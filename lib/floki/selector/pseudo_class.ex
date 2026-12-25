defmodule Floki.Selector.PseudoClass do
  @moduledoc false

  require Logger

  # Represents a pseudo-class selector
  defstruct name: "", value: nil

  alias Floki.HTMLTree.{HTMLNode, Text}
  alias Floki.Selector.Functional

  @type t :: %__MODULE__{
          name: String.t(),
          value: String.t() | [Floki.Selector.t()]
        }

  defimpl String.Chars do
    def to_string(%{name: name, value: nil}) do
      ":#{name}"
    end

    def to_string(%{name: name, value: selectors}) when is_list(selectors) do
      ":#{name}(#{Enum.join(selectors)})"
    end

    def to_string(pseudo_class) do
      ":#{pseudo_class.name}(#{pseudo_class.value})"
    end
  end

  @doc false
  # Name of the pseudo-class that has the positions needed to match the given
  # one, or `nil` if it doesn't depend on the position among siblings.
  def position_name("first-child"), do: "nth-child"
  def position_name("last-child"), do: "nth-last-child"
  def position_name("first-of-type"), do: "nth-of-type"
  def position_name("last-of-type"), do: "nth-last-of-type"

  def position_name(name)
      when name in ["nth-child", "nth-last-child", "nth-of-type", "nth-last-of-type"],
      do: name

  def position_name(_name), do: nil

  @doc false
  # Calculates the positions of all nodes with many siblings at once. Doing it
  # for each node when matching would go through its siblings every time.
  def sibling_positions(tree, name) do
    children_ids = for {_id, %HTMLNode{children_nodes_ids: ids}} <- tree.nodes, do: ids

    [tree.root_nodes_ids | children_ids]
    |> Enum.filter(&many_siblings?/1)
    |> Enum.reduce([], &add_positions(name, &1, tree.nodes, &2))
    |> Map.new()
  end

  # For short lists it is faster to go through the siblings when matching.
  defp many_siblings?(ids), do: Enum.drop(ids, 16) != []

  # The ids of siblings are stored from last to first.
  defp add_positions("nth-child", ids, nodes, acc),
    do: child_positions(Enum.reverse(ids), nodes, 1, acc)

  defp add_positions("nth-last-child", ids, nodes, acc),
    do: child_positions(ids, nodes, 1, acc)

  defp add_positions("nth-of-type", ids, nodes, acc),
    do: type_positions(Enum.reverse(ids), nodes, %{}, acc)

  defp add_positions("nth-last-of-type", ids, nodes, acc),
    do: type_positions(ids, nodes, %{}, acc)

  defp child_positions([], _nodes, _position, acc), do: acc

  defp child_positions([id | rest], nodes, position, acc) do
    case nodes do
      %{^id => %HTMLNode{}} -> child_positions(rest, nodes, position + 1, [{id, position} | acc])
      _ -> child_positions(rest, nodes, position, acc)
    end
  end

  defp type_positions([], _nodes, _counts, acc), do: acc

  defp type_positions([id | rest], nodes, counts, acc) do
    case nodes do
      %{^id => %HTMLNode{type: type}} ->
        position = Map.get(counts, type, 0) + 1
        type_positions(rest, nodes, Map.put(counts, type, position), [{id, position} | acc])

      _ ->
        type_positions(rest, nodes, counts, acc)
    end
  end

  def match_nth_child?(tree, html_node, %__MODULE__{value: value}) do
    tree
    |> node_position(html_node, "nth-child")
    |> match_position?(value, "nth-child")
  end

  def match_nth_of_type?(tree, html_node, %__MODULE__{value: value}) do
    tree
    |> node_position(html_node, "nth-of-type")
    |> match_position?(value, "nth-of-type")
  end

  def match_nth_last_child?(tree, html_node, %__MODULE__{value: value}) do
    tree
    |> node_position(html_node, "nth-last-child")
    |> match_position?(value, "nth-last-child")
  end

  def match_nth_last_of_type?(tree, html_node, %__MODULE__{value: value}) do
    tree
    |> node_position(html_node, "nth-last-of-type")
    |> match_position?(value, "nth-last-of-type")
  end

  def match_contains?(tree, html_node, %__MODULE__{value: value}) do
    res =
      Enum.find(html_node.children_nodes_ids, fn id ->
        case Map.get(tree.nodes, id) do
          %Text{content: content} -> content =~ value
          _ -> false
        end
      end)

    res != nil
  end

  # Case insensitive contains
  def match_icontains?(tree, html_node, %__MODULE__{value: value}) do
    downcase_value = String.downcase(value)

    res =
      Enum.find(html_node.children_nodes_ids, fn id ->
        case Map.get(tree.nodes, id) do
          %Text{content: content} -> String.downcase(content) =~ downcase_value
          _ -> false
        end
      end)

    res != nil
  end

  defp match_position?(relative_position, value, name) do
    case value do
      position when is_integer(position) ->
        relative_position == position

      "even" ->
        rem(relative_position, 2) == 0

      "odd" ->
        rem(relative_position, 2) == 1

      %Functional{a: 0, b: b} ->
        relative_position == b

      %Functional{a: a, b: b} when a > 0 ->
        relative_position >= b and rem(relative_position - b, a) == 0

      %Functional{a: a, b: b} when a < 0 ->
        relative_position <= b and rem(relative_position - b, a) == 0

      expression ->
        Logger.debug(fn ->
          "Pseudo-class #{name} with expressions like #{inspect(expression)} are not supported yet. Ignoring."
        end)

        false
    end
  end

  def match_checked?(%{type: "input"} = html_node) do
    attribute_present?(html_node.attributes, "checked")
  end

  def match_checked?(%{type: "option"} = html_node) do
    attribute_present?(html_node.attributes, "selected")
  end

  def match_checked?({"input", attributes, _children}) do
    attribute_present?(attributes, "checked")
  end

  def match_checked?({"option", attributes, _children}) do
    attribute_present?(attributes, "selected")
  end

  def match_checked?(_), do: false

  defp attribute_present?([{attr_name, _} | _], attr_name), do: true
  defp attribute_present?([_ | rest], attr_name), do: attribute_present?(rest, attr_name)
  defp attribute_present?(attrs, attr_name) when is_map(attrs), do: Map.has_key?(attrs, attr_name)
  defp attribute_present?(_, _), do: false

  @disableable_html_nodes ~w[button input select option textarea]

  def match_disabled?(%{type: type} = html_node) when type in @disableable_html_nodes do
    attribute_present?(html_node.attributes, "disabled")
  end

  def match_disabled?({type, attributes, _children}) when type in @disableable_html_nodes do
    attribute_present?(attributes, "disabled")
  end

  def match_disabled?(_html_node), do: false

  def match_root?(html_node, tree) do
    html_node.node_id in tree.root_nodes_ids
  end

  def match_has?(tree, html_node, %__MODULE__{value: value} = pseudo_class) do
    Enum.any?(value, fn inner_selector ->
      Enum.any?(html_node.children_nodes_ids, fn id ->
        child = Map.fetch!(tree.nodes, id)

        is_struct(child, HTMLNode) and
          (Floki.Selector.match?(child, inner_selector, tree) or
             match_has?(tree, child, pseudo_class))
      end)
    end)
  end

  defp node_position(tree, %HTMLNode{node_id: node_id} = html_node, name) do
    case tree.sibling_positions do
      %{^name => %{^node_id => position}} -> position
      _ -> count_position(tree, html_node, name)
    end
  end

  defp count_position(tree, %HTMLNode{node_id: node_id} = html_node, name) do
    {^node_id, position} =
      name
      |> add_positions(sibling_ids(tree, html_node), tree.nodes, [])
      |> List.keyfind(node_id, 0)

    position
  end

  defp sibling_ids(tree, %HTMLNode{parent_node_id: nil}), do: tree.root_nodes_ids

  defp sibling_ids(tree, %HTMLNode{parent_node_id: parent_node_id}),
    do: Map.fetch!(tree.nodes, parent_node_id).children_nodes_ids
end
