defmodule PhoenixKitWarehouse.Web.Components.WarehouseBrowser do
  @moduledoc """
  Warehouse-specific catalogue tree components.

  Stateless function components driven by assigns from the parent LiveView:

  - `stock_tree/1` — read-only lazy tree annotated with stock quantity and value.
  - `count_sheet/1` — editable table of inventory document lines grouped by
    catalogue → category, with conditional price/sum columns.

  Adding new positions to a document (internal orders, stocktakes, transfers)
  goes through `PhoenixKitCatalogue.Web.Components.ItemSelectorModal` directly
  — not through a component here. The picker that used to live in this module
  (`add_picker/1`) only ever added lines; it never touched a stock-specific
  field, so nothing warehouse-specific was lost by routing that action through
  the catalogue's own selector instead.

  Tree toggle state (`expanded_catalogues`, `expanded_categories`,
  `loaded_categories`, `loaded_items`) lives in the parent LV. These components
  are stateless — they only render.
  """

  use Phoenix.Component
  use Gettext, backend: PhoenixKitWarehouse.Gettext

  alias PhoenixKit.Utils.Number
  alias PhoenixKitWarehouse.StockLedger
  alias PhoenixKitWarehouse.Web.Components.LineOptionsText
  alias PhoenixKitWarehouse.Web.Refocus

  import PhoenixKitBilling.Web.Components.CurrencyDisplay, only: [currency_compact: 1]
  import PhoenixKitWeb.Components.Core.DecimalInput, only: [decimal_input: 1]
  import PhoenixKitWeb.Components.Core.Icon, only: [icon: 1]
  import PhoenixKitWeb.Components.Core.Modal, only: [modal: 1]

  alias PhoenixKitCatalogue.Catalogue

  # ---------------------------------------------------------------------------
  # stock_tree/1
  # ---------------------------------------------------------------------------

  @doc """
  Read-only lazy catalogue tree annotated with stock quantity and total value.

  Each item row shows:
  - Quantity in stock (with unit label)
  - Total value (`quantity * unit_value`) — only when `unit_value` is known;
    otherwise shows a `—` placeholder.

  Toggle events (`toggle_catalogue` / `toggle_category`) are sent to the
  parent LiveView which updates `expanded_*` and `loaded_*` assigns.
  """
  attr(:catalogue_summaries, :list, required: true)
  attr(:expanded_catalogues, :any, required: true)
  attr(:expanded_categories, :any, required: true)
  attr(:loaded_categories, :map, required: true)
  attr(:loaded_items, :map, required: true)
  attr(:locale, :string, required: true)
  attr(:stock_map, :map, required: true)

  def stock_tree(assigns) do
    ~H"""
    <div>
      <%= if @catalogue_summaries == [] do %>
        <div class="card bg-base-100 shadow-lg">
          <div class="card-body">
            <div class="text-center py-8">
              <.icon
                name="hero-building-storefront"
                class="w-12 h-12 mx-auto mb-3 text-base-content/20"
              />
              <p class="text-base-content/60">
                {dgettext("default", "No catalogues available.")}
              </p>
            </div>
          </div>
        </div>
      <% else %>
        <div class="bg-base-300 rounded-box p-1 flex flex-col gap-0.5">
          <%= for %{catalogue: catalogue} <- @catalogue_summaries do %>
            <% cat_expanded = MapSet.member?(@expanded_catalogues, catalogue.uuid) %>
            <div class={[
              "collapse collapse-arrow bg-base-100 shadow !overflow-visible",
              open_class(cat_expanded)
            ]}>
              <div
                class="collapse-title min-h-0 py-2 font-semibold text-base-content/80 flex items-center gap-2 cursor-pointer bg-base-300"
                phx-click="toggle_catalogue"
                phx-value-uuid={catalogue.uuid}
              >
                <.icon name="hero-rectangle-stack" class="w-4 h-4" />
                {catalogue_display_name(catalogue, @locale)}
              </div>
              <%= if cat_expanded do %>
                <div class="collapse-content px-0 pt-0 pb-0">
                  <%= for %{category: category} <- Map.get(@loaded_categories, catalogue.uuid, []) do %>
                    <% cat_key = if category, do: category.uuid, else: "uncategorized" %>
                    <% category_expanded =
                      MapSet.member?(@expanded_categories, {catalogue.uuid, cat_key}) %>
                    <div class={[
                      "collapse collapse-arrow bg-base-200/50 mb-0.5",
                      open_class(category_expanded)
                    ]}>
                      <div
                        class="collapse-title min-h-0 py-1.5 pl-6 font-medium text-sm flex items-center gap-2 cursor-pointer"
                        phx-click="toggle_category"
                        phx-value-catalogue_uuid={catalogue.uuid}
                        phx-value-key={cat_key}
                      >
                        <.icon name="hero-folder" class="w-4 h-4 text-base-content/50" />
                        {if category,
                          do: localized_name(category, @locale),
                          else: dgettext("default", "Uncategorized")}
                      </div>
                      <%= if category_expanded do %>
                        <div class="collapse-content pl-8 pr-2 pt-0 pb-2">
                          <% items = Map.get(@loaded_items, {catalogue.uuid, cat_key}, []) %>
                          <%= if items == [] do %>
                            <p class="text-xs text-base-content/40 py-2 pl-2">
                              {dgettext("default", "No items")}
                            </p>
                          <% else %>
                            <table class="table table-xs w-full">
                              <thead>
                                <tr>
                                  <th>{dgettext("default", "Item")}</th>
                                  <th class="w-24 text-right">{dgettext("default", "Current stock")}</th>
                                  <th class="w-28 text-right">{dgettext("default", "Total value")}</th>
                                </tr>
                              </thead>
                              <tbody>
                                <%= for item <- items do %>
                                  <% stock_entry = Map.get(@stock_map, item.uuid) %>
                                  <% qty = stock_entry && stock_entry.quantity %>
                                  <% unit_value = stock_entry && stock_entry.unit_value %>
                                  <tr class="hover">
                                    <td>
                                      <div class="font-medium">{localized_name(item, @locale)}</div>
                                      <div class="text-xs text-base-content/40 font-mono">
                                        {item.sku}
                                      </div>
                                    </td>
                                    <td class="text-right">
                                      <span class="font-medium tabular-nums">
                                        {format_quantity(qty)}
                                      </span>
                                      <span class="text-base-content/50 text-xs ml-0.5">
                                        {unit_label(item.unit)}
                                      </span>
                                    </td>
                                    <td class="text-right">
                                      <%= if qty && unit_value do %>
                                        <span class="tabular-nums">
                                          <.currency_compact amount={Decimal.mult(qty, unit_value)} currency="EUR" />
                                        </span>
                                      <% else %>
                                        <span class="text-base-content/30">—</span>
                                      <% end %>
                                    </td>
                                  </tr>
                                <% end %>
                              </tbody>
                            </table>
                          <% end %>
                        </div>
                      <% end %>
                    </div>
                  <% end %>
                </div>
              <% end %>
            </div>
          <% end %>
        </div>
      <% end %>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # count_sheet/1
  # ---------------------------------------------------------------------------

  @doc """
  Editable table of inventory document lines grouped by catalogue → category.

  Each catalogue group is rendered as a DaisyUI collapsible section (open by
  default). Category sub-headers are preserved; each category section ends with
  a `<tfoot>` row showing the quantity subtotal. A quantity subtotal badge is
  also shown in the catalogue-level collapsible header.

  Columns:
  - Name / SKU
  - Unit
  - Current stock (read-only, from `stock_map`)
  - Counted (decimal input, event `set_counted`)
  - Unit price (event `set_price`) — only when `track_value`
  - Sum (event `set_sum`) — only when `track_value`
  - Remove button (event `remove_line`)

  The `names` map provides localized display names keyed by UUID:
  - item UUID → item name
  - catalogue UUID → catalogue display name
  - category UUID → category name

  Line snapshot names (`line["name"]`) are used as fallback when the UUID
  is not in the map.

  Price/sum columns are hidden entirely when `track_value` is false.
  """
  attr(:lines, :list, required: true)
  attr(:track_value, :boolean, required: true)
  attr(:names, :map, required: true)
  attr(:stock_map, :map, required: true)
  attr(:locale, :string, required: true)
  attr(:editable, :boolean, default: true)

  # `{field, index} => n` for an input to be drawn anew: LiveView does not
  # redraw a focused one.
  attr(:redraw, :map, default: %{})

  def count_sheet(assigns) do
    ~H"""
    <div>
      <%= if @lines == [] do %>
        <div class="text-center py-8 text-base-content/50">
          <.icon name="hero-clipboard-document-list" class="w-8 h-8 mx-auto mb-2 opacity-30" />
          <p class="text-sm">
            {dgettext("default", "No lines yet. Add items from the catalogue below.")}
          </p>
        </div>
      <% else %>
        <% grouped = group_lines(@lines) %>
        <p
          :if={@editable and item_on_several_lines?(@lines)}
          id="count-lines-hint"
          class="alert alert-warning text-sm mb-2"
        >
          {dgettext(
            "default",
            "Some items are on several lines. An item's stock becomes the total of its lines, so count each of them."
          )}
        </p>
        <div class="flex flex-col gap-2">
          <%= for {catalogue_uuid, catalogue_groups} <- grouped do %>
            <% catalogue_name = resolve_name(@names, catalogue_uuid, nil) %>
            <% catalogue_stock_total =
              Enum.reduce(catalogue_groups, Decimal.new(0), fn {_cat_uuid, cat_lines}, acc ->
                cat_lines
                |> Enum.uniq_by(fn {_i, line} -> line["item_uuid"] end)
                |> Enum.reduce(acc, fn {_i, line}, inner ->
                  case Map.get(@stock_map, line["item_uuid"]) do
                    %{quantity: q} -> add_decimal(inner, q)
                    _ -> inner
                  end
                end)
              end) %>
            <% catalogue_qty_total =
              Enum.reduce(catalogue_groups, Decimal.new(0), fn {_cat_uuid, cat_lines}, acc ->
                Enum.reduce(cat_lines, acc, fn {_i, line}, inner ->
                  add_decimal(inner, safe_decimal(line["counted_quantity"]))
                end)
              end) %>
            <% catalogue_sum_total =
              Enum.reduce(catalogue_groups, Decimal.new(0), fn {_cat_uuid, cat_lines}, acc ->
                Enum.reduce(cat_lines, acc, fn {_i, line}, inner ->
                  case line_sum(line["counted_quantity"], line["unit_value"]) do
                    %Decimal{} = s -> add_decimal(inner, s)
                    _ -> inner
                  end
                end)
              end) %>
            <div class="collapse collapse-arrow bg-base-100 shadow border border-base-200">
              <input type="checkbox" checked />
              <div class="collapse-title min-h-0 py-2 font-semibold text-base-content/80 flex items-center gap-2 bg-base-200/50">
                <.icon name="hero-rectangle-stack" class="w-4 h-4 text-base-content/50" />
                <span class="flex-1 truncate">{catalogue_name}</span>
                <span class="w-16 text-center text-xs font-medium uppercase tracking-wide text-base-content/50">
                  {dgettext("default", "Total")}
                </span>
                <span class="w-28 text-right tabular-nums">
                  {format_quantity(catalogue_stock_total)}
                </span>
                <span class="w-28 text-center tabular-nums">
                  {format_quantity(catalogue_qty_total)}
                </span>
                <%= if @track_value do %>
                  <span class="w-28"></span>
                  <span class="w-28 text-right tabular-nums">
                    <.currency_compact amount={catalogue_sum_total} currency="EUR" />
                  </span>
                <% end %>
                <span class="w-10"></span>
              </div>
              <div class="collapse-content px-0 pt-1 pb-0">
                <%= for {category_uuid, category_lines} <- catalogue_groups do %>
                  <% category_name = resolve_name(@names, category_uuid, nil) %>
                  <div class="mb-3 px-2">
                    <div
                      :if={category_name}
                      class="text-sm font-semibold text-base-content/80 py-1 pl-2 mb-1"
                    >
                      {category_name}
                    </div>
                    <div class="overflow-x-auto">
                      <table class="table table-sm w-full">
                        <thead>
                          <tr>
                            <th>{dgettext("default", "Item")}</th>
                            <th class="w-16 text-center">{dgettext("default", "Unit")}</th>
                            <th class="w-28 text-right">{dgettext("default", "Current stock")}</th>
                            <th class="w-28 text-center">{dgettext("default", "Counted")}</th>
                            <%= if @track_value do %>
                              <th class="w-28 text-right">{dgettext("default", "Unit price")}</th>
                              <th class="w-28 text-right">{dgettext("default", "Sum")}</th>
                            <% end %>
                            <th class="w-10"></th>
                          </tr>
                        </thead>
                        <tbody>
                          <%= for {index, line} <- category_lines do %>
                            <% item_uuid = line["item_uuid"] %>
                            <% item_name = resolve_name(@names, item_uuid, line["name"]) %>
                            <% stock_entry = Map.get(@stock_map, item_uuid) %>
                            <% current_qty = stock_entry && stock_entry.quantity %>
                            <% counted = line["counted_quantity"] %>
                            <% unit_value = line["unit_value"] %>
                            <tr class="hover">
                              <td>
                                <div class="font-medium">{item_name}</div>
                                <LineOptionsText.line_options line={line} />
                                <div class="text-xs text-base-content/40 font-mono">
                                  {line["sku"]}
                                </div>
                              </td>
                              <td class="text-center text-xs text-base-content/60">
                                {unit_label(line["unit"])}
                              </td>
                              <td class="text-right text-sm text-base-content/60">
                                <span class="tabular-nums">{format_quantity(current_qty)}</span>
                              </td>
                              <td class="text-center">
                                <%= if @editable do %>
                                  <form phx-change="set_counted" phx-submit="set_counted">
                                    <input type="hidden" name="index" value={index} />
                                    <.decimal_input
                                      id={count_input_id(:counted, index, @redraw)}
                                      name="counted_quantity"
                                      value={format_input_decimal(counted)}
                                      placeholder="0"
                                      class="input-sm text-center"
                                      wrapper_class="inline-block w-24"
                                      phx-debounce="blur"
                                      phx-hook="InvEnterBlur"
                                      data-pkw-refused={Refocus.refusal(@redraw[{:counted, index}])}
                                    />
                                  </form>
                                <% else %>
                                  <span class="tabular-nums text-sm">{format_quantity(counted)}</span>
                                <% end %>
                              </td>
                              <%= if @track_value do %>
                                <td class="text-right">
                                  <%= if @editable do %>
                                    <form phx-change="set_price" phx-submit="set_price">
                                      <input type="hidden" name="index" value={index} />
                                      <.decimal_input
                                        id={count_input_id(:price, index, @redraw)}
                                        name="unit_value"
                                        value={format_input_decimal(unit_value)}
                                        placeholder="—"
                                        class="input-sm text-right"
                                        wrapper_class="inline-block w-24"
                                        phx-debounce="blur"
                                        phx-hook="InvEnterBlur"
                                        data-pkw-refused={Refocus.refusal(@redraw[{:price, index}])}
                                      />
                                    </form>
                                  <% else %>
                                    <span class="tabular-nums text-sm">{blank_to_dash(
                                      format_input_decimal(unit_value)
                                    )}</span>
                                  <% end %>
                                </td>
                                <td class="text-right">
                                  <%= if @editable do %>
                                    <form phx-change="set_sum" phx-submit="set_sum">
                                      <input type="hidden" name="index" value={index} />
                                      <.decimal_input
                                        id={count_input_id(:sum, index, @redraw)}
                                        name="sum"
                                        value={format_input_decimal(line_sum(counted, unit_value))}
                                        placeholder="—"
                                        class="input-sm text-right"
                                        wrapper_class="inline-block w-24"
                                        phx-debounce="blur"
                                        phx-hook="InvEnterBlur"
                                        data-pkw-refused={Refocus.refusal(@redraw[{:sum, index}])}
                                      />
                                    </form>
                                  <% else %>
                                    <span class="tabular-nums text-sm">{blank_to_dash(
                                      format_input_decimal(line_sum(counted, unit_value))
                                    )}</span>
                                  <% end %>
                                </td>
                              <% end %>
                              <td class="text-center">
                                <%= if @editable do %>
                                  <button
                                    type="button"
                                    phx-click="remove_line"
                                    phx-value-index={index}
                                    class="btn btn-xs btn-square btn-ghost text-error"
                                    aria-label={dgettext("default", "Remove line")}
                                  >
                                    <.icon name="hero-x-mark" class="w-3 h-3" />
                                  </button>
                                <% end %>
                              </td>
                            </tr>
                          <% end %>
                        </tbody>
                      </table>
                    </div>
                  </div>
                <% end %>
              </div>
            </div>
          <% end %>
        </div>
      <% end %>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # stock_group_filter/1
  # ---------------------------------------------------------------------------

  @doc """
  Group picker for `stock_sheet/1`: "All", "No category" and every category
  with its item count, counted from the same `stock_items` the sheet renders.
  Categories sit under an `<optgroup>` per catalogue when there are several.

  The value is `""` (all), `"none"` (items without a category) or a category
  uuid. Anything unknown is treated as `""`, so a stale link or an emptied
  group never produces a blank sheet.
  """
  attr(:stock_items, :list, required: true)
  attr(:locale, :string, required: true)
  attr(:group, :string, default: "")

  def stock_group_filter(assigns) do
    items = assigns.stock_items

    assigns =
      assigns
      |> assign(:group, resolve_stock_group(items, assigns.group))
      |> assign(:total, length(items))
      |> assign(:uncategorized, Enum.count(items, &(category_uuid(&1) == nil)))
      |> assign(:catalogues, stock_group_counts(items))

    ~H"""
    <form id="stock-group-filter" phx-change="set_group" class="contents">
      <select
        id="stock-group-select"
        name="group"
        class="select select-sm"
        aria-label={dgettext("default", "Group")}
      >
        <option value="" selected={@group == ""}>
          {dgettext("default", "All")} ({@total})
        </option>
        <option :if={@uncategorized > 0} value="none" selected={@group == "none"}>
          {dgettext("default", "No category")} ({@uncategorized})
        </option>
        <%= if match?([_, _ | _], @catalogues) do %>
          <optgroup
            :for={{catalogue, categories} <- @catalogues}
            label={
              if catalogue,
                do: catalogue_display_name(catalogue, @locale),
                else: dgettext("default", "Uncategorized")
            }
          >
            <.group_option
              :for={{category, count} <- categories}
              category={category}
              count={count}
              group={@group}
              locale={@locale}
            />
          </optgroup>
        <% else %>
          <%= for {_catalogue, categories} <- @catalogues do %>
            <.group_option
              :for={{category, count} <- categories}
              category={category}
              count={count}
              group={@group}
              locale={@locale}
            />
          <% end %>
        <% end %>
      </select>
    </form>
    """
  end

  attr(:category, :map, required: true)
  attr(:count, :integer, required: true)
  attr(:group, :string, required: true)
  attr(:locale, :string, required: true)

  defp group_option(assigns) do
    ~H"""
    <option value={@category.uuid} selected={@group == @category.uuid}>
      {localized_name(@category, @locale)} ({@count})
    </option>
    """
  end

  # The group to apply for `group`: "none" and category uuids are kept only
  # while some item matches them, anything else is "" (all).
  defp resolve_stock_group(_items, ""), do: ""

  defp resolve_stock_group(items, "none"),
    do: if(Enum.any?(items, &(category_uuid(&1) == nil)), do: "none", else: "")

  defp resolve_stock_group(items, group) when is_binary(group),
    do: if(Enum.any?(items, &(category_uuid(&1) == group)), do: group, else: "")

  defp resolve_stock_group(_items, _group), do: ""

  # The items that belong to an already resolved group.
  defp filter_stock_items(items, ""), do: items
  defp filter_stock_items(items, "none"), do: Enum.filter(items, &(category_uuid(&1) == nil))
  defp filter_stock_items(items, uuid), do: Enum.filter(items, &(category_uuid(&1) == uuid))

  defp category_uuid(%{item: %{category: %{uuid: uuid}}}), do: uuid
  defp category_uuid(_entry), do: nil

  # [{catalogue | nil, [{category, item_count}]}] — categorised items only,
  # in the same catalogue/category order as the sheet.
  defp stock_group_counts(items) do
    items
    |> group_stock_items()
    |> Enum.map(fn {catalogue, by_category} ->
      {catalogue, for({%{} = category, entries} <- by_category, do: {category, length(entries)})}
    end)
    |> Enum.reject(fn {_catalogue, categories} -> categories == [] end)
  end

  # ---------------------------------------------------------------------------
  # stock_sheet/1
  # ---------------------------------------------------------------------------

  @doc """
  Read-only stock sheet grouped by catalogue → category.

  Accepts a flat list of `%{item, quantity, unit_value}` maps where `item`
  has `:catalogue` and `:category` preloaded. Catalogues are DaisyUI
  collapsible sections (open by default) with quantity and value totals in the
  header. Each category inside is a collapsible section too, closed until its
  key is in `expanded_groups` (a chosen `group` is always open); its header
  shows the item count and the quantity and value totals.

  Columns: Item (name + SKU) / Unit / In stock (qty) / Total value.

  Entries may optionally carry a `:below_min?` boolean (§5 — deficit
  tracking, set by `Web.StockLive.build_stock_items/1`) — when true, a small
  warning icon renders next to the item name, and the category header carries
  a warning icon with the count of such items, so a closed category still
  shows it. Missing/false is the default (`Map.get(entry, :below_min?, false)`),
  so callers that don't track deficits can keep passing the plain
  `%{item, quantity, unit_value}` shape.

  ## Events

  The host LiveView must handle two events raised by the sheet:

    * `"show_product_card"` with `%{"uuid" => item_uuid}` — a row was clicked.
    * `"toggle_stock_group"` with `%{"key" => key}` — a category header was
      clicked. `key` is a `stock_group_key/2` value; add it to (or remove it
      from) the set passed back as `expanded_groups`. Ignore keys that are not
      present in the current `stock_items` (see `stock_group?/2`).

  Without a `"toggle_stock_group"` clause a click raises
  `FunctionClauseError` in the host.
  """
  attr(:stock_items, :list, required: true)
  attr(:locale, :string, required: true)

  attr(:group, :string,
    default: "",
    doc: "Group to show — see `stock_group_filter/1`. Unknown values show everything."
  )

  attr(:expanded_groups, :any,
    default: MapSet.new(),
    doc:
      "Keys (`stock_group_key/2`) of the opened category sections. " <>
        "Categories start collapsed; a chosen `group` is always shown open."
  )

  def stock_sheet(assigns) do
    group = resolve_stock_group(assigns.stock_items, assigns.group)

    assigns =
      assigns
      |> assign(:single_group?, group != "")
      |> assign(
        :grouped,
        assigns.stock_items |> filter_stock_items(group) |> group_stock_items()
      )

    ~H"""
    <div>
      <%= if @stock_items == [] do %>
        <div class="text-center py-8 text-base-content/50">
          <.icon name="hero-cube" class="w-8 h-8 mx-auto mb-2 opacity-30" />
          <p class="text-sm">{dgettext("default", "No items in stock.")}</p>
        </div>
      <% else %>
        <div class="flex flex-col gap-2">
          <%= for {catalogue, catalogue_groups} <- @grouped do %>
            <% catalogue_qty_total =
              Enum.reduce(catalogue_groups, Decimal.new(0), fn {_cat, items}, acc ->
                Enum.reduce(items, acc, fn entry, inner ->
                  add_decimal(inner, entry.quantity)
                end)
              end) %>
            <% catalogue_value_total =
              Enum.reduce(catalogue_groups, Decimal.new(0), fn {_cat, items}, acc ->
                Enum.reduce(items, acc, fn entry, inner ->
                  case entry.unit_value do
                    nil -> inner
                    uv -> add_decimal(inner, Decimal.mult(entry.quantity, uv))
                  end
                end)
              end) %>
            <div class="collapse collapse-arrow bg-base-100 shadow border border-base-200">
              <input type="checkbox" checked />
              <div class="collapse-title min-h-0 py-2 pr-10 font-semibold text-base-content/80 flex items-center gap-2 bg-base-200/50">
                <.icon name="hero-rectangle-stack" class="w-4 h-4 text-base-content/50" />
                <span class="flex-1 truncate">
                  {if catalogue,
                    do: catalogue_display_name(catalogue, @locale),
                    else: dgettext("default", "Uncategorized")}
                </span>
                <span class="w-16 text-center text-xs font-medium uppercase tracking-wide text-base-content/50">
                  {dgettext("default", "Total")}
                </span>
                <span class="w-28 text-right tabular-nums">
                  {format_quantity(catalogue_qty_total)}
                </span>
                <span class="w-36 text-right tabular-nums">
                  <.currency_compact amount={catalogue_value_total} currency="EUR" />
                </span>
              </div>
              <div class="collapse-content px-0 pt-1 pb-0">
                <%= for {category, category_items} <- catalogue_groups do %>
                  <% key = stock_group_key(catalogue, category) %>
                  <% section_id = "stock-group-#{key}" %>
                  <% open? = @single_group? or MapSet.member?(@expanded_groups, key) %>
                  <% below_min = Enum.count(category_items, &Map.get(&1, :below_min?, false)) %>
                  <%!--
                    Category sections start collapsed. The open state is a
                    server-side MapSet (StockLive's :expanded_stock_groups), not
                    a checkbox, so a re-render never resets it; a chosen group
                    is forced open and has no toggle.
                  --%>
                  <div
                    id={section_id}
                    class={[
                      "collapse bg-base-200/30 mb-1",
                      not @single_group? && "collapse-arrow",
                      if(open?, do: "collapse-open", else: "collapse-close")
                    ]}
                  >
                    <div class={[
                      "collapse-title relative min-h-0 py-1.5 font-medium text-sm",
                      if(@single_group?, do: "pr-4 cursor-default", else: "pr-10")
                    ]}>
                      <.category_title
                        toggle?={not @single_group?}
                        key={key}
                        open?={open?}
                        controls={"#{section_id}-content"}
                      >
                        <.icon name="hero-folder" class="w-4 h-4 text-base-content/50" />
                        <span class="flex-1 truncate">
                          {if category,
                            do: localized_name(category, @locale),
                            else: dgettext("default", "No category")}
                        </span>
                        <span
                          :if={below_min > 0}
                          class="relative z-10 inline-flex items-center gap-0.5 text-xs text-error"
                          title={dgettext("default", "Below minimum stock")}
                        >
                          <.icon name="hero-exclamation-triangle" class="w-3.5 h-3.5 shrink-0" />
                          <span class="sr-only">{dgettext("default", "Below minimum stock")}</span>
                          <span id={"#{section_id}-below-min"}>{below_min}</span>
                        </span>
                        <span class="w-16 text-center">
                          <span class="badge badge-ghost badge-sm">{length(category_items)}</span>
                        </span>
                        <span class="w-28 text-right tabular-nums">
                          {format_quantity(quantity_total(category_items))}
                        </span>
                        <span class="w-36 text-right tabular-nums">
                          <.currency_compact amount={value_total(category_items)} currency="EUR" />
                        </span>
                      </.category_title>
                    </div>
                    <div :if={open?} id={"#{section_id}-content"} class="collapse-content px-2 pt-0 pb-2">
                      <div class="overflow-x-auto">
                        <table class="table table-sm w-full">
                          <thead>
                            <tr>
                              <th>{dgettext("default", "Item")}</th>
                              <th class="w-16 text-center">{dgettext("default", "Unit")}</th>
                              <th class="w-28 text-right">{dgettext("default", "In stock")}</th>
                              <th class="w-36 text-right">{dgettext("default", "Total value")}</th>
                            </tr>
                          </thead>
                          <tbody>
                            <%= for entry <- category_items do %>
                              <%!--
                                The whole row opens the catalogue's product card
                                (handled by StockLive). Nothing in this row is
                                interactive on its own, so a row-level click has
                                nothing to collide with.
                              --%>
                              <tr
                                class="hover cursor-pointer"
                                phx-click="show_product_card"
                                phx-value-uuid={entry.item.uuid}
                              >
                                <td>
                                  <div class="font-medium flex items-center gap-1">
                                    {localized_name(entry.item, @locale)}
                                    <span
                                      :if={Map.get(entry, :below_min?, false)}
                                      title={dgettext("default", "Below minimum stock")}
                                    >
                                      <.icon
                                        name="hero-exclamation-triangle"
                                        class="w-3.5 h-3.5 text-error shrink-0"
                                      />
                                    </span>
                                  </div>
                                  <div
                                    :if={entry.item.sku}
                                    class="text-xs text-base-content/40 font-mono"
                                  >
                                    {entry.item.sku}
                                  </div>
                                </td>
                                <td class="text-center text-xs text-base-content/60">
                                  {unit_label(entry.item.unit)}
                                </td>
                                <td class="text-right font-medium tabular-nums">
                                  {format_quantity(entry.quantity)}
                                </td>
                                <td class="text-right">
                                  <%= if entry.unit_value do %>
                                    <span class="tabular-nums">
                                      <.currency_compact amount={Decimal.mult(entry.quantity, entry.unit_value)} currency="EUR" />
                                    </span>
                                  <% else %>
                                    <span class="text-base-content/30">—</span>
                                  <% end %>
                                </td>
                              </tr>
                            <% end %>
                          </tbody>
                        </table>
                      </div>
                    </div>
                  </div>
                <% end %>
              </div>
            </div>
          <% end %>
        </div>
      <% end %>
    </div>
    """
  end

  # The title row of a category section. A real button, so a category opens from
  # the keyboard; its ::after stretches it over the whole title, padding and
  # arrow included. A chosen group is always open and has nothing to toggle, so
  # it gets a plain div (no button, no aria-expanded). aria-controls points at
  # the content region, which only exists while the section is open.
  attr(:toggle?, :boolean, required: true)
  attr(:key, :string, required: true)
  attr(:open?, :boolean, required: true)
  attr(:controls, :string, required: true)
  slot(:inner_block, required: true)

  defp category_title(%{toggle?: true} = assigns) do
    ~H"""
    <button
      type="button"
      class="flex w-full items-center gap-2 text-left cursor-pointer after:absolute after:inset-0"
      phx-click="toggle_stock_group"
      phx-value-key={@key}
      aria-expanded={to_string(@open?)}
      aria-controls={@open? && @controls}
    >
      {render_slot(@inner_block)}
    </button>
    """
  end

  defp category_title(assigns) do
    ~H"""
    <div class="flex w-full items-center gap-2 text-left">
      {render_slot(@inner_block)}
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # source_picker/1
  # ---------------------------------------------------------------------------

  @doc """
  Stateless modal component for selecting source documents to import into a
  warehouse document.

  ## Attrs

  - `id` — explicit modal id (string, required). Pass a stable per-form id to
    avoid collision when multiple modals share the same page.
  - `show` — controls visibility (boolean, required).
  - `title` — modal header title string (required).
  - `on_close` — phx event name sent on cancel / backdrop click (string, required).
  - `candidates` — list of `%{uuid, label, label_prefix}` maps to display
    (label_prefix is optional). The parent LiveView builds this list from DB queries in
    `handle_event/3` for `"source_picker_search"`.
  - `selected_uuids` — `MapSet` (or list) of already-selected UUIDs; drives
    the checkbox state per row (required).
  - `search_query` — current value of the search input, echoed into the field
    on re-render (default `""`).

  ## Parent events to implement

  The component fires these fixed phx event names; the parent LiveView MUST
  implement `handle_event/3` for each:

  - `"source_picker_search"` — fired on phx-change of the search form.
    Params: `%{"query" => string}`.
    The parent should re-query candidates and assign them.

  - `"source_picker_toggle"` — fired on phx-click of a candidate row.
    Params: `%{"uuid" => binary}`.
    The parent should toggle the UUID in/out of `selected_uuids`.

  - `"source_picker_select_all"` — fired on phx-click of the "Select all"
    toggle. No extra phx-values. The parent should select every UUID
    currently in `candidates` when not all are selected yet, or clear the
    selection when they already all are.

  - `"source_picker_confirm"` — fired on the "Import (N)" primary button.
    No extra phx-values. The parent reads its own `selected_uuids` assign,
    runs the import logic, and then clears the modal.

  The `on_close` event is also a parent-side event (cancel / backdrop close).
  """
  attr(:id, :string, required: true)
  attr(:show, :boolean, required: true)
  attr(:title, :string, required: true)
  attr(:on_close, :string, required: true)
  attr(:candidates, :list, default: [])
  attr(:selected_uuids, :any, default: [])
  attr(:search_query, :string, default: "")

  def source_picker(assigns) do
    assigns =
      assigns
      |> assign(:selected_count, Enum.count(assigns.selected_uuids))
      |> assign(
        :all_selected?,
        assigns.candidates != [] &&
          Enum.all?(assigns.candidates, &Enum.member?(assigns.selected_uuids, &1.uuid))
      )

    ~H"""
    <.modal id={@id} show={@show} on_close={@on_close} max_width="2xl" max_height="80vh">
      <:title>{@title}</:title>

      <%!-- Search form --%>
      <form
        phx-change="source_picker_search"
        phx-submit="source_picker_search"
        class="mb-3 flex gap-2"
      >
        <input
          type="text"
          name="query"
          value={@search_query}
          placeholder={dgettext("default", "Search...")}
          class="input input-sm flex-1"
          phx-debounce="300"
          autocomplete="off"
        />
        <button
          type="button"
          phx-click="source_picker_select_all"
          disabled={@candidates == []}
          class="btn btn-sm btn-outline whitespace-nowrap"
        >
          {if @all_selected?,
            do: dgettext("default", "Deselect all"),
            else: dgettext("default", "Select all")}
        </button>
      </form>

      <%!-- Candidate list --%>
      <%= if @candidates == [] do %>
        <div class="text-center py-8 text-base-content/50">
          <.icon name="hero-document-magnifying-glass" class="w-8 h-8 mx-auto mb-2 opacity-30" />
          <p class="text-sm">{dgettext("default", "No documents found.")}</p>
        </div>
      <% else %>
        <div class="overflow-y-auto max-h-96 flex flex-col gap-0.5">
          <%= for candidate <- @candidates do %>
            <% selected? = Enum.member?(@selected_uuids, candidate.uuid) %>
            <label class={[
              "flex items-center gap-3 px-3 py-2 rounded-lg cursor-pointer transition-colors",
              selected? && "bg-primary/10 border border-primary/30",
              !selected? && "hover:bg-base-200 border border-transparent"
            ]}>
              <input
                type="checkbox"
                class="checkbox checkbox-sm checkbox-primary"
                checked={selected?}
                phx-click="source_picker_toggle"
                phx-value-uuid={candidate.uuid}
              />
              <div class="flex-1 min-w-0">
                <div class="font-medium text-sm">{candidate.label}</div>
              </div>
              <div :if={Map.get(candidate, :label_prefix)} class="flex-shrink-0">
                <span class="badge badge-sm badge-ghost">{candidate.label_prefix}</span>
              </div>
            </label>
          <% end %>
        </div>
      <% end %>

      <:actions>
        <button type="button" phx-click={@on_close} class="btn btn-sm btn-ghost">
          {dgettext("default", "Cancel")}
        </button>
        <button
          type="button"
          phx-click="source_picker_confirm"
          disabled={@selected_count == 0}
          class="btn btn-sm btn-primary"
        >
          {dgettext("default", "Import (%{n})", n: @selected_count)}
        </button>
      </:actions>
    </.modal>
    """
  end

  # ---------------------------------------------------------------------------
  # Public helpers (ported from the host application's catalogues helpers)
  # ---------------------------------------------------------------------------

  @doc """
  Returns the display name of a catalogue / category / item record in the
  given UI locale, reading translations from the multilang `data` JSONB via
  `PhoenixKitCatalogue.Catalogue.get_translation/2`. Falls back to the
  embedded primary translation, then to the denormalized `name` column.
  Returns `nil` for `nil` records.

  Ported from the host application's `localized_name/2` — that function does not
  exist on `PhoenixKitCatalogue.Catalogue` itself (confirmed, matching
  Plan 3's identical finding for `Inventories`), so this is real ported
  logic, not a call-through. Unlike the original, `locale` is used exactly
  as given — the original's locale
  normalization is host-specific and dropped; callers pass an
  already-resolved locale string (see this plan's Global Constraints on locale sync).
  """
  @spec localized_name(map() | struct() | nil, String.t() | nil) :: String.t() | nil
  def localized_name(nil, _locale), do: nil

  def localized_name(record, locale) do
    translation = safe_get_translation(record, locale)
    pick_name(translation) || Map.get(record, :name)
  end

  defp safe_get_translation(record, locale) do
    Catalogue.get_translation(record, locale)
  rescue
    _ -> %{}
  end

  # Always reached with a map: safe_get_translation/2 rescues to %{}, which is
  # the defensive layer here — a second non-map clause is unreachable and
  # dialyzer flags it as such.
  defp pick_name(translation) when is_map(translation) do
    case Map.get(translation, "_name") || Map.get(translation, "name") do
      name when is_binary(name) and name != "" -> name
      _ -> nil
    end
  end

  @doc """
  Short localized label for a catalogue item unit of measure. Ported from the
  host application's `unit_label/1` verbatim.
  """
  @spec unit_label(String.t() | nil) :: String.t()
  def unit_label(nil), do: ""
  def unit_label("piece"), do: dgettext("default", "pc")
  def unit_label("set"), do: dgettext("default", "set")
  def unit_label("pair"), do: dgettext("default", "pair")
  def unit_label("sheet"), do: dgettext("default", "sheet")
  def unit_label("m2"), do: dgettext("default", "m²")
  def unit_label("running_meter"), do: dgettext("default", "rm")
  def unit_label(other), do: other

  @doc """
  Strips a configurable catalogue-name prefix (case-insensitive), along with
  any single separating space. Returns the original name if the prefix isn't
  present, or if stripping would yield an empty string.

  Ported from the host application's `strip_prefix/1`. The original reads
  a host-specific app env with a hardcoded brand default — config the package cannot reference. This reads
  `Application.get_env(:phoenix_kit_warehouse, :catalogue_prefix, "")`
  instead, defaulting to an **empty string** (no-op — every catalogue name
  passes through unchanged) rather than a hardcoded brand string, so the
  package behaves sensibly out of the box for a fresh host with no
  catalogue-naming convention at all. A host that does use a shared naming
  prefix opts in via config.
  """
  @spec strip_prefix(String.t() | nil) :: String.t() | nil
  def strip_prefix(nil), do: nil

  def strip_prefix(name) when is_binary(name) do
    prefix = Application.get_env(:phoenix_kit_warehouse, :catalogue_prefix, "")
    plen = String.length(prefix)

    if plen > 0 and String.downcase(String.slice(name, 0, plen)) == String.downcase(prefix) do
      rest = name |> String.slice(plen, String.length(name)) |> String.trim_leading()
      if rest == "", do: name, else: rest
    else
      name
    end
  end

  # ---------------------------------------------------------------------------
  # Private helpers
  # ---------------------------------------------------------------------------

  defp item_on_several_lines?(lines) do
    uuids = Enum.map(lines, & &1["item_uuid"])
    uuids != Enum.uniq(uuids)
  end

  # Groups lines by catalogue_uuid then category_uuid, preserving original
  # index so events reference the right line.
  defp group_lines(lines) do
    lines
    |> Enum.with_index()
    |> Enum.group_by(fn {line, _i} -> line["catalogue_uuid"] end)
    |> Enum.map(fn {cat_uuid, cat_lines} ->
      by_category =
        cat_lines
        |> Enum.group_by(fn {line, _i} -> line["category_uuid"] end)
        |> Enum.map(fn {cat_key, pairs} ->
          {cat_key, Enum.map(pairs, fn {line, i} -> {i, line} end)}
        end)

      {cat_uuid, by_category}
    end)
  end

  defp resolve_name(names, uuid, fallback) do
    Map.get(names, uuid) || fallback
  end

  defp catalogue_display_name(catalogue, locale) do
    catalogue |> localized_name(locale) |> strip_prefix()
  end

  defp open_class(true), do: "collapse-open"
  defp open_class(false), do: "collapse-close"

  defp format_quantity(nil), do: "0"
  defp format_quantity(n) when is_integer(n), do: Integer.to_string(n)
  defp format_quantity(value), do: trim_scale(value, "0")

  # format_input_decimal/1 returns "" — never nil — for a missing value, and ""
  # is truthy, so the `|| "—"` these read-only cells used to carry could never
  # fire and the placeholder never appeared.
  defp blank_to_dash(""), do: "—"
  defp blank_to_dash(value), do: value

  @doc "The DOM id of a count sheet input; it changes when the input is drawn anew."
  def count_input_id(field, index, redraw) do
    case Map.fetch(redraw, {field, index}) do
      {:ok, kept} -> "#{field}-input-#{index}-#{Refocus.number(kept)}"
      :error -> "#{field}-input-#{index}"
    end
  end

  defp format_input_decimal(nil), do: ""
  defp format_input_decimal(""), do: ""
  defp format_input_decimal(n) when is_integer(n), do: Integer.to_string(n)
  defp format_input_decimal(value), do: trim_scale(value, "")

  # Quantities come out of `numeric(_, 6)` columns (and out of jsonb line maps
  # that were written from them), so a whole count arrives as `5.000000` and
  # printing it verbatim shows six zeros nobody typed. StockLedger.format_quantity/1
  # drops the padding. A value that is not a number at all (a half-typed input
  # string, say) would parse to 0 there and silently rewrite what the user is
  # holding, so it is handed back untouched instead.
  defp trim_scale(%Decimal{} = d, _fallback), do: StockLedger.format_quantity(d)
  defp trim_scale(n, _fallback) when is_float(n), do: StockLedger.format_quantity(n)

  defp trim_scale(s, _fallback) when is_binary(s) do
    case Number.parse_decimal(s) do
      {:ok, _d} -> StockLedger.format_quantity(s)
      {:error, _reason} -> s
    end
  end

  defp trim_scale(_other, fallback), do: fallback

  defp line_sum(counted, unit_value) do
    with %Decimal{} <- safe_decimal(counted),
         %Decimal{} <- safe_decimal(unit_value) do
      Decimal.mult(safe_decimal(counted), safe_decimal(unit_value))
      |> Decimal.round(2)
    else
      _ -> nil
    end
  end

  defp safe_decimal(nil), do: nil
  defp safe_decimal(""), do: nil
  defp safe_decimal(%Decimal{} = d), do: d

  defp safe_decimal(s) when is_binary(s) do
    case Decimal.parse(s) do
      {d, _} -> d
      :error -> nil
    end
  end

  defp safe_decimal(n) when is_integer(n), do: Decimal.new(n)
  defp safe_decimal(n) when is_float(n), do: Decimal.from_float(n)
  defp safe_decimal(_), do: nil

  # Groups a flat list of %{item, quantity, unit_value} by item.catalogue then
  # item.category. Both are preloaded structs (or nil for uncategorized items).
  # Returns [{catalogue | nil, [{category | nil, [entry]}]}]
  defp group_stock_items(items) do
    items
    |> Enum.group_by(fn %{item: item} -> item.catalogue end)
    |> Enum.sort_by(fn {catalogue, _} ->
      String.downcase((catalogue && catalogue.name) || "")
    end)
    |> Enum.map(fn {catalogue, catalogue_items} ->
      by_category =
        catalogue_items
        |> Enum.group_by(fn %{item: item} -> item.category end)
        |> Enum.sort_by(fn {category, _} ->
          String.downcase((category && category.name) || "")
        end)

      {catalogue, by_category}
    end)
  end

  @doc """
  Stable key of the category section `category` inside `catalogue` (either may
  be `nil`): the section's DOM id suffix and its entry in `expanded_groups`.
  """
  def stock_group_key(catalogue, category) do
    "#{catalogue && catalogue.uuid}--#{(category && category.uuid) || "none"}"
  end

  @doc "Whether the stock sheet contains a section with this key."
  def stock_group?(items, key) do
    Enum.any?(items, fn %{item: item} -> stock_group_key(item.catalogue, item.category) == key end)
  end

  defp quantity_total(entries),
    do: Enum.reduce(entries, Decimal.new(0), &add_decimal(&2, &1.quantity))

  defp value_total(entries) do
    Enum.reduce(entries, Decimal.new(0), fn
      %{unit_value: nil}, acc -> acc
      entry, acc -> add_decimal(acc, Decimal.mult(entry.quantity, entry.unit_value))
    end)
  end

  # Adds two Decimal values; treats nil as zero.
  defp add_decimal(acc, nil), do: acc
  defp add_decimal(acc, %Decimal{} = d), do: Decimal.add(acc, d)
end
