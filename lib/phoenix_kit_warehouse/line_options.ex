defmodule PhoenixKitWarehouse.LineOptions do
  @moduledoc """
  The optional `"options"` key of a document line: the choices that tell one
  line of an item from another (a size, a colour), as a list of

      %{"key" => "size", "value" => "m", "name" => "Size", "label" => "M"}

  `"key"` and `"value"` are required and identify the choice. `"name"` and
  `"label"` are what a person reads and are optional; without them the key and
  the value are shown. A line without options has no `"options"` key.

  A line takes at most 20 options and each text at most 255 characters
  (code points). Texts are trimmed and control characters removed; a tab or a
  line break reads as a space.

  Keys and values are compared exactly as stored, so `"Size"` and `"size"`
  are two different choices.

  Two lines of one item are different lines when their key/value pairs differ,
  whatever the order of the pairs and their display texts (`line_key/1`).
  Stock is kept per item and location, not per combination: whatever moves
  stock adds up all the lines of an item.

  Lines are stored as jsonb, so every key here is a string.
  """

  alias PhoenixKitWarehouse.LineExplanation
  alias PhoenixKitWarehouse.StockLedger

  @key "options"
  @max_options 20
  @max_length 255

  @type option :: %{String.t() => String.t()}

  @doc "The most options a line takes."
  @spec max_options() :: pos_integer()
  def max_options, do: @max_options

  @doc "The most characters a text of an option takes."
  @spec max_length() :: pos_integer()
  def max_length, do: @max_length

  @doc """
  The options of a value a caller supplies, with string keys and cleaned
  texts. `nil` and `[]` are no options. `:error` when it is not a list of maps
  with a non-blank `"key"` and `"value"`, a key is given twice, or it is
  beyond the limits (see the module doc).
  """
  @spec normalize(term()) :: {:ok, [option()]} | :error
  def normalize(nil), do: {:ok, []}

  def normalize(options) when is_list(options) and length(options) <= @max_options do
    normalized = Enum.map(options, &normalize_option/1)
    keys = for {:ok, option} <- normalized, do: option["key"]

    if length(keys) == length(options) and keys == Enum.uniq(keys),
      do: {:ok, Enum.map(normalized, fn {:ok, option} -> option end)},
      else: :error
  end

  def normalize(_other), do: :error

  defp normalize_option(%{} = option) when not is_struct(option) do
    option = Map.new(option, fn {key, value} -> {to_string(key), value} end)

    with {:ok, key} when is_binary(key) <- text_value(option["key"]),
         {:ok, value} when is_binary(value) <- text_value(option["value"]),
         {:ok, name} <- text_value(option["name"]),
         {:ok, label} <- text_value(option["label"]) do
      {:ok,
       %{"key" => key, "value" => value}
       |> put_text("name", name)
       |> put_text("label", label)}
    else
      _ -> :error
    end
  end

  defp normalize_option(_other), do: :error

  # `{:ok, nil}` for an absent or blank text, `:error` for a non-text or one
  # that is too long.
  defp text_value(nil), do: {:ok, nil}

  defp text_value(value) when is_binary(value) do
    if String.valid?(value), do: limited(clean(value)), else: :error
  end

  defp text_value(_other), do: :error

  # jsonb cannot hold NUL, and no other control character belongs in a label.
  defp clean(value) do
    value
    |> String.replace(~r/[\t\n\v\f\r]+/u, " ")
    |> String.replace(~r/\p{Cc}/u, "")
    |> String.trim()
  end

  defp limited(""), do: {:ok, nil}

  defp limited(text) do
    if length(String.to_charlist(text)) <= @max_length, do: {:ok, text}, else: :error
  end

  defp put_text(option, _key, nil), do: option
  defp put_text(option, key, value), do: Map.put(option, key, value)

  @doc """
  The options of a stored line, in their stored order. Anything that is not an
  option within the limits reads as absent, as does everything past the 20th,
  so a malformed value never breaks a page.
  """
  @spec get(term()) :: [option()]
  def get(%{@key => options}) when is_list(options) do
    options
    |> Enum.flat_map(fn option ->
      case normalize_option(option) do
        {:ok, normalized} -> [normalized]
        :error -> []
      end
    end)
    |> Enum.uniq_by(& &1["key"])
    |> Enum.take(@max_options)
  end

  def get(_line), do: []

  @doc "Sets the options of a line; no options leaves the line without the key."
  @spec put(map(), [option()]) :: map()
  def put(line, []), do: Map.delete(line, @key)
  def put(line, options), do: Map.put(line, @key, options)

  @doc "Copies the options of `source` into `line`."
  @spec carry(map(), map()) :: map()
  def carry(line, source), do: put(line, get(source))

  @doc "The `{key, value}` pairs of a line's options, sorted."
  @spec identity(map()) :: [{String.t(), String.t()}]
  def identity(line), do: line |> get() |> Enum.map(&{&1["key"], &1["value"]}) |> Enum.sort()

  @doc """
  What makes a line of a document: its item and its options. Two lines with
  the same key are the same line twice.
  """
  @spec line_key(map()) :: {term(), [{String.t(), String.t()}]}
  def line_key(line), do: {line["item_uuid"], identity(line)}

  @doc ~S|The options of a line as a person reads them ("Size: M, Color: Red"), or `nil`.|
  @spec text(map()) :: String.t() | nil
  def text(line) do
    case get(line) do
      [] -> nil
      options -> Enum.map_join(options, ", ", &option_text/1)
    end
  end

  defp option_text(option),
    do: "#{option["name"] || humanize(option["key"])}: #{option["label"] || option["value"]}"

  defp humanize(key) do
    {first, rest} = key |> String.replace(["_", "-"], " ") |> String.next_grapheme()
    String.upcase(first) <> rest
  end

  @doc "`%{item_uuid => Decimal}`: the quantity under `field` of all the lines of each item."
  @spec totals_by_item([map()], String.t()) :: %{term() => Decimal.t()}
  def totals_by_item(lines, field) do
    Enum.reduce(lines, %{}, fn line, acc ->
      quantity = StockLedger.to_decimal(line[field])
      Map.update(acc, line["item_uuid"], quantity, &Decimal.add(&1, quantity))
    end)
  end

  @doc """
  One line per item, for documents that do not tell options apart: the lines
  of an item become its first line with the quantity under `field` summed,
  their explanations merged and no options. An item with a single line keeps
  that line as it is. Items stay in the order of their first line.
  """
  @spec merge_by_item([map()], String.t()) :: [map()]
  def merge_by_item(lines, field) do
    by_item = Enum.group_by(lines, & &1["item_uuid"])
    totals = totals_by_item(lines, field)

    lines
    |> Enum.uniq_by(& &1["item_uuid"])
    |> Enum.map(fn first ->
      case by_item[first["item_uuid"]] do
        [only] ->
          only

        [_ | rest] ->
          merged = Enum.reduce(rest, first, &LineExplanation.merge_into(&2, &1))

          merged
          |> put([])
          |> Map.put(field, totals[first["item_uuid"]])
      end
    end)
  end

  @doc """
  Spreads quantities already taken per item (`%{item_uuid => Decimal}`) over
  lines in their order, against the quantity under `field`. Returns
  `[{line, remaining}]`.

  The record of what was taken is per item, so which combination it was is not
  known: the earlier lines of an item count as taken first.
  """
  @spec outstanding([map()], String.t(), %{term() => Decimal.t()}) :: [{map(), Decimal.t()}]
  def outstanding(lines, field, taken) do
    zero = Decimal.new(0)

    {outstanding, _left} =
      Enum.map_reduce(lines, taken, fn line, left ->
        item = line["item_uuid"]
        wanted = StockLedger.to_decimal(line[field])
        already = Map.get(left, item, zero)
        remaining = Decimal.max(zero, Decimal.sub(wanted, already))
        left = Map.put(left, item, Decimal.max(zero, Decimal.sub(already, wanted)))
        {{line, remaining}, left}
      end)

    outstanding
  end
end
