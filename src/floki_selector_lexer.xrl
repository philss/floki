Definitions.

HEX = [0-9a-fA-F]
ESCAPED = \\([^0-9a-fA-F\r\n\f]|{HEX}({HEX}({HEX}({HEX}({HEX}{HEX}?)?)?)?)?(\r\n|[\s\t\r\n\f])?)
NON_ASCII = [^\x{0}-\x{7F}]
IDENTIFIER = ([-A-Za-z0-9_]|{NON_ASCII}|{ESCAPED})+
QUOTED = (\"[^"]*\"|\'[^']*\')
PARENTESIS = \([^)]*\)
INT = [0-9]+
NOT = (n|N)(o|O)(t|T)
HAS = (h|H)(a|A)(s|S)
ODD = (o|O)(d|D)(d|D)
EVEN = (e|E)(v|V)(e|E)(n|N)
W = [\s\t\r\n\f]
PSEUDO_PATT = (\+|-)?({INT})?(n|N)({W}*(\+|-){W}*{INT})?
SYMBOL = [\[\]*]
ATTRIBUTE_IDENTIFIER = \s[is]\]

Rules.

{IDENTIFIER}                         : {token, {identifier, TokenLine, unescape(TokenChars)}}.
{QUOTED}                             : {token, {quoted, TokenLine, remove_wrapper(TokenChars)}}.
{ATTRIBUTE_IDENTIFIER}               : {token, {attribute_identifier, TokenLine, TokenChars}}.
{SYMBOL}                             : {token, {TokenChars, TokenLine}}.
#{IDENTIFIER}                        : {token, {hash, TokenLine, unescape(tail(TokenChars))}}.
\.{IDENTIFIER}                       : {token, {class, TokenLine, unescape(tail(TokenChars))}}.
\:{NOT}\(                            : {token, {pseudo_not, TokenLine}}.
\:{HAS}\(                            : {token, {pseudo_has, TokenLine}}.
\:{IDENTIFIER}                       : {token, {pseudo, TokenLine, tail(TokenChars)}}.
\({W}*(\+|-)?{INT}{W}*\)             : {token, {pseudo_class_int, TokenLine, list_to_integer(string:trim(remove_wrapper(TokenChars)))}}.
\({W}*{ODD}{W}*\)                    : {token, {pseudo_class_odd, TokenLine}}.
\({W}*{EVEN}{W}*\)                   : {token, {pseudo_class_even, TokenLine}}.
\({W}*{PSEUDO_PATT}{W}*\)            : {token, {pseudo_class_pattern, TokenLine, remove_wrapper(TokenChars)}}.
\({QUOTED}\)                         : {token, {pseudo_class_quoted, TokenLine, remove_wrapper(remove_wrapper(TokenChars))}}.
{W}*\)                               : {token, {close_parentesis, TokenLine}}.
~=                                   : {token, {includes, TokenLine}}.
\|=                                  : {token, {dash_match, TokenLine}}.
\^=                                  : {token, {prefix_match, TokenLine}}.
\$=                                  : {token, {suffix_match, TokenLine}}.
\*=                                  : {token, {substring_match, TokenLine}}.
=                                    : {token, {equal, TokenLine}}.
{W}*,{W}*                            : {token, {comma, TokenLine}}.
{W}*>{W}*                            : {token, {greater, TokenLine}}.
{W}*\+{W}*                           : {token, {plus, TokenLine}}.
{W}*~{W}*                            : {token, {tilde, TokenLine}}.
{W}*\|{W}*                           : {token, {namespace_pipe, TokenLine}}.
{W}+                                 : {token, {space, TokenLine}}.
.                                    : {token, {unknown, TokenLine, TokenChars}}.

Erlang code.

-define(IS_HEX(C), ((C >= $0 andalso C =< $9) orelse (C >= $a andalso C =< $f) orelse (C >= $A andalso C =< $F))).
-define(IS_WHITESPACE(C), (C =:= $\s orelse C =:= $\t orelse C =:= $\r orelse C =:= $\n orelse C =:= $\f)).

remove_wrapper(Chars) ->
  Len = string:len(Chars),
  string:substr(Chars, 2, Len - 2).

tail([_|T]) ->
  T.

% Resolves CSS escapes in an identifier, as described in
% https://www.w3.org/TR/css-syntax-3/#consume-escaped-code-point
%
% A backslash followed by up to six hex digits is replaced by the code point
% they encode, and a single whitespace character after the digits is dropped.
% A backslash followed by any other character is replaced by that character.
unescape([]) ->
  [];
unescape([$\\ | Chars]) ->
  case take_hex(Chars, 6, []) of
    {[], [Char | Rest]} ->
      [Char | unescape(Rest)];
    {Hex, Rest} ->
      [hex_to_code_point(Hex) | unescape(skip_whitespace(Rest))]
  end;
unescape([Char | Rest]) ->
  [Char | unescape(Rest)].

take_hex([Char | Rest], N, Acc) when N > 0, ?IS_HEX(Char) ->
  take_hex(Rest, N - 1, [Char | Acc]);
take_hex(Rest, _N, Acc) ->
  {lists:reverse(Acc), Rest}.

skip_whitespace([$\r, $\n | Rest]) -> Rest;
skip_whitespace([Char | Rest]) when ?IS_WHITESPACE(Char) -> Rest;
skip_whitespace(Rest) -> Rest.

% Zero, surrogates and values past the last code point become U+FFFD.
hex_to_code_point(Hex) ->
  case list_to_integer(Hex, 16) of
    0 -> 16#FFFD;
    CodePoint when CodePoint >= 16#D800, CodePoint =< 16#DFFF -> 16#FFFD;
    CodePoint when CodePoint > 16#10FFFF -> 16#FFFD;
    CodePoint -> CodePoint
  end.
