defmodule Floki.Selector.AttributeSelector do
  @moduledoc false

  # It is very similar to the `Selector` module, but is specialized in attributes
  # and attribute selectors.

  alias Floki.Selector.AttributeSelector

  defstruct match_type: nil, attribute: nil, value: nil, flag: nil

  @type match_type ::
          nil
          | :equal
          | :includes
          | :dash_match
          | :prefix_match
          | :suffix_match
          | :substring_match

  @type t :: %__MODULE__{
          match_type: match_type(),
          attribute: String.t(),
          value: String.t() | nil,
          flag: String.t() | nil
        }

  defimpl String.Chars do
    def to_string(selector) do
      "[#{selector.attribute}#{type(selector.match_type)}'#{selector.value}'#{flag(selector.flag)}]"
    end

    defp type(match_type) do
      case match_type do
        :equal -> "="
        :includes -> "~="
        :dash_match -> "|="
        :prefix_match -> "^="
        :suffix_match -> "$="
        :substring_match -> "*="
        _ -> ""
      end
    end

    defp flag(nil), do: ""
    defp flag(flag), do: " " <> flag
  end

  # Returns if attributes of a node matches with a given attribute selector.
  def match?(attributes, s = %AttributeSelector{match_type: nil, value: nil})
      when is_list(attributes) or is_map(attributes) do
    attribute_present?(s.attribute, attributes)
  end

  # [a^=""], [a$=""] and [a*=""] represent nothing.
  def match?(_attributes, %AttributeSelector{match_type: type, value: ""})
      when type in [:prefix_match, :suffix_match, :substring_match] do
    false
  end

  # The other match types need the attribute to be present.
  def match?(attributes, s = %AttributeSelector{}) do
    case fetch_value(s.attribute, attributes) do
      {:ok, value} -> value_match?(value, s)
      :error -> false
    end
  end

  # Case-insensitive matches

  defp value_match?(value, s = %AttributeSelector{match_type: :equal, flag: "i"}) do
    String.downcase(value) == String.downcase(s.value)
  end

  defp value_match?(value, s = %AttributeSelector{match_type: :includes, flag: "i"}) do
    selector_value = String.downcase(s.value)
    attribute_value = String.downcase(value)

    if String.contains?(attribute_value, selector_value) do
      attribute_value
      # Splits by whitespaces ("a  b c" -> ["a", "b", "c"])
      |> String.split([" ", "\t", "\n"], trim: true)
      |> Enum.member?(selector_value)
    else
      false
    end
  end

  defp value_match?(value, s = %AttributeSelector{match_type: :dash_match, flag: "i"}) do
    selector_value = String.downcase(s.value)
    value = String.downcase(value)

    value == selector_value || String.starts_with?(value, "#{selector_value}-")
  end

  defp value_match?(value, s = %AttributeSelector{match_type: :prefix_match, flag: "i"}) do
    value
    |> String.downcase()
    |> String.starts_with?(String.downcase(s.value))
  end

  defp value_match?(value, s = %AttributeSelector{match_type: :suffix_match, flag: "i"}) do
    value
    |> String.downcase()
    |> String.ends_with?(String.downcase(s.value))
  end

  defp value_match?(value, s = %AttributeSelector{match_type: :substring_match, flag: "i"}) do
    value
    |> String.downcase()
    |> String.contains?(String.downcase(s.value))
  end

  # Case-sensitive matches

  defp value_match?(value, s = %AttributeSelector{match_type: :equal}) do
    value == s.value
  end

  defp value_match?(attribute_value, %AttributeSelector{match_type: :includes, value: value}) do
    if String.contains?(attribute_value, value) do
      attribute_value
      |> String.split([" ", "\t", "\n"], trim: true)
      |> Enum.member?(value)
    else
      false
    end
  end

  defp value_match?(value, s = %AttributeSelector{match_type: :dash_match}) do
    value == s.value || String.starts_with?(value, "#{s.value}-")
  end

  defp value_match?(value, s = %AttributeSelector{match_type: :prefix_match}) do
    String.starts_with?(value, s.value)
  end

  defp value_match?(value, s = %AttributeSelector{match_type: :suffix_match}) do
    String.ends_with?(value, s.value)
  end

  defp value_match?(value, s = %AttributeSelector{match_type: :substring_match}) do
    String.contains?(value, s.value)
  end

  defp fetch_value(attr_name, [{attr_name, value} | _]), do: {:ok, value}
  defp fetch_value(attr_name, [_ | rest]), do: fetch_value(attr_name, rest)
  defp fetch_value(attr_name, attrs) when is_map(attrs), do: Map.fetch(attrs, attr_name)
  defp fetch_value(_, _), do: :error

  defp attribute_present?(name, [{name, _} | _]), do: true
  defp attribute_present?(name, [_ | rest]), do: attribute_present?(name, rest)
  defp attribute_present?(name, attrs) when is_map(attrs), do: Map.has_key?(attrs, name)
  defp attribute_present?(_, _), do: false
end
