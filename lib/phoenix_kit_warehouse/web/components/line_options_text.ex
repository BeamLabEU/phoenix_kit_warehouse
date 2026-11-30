defmodule PhoenixKitWarehouse.Web.Components.LineOptionsText do
  @moduledoc """
  The options of a document line ("Size: M"), shown under the item's name so
  the keeper sees which one to pick. Renders nothing for a line without
  options. See `PhoenixKitWarehouse.LineOptions`.
  """

  use Phoenix.Component

  alias PhoenixKitWarehouse.LineOptions

  attr(:line, :map, required: true)

  def line_options(assigns) do
    assigns = assign(assigns, :text, LineOptions.text(assigns.line))

    ~H"""
    <div :if={@text} data-line-options class="text-sm text-base-content/70">{@text}</div>
    """
  end
end
