defmodule PhoenixKitWarehouse.Web.Components.LineOptionsText do
  @moduledoc """
  The options of a document line ("Size: M"), shown under the item's name so
  the keeper sees which one to pick. Renders nothing for a line without
  options. See `PhoenixKitWarehouse.LineOptions`.
  """

  use Phoenix.Component
  use Gettext, backend: PhoenixKitWarehouse.Gettext

  alias PhoenixKitWarehouse.LineOptions
  alias PhoenixKitWarehouse.SourceKinds

  attr(:status, :string, required: true)
  attr(:source_refs, :list, required: true)

  attr(:source_types, :any,
    required: true,
    doc: "the ref types whose quantities are netted, or `:registered_kinds`"
  )

  attr(:lines, :list, required: true)

  @doc """
  On a draft linked to a source, with options on its lines: what was already
  taken from a source is recorded per item, so the options of an import of
  what is left may not be the ones left.
  """
  def taken_hint(assigns) do
    assigns = assign(assigns, :show?, show_taken_hint?(assigns))

    ~H"""
    <p :if={@show?} id="options-taken-hint" class="alert alert-warning text-sm mb-2">
      {dgettext(
        "default",
        "Quantities already taken from the source are recorded per item, not per option. Check the options of these lines against what has already been taken."
      )}
    </p>
    """
  end

  defp show_taken_hint?(%{status: "draft"} = assigns) do
    Enum.any?(assigns.lines, &(LineOptions.get(&1) != [])) and
      linked?(assigns.source_refs, assigns.source_types)
  end

  defp show_taken_hint?(_assigns), do: false

  defp linked?(refs, :registered_kinds),
    do: linked?(refs, Enum.map(SourceKinds.list_kinds(), & &1.kind))

  defp linked?(refs, types), do: Enum.any?(refs || [], &(&1["type"] in types))

  attr(:line, :map, required: true)

  def line_options(assigns) do
    assigns = assign(assigns, :text, LineOptions.text(assigns.line))

    ~H"""
    <div :if={@text} data-line-options class="text-sm text-base-content/70">{@text}</div>
    """
  end
end
