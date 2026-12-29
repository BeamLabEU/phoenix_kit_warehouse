defmodule PhoenixKitWarehouse.Web.TypedNumber do
  @moduledoc """
  What a person typed into a number field: a quantity, a minimum, a price or a
  sum. A text that is not one is refused, never read as zero.

  A document page also keeps, by `{line, field}`, what was typed and not taken,
  so that the first press on a posting button after it does not post: a posted
  document is not something its author can correct.
  """

  use Gettext, backend: PhoenixKitWarehouse.Gettext

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [put_flash: 3]

  alias PhoenixKit.Utils.Number

  @doc """
  `{:ok, number}` for a number of zero or more, `:empty` for a field with
  nothing in it, `:too_large` for a million million or more, `:refused` for
  anything else. What an empty field means is the field's own business.
  """
  @spec parse(term()) :: {:ok, Decimal.t()} | :empty | :too_large | :refused
  def parse(text) do
    case Number.parse_decimal(text, min: 0) do
      {:ok, number} -> {:ok, number}
      {:error, :empty} -> :empty
      {:error, :above_max} -> :too_large
      {:error, _reason} -> :refused
    end
  end

  @doc "Whether a text holds something that cannot be taken."
  @spec refused?(term()) :: boolean()
  def refused?(text), do: parse(text) in [:refused, :too_large]

  @doc "What to say about a refused text; `item` names the line it was typed into."
  @spec refused_message(:refused | :too_large, String.t()) :: String.t()
  def refused_message(:refused, item) do
    dgettext("default", "%{item}: enter a number of zero or more. The previous value is kept.",
      item: item
    )
  end

  def refused_message(:too_large, item) do
    dgettext("default", "%{item}: the number is too large. The previous value is kept.",
      item: item
    )
  end

  @doc "Remembers that what was typed into `field` was not taken; `item` names its line."
  def hold(socket, field, item),
    do: assign(socket, :unaccepted, Map.put(held(socket), field, item))

  @doc "A value was taken into `field`: nothing is held for it any more."
  def release(socket, field), do: assign(socket, :unaccepted, Map.delete(held(socket), field))

  @doc "A removed line holds nothing."
  def release_line(socket, line) do
    assign(socket, :unaccepted, Map.reject(held(socket), fn {{held, _}, _} -> held == line end))
  end

  @doc "The answer to the first press on a posting button while something is held."
  def hold_posting(socket) do
    items = socket |> held() |> Map.values() |> Enum.uniq() |> Enum.sort() |> Enum.join(", ")

    message =
      dgettext(
        "default",
        "%{items}: what was typed was not accepted, the previous value is still there. Check it and press again.",
        items: items
      )

    socket |> assign(:unaccepted, %{}) |> put_flash(:error, message)
  end

  defp held(socket), do: socket.assigns[:unaccepted] || %{}
end
