defmodule PhoenixKitWarehouse.Web.TypedNumber do
  @moduledoc """
  What a person typed into a number field: a quantity, a minimum, a price or a
  sum. A text that is not one is refused, never read as zero.
  """

  use Gettext, backend: PhoenixKitWarehouse.Gettext

  alias PhoenixKit.Utils.Number

  @doc """
  `{:ok, number}` for a number of zero or more, `:empty` for a field with
  nothing in it, `:refused` for anything else. What an empty field means is the
  field's own business.
  """
  @spec parse(term()) :: {:ok, Decimal.t()} | :empty | :refused
  def parse(text) do
    case Number.parse_decimal(text, min: 0) do
      {:ok, number} -> {:ok, number}
      {:error, :empty} -> :empty
      {:error, _reason} -> :refused
    end
  end

  @doc "What to say about a refused text; `item` names the line it was typed into."
  @spec refused_message(String.t()) :: String.t()
  def refused_message(item) do
    dgettext("default", "%{item}: enter a number of zero or more. The previous value is kept.",
      item: item
    )
  end
end
