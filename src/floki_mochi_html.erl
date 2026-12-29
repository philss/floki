%% @author Bob Ippolito <bob@mochimedia.com>
%% @copyright 2007 Mochi Media, Inc.
%%
%% Permission is hereby granted, free of charge, to any person obtaining a
%% copy of this software and associated documentation files (the "Software"),
%% to deal in the Software without restriction, including without limitation
%% the rights to use, copy, modify, merge, publish, distribute, sublicense,
%% and/or sell copies of the Software, and to permit persons to whom the
%% Software is furnished to do so, subject to the following conditions:
%%
%% The above copyright notice and this permission notice shall be included in
%% all copies or substantial portions of the Software.
%%
%% THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
%% IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
%% FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL
%% THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
%% LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
%% FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
%% DEALINGS IN THE SOFTWARE.

%% @doc Loosely tokenizes and generates parse trees for HTML 4.
-module(floki_mochi_html).
-export([
    tokens/1,
    parse/2,
    parse_document/2
]).
-ifdef(TEST).
-export([destack/1, destack/2, is_singleton/1]).
-endif.

%% This is a macro to placate syntax highlighters..

%% $\"
-define(QUOTE, $\").
%% $\'
-define(SQUOTE, $\').
-define(ADV_COL(S, N), S#decoder{
    column = N + S#decoder.column,
    offset = N + S#decoder.offset
}).
-define(INC_COL(S), S#decoder{
    column = 1 + S#decoder.column,
    offset = 1 + S#decoder.offset
}).
-define(INC_LINE(S), S#decoder{
    column = 1,
    line = 1 + S#decoder.line,
    offset = 1 + S#decoder.offset
}).
-define(INC_CHAR(S, C),
    case C of
        $\n ->
            S#decoder{
                column = 1,
                line = 1 + S#decoder.line,
                offset = 1 + S#decoder.offset
            };
        _ ->
            S#decoder{
                column = 1 + S#decoder.column,
                offset = 1 + S#decoder.offset
            }
    end
).

-define(IS_WHITESPACE(C),
    (C =:= $\s orelse C =:= $\t orelse C =:= $\r orelse C =:= $\n)
).
-define(IS_LETTER(C),
    ((C >= $A andalso C =< $Z) orelse (C >= $a andalso C =< $z))
).
-define(IS_LITERAL_SAFE(C),
    ((C >= $A andalso C =< $Z) orelse (C >= $a andalso C =< $z) orelse
        (C >= $0 andalso C =< $9))
).
-define(PROBABLE_CLOSE(C),
    (C =:= $> orelse ?IS_WHITESPACE(C))
).

-record(decoder, {
    line = 1,
    column = 1,
    offset = 0
}).

%% @type html_node() = {string(), [html_attr()], [html_node() | string()]}
%% @type html_attr() = {string(), string()}
%% @type html_token() = html_data() | start_tag() | end_tag() | inline_html() | html_comment() | html_doctype()
%% @type html_data() = {data, string(), Whitespace::boolean()}
%% @type start_tag() = {start_tag, Name, [html_attr()], Singleton::boolean()}
%% @type end_tag() = {end_tag, Name}
%% @type html_comment() = {comment, Comment}
%% @type html_doctype() = {doctype, [Doctype]}
%% @type inline_html() = {'=', iolist()}

%% External API.

%% @spec parse(string() | binary(), list()) -> html_node()
%% @doc tokenize and then transform the token stream into a HTML tree.
%%
%% The following option is supported:
%%
%% <dl>
%% <dt>`attributes_as_maps`</dt>
%% <dd>
%% When `true`, it configures the parser to use maps for the attributes.
%% It is `false` by default, which means attributes are going to be represented
%% as a list of tuples.
%% </dd>
%% </dl>
parse(Input, Opts) ->
    parse_tokens(tokens(Input), Opts).

%% @spec parse_document(string() | binary(), list()) -> [html_node() | string()]
%% @doc tokenize and then transform the token stream into a list of HTML nodes.
%%
%% Uses a non-binary atom sentinel (`root`) at the bottom of the stack with an
%% empty open-names multiset so user end tags (which `norm/2` always produces
%% as binaries) can never prematurely close the document root.
parse_document(Input, Opts) when is_list(Opts) ->
    {{root, [], Children}, _} = tree(tokens(Input), [{root, [], []}], open_names_new(), Opts),
    Children.

%% @spec parse_tokens([html_token()]) -> html_node()
%% @doc Transform the output of tokens(Doc) into a HTML tree.
parse_tokens(Tokens, Opts) when is_list(Tokens) andalso is_list(Opts) ->
    %% Skip over doctype, processing instructions
    [{start_tag, Tag, Attrs, false} | Rest] = find_document(Tokens, normal),
    Root = norm({Tag, Attrs}, Opts),
    {Tree, _} = tree(Rest, [Root], open_names_push(name_of(Root), open_names_new()), Opts),
    Tree.

find_document(Tokens = [{start_tag, _Tag, _Attrs, false} | _Rest], Mode) ->
    maybe_add_html_tag(Tokens, Mode);
