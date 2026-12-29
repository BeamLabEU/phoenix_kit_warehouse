defmodule PhoenixKitWarehouse.Web.Refocus do
  @moduledoc """
  A control whose value was refused is drawn anew under a new id, and the
  keyboard focus is lost with the old one. `push/2` names the new control to the
  package's script (`priv/static/assets/phoenix_kit_warehouse.js`), which
  focuses it unless the person has already gone to another one.
  """

  import Phoenix.LiveView, only: [push_event: 3]

  @doc "Asks the browser to focus the element `id`."
  @spec push(Phoenix.LiveView.Socket.t(), String.t()) :: Phoenix.LiveView.Socket.t()
  def push(socket, id), do: push_event(socket, "phoenix_kit_warehouse:refocus", %{id: id})
end
