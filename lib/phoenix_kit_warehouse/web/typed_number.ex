defmodule PhoenixKitWarehouse.Web.TypedNumber do
  @moduledoc """
  What a person typed into a number field: a quantity, a minimum, a price or a
  sum. A text that is not one is refused, never read as zero.

  A document page also keeps, by `{line, field}`, what was typed and not taken,
  so that the first press on a posting button after it does not post, and
  neither does the second half of a double click: a posted document is not
  something its author can correct.
  """

  use Gettext, backend: PhoenixKitWarehouse.Gettext

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [clear_flash: 2, put_flash: 3]

  alias PhoenixKit.Utils.Number

  # A press sooner than this after the warning is the same double click.
  @confirm_after_ms 1_000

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
  def hold(socket, field, item) do
    socket
    |> assign(:unaccepted, Map.put(held(socket), field, item))
    |> assign(:warned_at, nil)
  end

  @doc "Says that a text was not taken; the message stays while something is held."
  def say(socket, message), do: socket |> put_flash(:error, message) |> assign(:said, message)

  @doc "A value was taken into `field`: nothing is held for it any more."
  def release(socket, field), do: hold_only(socket, Map.delete(held(socket), field))

  @doc "A value was written into every field: nothing is held."
  def release_all(socket), do: hold_only(socket, %{})

  @doc "A removed line holds nothing."
  def release_line(socket, line) do
    hold_only(socket, Map.reject(held(socket), fn {{held, _}, _} -> held == line end))
  end

  # The message goes with the last field it was about; another error stays.
  defp hold_only(socket, held) do
    socket = assign(socket, :unaccepted, held)
    said = socket.assigns[:said]

    if held == %{} && said && Phoenix.Flash.get(socket.assigns.flash, :error) == said,
      do: socket |> assign(:said, nil) |> clear_flash(:error),
      else: socket
  end

  @doc """
  A press on a posting button while something is held. The first one says what
  was not accepted. One made a second or more after that warning runs `post`
  with nothing held; a sooner one gets the warning again.
  """
  def hold_posting(socket, post) do
    now = System.monotonic_time(:millisecond)
    warned_at = socket.assigns[:warned_at]

    if warned_at && now - warned_at >= confirm_after_ms() do
      post.(release_all(socket))
    else
      {:noreply, socket |> assign(:warned_at, warned_at || now) |> warn()}
    end
  end

  defp warn(socket) do
    items = socket |> held() |> Map.values() |> Enum.uniq() |> Enum.sort() |> Enum.join(", ")

    message =
      dgettext(
        "default",
        "%{items}: what was typed was not accepted, the previous value is still there. Check it and press again.",
        items: items
      )

    say(socket, message)
  end

  defp confirm_after_ms do
    Application.get_env(:phoenix_kit_warehouse, :posting_confirm_after_ms, @confirm_after_ms)
  end

  defp held(socket), do: socket.assigns[:unaccepted] || %{}
end