find_document([{doctype, [<<"html">>]} | Rest], _Mode) ->
    find_document(Rest, html5);
find_document([_T | Rest], Mode) ->
    find_document(Rest, Mode);
find_document([], _Mode) ->
    [].

maybe_add_html_tag(Tokens = [{start_tag, Tag, _Attrs, false} | _], html5) when
    Tag =/= <<"html">>
->
    [{start_tag, <<"html">>, [], false} | Tokens];
maybe_add_html_tag(Tokens, _Mode) ->
    Tokens.

%% @spec tokens(StringOrBinary) -> [html_token()]
%% @doc Transform the input UTF-8 HTML into a token stream.
tokens(Input) ->
    tokens(iolist_to_binary(Input), #decoder{}, []).

tokens(B, S = #decoder{offset = O}, Acc) ->
    case B of
        <<_:O/binary>> ->
            lists:reverse(Acc);
        _ ->
            case tokenize(B, S) of
                {eof, _S1} ->
                    lists:reverse(Acc);
                {Tag, S1} ->
                    case parse_flag(Tag) of
                        script ->
                            {Tag2, S2} = tokenize_script(B, S1),
                            tokens(B, S2, [Tag2, Tag | Acc]);
                        style ->
                            {Tag2, S2} = tokenize_style(B, S1),
                            tokens(B, S2, [Tag2, Tag | Acc]);
                        title ->
                            {Tag2, S2} = tokenize_title(B, S1),
                            tokens(B, S2, [Tag2, Tag | Acc]);
                        textarea ->
                            {Tag2, S2} = tokenize_textarea(B, S1),
                            tokens(B, S2, [Tag2, Tag | Acc]);
                        none ->
                            tokens(B, S1, [Tag | Acc])
                    end
            end
    end.

parse_flag({start_tag, B, _, false}) ->
    case B of
        <<"script">> ->
            script;
        <<"style">> ->
            style;
        <<"title">> ->
            title;
        <<"textarea">> ->
            textarea;
        _ ->
            none
    end;
parse_flag(_) ->
    none.

tokenize(B, S = #decoder{offset = O}) ->
    case B of
        <<_:O/binary, "<!--", _/binary>> ->
            tokenize_comment(B, ?ADV_COL(S, 4));
        <<_:O/binary, "<!doctype", _/binary>> ->
            tokenize_doctype(B, ?ADV_COL(S, 9));
        <<_:O/binary, "<!DOCTYPE", _/binary>> ->
            tokenize_doctype(B, ?ADV_COL(S, 9));
        <<_:O/binary, "<![CDATA[", _/binary>> ->
            tokenize_cdata(B, ?ADV_COL(S, 9));
        <<_:O/binary, "<!", _/binary>> ->
            tokenize_bogus_comment(B, ?ADV_COL(S, 2));
        <<_:O/binary, "<?php", _/binary>> ->
            {Body, S1} = raw_qgt(B, ?ADV_COL(S, 2)),
            {{pi, Body, []}, S1};
        <<_:O/binary, "<?", _/binary>> ->
            {Tag, S1} = tokenize_literal(B, ?ADV_COL(S, 2)),
            {Attrs, S2} = tokenize_attributes(B, S1),
            S3 = find_qgt(B, S2),
            {{pi, Tag, Attrs}, S3};
        <<_:O/binary, "&", _/binary>> ->
            tokenize_text_charref(B, ?INC_COL(S));
        <<_:O/binary, "</", _/binary>> ->
            {Tag, S1} = tokenize_literal(B, ?ADV_COL(S, 2)),
            case find_gt(B, S1) of
                {S2, _, true} ->
                    {{end_tag, Tag}, S2};
                {S2, _, false} ->
                    %% Incomplete end tag at EOF (eof-in-tag): discard instead of
                    %% emitting an end_tag token.
                    {eof, S2}
            end;
        <<_:O/binary, "<">> ->
            {{data, <<"<">>, false}, ?INC_COL(S)};
        <<_:O/binary, "<", C, _/binary>> when
            ?IS_WHITESPACE(C); not ?IS_LETTER(C)
        ->
            %% This isn't really strict HTML
            {{data, Data, _Whitespace}, S1} = tokenize_data(B, ?INC_COL(S)),
            {{data, <<$<, Data/binary>>, false}, S1};
        <<_:O/binary, "<", _/binary>> ->
            {Tag, S1} = tokenize_literal(B, ?INC_COL(S)),
            {Attrs, S2} = tokenize_attributes(B, S1),
            case find_gt(B, S2) of
                {S3, HasSlash, true} ->
                    Singleton = HasSlash orelse is_singleton(Tag),
                    {{start_tag, Tag, Attrs, Singleton}, S3};
                {S3, _HasSlash, false} ->
                    %% Incomplete start tag at EOF (eof-in-tag): discard instead of
                    %% emitting a start_tag token.
                    {eof, S3}
            end;
        _ ->
            tokenize_data(B, S)
    end.

tree_data([{data, Data, Whitespace} | Rest], AllWhitespace, Acc) ->
    tree_data(Rest, (Whitespace andalso AllWhitespace), [Data | Acc]);
tree_data(Rest, AllWhitespace, Acc) ->
    {iolist_to_binary(lists:reverse(Acc)), AllWhitespace, Rest}.

tree([], Stack, _Names, _Opts) ->
    {destack(Stack), []};
tree([{end_tag, Tag} | Rest], Stack, Names, Opts) ->
    case destack(norm(Tag, Opts), Stack, Names) of
        {S, Names1} when is_list(S) ->
            tree(Rest, S, Names1, Opts);
        {Result, _Names1} ->
            {Result, []}
    end;
tree([{start_tag, Tag, Attrs, true} | Rest], S, Names, Opts) ->
    tree(Rest, append_stack_child(norm({Tag, Attrs}, Opts), S), Names, Opts);
tree([{start_tag, Tag, Attrs, false} | Rest], S, Names, Opts) ->
    {S1, Names1} = stack(norm({Tag, Attrs}, Opts), S, Names),
    tree(Rest, S1, Names1, Opts);
tree([T = {pi, _Tag, _Attrs} | Rest], S, Names, Opts) ->
    tree(Rest, append_stack_child(T, S), Names, Opts);
tree([T = {comment, _Comment} | Rest], S, Names, Opts) ->
    tree(Rest, append_stack_child(T, S), Names, Opts);
tree(L = [{data, _Data, _Whitespace} | _], S, Names, Opts) ->
    case tree_data(L, true, []) of
        {Data, true, Rest} ->
            case lists:keyfind(keep_whitespace_text, 1, Opts) of
                {keep_whitespace_text, true} ->
                    tree(Rest, append_stack_child(Data, S), Names, Opts);
                _ ->
                    tree(Rest, S, Names, Opts)
            end;
        {Data, false, Rest} ->
            tree(Rest, append_stack_child(Data, S), Names, Opts)
    end;
tree([{doctype, _} | Rest], Stack, Names, Opts) ->
    tree(Rest, Stack, Names, Opts).

norm({Tag, Attrs}, Opts) ->
    Attrs0 = [{norm(K, Opts), iolist_to_binary(V)} || {K, V} <- Attrs],
    case lists:keyfind(attributes_as_maps, 1, Opts) of
        {attributes_as_maps, true} ->
            % The HTML specs says we should ignore duplicated attributes and keep the first
            % occurrence of a given key.
            % Since `maps:from_list/1` does the opposite, we need to reverse the attributes.
            % See https://github.com/philss/floki/pull/467#discussion_r1225548333
            {norm(Tag, Opts), maps:from_list(lists:reverse(Attrs0)), []};
        _ ->
            {norm(Tag, Opts), Attrs0, []}
    end;
norm(Tag, _Opts) when is_binary(Tag) ->
    Tag;
norm(Tag, _Opts) ->
    list_to_binary(string:to_lower(Tag)).

stack(T1 = {<<"p">>, _, _}, Stack, Names) ->
    case open_names_member(<<"p">>, Names) andalso p_in_button_scope(Stack) of
        true ->
            {S1, Names1} = destack(<<"p">>, Stack, Names),
            {[T1 | S1], open_names_push(<<"p">>, Names1)};
        false ->
            {[T1 | Stack], open_names_push(<<"p">>, Names)}
    end;
stack(T1 = {TN, _, _}, Stack = [{TN, _, _} | _Rest], Names) when
    TN =:= <<"li">> orelse TN =:= <<"option">>
->
    {S1, Names1} = destack(TN, Stack, Names),
    {[T1 | S1], open_names_push(TN, Names1)};
stack(T1 = {TN0, _, _}, Stack = [{TN1, _, _} | _Rest], Names) when
    (TN0 =:= <<"dd">> orelse TN0 =:= <<"dt">>) andalso
        (TN1 =:= <<"dd">> orelse TN1 =:= <<"dt">>)
->
    {S1, Names1} = destack(TN1, Stack, Names),
    {[T1 | S1], open_names_push(TN0, Names1)};
stack(T1 = {TN, _, _}, Stack, Names) ->
    {[T1 | Stack], open_names_push(TN, Names)}.

p_in_button_scope([{<<"p">>, _, _} | _]) ->
    true;
p_in_button_scope([{TN, _, _} | _]) when
    TN =:= <<"applet">> orelse TN =:= <<"caption">> orelse TN =:= <<"html">> orelse
        TN =:= <<"table">> orelse TN =:= <<"td">> orelse TN =:= <<"th">> orelse
        TN =:= <<"marquee">> orelse TN =:= <<"object">> orelse TN =:= <<"template">> orelse
        TN =:= <<"button">>
->
    false;
p_in_button_scope([_ | Rest]) ->
    p_in_button_scope(Rest);
p_in_button_scope([]) ->
    false.

append_stack_child(StartTag, [{Name, Attrs, Acc} | Stack]) ->
    [{Name, Attrs, [StartTag | Acc]} | Stack].

%% @doc Names-aware wrapper around destack/2.
%%
%% `Names` is a multiset (`#{TagName => Count}`) of the tag names of the frames
%% currently on the top level of `Stack`. It lets us answer "is there an open
%% element with this name?" in O(1) instead of scanning the whole stack on every
%% end tag. This is what keeps parsing of malformed input (many non-matching end
%% tags against a deep stack) linear instead of quadratic.
%%
%% The parse tree produced is identical to the one produced by destack/2 alone:
%% when a matching open element exists we delegate to destack/2 unchanged; when
%% none exists we reproduce destack/2's "no match" result directly. Returns
%% `{StackOrTree, Names}`.
destack(<<"br">>, Stack, Names) ->
    %% Mirrors destack(<<"br">>, Stack) -> Stack. No frame opened or closed.
    {Stack, Names};
destack(TagName, Stack, Names) when is_list(Stack) ->
    case open_names_member(TagName, Names) of
        false ->
            %% No open element on the stack has this name, so destack/2 would scan
            %% the whole stack, find nothing, and take its `{_, []}` branch. We
            %% reproduce that branch's result without the scan.
            case is_singleton(TagName) of
                true ->
                    %% Rare recovery path (e.g. a </link> with a matching open tag
                    %% nested in the top frame's children). destack/2 only ever
                    %% restructures the children of the top frame here, so the set
                    %% of top-level frame names is unchanged.
                    {destack(TagName, Stack), Names};
                false ->
                    %% The common malformed case: a stray end tag with no matching
                    %% open element. destack/2 returns the stack unchanged.
                    {Stack, Names}
            end;
        true ->
            %% A matching open element exists: let the reference implementation do
            %% the exact tree transformation, then update the multiset from the
            %% frames it unfurled (everything at or above the first match).
            Result = destack(TagName, Stack),
            case is_list(Result) of
                true ->
                    F = fun
                        ({T, _, _}) when T =:= TagName -> false;
                        (_) -> true
                    end,
                    {Pre, _Suf} = lists:splitwith(F, Stack),
                    Removed = [name_of(Frame) || Frame <- Pre] ++ [TagName],
                    {Result, open_names_remove(Removed, Names)};
                false ->
                    %% The whole stack was unfurled into a single completed node.
                    {Result, open_names_new()}
            end
    end.

%% --- open-frame name multiset -------------------------------------------------

name_of(Frame) -> element(1, Frame).

open_names_new() -> #{}.

open_names_member(Name, Names) -> is_map_key(Name, Names).

open_names_push(Name, Names) ->
    case Names of
        #{Name := Count} -> Names#{Name := Count + 1};
        _ -> Names#{Name => 1}
    end.

open_names_remove([], Names) ->
    Names;
open_names_remove([Name | Rest], Names) ->
    open_names_remove(Rest, open_names_pop(Name, Names)).

open_names_pop(Name, Names) ->
    case Names of
        #{Name := 1} -> maps:remove(Name, Names);
        #{Name := Count} -> Names#{Name := Count - 1};
        _ -> Names
    end.

destack(<<"br">>, Stack) ->
    %% This is an ugly hack to make dumb_br_test() pass,
    %% this makes it such that br can never have children.
    Stack;
destack(TagName, Stack) when is_list(Stack) ->
    F = fun(X) ->
        case X of
            {TagName, _, _} ->
                false;
            _ ->
                true
        end
    end,
    case lists:splitwith(F, Stack) of
        {_, []} ->
            %% If we're parsing something like XML we might find
            %% a <link>tag</link> that is normally a singleton
            %% in HTML but isn't here
            case {is_singleton(TagName), Stack} of
                {true, [{T0, A0, Acc0} | Post0]} ->
                    case lists:splitwith(F, Acc0) of
                        {_, []} ->
                            %% Actually was a singleton
                            Stack;
                        {Pre, [{T1, A1, Acc1} | Post1]} ->
                            [
                                {T0, A0, [{T1, A1, Acc1 ++ lists:reverse(Pre)} | Post1]}
                                | Post0
                            ]
                    end;
                _ ->
                    %% No match, no state change
                    Stack
            end;
        {_Pre, [_T]} ->
            %% Unfurl the whole stack, we're done
            destack(Stack);
        {Pre, [T, {T0, A0, Acc0} | Post]} ->
            %% Unfurl up to the tag, then accumulate it
            [{T0, A0, [destack(Pre ++ [T]) | Acc0]} | Post]
    end.

destack([{Tag, Attrs, Acc}]) ->
    {Tag, Attrs, lists:reverse(Acc)};
destack([{T1, A1, Acc1}, {T0, A0, Acc0} | Rest]) ->
    destack([{T0, A0, [{T1, A1, lists:reverse(Acc1)} | Acc0]} | Rest]).

is_singleton(<<"area">>) -> true;
is_singleton(<<"base">>) -> true;
is_singleton(<<"br">>) -> true;
is_singleton(<<"col">>) -> true;
is_singleton(<<"embed">>) -> true;
is_singleton(<<"hr">>) -> true;
is_singleton(<<"img">>) -> true;
is_singleton(<<"input">>) -> true;
is_singleton(<<"keygen">>) -> true;
is_singleton(<<"link">>) -> true;
is_singleton(<<"meta">>) -> true;
is_singleton(<<"param">>) -> true;
is_singleton(<<"source">>) -> true;
is_singleton(<<"track">>) -> true;
is_singleton(<<"wbr">>) -> true;
is_singleton(_) -> false.

tokenize_data(B, S = #decoder{offset = O}) ->
    tokenize_data(B, S, O, true).

tokenize_data(B, S = #decoder{offset = O}, Start, Whitespace) ->
    case B of
        <<_:O/binary, C, _/binary>> when (C =/= $< andalso C =/= $&) ->
            tokenize_data(
                B,
                ?INC_CHAR(S, C),
                Start,
                (Whitespace andalso ?IS_WHITESPACE(C))
            );
        _ ->
            Len = O - Start,
            <<_:Start/binary, Data:Len/binary, _/binary>> = B,
            {{data, Data, Whitespace}, S}
    end.

tokenize_attributes(B, S) ->
    tokenize_attributes(B, S, []).

tokenize_attributes(B, S = #decoder{offset = O}, Acc) ->
    case B of
        <<_:O/binary>> ->
            {lists:reverse(Acc), S};
        <<_:O/binary, C, _/binary>> when (C =:= $> orelse C =:= $/) ->
            {lists:reverse(Acc), S};
        <<_:O/binary, "?>", _/binary>> ->
            {lists:reverse(Acc), S};
        <<_:O/binary, C, _/binary>> when ?IS_WHITESPACE(C) ->
            tokenize_attributes(B, ?INC_CHAR(S, C), Acc);
        _ ->
            {Attr, S1} = tokenize_literal(B, S),
            {Value, S2} = tokenize_attr_value(Attr, B, S1),
            tokenize_attributes(B, S2, [{Attr, Value} | Acc])
    end.

tokenize_attr_value(Attr, B, S) ->
    S1 = skip_whitespace(B, S),
    O = S1#decoder.offset,
    case B of
        <<_:O/binary, "=", _/binary>> ->
            S2 = skip_whitespace(B, ?INC_COL(S1)),
            tokenize_quoted_or_unquoted_attr_value(B, S2);
        _ ->
            {Attr, S1}
    end.

tokenize_quoted_or_unquoted_attr_value(B, S = #decoder{offset = O}) ->
    case B of
        <<_:O/binary>> ->
            {<<>>, S};
        <<_:O/binary, Q, _/binary>> when
            Q =:= ?QUOTE orelse
                Q =:= ?SQUOTE
        ->
            tokenize_quoted_attr_value(B, ?INC_COL(S), [], Q);
        <<_:O/binary, _/binary>> ->
            tokenize_unquoted_attr_value(B, S, [])
    end.

tokenize_quoted_attr_value(B, S = #decoder{offset = O}, Acc, Q) ->
    case B of
        <<_:O/binary>> ->
            {iolist_to_binary(lists:reverse(Acc)), S};
        <<_:O/binary, $&, _/binary>> ->
            {{data, Data, false}, S1} = tokenize_charref(B, ?INC_COL(S)),
            tokenize_quoted_attr_value(B, S1, [Data | Acc], Q);
        <<_:O/binary, Q, _/binary>> ->
            {iolist_to_binary(lists:reverse(Acc)), ?INC_COL(S)};
        <<_:O/binary, C, _/binary>> ->
            tokenize_quoted_attr_value(B, ?INC_COL(S), [C | Acc], Q)
    end.

tokenize_unquoted_attr_value(B, S = #decoder{offset = O}, Acc) ->
    case B of
        <<_:O/binary>> ->
            {iolist_to_binary(lists:reverse(Acc)), S};
        <<_:O/binary, $&, _/binary>> ->
            {{data, Data, false}, S1} = tokenize_charref(B, ?INC_COL(S)),
            tokenize_unquoted_attr_value(B, S1, [Data | Acc]);
        <<_:O/binary, $/, $>, _/binary>> ->
            {iolist_to_binary(lists:reverse(Acc)), S};
        <<_:O/binary, C, _/binary>> when ?PROBABLE_CLOSE(C) ->
            {iolist_to_binary(lists:reverse(Acc)), S};
        <<_:O/binary, C, _/binary>> ->
            tokenize_unquoted_attr_value(B, ?INC_COL(S), [C | Acc])
    end.

skip_whitespace(B, S = #decoder{offset = O}) ->
    case B of
        <<_:O/binary, C, _/binary>> when ?IS_WHITESPACE(C) ->
            skip_whitespace(B, ?INC_CHAR(S, C));
        _ ->
            S
    end.

tokenize_literal(Bin, S = #decoder{offset = O}) ->
    case Bin of
        <<_:O/binary, C, _/binary>> when
            C =:= $> orelse
                C =:= $/ orelse
                C =:= $=
        ->
            %% Handle case where tokenize_literal would consume
            %% 0 chars. http://github.com/mochi/mochiweb/pull/13
            {[C], ?INC_COL(S)};
        _ ->
            tokenize_literal(Bin, S, [])
    end.

tokenize_literal(Bin, S = #decoder{offset = O}, Acc) ->
    case Bin of
        <<_:O/binary, $&, _/binary>> ->
            {{data, Data, false}, S1} = tokenize_charref(Bin, ?INC_COL(S)),
            tokenize_literal(Bin, S1, [Data | Acc]);
        <<_:O/binary, C, _/binary>> when
            not (?IS_WHITESPACE(C) orelse
                C =:= $> orelse
                C =:= $/ orelse
                C =:= $=)
        ->
            tokenize_literal(Bin, ?INC_COL(S), [C | Acc]);
        _ ->
            {iolist_to_binary(string:to_lower(lists:reverse(Acc))), S}
    end.

raw_qgt(Bin, S = #decoder{offset = O}) ->
    raw_qgt(Bin, S, O).

raw_qgt(Bin, S = #decoder{offset = O}, Start) ->
    case Bin of
        <<_:O/binary, "?>", _/binary>> ->
            Len = O - Start,
            <<_:Start/binary, Raw:Len/binary, _/binary>> = Bin,
            {Raw, ?ADV_COL(S, 2)};
        <<_:O/binary, C, _/binary>> ->
            raw_qgt(Bin, ?INC_CHAR(S, C), Start);
        <<_:O/binary>> ->
            <<_:Start/binary, Raw/binary>> = Bin,
            {Raw, S}
    end.

find_qgt(Bin, S = #decoder{offset = O}) ->
    case Bin of
        <<_:O/binary, "?>", _/binary>> ->
            ?ADV_COL(S, 2);
        <<_:O/binary, ">", _/binary>> ->
            ?ADV_COL(S, 1);
        <<_:O/binary, "/>", _/binary>> ->
            ?ADV_COL(S, 2);
        <<_:O/binary, C, _/binary>> ->
            find_qgt(Bin, ?INC_CHAR(S, C));
        <<_:O/binary>> ->
            S
    end.

find_gt(Bin, S) ->
    find_gt(Bin, S, false).

find_gt(Bin, S = #decoder{offset = O}, HasSlash) ->
    case Bin of
        <<_:O/binary, $/, _/binary>> ->
            find_gt(Bin, ?INC_COL(S), true);
        <<_:O/binary, $>, _/binary>> ->
            {?INC_COL(S), HasSlash, true};
        <<_:O/binary, C, _/binary>> ->
            find_gt(Bin, ?INC_CHAR(S, C), HasSlash);
        _ ->
            {S, HasSlash, false}
    end.

tokenize_charref(Bin, S = #decoder{offset = O}) ->
    try
        case tokenize_charref_raw(Bin, S, O) of
            {C1, S1} when C1 >= 16#D800 andalso C1 =< 16#DFFF ->
                %% Surrogate pair
                tokeninize_charref_surrogate_pair(Bin, S1, C1);
            {Unichar, S1} when is_integer(Unichar) ->
                %% CHANGED: Previously this was mochiutf8:codepoint_to_bytes(Unichar)
                %% but that is equivalent to the below.
                {{data, <<Unichar/utf8>>, false}, S1}
        end
    catch
        throw:invalid_charref ->
            {{data, <<"&">>, false}, S}
    end.

%% In text, the HTML spec allows a legacy subset of named character references
%% (like `&nbsp` or `&amp`) to omit the trailing semicolon. When the regular
%% lookup fails, try the longest alphanumeric prefix that is such a reference.
tokenize_text_charref(Bin, S = #decoder{offset = O}) ->
    case tokenize_charref(Bin, S) of
        {{data, <<"&">>, false}, S} = Failed ->
            case legacy_charref(Bin, O) of
                {ok, Data, Len} ->
                    {{data, Data, false}, ?ADV_COL(S, Len)};
                error ->
                    Failed
            end;
        Result ->
            Result
    end.

legacy_charref(Bin, Start) ->
    <<_:Start/binary, Rest/binary>> = Bin,
    legacy_charref_prefix(alnum_prefix_len(Rest, 0), Rest).

legacy_charref_prefix(Len, _Rest) when Len < 2 ->
    error;
legacy_charref_prefix(Len, Rest) ->
    <<Name:Len/binary, _/binary>> = Rest,
    case 'Elixir.Floki.Entities':decode(<<$&, Name/binary>>) of
        {ok, <<_/utf8>> = Data} ->
            {ok, Data, Len};
        _ ->
            legacy_charref_prefix(Len - 1, Rest)
    end.

alnum_prefix_len(<<C, Rest/binary>>, N) when
    ?IS_LETTER(C) orelse (C >= $0 andalso C =< $9)
->
    alnum_prefix_len(Rest, N + 1);
alnum_prefix_len(_, N) ->
    N.

tokeninize_charref_surrogate_pair(Bin, S = #decoder{offset = O}, C1) ->
    case Bin of
        <<_:O/binary, $&, _/binary>> ->
            case tokenize_charref_raw(Bin, ?INC_COL(S), O + 1) of
                {C2, S1} when C2 >= 16#D800 andalso C1 =< 16#DFFF ->
                    {
                        {data,
                            unicode:characters_to_binary(
                                <<C1:16, C2:16>>,
                                utf16,
                                utf8
                            ),
                            false},
                        S1
                    };
                _ ->
                    throw(invalid_charref)
            end;
        _ ->
            throw(invalid_charref)
    end.

tokenize_charref_raw(Bin, S = #decoder{offset = O}, Start) ->
    case Bin of
        <<_:O/binary>> ->
            throw(invalid_charref);
        <<_:O/binary, C, _/binary>> when
            ?IS_WHITESPACE(C) orelse
                C =:= ?SQUOTE orelse
                C =:= ?QUOTE orelse
                C =:= $/ orelse
                C =:= $>
        ->
            throw(invalid_charref);
        <<_:O/binary, $;, _/binary>> ->
            Len = O - Start,
            %% CHANGED: Previously this was mochiweb_charref:charref/1
            %% but the functionality below is equivalent;
            <<_:Start/binary, Raw:Len/binary, _/binary>> = Bin,

            case 'Elixir.Floki.Entities':decode(<<$&, Raw/binary, $;>>) of
                {ok, <<CP/utf8>>} ->
                    {CP, ?INC_COL(S)};
                _ ->
                    throw(invalid_charref)
            end;
        _ ->
            tokenize_charref_raw(Bin, ?INC_COL(S), Start)
    end.

tokenize_doctype(Bin, S) ->
    tokenize_doctype(Bin, S, []).

tokenize_doctype(Bin, S = #decoder{offset = O}, Acc) ->
    case Bin of
        <<_:O/binary>> ->
            {{doctype, lists:reverse(Acc)}, S};
        <<_:O/binary, $>, _/binary>> ->
            {{doctype, lists:reverse(Acc)}, ?INC_COL(S)};
        <<_:O/binary, C, _/binary>> when ?IS_WHITESPACE(C) ->
            tokenize_doctype(Bin, ?INC_CHAR(S, C), Acc);
        _ ->
            {Word, S1} = tokenize_word_or_literal(Bin, S),
            tokenize_doctype(Bin, S1, [Word | Acc])
    end.

tokenize_word_or_literal(Bin, S = #decoder{offset = O}) ->
    case Bin of
        <<_:O/binary, C, _/binary>> when C =:= ?QUOTE orelse C =:= ?SQUOTE ->
            tokenize_word(Bin, ?INC_COL(S), C);
        <<_:O/binary, C, _/binary>> when not ?IS_WHITESPACE(C) ->
            %% Sanity check for whitespace
            tokenize_literal(Bin, S)
    end.

tokenize_word(Bin, S, Quote) ->
    tokenize_word(Bin, S, Quote, []).

tokenize_word(Bin, S = #decoder{offset = O}, Quote, Acc) ->
    case Bin of
        <<_:O/binary>> ->
            {iolist_to_binary(lists:reverse(Acc)), S};
        <<_:O/binary, Quote, _/binary>> ->
            {iolist_to_binary(lists:reverse(Acc)), ?INC_COL(S)};
        <<_:O/binary, $&, _/binary>> ->
            {{data, Data, false}, S1} = tokenize_charref(Bin, ?INC_COL(S)),
            tokenize_word(Bin, S1, Quote, [Data | Acc]);
        <<_:O/binary, C, _/binary>> ->
            tokenize_word(Bin, ?INC_CHAR(S, C), Quote, [C | Acc])
    end.

tokenize_cdata(Bin, S = #decoder{offset = O}) ->
    tokenize_cdata(Bin, S, O).

tokenize_cdata(Bin, S = #decoder{offset = O}, Start) ->
    case Bin of
        <<_:O/binary, "]]>", _/binary>> ->
            Len = O - Start,
            <<_:Start/binary, Raw:Len/binary, _/binary>> = Bin,
            {{data, Raw, false}, ?ADV_COL(S, 3)};
        <<_:O/binary, C, _/binary>> ->
            tokenize_cdata(Bin, ?INC_CHAR(S, C), Start);
        _ ->
            <<_:O/binary, Raw/binary>> = Bin,
            {{data, Raw, false}, S}
    end.

tokenize_comment(Bin, S = #decoder{offset = O}) ->
    tokenize_comment(Bin, S, O).

tokenize_comment(Bin, S = #decoder{offset = O}, Start) ->
    case Bin of
        <<_:O/binary, "-->", _/binary>> ->
            Len = O - Start,
            <<_:Start/binary, Raw:Len/binary, _/binary>> = Bin,
            {{comment, Raw}, ?ADV_COL(S, 3)};
        <<_:O/binary, C, _/binary>> ->
            tokenize_comment(Bin, ?INC_CHAR(S, C), Start);
        <<_:Start/binary, Raw/binary>> ->
            {{comment, Raw}, S}
    end.

tokenize_bogus_comment(Bin, S = #decoder{offset = O}) ->
    tokenize_bogus_comment(Bin, S, O).

tokenize_bogus_comment(Bin, S = #decoder{offset = O}, Start) ->
    case Bin of
        <<_:O/binary, $>, _/binary>> ->
            Len = O - Start,
            <<_:Start/binary, Raw:Len/binary, _/binary>> = Bin,
            {{comment, Raw}, ?INC_COL(S)};
        <<_:O/binary, C, _/binary>> ->
            tokenize_bogus_comment(Bin, ?INC_CHAR(S, C), Start);
        <<_:Start/binary, Raw/binary>> ->
            {{comment, Raw}, S}
    end.

tokenize_script(Bin, S = #decoder{offset = O}) ->
    tokenize_script(Bin, S, O).

tokenize_script(Bin, S = #decoder{offset = O}, Start) ->
    case Bin of
        %% Just a look-ahead, we want the end_tag separately
        <<_:O/binary, $<, $/, SS, CC, RR, II, PP, TT, ZZ, _/binary>> when
            (SS =:= $s orelse SS =:= $S) andalso
                (CC =:= $c orelse CC =:= $C) andalso
                (RR =:= $r orelse RR =:= $R) andalso
                (II =:= $i orelse II =:= $I) andalso
                (PP =:= $p orelse PP =:= $P) andalso
                (TT =:= $t orelse TT =:= $T) andalso
                ?PROBABLE_CLOSE(ZZ)
        ->
            Len = O - Start,
            <<_:Start/binary, Raw:Len/binary, _/binary>> = Bin,
            {{data, Raw, false}, S};
        <<_:O/binary, C, _/binary>> ->
            tokenize_script(Bin, ?INC_CHAR(S, C), Start);
        <<_:Start/binary, Raw/binary>> ->
            {{data, Raw, false}, S}
    end.

tokenize_style(Bin, S = #decoder{offset = O}) ->
    tokenize_style(Bin, S, O).

tokenize_style(Bin, S = #decoder{offset = O}, Start) ->
    case Bin of
        %% Just a look-ahead, we want the end_tag separately
        <<_:O/binary, $<, $/, SS, TT, YY, LL, EE, ZZ, _/binary>> when
            (SS =:= $s orelse SS =:= $S) andalso
                (TT =:= $t orelse TT =:= $T) andalso
                (YY =:= $y orelse YY =:= $Y) andalso
                (LL =:= $l orelse LL =:= $L) andalso
                (EE =:= $e orelse EE =:= $E) andalso
                ?PROBABLE_CLOSE(ZZ)
        ->
            Len = O - Start,
            <<_:Start/binary, Raw:Len/binary, _/binary>> = Bin,
            {{data, Raw, false}, S};
        <<_:O/binary, C, _/binary>> ->
            tokenize_style(Bin, ?INC_CHAR(S, C), Start);
        <<_:Start/binary, Raw/binary>> ->
            {{data, Raw, false}, S}
    end.

tokenize_title(Bin, S = #decoder{offset = O}) ->
    tokenize_title(Bin, S, O).

tokenize_title(Bin, S = #decoder{offset = O}, Start) ->
    case Bin of
        %% Just a look-ahead, we want the end_tag separately
        <<_:O/binary, $<, $/, TT, II, TT2, LL, EE, ZZ, _/binary>> when
            (TT =:= $t orelse TT =:= $T) andalso
                (II =:= $i orelse II =:= $I) andalso
                (TT2 =:= $t orelse TT2 =:= $T) andalso
                (LL =:= $l orelse LL =:= $L) andalso
                (EE =:= $e orelse EE =:= $E) andalso
                ?PROBABLE_CLOSE(ZZ)
        ->
            Len = O - Start,
            <<_:Start/binary, Raw:Len/binary, _/binary>> = Bin,
            {{data, Raw, false}, S};
        <<_:O/binary, C, _/binary>> ->
            tokenize_title(Bin, ?INC_CHAR(S, C), Start);
        <<_:Start/binary, Raw/binary>> ->
            {{data, Raw, false}, S}
    end.

tokenize_textarea(Bin, S = #decoder{offset = O}) ->
    tokenize_textarea(Bin, S, O).

tokenize_textarea(Bin, S = #decoder{offset = O}, Start) ->
    case Bin of
        %% Just a look-ahead, we want the end_tag separately
        <<_:O/binary, $<, $/, TT, EE, XX, TT2, AA, RR, EE2, AA2, ZZ, _/binary>> when
            (TT =:= $t orelse TT =:= $T) andalso
                (EE =:= $e orelse EE =:= $E) andalso
                (XX =:= $x orelse XX =:= $X) andalso
                (TT2 =:= $t orelse TT2 =:= $T) andalso
                (AA =:= $a orelse AA =:= $A) andalso
                (RR =:= $r orelse RR =:= $R) andalso
                (EE2 =:= $e orelse EE2 =:= $E) andalso
                (AA2 =:= $a orelse AA2 =:= $A) andalso
                ?PROBABLE_CLOSE(ZZ)
        ->
            Len = O - Start,
            <<_:Start/binary, Raw:Len/binary, _/binary>> = Bin,
            {{data, Raw, false}, S};
        <<_:O/binary, C, _/binary>> ->
            tokenize_textarea(Bin, ?INC_CHAR(S, C), Start);
        <<_:Start/binary, Raw/binary>> ->
            {{data, Raw, false}, S}
    end.
