defmodule PhoenixKitWarehouse.Web.StockLive do
  @moduledoc """
  LiveView for the Warehouse "In stock" page.

  Two views, toggled per-user:
  - **Grouped** (default): read-only catalogue/category tree via
    `WarehouseBrowser.stock_sheet`. A group picker next to the view toggle
    (`WarehouseBrowser.stock_group_filter`) narrows the sheet to one category
    or to the items without a category; the choice lives in the `?group=` URL
    param. Each category is a collapsible section that starts closed — which
    sections are open is per-mount state (`:expanded_stock_groups`), and a
    chosen group is always shown open.
  - **Flat**: full table-parity view backed by `PhoenixKitWarehouse.ColumnConfig.Stock`
    — global search, per-column filtering, sorting, and configurable columns.

  Both views share a **warehouse scope** selector, rendered next to the
  Grouped/Flat toggle: "All warehouses" (the `:warehouse_scope` assign is
  `nil`, totals aggregate every location via `StockLedger.stock_map/0`) or one
  specific warehouse (`:warehouse_scope` holds its `location_uuid`, totals
  come from `StockLedger.stock_map_for_location/1`). Persisted per-user via
  `ViewConfigs`, same as `stock_view`. Hidden entirely when no warehouse
  LocationType is configured (`StockLedger.list_warehouses/0` returns `nil`).

  Both views also carry a **deficit indicator** (§5 — `PhoenixKitWarehouse.
  Deficits` / `MinStockSettings`), always computed across every warehouse
  regardless of `:warehouse_scope` (same as `Deficits.available_by_item/0`).
  Grouped shows a light warning icon next to items below their configured
  minimum, and on the header of a category holding any (with their count), so
  a closed category still shows it; Flat additionally exposes `Min. quantity`
  (inline-editable), `Available`, and `Deficit` columns, a per-row highlight,
  a "Deficit" filter, and a "Create supplier order" action button on deficit
  rows.

  Admin-chrome pattern: self-wrapping render with `LayoutWrapper.app_layout`
  so the page title lands in the global admin header (see `:self_wrapped_layout`
  on_mount). Navigation via `PhoenixKit.Utils.Routes.path/1`.
  """

  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitWarehouse.Gettext

  # Search, sort and the Grouped view's group live in the query string so a
  # filtered list is a real URL: shareable, reload-proof, and Back returns to
  # the previous query instead of leaving the page. `group` is "" (all),
  # "none" (no category) or a category uuid; WarehouseBrowser resolves an
  # unknown value to "all". `stock_view` and `warehouse_scope` are per-user
  # ViewConfig preferences — they intentionally stay out of the URL.
  use PhoenixKitWeb.Live.UrlState,
    params: [
      search: [default: "", url_key: "q"],
      group: [default: "", url_key: "group"],
      sort_by: [
        default: "item",
        url_key: "sort",
        in:
          ~w(item sku catalogue category unit quantity unit_value total_value min_quantity available deficit)
      ],
      sort_dir: [default: :asc, cast: :atom, in: [:asc, :desc], url_key: "dir"]
    ]

  use PhoenixKitWarehouse.Web.ColumnManagement,
    column_config: PhoenixKitWarehouse.ColumnConfig.Stock,
    scope: "warehouse_stock"

  require Logger

  import PhoenixKitBilling.Web.Components.CurrencyDisplay, only: [currency_compact: 1]
  import PhoenixKitWarehouse.Web.Components.SortHeader, only: [sort_header: 1]

  alias PhoenixKitCatalogue.Catalogue
  alias PhoenixKitCatalogue.Schemas.Item
  alias PhoenixKitCatalogue.Web.Components.ProductCard
  alias PhoenixKitLocations.Locations
  alias PhoenixKitWarehouse.ColumnConfig.Stock, as: StockColumnConfig
  alias PhoenixKitWarehouse.Deficits
  alias PhoenixKitWarehouse.MinStockSettings
  alias PhoenixKitWarehouse.StockLedger
  alias PhoenixKitWarehouse.SupplierOrders
  alias PhoenixKitWarehouse.ViewConfigs

  alias PhoenixKitWarehouse.Web.Components.{
    ColumnModal,
    FilterChips,
    SetupNotice,
    WarehouseBrowser,
    WarehouseHeader
  }

  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWarehouse.Web.ColumnManagement
  alias PhoenixKitWarehouse.Web.Refocus
  alias PhoenixKitWarehouse.Web.TypedNumber

  # Opt out of PhoenixKit's auto admin-chrome layout so this view self-wraps
  # with `LayoutWrapper.app_layout` in render/1. Same pattern as orders/index.ex.
  on_mount({__MODULE__, :self_wrapped_layout})

  def on_mount(:self_wrapped_layout, _params, _session, socket) do
    {:cont, put_in(socket.private[:live_layout], {PhoenixKitWeb.Layouts, :app})}
  end

  @impl true
  def mount(_params, _session, socket) do
    locale = socket.assigns[:current_locale] || Gettext.get_locale()

    scope = socket.assigns[:phoenix_kit_current_scope]
    current_user = scope && Scope.user(scope)
    user_uuid = current_user && current_user.uuid
    admin? = !!(scope && Scope.can_access_admin_area?(scope))

    # ViewConfig preferences (stock_view, warehouse_scope) are per-user stored
    # settings, not URL state — they live in mount so handle_url_state can
    # already see warehouse_scope when it builds stock_items.
    view_config =
      if is_binary(user_uuid),
        do: ViewConfigs.get_view_config(user_uuid, "warehouse_stock"),
        else: %{}

    stock_view = Map.get(view_config, "stock_view") || "grouped"
    warehouse_scope = view_config |> Map.get("warehouse_scope") |> normalize_warehouse_scope()

    socket =
      socket
      |> assign(:page_title, dgettext("default", "Warehouse"))
      |> SetupNotice.assign_setup_status()
      |> assign(:locale, locale)
      |> assign(:stock_items, [])
      |> assign(:stock_items_loaded?, false)
      |> assign(:stock_rows, [])
      |> assign(:stock_view, stock_view)
      |> assign(:expanded_stock_groups, MapSet.new())
      |> assign(:warehouses, StockLedger.list_warehouses())
      |> assign(:warehouse_scope, warehouse_scope)
      |> assign_unlisted_scope_name()
      |> assign(:redraw, nil)
      |> assign(:min_redraw, %{})
      |> assign(:current_user_uuid, user_uuid)
      |> assign(:admin?, admin?)
      |> assign_closed_product_card()
      |> ColumnManagement.assign_column_state(StockColumnConfig)

    {:ok, socket}
  end

  @impl true
  def handle_url_state(_state, socket) do
    # Search and sort only re-slice the list already loaded for this mount, so
    # they must reuse the cached :stock_items — rebuilding here would re-run
    # Deficits.available_by_item/0, min_stock_map/0 and the Catalogue load on
    # every debounced keystroke, which is exactly what the cache exists to
    # prevent. The ledger is re-read only when there is nothing cached yet
    # (first render of a mount); the events that genuinely invalidate it —
    # set_warehouse_scope, set_min_quantity, create_supplier_order_from_deficit
    # — refresh :stock_items themselves.
    # Tracked with an explicit flag rather than by testing :stock_items for
    # emptiness — an empty warehouse legitimately has no items, and would
    # otherwise re-query the ledger on every keystroke forever.
    if socket.assigns.stock_items_loaded? do
      assign_stock_rows(socket, socket.assigns.stock_items)
    else
      items = build_stock_items(socket.assigns.warehouse_scope)

      socket
      |> assign(:stock_items, items)
      |> assign(:stock_items_loaded?, true)
      |> assign_stock_rows(items)
    end
  end

  @impl true
  def handle_params(_params, _uri, socket) do
    {:noreply, socket}
  end

  # Re-run the pipeline after a filter value change or a column save (called by
  # the ColumnManagement macro); reset sort if its column was hidden.
  def __view_config_changed__(socket) do
    # A hidden sort column has to be re-picked through the URL, not with a
    # bare assign. push_url_state merges the next search onto the URL state
    # map, so an assign alone leaves ?sort= naming the column that was just
    # hidden — and a reload sorts by it again, invisibly.
    next = next_sort_by(socket)

    if next == socket.assigns.sort_by do
      assign_stock_rows(socket)
    else
      push_url_state(socket, sort_by: next)
    end
  end

  # ---------------------------------------------------------------------------
  # Events
  # ---------------------------------------------------------------------------

  @impl true
  # A stock row is a catalogue item seen from the warehouse's side: it says how
  # many there are, never what the thing IS. Clicking the row opens the
  # catalogue's own read-only product card — photos, files, the item's filled
  # fields — so "what is item 4417?" is answered here instead of in a second tab
  # on the catalogue page. The card is the catalogue's exported component, so it
  # shows exactly what the catalogue shows, and stays in step with it.
  def handle_event("show_product_card", %{"uuid" => uuid}, socket) do
    case Catalogue.get_item(uuid) do
      %Item{} = item ->
        {:noreply,
         assign(socket,
           card_open: true,
           card_name: ProductCard.resolve_name(item, socket.assigns.locale),
           card_images: ProductCard.resolve_images(item),
           card_fields: ProductCard.build_fields(item, socket.assigns.locale),
           card_files: ProductCard.resolve_files(item)
         )}

      _ ->
        {:noreply, socket}
    end
  rescue
    # A malformed uuid raises a cast error inside the catalogue query; the
    # click came from our own rendered row, so simply leave the card closed
    # rather than crash the whole stock page.
    error ->
      Logger.debug("show_product_card failed: #{inspect(error)}")
      {:noreply, socket}
  end

  def handle_event("show_product_card", _params, socket), do: {:noreply, socket}

  def handle_event("card_close", _params, socket) do
    {:noreply, assign(socket, :card_open, false)}
  end

  def handle_event("set_stock_view", %{"view" => v}, socket) when v in ["grouped", "flat"] do
    # Shown either way: a store that keeps failing must not hide the other view.
    socket = assign(socket, :stock_view, v)

    case save_choice(socket.assigns.current_user_uuid, %{"stock_view" => v}) do
      :ok ->
        {:noreply, socket}

      :error ->
        message = dgettext("default", "The view is changed, but the choice could not be saved.")
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  # Scopes both views (Grouped's :stock_items and Flat's :stock_rows) to one
  # warehouse, or back to every warehouse summed when `v` is "" (the "All
  # warehouses" option). Persisted per-user, same as set_stock_view above.
  @impl true
  def handle_event("set_warehouse_scope", %{"location_uuid" => v}, socket) do
    case save_choice(socket.assigns.current_user_uuid, %{"warehouse_scope" => v}) do
      :ok ->
        {:noreply,
         socket
         |> assign(:warehouse_scope, normalize_warehouse_scope(v))
         |> assign_unlisted_scope_name()
         |> assign_stock_items()
         |> assign_stock_rows()}

      :error ->
        # The select still shows the refused choice while "shown" does not: the
        # next reconnect would save it. A new id draws the saved one.
        redraw = System.unique_integer([:positive])

        {:noreply,
         socket
         |> assign(:redraw, redraw)
         |> Refocus.push(scope_select_id(redraw))
         |> put_flash(:error, dgettext("default", "Failed to change warehouse"))}
    end
  end

  # Form recovery after a reconnect: saved only when the person picked another
  # warehouse than the old page had rendered in "shown". Without "shown" (a page
  # opened before it existed) there is nothing to compare with.
  def handle_event(
        "recover_warehouse_scope",
        %{"location_uuid" => v, "shown" => shown} = params,
        socket
      )
      when v != shown,
      do: handle_event("set_warehouse_scope", params, socket)

  # Nothing to save, but the select may still show the old page's choice:
  # LiveView does not redraw a focused control, yet updates "shown", so the next
  # reconnect would save that choice. A new id draws the select anew.
  def handle_event("recover_warehouse_scope", _params, socket),
    do: {:noreply, assign(socket, :redraw, System.unique_integer([:positive]))}

  # Sets (upserts) the per-item minimum stock threshold (§5) from the
  # inline-editable "Min. quantity" field in the Flat table. Persists
  # immediately (no draft/save step, unlike document forms) and refreshes
  # both views so the Grouped deficit icon and the Flat badge/highlight/
  # filter stay in sync with the new value right away.
  @impl true
  def handle_event("set_min_quantity", params, %{assigns: %{admin?: false}} = socket) do
    {:noreply,
     socket
     |> refuse_min_field(params["item_uuid"])
     |> put_flash(:error, dgettext("default", "Not authorized"))}
  end

  def handle_event(
        "set_min_quantity",
        %{"item_uuid" => item_uuid, "min_quantity" => raw},
        socket
      ) do
    case TypedNumber.parse(raw) do
      :empty ->
        save_min_quantity(socket, item_uuid, Decimal.new(0))

      {:ok, quantity} ->
        save_min_quantity(socket, item_uuid, quantity)

      reason ->
        message = TypedNumber.refused_message(reason, row_name(socket, item_uuid))
        {:noreply, socket |> refuse_min_field(item_uuid) |> put_flash(:error, message)}
    end
  end

  # Form recovery after a reconnect: the browser sends each row's field again,
  # with the minimum the old page had rendered in "shown". It is written only
  # when both are numbers, and different ones. A field nobody typed in holds the
  # same number, or nothing: a zero is cleared when the field gets focus. A page
  # opened before "shown" existed sends none, so nothing is written for it.
  def handle_event(
        "recover_min_quantity",
        %{"item_uuid" => item_uuid, "min_quantity" => raw} = params,
        socket
      ) do
    typed = StockLedger.to_decimal_or_nil(raw)
    shown = StockLedger.to_decimal_or_nil(params["shown"])

    cond do
      TypedNumber.refused?(raw) ->
        message =
          dgettext(
            "default",
            "Some minimum quantities were not restored after reconnecting. Check them."
          )

        {:noreply, socket |> redraw_min_field(item_uuid) |> put_flash(:error, message)}

      typed && shown && !Decimal.equal?(typed, shown) ->
        handle_event("set_min_quantity", params, socket)

      true ->
        {:noreply, redraw_stale_min_field(socket, item_uuid, shown || typed)}
    end
  end

  # Creates a single-line draft supplier order from a deficit row and
  # navigates straight to its edit page — same "create then push_navigate to
  # :edit" pattern as InternalOrderFormLive's issue_to_production and
  # SupplierOrderFormLive's own :new action. Re-checks `below_min?` against
  # the row's already-computed Deficits values (not a fresh recompute) since
  # that's what the keeper saw when they clicked.
  @impl true
  def handle_event(
        "create_supplier_order_from_deficit",
        _params,
        %{assigns: %{admin?: false}} = socket
      ) do
    {:noreply, put_flash(socket, :error, dgettext("default", "Not authorized"))}
  end

  def handle_event("create_supplier_order_from_deficit", %{"item_uuid" => item_uuid}, socket) do
    socket.assigns.stock_rows
    |> Enum.find(&(&1.item.uuid == item_uuid))
    |> case do
      %{below_min?: true} = row ->
        {:noreply, create_supplier_order_from_row(socket, row)}

      _ ->
        # Rejected (stale click on a row that's no longer a deficit, or the
        # item vanished from the cached list) — refresh the cache so the
        # keeper immediately sees the row's real current state instead of
        # staring at the same stale badge that just got rejected.
        {:noreply,
         socket
         |> assign_stock_items()
         |> assign_stock_rows()
         |> put_flash(
           :error,
           dgettext("default", "Could not create a supplier order for this item")
         )}
    end
  end

  @impl true
  def handle_event("search", %{"search" => search}, socket) do
    {:noreply, push_url_state(socket, [search: search], replace: true)}
  end

  @impl true
  def handle_event("set_group", %{"group" => group}, socket) do
    {:noreply, push_url_state(socket, group: group)}
  end

  # Opens/closes one category section of the Grouped sheet. Per-mount UI state,
  # like the catalogue tree's expanded sets — deliberately not in the URL.
  # Keys that match no section of the current sheet are ignored.
  @impl true
  def handle_event("toggle_stock_group", %{"key" => key}, socket) do
    if WarehouseBrowser.stock_group?(socket.assigns.stock_items, key) do
      expanded = socket.assigns.expanded_stock_groups

      expanded =
        if MapSet.member?(expanded, key),
          do: MapSet.delete(expanded, key),
          else: MapSet.put(expanded, key)

      {:noreply, assign(socket, :expanded_stock_groups, expanded)}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("set_sort", %{"sort_by" => by}, socket) do
    {:noreply, push_url_state(socket, sort_by: parse_sort_by(by))}
  end

  @impl true
  def handle_event("toggle_sort", %{"by" => by}, socket) do
    by_id = parse_sort_by(by)

    {sort_by, sort_dir} =
      if socket.assigns.sort_by == by_id,
        do: {by_id, flip_dir(socket.assigns.sort_dir)},
        else: {by_id, default_dir(by_id)}

    {:noreply, push_url_state(socket, sort_by: sort_by, sort_dir: sort_dir)}
  end

  @impl true
  def handle_event("flip_sort_dir", _params, socket) do
    {:noreply, push_url_state(socket, sort_dir: flip_dir(socket.assigns.sort_dir))}
  end

  # ---------------------------------------------------------------------------
  # Pipeline
  # ---------------------------------------------------------------------------

  # Re-derives :stock_rows from the already-cached :stock_items — used by
  # search/sort/filter event handlers, which only need to re-slice/re-sort/
  # re-filter the list already loaded for this mount cycle, not re-run
  # build_stock_items/1's Deficits.available_by_item/0 + min_stock_map/0 +
  # Catalogue load on every keystroke. :stock_items itself is refreshed from
  # the DB wherever the underlying data can actually change — handle_params,
  # set_warehouse_scope, set_min_quantity, create_supplier_order_from_deficit
  # (see assign_stock_items/1's callers) — search/sort/filtering never do.
  defp assign_stock_rows(socket),
    do: assign_stock_rows(socket, socket.assigns.stock_items)

  # Builds :stock_rows from an already-fetched item list — used by
  # handle_params/3, which fetches `items` once for both :stock_items and
  # :stock_rows instead of querying twice.
  defp assign_stock_rows(socket, items) do
    locale = socket.assigns.locale

    rows =
      items
      |> enrich_stock(locale)
      |> apply_global_search(socket.assigns.search)
      |> apply_column_filters(socket.assigns.active_filters, socket.assigns.filter_values)
      |> apply_sort(socket.assigns.sort_by, socket.assigns.sort_dir)

    assign(socket, :stock_rows, rows)
  end

  # Recomputes :stock_items (the Grouped view's source list) for the current
  # :warehouse_scope. Called from mount and from set_warehouse_scope so both
  # views stay in sync regardless of which one is currently visible.
  defp assign_stock_items(socket) do
    assign(socket, :stock_items, build_stock_items(socket.assigns.warehouse_scope))
  end

  # "" (the "All warehouses" <option> value) and nil both mean "no scope".
  defp normalize_warehouse_scope(v) when v in [nil, ""], do: nil
  defp normalize_warehouse_scope(v), do: v

  defp enrich_stock(items, locale) do
    Enum.map(items, fn %{
                         item: item,
                         quantity: q,
                         unit_value: uv,
                         min_quantity: min_quantity,
                         available: available,
                         below_min?: below_min?
                       } ->
      catalogue_name =
        (item.catalogue &&
           WarehouseBrowser.localized_name(item.catalogue, locale)
           |> WarehouseBrowser.strip_prefix()) ||
          ""

      %{
        item: item,
        display_name: WarehouseBrowser.localized_name(item, locale),
        sku: item.sku,
        catalogue_name: catalogue_name,
        category_name:
          (item.category && WarehouseBrowser.localized_name(item.category, locale)) || "",
        unit_label: WarehouseBrowser.unit_label(item.unit),
        quantity: q,
        unit_value: uv,
        total_value: uv && Decimal.mult(q, uv),
        min_quantity: min_quantity,
        available: available,
        below_min?: below_min?
      }
    end)
  end

  defp apply_global_search(entries, ""), do: entries

  defp apply_global_search(entries, query) do
    q = String.downcase(query)

    Enum.filter(entries, fn e ->
      String.downcase(e.display_name || "") |> String.contains?(q) or
        String.downcase(e.sku || "") |> String.contains?(q)
    end)
  end

  defp apply_column_filters(entries, active_filters, filter_values) do
    meta_map = StockColumnConfig.column_metadata_map()

    Enum.reduce(active_filters, entries, fn id, acc ->
      meta = Map.get(meta_map, id)
      value = Map.get(filter_values, id)

      cond do
        is_nil(meta) -> acc
        is_nil(value) -> acc
        true -> meta.filter_apply.(acc, value)
      end
    end)
  end

  # The column to sort by after a column save: the current one while it is still
  # visible, else the first visible column that is actually sortable. Sortable
  # is not optional here — push_url_state sanitizes anything outside the
  # declared `in:` whitelist back to the default, so re-picking a non-sortable
  # column can resolve to the sort column already in effect, and a state that
  # does not move never re-runs handle_url_state/2. The list would then keep
  # rendering the rows it had before the column change.
  defp next_sort_by(socket) do
    %{sort_by: sort_by, selected_columns: selected} = socket.assigns

    if sort_by in selected,
      do: sort_by,
      else: selected |> Enum.find(&sortable_column?/1) |> parse_sort_by()
  end

  defp sortable_column?(column_id) do
    match?(%{sortable?: true}, Map.get(StockColumnConfig.column_metadata_map(), column_id))
  end

  defp parse_sort_by(value) when is_binary(value) do
    case Map.get(StockColumnConfig.column_metadata_map(), value) do
      %{sortable?: true} -> value
      _ -> "item"
    end
  end

  defp parse_sort_by(value) when is_atom(value), do: parse_sort_by(Atom.to_string(value))
  defp parse_sort_by(_), do: "item"

  defp flip_dir(:asc), do: :desc
  defp flip_dir(_), do: :asc

  defp default_dir(column_id) do
    case Map.get(StockColumnConfig.column_metadata_map(), column_id) do
      %{default_dir: dir} -> dir
      _ -> :asc
    end
  end

  defp apply_sort(entries, by, dir) do
    case Map.get(StockColumnConfig.column_metadata_map(), by) do
      %{sort_key: key_fn} when is_function(key_fn, 1) -> Enum.sort_by(entries, key_fn, dir)
      _ -> entries
    end
  end

  defp sortable_visible(selected_columns) do
    meta_map = StockColumnConfig.column_metadata_map()

    selected_columns
    |> Enum.map(&Map.get(meta_map, &1))
    |> Enum.filter(&(&1 && &1.sortable?))
  end

  # After a recovery that wrote nothing: a field that does not hold what the old
  # page was shown gets a new id. LiveView does not redraw a focused field, yet
  # updates "shown", so the next reconnect would take the old number for a typed
  # one. Kept by item, apart from the rows: those are rebuilt after every save.
  # Compared with the row the page was drawn from, which the new field would
  # show: no query for each field a reconnect sends.
  defp redraw_stale_min_field(socket, item_uuid, seen) do
    drawn =
      Enum.find_value(socket.assigns.stock_rows, fn row ->
        row.item.uuid == item_uuid && row.min_quantity
      end)

    if seen && drawn && Decimal.equal?(drawn, seen),
      do: socket,
      else: redraw_min_field(socket, item_uuid)
  end

  defp save_min_quantity(socket, item_uuid, quantity) do
    case MinStockSettings.set_min_quantity(item_uuid, quantity) do
      {:ok, _min_stock} ->
        {:noreply, socket |> assign_stock_items() |> assign_stock_rows()}

      {:error, _changeset} ->
        # The field still holds a number that was not stored, while "shown" holds
        # the saved one: drawn anew, it shows what is stored and a reconnect has
        # nothing to send.
        {:noreply,
         socket
         |> refuse_min_field(item_uuid)
         |> put_flash(
           :error,
           dgettext("default", "Minimum quantity must be zero or greater")
         )}
    end
  end

  defp row_name(socket, item_uuid) do
    Enum.find_value(socket.assigns.stock_rows, "—", fn row ->
      row.item.uuid == item_uuid && row.display_name
    end)
  end

  # A refused entry: the field is drawn anew and gets the focus back.
  defp refuse_min_field(socket, item_uuid) do
    socket = update(socket, :min_redraw, &Map.put(&1, item_uuid, Refocus.refused()))
    Refocus.push(socket, min_field_id(item_uuid, socket.assigns.min_redraw[item_uuid]))
  end

  defp min_field_id(item_uuid, redraw),
    do: "stock-min-#{item_uuid}#{Refocus.number(redraw)}"

  defp scope_select_id(redraw), do: "stock-warehouse-scope-select#{redraw}"

  # A new id draws one row's field anew with the saved minimum; its neighbours
  # keep what is being typed into them.
  defp redraw_min_field(socket, item_uuid) do
    id = System.unique_integer([:positive])
    update(socket, :min_redraw, &Map.put(&1, item_uuid, id))
  end

  # The name of a saved warehouse that is no longer among the warehouses, else
  # nil. Without its own option the select would read "All warehouses" over a
  # list still filtered by it, and "All" could not be chosen.
  defp assign_unlisted_scope_name(socket) do
    %{warehouse_scope: scope, warehouses: warehouses} = socket.assigns

    name =
      if scope && !Enum.any?(warehouses || [], &(&1.uuid == scope)) do
        case Locations.get_location(scope) do
          nil -> dgettext("default", "Deleted warehouse")
          location -> location.name
        end
      end

    assign(socket, :unlisted_scope_name, name)
  end

  defp save_choice(user_uuid, partial) when is_binary(user_uuid) do
    case ViewConfigs.merge_view_config(user_uuid, "warehouse_stock", partial) do
      {:ok, _} -> :ok
      {:error, _} -> :error
    end
  end

  # Without a user there is nothing to save the choice under.
  defp save_choice(_user_uuid, _partial), do: :ok

  # `list_warehouses/0` returns nil when the warehouse LocationType isn't
  # configured yet, or [] when configured but empty — neither is selectable.
  defp warehouse_options?(nil), do: false
  defp warehouse_options?([]), do: false
  defp warehouse_options?(_), do: true

  # ---------------------------------------------------------------------------
  # Private helpers — stock items (used by both views)
  # ---------------------------------------------------------------------------

  # Items with a non-zero balance, preloaded with catalogue/category. Used as
  # source for both the grouped view (stock_items) and the flat pipeline.
  # `warehouse_scope` nil sums every warehouse (stock_map/0); a location_uuid
  # scopes to that single warehouse (stock_map_for_location/1).
  #
  # Also mixes in `min_quantity` / `available` / `below_min?` (§5 — Deficits /
  # MinStockSettings) — ONE call each for the whole list (not per item, to
  # avoid N+1), and always global across every warehouse regardless of
  # `warehouse_scope`, per the wave-1 "minimum is per-item, not per-warehouse"
  # decision (see `Deficits.available_by_item/0`). Computed once here so both
  # `enrich_stock/2` (Flat) and `WarehouseBrowser.stock_sheet` (Grouped) share
  # the same numbers instead of recomputing separately.
  defp build_stock_items(warehouse_scope) do
    stock_map =
      if warehouse_scope do
        StockLedger.stock_map_for_location(warehouse_scope)
      else
        StockLedger.stock_map()
      end

    available_by_item = Deficits.available_by_item()
    min_stock_map = MinStockSettings.min_stock_map()

    # Items with a non-zero balance are the common case, but an item can
    # have a configured minimum and yet zero (or no) Stock row at all —
    # often the sharpest deficit of all (nothing on hand against a real
    # minimum) — so it must still surface a row (and the "Create supplier
    # order" action) even though it's absent from `stock_map`.
    uuids =
      stock_map
      |> Enum.filter(fn {_uuid, s} -> Decimal.gt?(s.quantity, Decimal.new(0)) end)
      |> Enum.map(&elem(&1, 0))
      |> Kernel.++(Map.keys(min_stock_map))
      |> Enum.uniq()

    Catalogue.list_items_by_uuids(uuids)
    |> Enum.map(fn item ->
      s = Map.get(stock_map, item.uuid, %{quantity: Decimal.new("0"), unit_value: nil})
      min_quantity = Map.get(min_stock_map, item.uuid, Decimal.new("0"))
      available = Map.get(available_by_item, item.uuid, Decimal.new("0"))
      below_min? = Map.has_key?(min_stock_map, item.uuid) and Decimal.lt?(available, min_quantity)

      %{
        item: item,
        quantity: s.quantity,
        unit_value: s.unit_value,
        min_quantity: min_quantity,
        available: available,
        below_min?: below_min?
      }
    end)
    |> Enum.sort_by(fn %{item: item} ->
      {String.downcase((item.catalogue && item.catalogue.name) || ""),
       String.downcase((item.category && item.category.name) || ""),
       String.downcase(item.name || "")}
    end)
  end

  # ---------------------------------------------------------------------------
  # Deficit action — create a draft supplier order from a deficit row
  # ---------------------------------------------------------------------------

  # Builds the single enriched line from `row` (already-computed Deficits
  # values, not a fresh recompute) and creates the draft. `name`/`sku`/`unit`/
  # `catalogue_uuid`/`base_price` all come from `row.item` (itself sourced via
  # `Catalogue.list_items_by_uuids/1` in `build_stock_items/1`) since — unlike
  # `SupplierOrders.generate_from_internal_order/2` — there's no pre-existing
  # internal-order line snapshot to copy text from here.
  defp create_supplier_order_from_row(socket, row) do
    item = row.item
    deficit_qty = Decimal.sub(row.min_quantity, row.available)

    attrs = %{
      location_uuid: StockLedger.default_location_uuid(),
      supplier_uuid: nil,
      created_by_uuid: socket.assigns.current_user_uuid,
      lines: [
        %{
          "item_uuid" => item.uuid,
          "name" => item.name,
          "sku" => item.sku,
          "unit" => item.unit,
          "catalogue_uuid" => item.catalogue_uuid,
          "required_quantity" => deficit_qty,
          "on_hand_quantity" => row.available,
          "shortfall_quantity" => deficit_qty,
          "ordered_quantity" => deficit_qty,
          "base_price" => StockLedger.to_decimal_or_nil(item.base_price)
        }
      ]
    }

    case SupplierOrders.create_supplier_order(attrs) do
      {:ok, order} ->
        socket
        |> put_flash(:info, dgettext("default", "Supplier order draft created"))
        |> push_navigate(to: Routes.path("/admin/warehouse/supplier-orders/#{order.uuid}"))

      {:error, _changeset} ->
        put_flash(socket, :error, dgettext("default", "Failed to create supplier order"))
    end
  end

  # ---------------------------------------------------------------------------
  # Render
  # ---------------------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <PhoenixKitWeb.Components.LayoutWrapper.app_layout
      socket={@socket}
      flash={@flash}
      phoenix_kit_current_scope={assigns[:phoenix_kit_current_scope]}
      page_title={dgettext("default", "Warehouse")}
      current_path={
        assigns[:url_path] || assigns[:current_path] ||
          PhoenixKit.Utils.Routes.path("/admin/warehouse")
      }
      current_locale={assigns[:current_locale]}
    >
      <div class="flex flex-col mx-auto max-w-none sm:px-4 py-2 sm:py-6 gap-2">
        <WarehouseHeader.warehouse_header active={:stock} />
        <SetupNotice.setup_notice status={@setup_status} />

        <%!-- Grouped / Flat toggle + warehouse scope --%>
        <div class="flex flex-wrap items-center gap-2 mb-1">
          <div class="join">
            <button
              type="button"
              class={[
                "btn btn-sm join-item",
                @stock_view == "grouped" && "btn-active"
              ]}
              phx-click="set_stock_view"
              phx-value-view="grouped"
            >
              {dgettext("default", "Grouped")}
            </button>
            <button
              type="button"
              class={[
                "btn btn-sm join-item",
                @stock_view == "flat" && "btn-active"
              ]}
              phx-click="set_stock_view"
              phx-value-view="flat"
            >
              {dgettext("default", "Flat")}
            </button>
          </div>

          <%= if warehouse_options?(@warehouses) do %>
            <%!-- Saves the person's preference at once, so recovery after a
                 reconnect goes to its own event, which saves only a choice
                 that differs from the "shown" one. --%>
            <form
              id="stock-warehouse-scope"
              phx-change="set_warehouse_scope"
              phx-auto-recover="recover_warehouse_scope"
              class="contents"
            >
              <input type="hidden" name="shown" value={@warehouse_scope || ""} />
              <select
                id={scope_select_id(@redraw)}
                name="location_uuid"
                class="select select-sm"
              >
                <option value="" selected={@warehouse_scope == nil}>
                  {dgettext("default", "All warehouses")}
                </option>
                <%= for warehouse <- @warehouses do %>
                  <option value={warehouse.uuid} selected={@warehouse_scope == warehouse.uuid}>
                    {warehouse.name}
                  </option>
                <% end %>
                <option :if={@unlisted_scope_name} value={@warehouse_scope} selected>
                  {@unlisted_scope_name}
                </option>
              </select>
            </form>
          <% end %>

          <%!-- Group picker: narrows the Grouped sheet to one category (URL-backed) --%>
          <WarehouseBrowser.stock_group_filter
            :if={@stock_view == "grouped" and @stock_items != []}
            stock_items={@stock_items}
            group={@group}
            locale={@locale}
          />
        </div>

        <%= if @stock_view == "flat" do %>
          <%!-- Flat view: full table parity --%>
          <.table_default
            id="stock-table"
            variant="zebra"
            size="sm"
            toggleable
            items={@stock_rows}
            card_class="card card-sm bg-base-200 shadow-sm"
            card_fields={
              fn entry ->
                meta_map = StockColumnConfig.column_metadata_map()

                Enum.map(@selected_columns, fn col ->
                  %{label: column_label(meta_map, col), value: render_card_value(col, entry)}
                end)
              end
            }
          >
            <:toolbar_title>
              <div class="flex flex-wrap items-center gap-2">
                <form id="stock-search" phx-change="search" class="contents">
                  <label class="input input-sm w-full sm:w-64">
                    <.icon name="hero-magnifying-glass" class="h-4 w-4 opacity-50" />
                    <input
                      type="search"
                      name="search"
                      value={@search}
                      placeholder={dgettext("default", "Search...")}
                      class="grow"
                      phx-debounce="300"
                    />
                  </label>
                </form>

                <%= for id <- @active_filters,
                        meta = Map.get(StockColumnConfig.column_metadata_map(), id),
                        meta do %>
                  <FilterChips.filter_chip
                    meta={meta}
                    value={Map.get(@filter_values, id)}
                    entries={@stock_rows}
                  />
                <% end %>
              </div>
            </:toolbar_title>

            <:toolbar_actions>
              <span class="text-sm text-base-content/70 whitespace-nowrap">
                {dgettext("default", "Sort by:")}
              </span>
              <form id="stock-sort" phx-change="set_sort" class="join">
                <select name="sort_by" class="select select-sm join-item">
                  <%= for meta <- sortable_visible(@selected_columns) do %>
                    <option value={meta.id} selected={@sort_by == meta.id}>{meta.label.()}</option>
                  <% end %>
                </select>
                <button
                  type="button"
                  phx-click="flip_sort_dir"
                  class="btn btn-sm btn-ghost join-item"
                  title={
                    if @sort_dir == :asc,
                      do: dgettext("default", "Ascending"),
                      else: dgettext("default", "Descending")
                  }
                >
                  <.icon
                    name={if @sort_dir == :asc, do: "hero-chevron-up", else: "hero-chevron-down"}
                    class="w-4 h-4"
                  />
                </button>
              </form>

              <button
                type="button"
                class="btn btn-outline btn-sm"
                phx-click="show_column_modal"
                title={dgettext("default", "Customize columns")}
              >
                <.icon name="hero-adjustments-horizontal" class="w-4 h-4" />
                <span class="hidden sm:inline">{dgettext("default", "Columns")}</span>
              </button>
            </:toolbar_actions>

            <:card_header :let={entry}>
              <span class="font-medium text-sm">{entry.display_name || "—"}</span>
              <span :if={entry.sku} class="text-xs text-base-content/60 font-mono">{entry.sku}</span>
            </:card_header>

            <.table_default_header>
              <.table_default_row hover={false}>
                <% meta_map = StockColumnConfig.column_metadata_map() %>
                <%= for col <- @selected_columns, meta = Map.get(meta_map, col), meta do %>
                  <.table_default_header_cell class={if meta.align == :right, do: "text-right"}>
                    <%= if meta.sortable? do %>
                      <.sort_header
                        by={meta.id}
                        label={meta.label.()}
                        sort_by={@sort_by}
                        sort_dir={@sort_dir}
                        align={meta.align}
                      />
                    <% else %>
                      {meta.label.()}
                    <% end %>
                  </.table_default_header_cell>
                <% end %>
                <.table_default_header_cell class="w-12"></.table_default_header_cell>
              </.table_default_row>
            </.table_default_header>

            <.table_default_body>
              <%= if @stock_rows == [] do %>
                <.table_default_row hover={false}>
                  <.table_default_cell
                    colspan={length(@selected_columns) + 1}
                    class="text-center py-10 text-base-content/50"
                  >
                    <.icon name="hero-cube" class="h-10 w-10 mx-auto mb-2 opacity-50" />
                    <div class="text-sm font-medium">{dgettext("default", "No items in stock.")}</div>
                  </.table_default_cell>
                </.table_default_row>
              <% end %>
              <%= for row <- @stock_rows do %>
                <.table_default_row class={["relative", row.below_min? && "bg-error/5"]}>
                  <% meta_map = StockColumnConfig.column_metadata_map() %>
                  <%= for col <- @selected_columns, meta = Map.get(meta_map, col), meta do %>
                    <.table_default_cell
                      class={[cell_class(col, meta), card_openable?(col) && "cursor-pointer"]}
                      {card_click_attrs(col, row)}
                    >
                      {render_cell(col, Map.put(row, :redraw, @min_redraw[row.item.uuid]))}
                    </.table_default_cell>
                  <% end %>
                  <.table_default_cell class="text-right">
                    <button
                      :if={row.below_min?}
                      type="button"
                      phx-click="create_supplier_order_from_deficit"
                      phx-value-item_uuid={row.item.uuid}
                      class="btn btn-xs btn-error btn-outline"
                      title={dgettext("default", "Create supplier order")}
                    >
                      <.icon name="hero-shopping-cart" class="w-3.5 h-3.5" />
                    </button>
                  </.table_default_cell>
                </.table_default_row>
              <% end %>
            </.table_default_body>
          </.table_default>

          <ColumnModal.column_modal
            show={@show_column_modal}
            column_config={StockColumnConfig}
            selected={@selected_columns}
            active_filters={@active_filters}
            temp_selected={@temp_selected_columns}
            temp_active_filters={@temp_active_filters}
          />
        <% else %>
          <%!-- Grouped view (default): catalogue → category tree --%>
          <WarehouseBrowser.stock_sheet
            stock_items={@stock_items}
            group={@group}
            expanded_groups={@expanded_stock_groups}
            locale={@locale}
          />
        <% end %>

        <%!--
          One card for the page, outside the view switch: both the flat table
          and the grouped sheet raise the same "show_product_card" event, so
          the modal must not live inside either branch.
        --%>
        <ProductCard.product_card
          id="warehouse-stock-product"
          show={@card_open}
          item_name={@card_name}
          images={@card_images}
          fields={@card_fields}
          files={@card_files}
          target={nil}
          on_close="card_close"
        />
      </div>
    </PhoenixKitWeb.Components.LayoutWrapper.app_layout>
    """
  end

  # ---------------------------------------------------------------------------
  # Per-column rendering
  # ---------------------------------------------------------------------------

  defp column_label(meta_map, col) do
    case Map.get(meta_map, col) do
      %{label: label_fn} -> label_fn.()
      _ -> col
    end
  end

  defp cell_class(_col, %{align: :right}), do: "text-right text-sm"
  defp cell_class(_col, _meta), do: "text-sm"

  defp render_cell("item", entry) do
    assigns = %{entry: entry}

    ~H"""
    <div class="font-medium">{@entry.display_name || "—"}</div>
    <div :if={@entry.sku} class="text-xs text-base-content/40 font-mono">{@entry.sku}</div>
    """
  end

  defp render_cell("sku", entry), do: entry.sku || "—"
  defp render_cell("catalogue", entry), do: emdash(entry.catalogue_name)
  defp render_cell("category", entry), do: emdash(entry.category_name)
  defp render_cell("unit", entry), do: emdash(entry.unit_label)

  defp render_cell("quantity", entry) do
    assigns = %{entry: entry}
    ~H"{@entry.quantity}"
  end

  defp render_cell("unit_value", entry) do
    assigns = %{entry: entry}
    ~H[<.currency_compact amount={@entry.unit_value} currency="EUR" />]
  end

  defp render_cell("total_value", entry) do
    assigns = %{entry: entry}
    ~H[<.currency_compact amount={@entry.total_value} currency="EUR" />]
  end

  # Inline-editable — persists immediately via set_min_quantity (no
  # draft/save step). Pattern matches the qty inputs in the document forms
  # (e.g. internal_order_form_live.ex): a <form> wrapping the input, with
  # item_uuid as a hidden field. Enter blurs the field (InvEnterBlur), so the
  # value goes once, through phx-change; phx-submit names the same event for
  # a page where the hook is not loaded.
  defp render_cell("min_quantity", entry) do
    assigns = %{entry: entry}

    ~H"""
    <%!-- Saves at once, so recovery after a reconnect goes to its own event,
         which writes only a value that differs from the "shown" one. --%>
    <form
      id={"stock-min-form-#{@entry.item.uuid}"}
      phx-change="set_min_quantity"
      phx-submit="set_min_quantity"
      phx-auto-recover="recover_min_quantity"
    >
      <input type="hidden" name="item_uuid" value={@entry.item.uuid} />
      <input type="hidden" name="shown" value={fmt_qty(@entry.min_quantity)} />
      <.decimal_input
        id={min_field_id(@entry.item.uuid, @entry.redraw)}
        name="min_quantity"
        value={fmt_qty(@entry.min_quantity)}
        class="input-sm text-right tabular-nums"
        wrapper_class="inline-block w-20"
        phx-debounce="blur"
        phx-hook="InvEnterBlur"
        data-pkw-refused={Refocus.refusal(@entry.redraw)}
      />
    </form>
    """
  end

  defp render_cell("available", entry) do
    assigns = %{entry: entry}

    ~H"""
    <span class={["tabular-nums", @entry.below_min? && "text-error font-semibold"]}>
      {@entry.available}
    </span>
    """
  end

  defp render_cell("deficit", entry) do
    assigns = %{entry: entry}

    ~H"""
    <span class={["badge badge-sm", if(@entry.below_min?, do: "badge-error", else: "badge-ghost")]}>
      {if @entry.below_min?, do: dgettext("default", "Yes"), else: dgettext("default", "No")}
    </span>
    """
  end

  defp render_cell(_col, _entry), do: "—"

  # Card values: plain text (no row-overlay link).
  defp render_card_value("item", entry), do: entry.display_name || "—"
  defp render_card_value("sku", entry), do: entry.sku || "—"
  defp render_card_value("catalogue", entry), do: emdash(entry.catalogue_name)
  defp render_card_value("category", entry), do: emdash(entry.category_name)
  defp render_card_value("unit", entry), do: emdash(entry.unit_label)
  defp render_card_value("quantity", entry), do: entry.quantity

  defp render_card_value("unit_value", entry) do
    assigns = %{entry: entry}
    ~H[<.currency_compact amount={@entry.unit_value} currency="EUR" />]
  end

  defp render_card_value("total_value", entry) do
    assigns = %{entry: entry}
    ~H[<.currency_compact amount={@entry.total_value} currency="EUR" />]
  end

  # Card view is read-only — no inline edit affordance for min_quantity there.
  defp render_card_value("min_quantity", entry), do: fmt_qty(entry.min_quantity)
  defp render_card_value("available", entry), do: fmt_qty(entry.available)

  defp render_card_value("deficit", entry),
    do: if(entry.below_min?, do: dgettext("default", "Yes"), else: dgettext("default", "No"))

  defp render_card_value(_col, _entry), do: "—"

  defp emdash(nil), do: "—"
  defp emdash(""), do: "—"
  defp emdash(v), do: v

  # The click lands on the CELLS, not on the row, and skips the two cells that
  # own an interactive control of their own: "Min. quantity" holds an inline
  # input (clicking it to type must not also pop a modal over the field) and the
  # trailing action cell holds the deficit button. A row-level phx-click would
  # fire for those too — the click bubbles, and LiveView would deliver both
  # events.
  defp card_openable?("min_quantity"), do: false
  defp card_openable?(_col), do: true

  defp card_click_attrs(col, row) do
    if card_openable?(col) and row.item != nil and row.item.uuid != nil do
      %{"phx-click" => "show_product_card", "phx-value-uuid" => row.item.uuid}
    else
      %{}
    end
  end

  defp assign_closed_product_card(socket) do
    assign(socket,
      card_open: false,
      card_name: nil,
      card_images: [],
      card_fields: [],
      card_files: []
    )
  end

  defp fmt_qty(nil), do: "0"
  defp fmt_qty(%Decimal{} = d), do: StockLedger.format_quantity(d)
  defp fmt_qty(v), do: to_string(v)
end
