defmodule PhoenixKitWarehouse.Web.Refocus do
  @moduledoc """
  A control whose value was refused is drawn anew under a new id, and the
  keyboard focus is lost with the old one. `push/2` names the new control to the
  package's script (`priv/static/assets/phoenix_kit_warehouse.js`), which
  focuses it unless the person has already gone to another one.

  A page keeps a number for each control it has drawn anew. After a refusal it
  is kept as `{:refused, n}`, and the field says so: what the person has typed
  into the old one by then is written into it by the script. A field drawn anew
  for another reason, a recovery after a reconnect above all, is never filled:
  it is drawn to show the stored number.
  """

  import Phoenix.LiveView, only: [push_event: 3]

  @type redraw :: integer() | {:refused, integer()}

  @doc "What to keep for a control drawn anew after a refusal."
  @spec refused() :: redraw()
  def refused, do: {:refused, System.unique_integer([:positive])}

  @doc "The number that makes the id of a control new."
  @spec number(redraw() | nil) :: integer() | nil
  def number({:refused, n}), do: n
  def number(n), do: n

  @doc "The number of the refusal a field was drawn anew after, or nil."
  @spec refusal(redraw() | nil) :: integer() | nil
  def refusal({:refused, n}), do: n
  def refusal(_), do: nil

  @doc "Asks the browser to focus the element `id`."
  @spec push(Phoenix.LiveView.Socket.t(), String.t()) :: Phoenix.LiveView.Socket.t()
  def push(socket, id), do: push_event(socket, "phoenix_kit_warehouse:refocus", %{id: id})
end
