defmodule PhoenixKitWarehouse.Web.SupplierOrderFormLive do
  @moduledoc """
  LiveView for creating and editing supplier orders.

  Handles:
  - `:new`      — creates an empty draft (no supplier, no lines) and
                  push_navigate to :edit. Immediate-draft pattern.
  - `:edit`     — loads an existing order; :general tab.
  - `:lines`    — ordered lines editor (ordered_quantity editable on draft).
  - `:files`    — MediaBrowser; storage folder resolved asynchronously.
  - `:comments` — supplier order comments thread.

  Uses the admin header-breadcrumb pattern: `use PhoenixKitWeb, :live_view` +
  a `self_wrapped_layout` on_mount wrapping render/1 in
  `<LayoutWrapper.app_layout>` (title in the global admin header). No streams.
  All navigation paths wrapped in `PhoenixKit.Utils.Routes.path/1`.
  """

  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitWarehouse.Gettext
  use PhoenixKitComments.Embed
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKitWeb.Components.MediaBrowser

  on_mount({__MODULE__, :self_wrapped_layout})

  def on_mount(:self_wrapped_layout, _params, _session, socket) do
    {:cont, put_in(socket.private[:live_layout], {PhoenixKitWeb.Layouts, :app})}
  end

  alias PhoenixKitWarehouse.Comments
  alias PhoenixKitWarehouse.DocRefs
  alias PhoenixKitWarehouse.GoodsReceipts
  alias PhoenixKitWarehouse.StockLedger
  alias PhoenixKitWarehouse.StorageFolders
  alias PhoenixKitWarehouse.SupplierOrders

  alias PhoenixKitWarehouse.Web.Components.{
    CommentsPanel,
    RelatedDocuments,
    TrashAction,
    WarehouseBrowser
  }

  alias PhoenixKitWarehouse.Web.Components.LineExplanations

  alias PhoenixKitWarehouse.Web.FilesFolderError
  alias PhoenixKitWarehouse.Web.LineKeys
  alias PhoenixKitWarehouse.Web.TrashActions
  alias PhoenixKitWarehouse.Web.TrashMessages
  alias PhoenixKitWarehouse.Web.TypedNumber

  alias PhoenixKit.Utils.Routes
  alias PhoenixKitCatalogue.Catalogue

  # Events that change the document, its links or what is made from it. A
  # document in the trash answers none of them; the buttons are hidden, this
  # is for a stale event.
  @trash_blocked ~w(set_supplier set_ordered_qty add_reserve save_draft post register_receipt
                    save_correction open_source_picker open_link_picker source_picker_confirm
                    remove_source_ref)

  # Events that write the draft on the version the form keeps (`expected_version`).
  @versioned ~w(set_supplier add_reserve save_draft post source_picker_confirm remove_source_ref)

  # ---------------------------------------------------------------------------
  # Lifecycle
  # ---------------------------------------------------------------------------

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns[:phoenix_kit_current_scope]
    current_user = scope && Scope.user(scope)
    admin? = !!(scope && Scope.can_access_admin_area?(scope))

    comments_available? = Comments.available?()

    socket =
      socket
      |> assign(:current_user, current_user)
      |> assign(:admin?, admin?)
      |> assign(:order, nil)
      |> assign(:lines, [])
      |> assign(:qty_redraw, %{})
      |> assign(:saved_qty, %{})
      |> assign(:qty_notes, %{})
      |> assign(:note, "")
      |> assign(:draft_version, nil)
      |> assign(:active_tab, :general)
      |> assign(:files_scope_folder_uuid, nil)
      |> assign(:files_folder_loading, false)
      |> assign(:comments_available?, comments_available?)
      |> assign(:comment_count, 0)
      |> assign(:comments_subscribed?, false)
      |> assign(:supplier_name, nil)
      |> assign(:location_name, nil)
      |> assign(:internal_order_ref, nil)
      |> assign(:sub_order_ref, nil)
      |> assign(:received_summary, %{})
      |> assign(:source_refs, [])
      |> assign(:child_goods_receipt_refs, [])
      |> assign(:suppliers, [])
      |> assign(:deleted_by_name, nil)
      |> assign(:trash_candidate, nil)
      |> assign(:show_source_picker, false)
      |> assign(:picker_purpose, :import)
      |> assign(:source_picker_candidates, [])
      |> assign(:source_picker_selected, [])
      |> assign(:source_picker_query, "")
      |> assign(:page_title, dgettext("default", "Supplier Order"))
      |> MediaBrowser.setup_uploads()

    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    action = socket.assigns.live_action

    case action do
      :new ->
        handle_params_new(socket)

      :edit ->
        uuid = params["uuid"]
        socket = load_order_into_socket(socket, uuid)

        {:noreply,
         socket |> assign(:active_tab, :general) |> maybe_subscribe_and_refresh_comments()}

      :lines ->
        uuid = params["uuid"]
        socket = load_order_into_socket(socket, uuid)

        {:noreply,
         socket |> assign(:active_tab, :lines) |> maybe_subscribe_and_refresh_comments()}

      :files ->
        uuid = params["uuid"]
        socket = load_order_into_socket(socket, uuid)

        {:noreply,
         socket
         |> assign(:active_tab, :files)
         |> maybe_start_files_folder_resolution()
         |> maybe_subscribe_and_refresh_comments()}

      :comments ->
        uuid = params["uuid"]
        socket = load_order_into_socket(socket, uuid)

        {:noreply,
         socket
         |> assign(:active_tab, :comments)
         |> maybe_subscribe_and_refresh_comments()}

      _ ->
        {:noreply, socket}
    end
  end

  defp handle_params_new(socket) do
    scope = socket.assigns[:phoenix_kit_current_scope]
    current_user = scope && Scope.user(scope)
    user_uuid = current_user && current_user.uuid

    attrs = %{
      lines: [],
      created_by_uuid: user_uuid
    }

    case SupplierOrders.create_supplier_order(attrs) do
      {:ok, order} ->
        {:noreply,
         push_navigate(socket,
           to: Routes.path("/admin/warehouse/supplier-orders/#{order.uuid}")
         )}

      {:error, _changeset} ->
        {:noreply,
         socket
         |> put_flash(:error, dgettext("default", "Failed to create draft supplier order"))
         |> push_navigate(to: Routes.path("/admin/warehouse/supplier-orders"))}
    end
  end

  defp load_order_into_socket(socket, uuid) do
    order = SupplierOrders.get_supplier_order!(uuid)
    same_order? = match?(%{uuid: ^uuid}, socket.assigns[:order])

    suppliers =
      if same_order?, do: socket.assigns.suppliers, else: SupplierOrders.list_suppliers()

    supplier_name = resolve_supplier_name(order.supplier_uuid)
    location_name = resolve_location_name(order.location_uuid)
    internal_order_ref = DocRefs.internal_order_ref(order.internal_order_uuid)

    sub_order_ref =
      if internal_order_ref do
        # Resolve sub-order via the internal order's sub_order_uuid
        internal_order =
          PhoenixKitWarehouse.InternalOrders.get_internal_order!(order.internal_order_uuid)

        DocRefs.sub_order_ref(sub_order_uuid_of(internal_order))
      end

    received_summary = SupplierOrders.received_summary(order)
    source_refs = DocRefs.refs_for(order.source_refs || [])
    child_goods_receipt_refs = DocRefs.goods_receipt_refs_for_supplier_order(order.uuid)

    socket =
      socket
      |> assign(:order, order)
      |> assign(:suppliers, suppliers)
      |> assign(:supplier_name, supplier_name)
      |> assign(:location_name, location_name)
      |> assign(:internal_order_ref, internal_order_ref)
      |> assign(:sub_order_ref, sub_order_ref)
      |> assign(:received_summary, received_summary)
      |> assign(:source_refs, source_refs)
      |> assign(:child_goods_receipt_refs, child_goods_receipt_refs)
      |> assign(:deleted_by_name, TrashActions.deleted_by_name(order))
      |> assign(
        :page_title,
        dgettext("default", "Supplier Order #%{number}", number: order.number)
      )

    if same_order?, do: socket, else: assign_edit_buffer(socket, order)
  end

  # Reads the document again, buffer included: what the person had typed is
  # not what the stored (possibly trashed) document holds.
  defp reload_order(socket) do
    socket
    |> assign(:order, nil)
    |> load_order_into_socket(socket.assigns.order.uuid)
  end

  # The write found the document in the trash (someone replaced it meanwhile):
  # say so and draw the stored document, not the unsaved buffer.
  defp trashed_meanwhile(socket), do: TrashActions.trashed_meanwhile(socket, &reload_order/1)

  # The version goes with the buffer: it is the draft the buffer was read
  # from, never the `@order` a tab switch reads again (that one would let the
  # old buffer overwrite what was written meanwhile).
  defp assign_edit_buffer(socket, order) do
    socket
    |> assign(:lines, order.lines)
    |> LineKeys.assign_saved(order, "ordered_quantity")
    |> assign(:note, order.note || "")
    |> assign(:draft_version, SupplierOrders.draft_version(order))
  end

  # After a write of the form: the document as written is what the buffer
  # stands on now.
  defp assign_written(socket, order) do
    socket
    |> assign(:order, order)
    |> assign(:draft_version, SupplierOrders.draft_version(order))
  end

  # The writes go out with a version or not at all (see the `@versioned` clause).
  defp version!(%{assigns: %{draft_version: version}}) when is_binary(version), do: version

  defp version_opts(socket), do: [expected_version: version!(socket)]

  # The draft changed after the form read it (generation appended to it): the
  # write was refused; draw the stored draft, buffer included.
  defp changed_elsewhere(socket) do
    socket
    |> assign(:show_source_picker, false)
    |> put_flash(
      :error,
      dgettext(
        "default",
        "The draft was changed elsewhere — the current version is shown, repeat the action"
      )
    )
    |> reload_order()
  end

  defp maybe_subscribe_and_refresh_comments(socket) do
    order = socket.assigns.order

    if connected?(socket) and order do
      socket =
        if socket.assigns.comments_subscribed? do
          socket
        else
          Comments.subscribe(:supplier_order, [order.uuid])
          assign(socket, :comments_subscribed?, true)
        end

      count = Comments.count(:supplier_order, order.uuid)
      assign(socket, :comment_count, count)
    else
      socket
    end
  end

  defp resolve_supplier_name(nil), do: nil

  # Cross-source: a supplier row linked to a CRM company resolves to the
  # party's current name, not the local row's stored snapshot. Falls back to
  # the local name when the link is unset, the party is gone, or CRM isn't
  # installed — see `Suppliers.resolve/1`.
  defp resolve_supplier_name(supplier_uuid) do
    case Catalogue.resolve_supplier(supplier_uuid) do
      {:ok, %{name: name}} -> name
      :error -> nil
    end
  end

  defp resolve_location_name(nil), do: nil

  defp resolve_location_name(location_uuid) do
    case PhoenixKitLocations.Locations.get_location(location_uuid) do
      nil -> nil
      location -> location.name
    end
  end

  # ---------------------------------------------------------------------------
  # File folder resolution
  # ---------------------------------------------------------------------------

  # The Files tab skipped the folder lookup while the document was in the
  # trash; a restore makes up for it, so the tab does not stay empty.
  defp resume_files_tab(socket),
    do: TrashActions.resume_files_tab(socket, &maybe_start_files_folder_resolution/1)

  defp maybe_start_files_folder_resolution(socket) do
    cond do
      not is_nil(socket.assigns.files_scope_folder_uuid) ->
        socket

      socket.assigns.order.deleted_at != nil ->
        socket

      not connected?(socket) ->
        assign(socket, :files_folder_loading, true)

      true ->
        order = socket.assigns.order
        user_uuid = socket.assigns.current_user && socket.assigns.current_user.uuid

        FilesFolderError.resolve_async(order, fn ->
          StorageFolders.ensure_for_supplier_order(order, user_uuid)
        end)

        assign(socket, :files_folder_loading, true)
    end
  end

  # ---------------------------------------------------------------------------
  # Supplier selection
  # ---------------------------------------------------------------------------

  # MediaBrowser allows the `:media_files` upload on this parent LiveView
  # (see setup_uploads/1), so its `phx-change="validate"` channel fires here.
  # Absorb it to avoid a FunctionClauseError crash on file upload.
  @impl true
  def handle_event("validate", _params, socket), do: {:noreply, socket}

  # A document in the trash answers none of the events that change it.
  def handle_event(
        event,
        _params,
        %{assigns: %{order: %{deleted_at: %DateTime{}}}} = socket
      )
      when event in @trash_blocked,
      do:
        {:noreply,
         TrashActions.refuse_trashed(socket, :order, &reload_order/1, &resume_files_tab/1)}

  # Something typed was not taken: the person is told before anything is posted.
  def handle_event("post", params, %{assigns: %{unaccepted: unaccepted}} = socket)
      when map_size(unaccepted) > 0,
      do: TypedNumber.hold_posting(socket, &handle_event("post", params, &1))

  # A form without a version never read its buffer from the draft: it does not
  # write unchecked, it reads the draft again, as on a stale write.
  def handle_event(event, _params, %{assigns: %{order: %{uuid: _}, draft_version: nil}} = socket)
      when event in @versioned,
      do: {:noreply, changed_elsewhere(socket)}

  # "Move to trash" of the form's own document (TrashActions); the uuid is the
  # form's, not the browser's. After the move the form is drawn as trashed.
  def handle_event("request_trash", _params, %{assigns: %{order: nil}} = socket) do
    {:noreply, put_flash(socket, :error, TrashMessages.restore_error(:not_found))}
  end

  def handle_event("request_trash", _params, socket) do
    {:noreply,
     TrashActions.request_trash(
       socket,
       :supplier_order,
       socket.assigns.order.uuid,
       &reload_order/1
     )}
  end

  def handle_event("confirm_trash", _params, socket),
    do: {:noreply, TrashActions.confirm_trash(socket, :supplier_order, &reload_order/1)}

  def handle_event("cancel_trash", _params, socket),
    do: {:noreply, TrashActions.cancel_trash(socket)}

  def handle_event("restore", _params, %{assigns: %{order: nil}} = socket) do
    {:noreply, put_flash(socket, :error, TrashMessages.restore_error(:not_found))}
  end

  def handle_event("restore", _params, socket) do
    order = socket.assigns.order
    user_uuid = socket.assigns.current_user && socket.assigns.current_user.uuid
    swap? = PhoenixKitWarehouse.one_draft_per_source?()

    case SupplierOrders.restore_supplier_order(order, user_uuid, swap: swap?) do
      {:ok, %{order: restored, superseded: superseded}} ->
        {:noreply,
         socket
         |> put_flash(:info, TrashMessages.restored(restored, superseded))
         |> reload_order()
         |> resume_files_tab()}

      {:error, reason} ->
        {:noreply,
         socket
         |> put_flash(:error, TrashMessages.restore_error(reason))
         |> reload_order()
         |> resume_files_tab()}
    end
  end

  def handle_event("set_supplier", %{"supplier_uuid" => supplier_uuid}, socket) do
    order = socket.assigns.order

    case order do
      %PhoenixKitWarehouse.SupplierOrder{status: "draft"} ->
        supplier_uuid_val = if supplier_uuid == "", do: nil, else: supplier_uuid

        attrs = %{
          note: socket.assigns.note,
          lines: socket.assigns.lines,
          supplier_uuid: supplier_uuid_val
        }

        case SupplierOrders.update_draft(order, attrs, version_opts(socket)) do
          {:ok, updated_order} ->
            supplier_name = resolve_supplier_name(supplier_uuid_val)

            {:noreply,
             socket
             |> assign_written(updated_order)
             |> LineKeys.assign_saved(updated_order, "ordered_quantity")
             |> assign(:supplier_name, supplier_name)}

          {:error, :deleted} ->
            {:noreply, trashed_meanwhile(socket)}

          {:error, :stale} ->
            {:noreply, changed_elsewhere(socket)}

          {:error, _changeset} ->
            {:noreply, put_flash(socket, :error, dgettext("default", "Failed to set supplier"))}
        end

      _ ->
        {:noreply,
         put_flash(socket, :error, dgettext("default", "Cannot modify: document is not a draft"))}
    end
  end

  # ---------------------------------------------------------------------------
  # Line quantity editing
  # ---------------------------------------------------------------------------

  @impl true
  def handle_event("set_ordered_qty", params, socket) do
    {:noreply, LineKeys.set_quantity(socket, params, "ordered_quantity", "so-qty")}
  end

  def handle_event("recover_ordered_qty", params, socket) do
    LineKeys.recover(socket, socket.assigns.order, params, "ordered_quantity", fn ->
      handle_event("set_ordered_qty", params, socket)
    end)
  end

  # ---------------------------------------------------------------------------
  # Add 10% reserve (draft only)
  # ---------------------------------------------------------------------------

  @impl true
  def handle_event("add_reserve", _params, %{assigns: %{order: %{status: "draft"}}} = socket) do
    lines =
      Enum.map(socket.assigns.lines, fn line ->
        shortfall = StockLedger.to_decimal(line["shortfall_quantity"] || "0")
        reserve_add = Decimal.round(Decimal.mult(shortfall, Decimal.new("0.10")), 0, :ceiling)
        new_ordered = Decimal.add(shortfall, reserve_add)
        # Never below shortfall
        new_ordered = Decimal.max(shortfall, new_ordered)
        Map.put(line, "ordered_quantity", new_ordered)
      end)

    attrs = %{note: socket.assigns.note, lines: lines}
    order = socket.assigns.order

    case SupplierOrders.update_draft(order, attrs, version_opts(socket)) do
      {:ok, updated_order} ->
        {:noreply,
         socket
         |> assign_written(updated_order)
         |> LineKeys.assign_saved(updated_order, "ordered_quantity")
         |> assign(:lines, lines)
         |> TypedNumber.release_all()
         |> put_flash(:info, dgettext("default", "10% reserve applied"))}

      {:error, :deleted} ->
        {:noreply, trashed_meanwhile(socket)}

      {:error, :stale} ->
        {:noreply, changed_elsewhere(socket)}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, dgettext("default", "Failed to apply reserve"))}
    end
  end

  def handle_event("add_reserve", _params, socket) do
    {:noreply,
     put_flash(socket, :error, dgettext("default", "Cannot modify: document is not a draft"))}
  end

  # ---------------------------------------------------------------------------
  # Note editing
  # ---------------------------------------------------------------------------

  @impl true
  def handle_event("set_note", %{"note" => note}, socket) do
    {:noreply, assign(socket, :note, note)}
  end

  # ---------------------------------------------------------------------------
  # Save draft
  # ---------------------------------------------------------------------------

  @impl true
  def handle_event("save_draft", _params, socket) do
    attrs = %{
      note: socket.assigns.note,
      lines: socket.assigns.lines
    }

    case socket.assigns.order do
      %PhoenixKitWarehouse.SupplierOrder{status: "draft"} = order ->
        case SupplierOrders.update_draft(order, attrs, version_opts(socket)) do
          {:ok, updated_order} ->
            {:noreply,
             socket
             |> assign_written(updated_order)
             |> LineKeys.assign_saved(updated_order, "ordered_quantity")
             |> put_flash(:info, dgettext("default", "Draft saved"))}

          {:error, :deleted} ->
            {:noreply, trashed_meanwhile(socket)}

          {:error, :stale} ->
            {:noreply, changed_elsewhere(socket)}

          {:error, _changeset} ->
            {:noreply, put_flash(socket, :error, dgettext("default", "Failed to save draft"))}
        end

      _ ->
        {:noreply,
         put_flash(socket, :error, dgettext("default", "Cannot save: document is not a draft"))}
    end
  end

  # ---------------------------------------------------------------------------
  # Post (conduct)
  # ---------------------------------------------------------------------------

  @impl true
  def handle_event("post", _params, socket) do
    current_user = socket.assigns.current_user
    user_uuid = current_user && current_user.uuid

    save_attrs = %{
      note: socket.assigns.note,
      lines: socket.assigns.lines
    }

    order = socket.assigns.order

    case ensure_saved(order, save_attrs, version!(socket)) do
      # Posted is the version the save wrote: whatever got appended between
      # the two transactions is not posted unseen.
      {:ok, saved_order, version} ->
        socket =
          socket
          |> assign_written(saved_order)
          |> LineKeys.assign_saved(saved_order, "ordered_quantity")

        case SupplierOrders.post_supplier_order(saved_order, user_uuid, expected_version: version) do
          {:ok, _posted_order} ->
            {:noreply,
             socket
             |> put_flash(:info, dgettext("default", "Supplier order posted"))
             |> push_navigate(to: Routes.path("/admin/warehouse/supplier-orders"))}

          {:error, reason} ->
            post_failed(socket, reason)
        end

      {:error, reason} ->
        post_failed(socket, reason)
    end
  end

  # ---------------------------------------------------------------------------
  # Register receipt (creates a goods receipt from this posted supplier order)
  # ---------------------------------------------------------------------------

  @impl true
  def handle_event(
        "register_receipt",
        _params,
        %{assigns: %{order: %{status: "posted"}}} = socket
      ) do
    current_user = socket.assigns.current_user
    user_uuid = current_user && current_user.uuid
    order = socket.assigns.order

    case GoodsReceipts.create_from_supplier_order(order, user_uuid) do
      {:ok, receipt} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           dgettext("default", "Goods receipt #GR-%{number} created", number: receipt.number)
         )
         |> push_navigate(to: Routes.path("/admin/warehouse/goods-receipts/#{receipt.uuid}"))}

      {:error, _reason} ->
        {:noreply,
         put_flash(socket, :error, dgettext("default", "Failed to create goods receipt"))}
    end
  end

  def handle_event("register_receipt", _params, socket) do
    {:noreply, put_flash(socket, :error, dgettext("default", "Order is not posted"))}
  end

  # ---------------------------------------------------------------------------
  # Save correction (note-only admin)
  # ---------------------------------------------------------------------------

  @impl true
  def handle_event("save_correction", _params, %{assigns: %{admin?: false}} = socket) do
    {:noreply, put_flash(socket, :error, dgettext("default", "Not authorized"))}
  end

  def handle_event("save_correction", _params, socket) do
    order = socket.assigns.order
    attrs = %{note: socket.assigns.note}

    case SupplierOrders.correct_supplier_order(order, attrs) do
      {:ok, corrected_order} ->
        {:noreply,
         socket
         |> assign_written(corrected_order)
         |> put_flash(:info, dgettext("default", "Correction saved"))}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, dgettext("default", "Failed to save correction"))}
    end
  end

  # ---------------------------------------------------------------------------
  # Source picker — open/close/search/toggle/confirm
  # ---------------------------------------------------------------------------

  @impl true
  def handle_event("open_source_picker", _params, socket) do
    order = socket.assigns.order

    case order do
      %PhoenixKitWarehouse.SupplierOrder{status: "draft", supplier_uuid: nil} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           dgettext("default", "Please set a supplier before importing lines")
         )}

      %PhoenixKitWarehouse.SupplierOrder{status: "draft"} ->
        {:noreply,
         socket
         |> assign(:picker_purpose, :import)
         |> assign(:show_source_picker, true)
         |> assign(:source_picker_candidates, build_io_candidates())
         |> assign(:source_picker_selected, [])
         |> assign(:source_picker_query, "")}

      _ ->
        {:noreply,
         put_flash(socket, :error, dgettext("default", "Cannot modify: document is not a draft"))}
    end
  end

  @doc false
  # Opens the picker in "manual link" mode — attaches a traceability
  # reference without touching lines. Unlike "open_source_picker" (line
  # import), this works regardless of supplier/draft status.
  @impl true
  def handle_event("open_link_picker", _params, socket) do
    socket =
      socket
      |> assign(:picker_purpose, :link)
      |> assign(:show_source_picker, true)
      |> assign(:source_picker_candidates, build_io_candidates())
      |> assign(:source_picker_selected, [])
      |> assign(:source_picker_query, "")

    {:noreply, socket}
  end

  @impl true
  def handle_event("close_source_picker", _params, socket) do
    {:noreply, assign(socket, :show_source_picker, false)}
  end

  @impl true
  def handle_event("source_picker_search", %{"query" => query}, socket) do
    {:noreply,
     socket
     |> assign(:source_picker_candidates, build_io_candidates(query))
     |> assign(:source_picker_query, query)}
  end

  @impl true
  def handle_event("source_picker_toggle", %{"uuid" => uuid}, socket) do
    selected = socket.assigns.source_picker_selected

    updated =
      if uuid in selected do
        List.delete(selected, uuid)
      else
        selected ++ [uuid]
      end

    {:noreply, assign(socket, :source_picker_selected, updated)}
  end

  @impl true
  def handle_event("source_picker_select_all", _params, socket) do
    candidates = socket.assigns.source_picker_candidates
    selected = socket.assigns.source_picker_selected

    all_selected? = candidates != [] && Enum.all?(candidates, &(&1.uuid in selected))

    updated =
      if all_selected? do
        []
      else
        Enum.uniq(selected ++ Enum.map(candidates, & &1.uuid))
      end

    {:noreply, assign(socket, :source_picker_selected, updated)}
  end

  @impl true
  def handle_event(
        "source_picker_confirm",
        _params,
        %{assigns: %{picker_purpose: :link}} = socket
      ) do
    order = socket.assigns.order
    selected_uuids = socket.assigns.source_picker_selected

    # Each link is written on the version the previous one left.
    result =
      Enum.reduce_while(
        selected_uuids,
        {:ok, order, version!(socket)},
        fn uuid, {:ok, current_order, version} ->
          case SupplierOrders.add_source_ref(current_order, "internal_order", uuid,
                 expected_version: version
               ) do
            {:ok, updated} -> {:cont, {:ok, updated, SupplierOrders.draft_version(updated)}}
            error -> {:halt, error}
          end
        end
      )

    case result do
      {:ok, updated_order, _version} ->
        socket =
          socket
          |> assign_written(updated_order)
          |> assign(:source_refs, DocRefs.refs_for(updated_order.source_refs || []))
          |> assign(:show_source_picker, false)
          |> assign(:source_picker_selected, [])
          |> put_flash(:info, dgettext("default", "Link added"))

        {:noreply, socket}

      {:error, :deleted} ->
        {:noreply, socket |> assign(:show_source_picker, false) |> trashed_meanwhile()}

      {:error, :stale} ->
        {:noreply, changed_elsewhere(socket)}

      {:error, _reason} ->
        {:noreply,
         socket
         |> assign(:show_source_picker, false)
         |> put_flash(:error, dgettext("default", "Failed to add link"))}
    end
  end

  def handle_event("source_picker_confirm", _params, socket) do
    order = socket.assigns.order
    selected_uuids = socket.assigns.source_picker_selected
    current_user = socket.assigns.current_user
    user_uuid = current_user && current_user.uuid

    case order do
      %PhoenixKitWarehouse.SupplierOrder{supplier_uuid: nil} ->
        {:noreply,
         socket
         |> assign(:show_source_picker, false)
         |> put_flash(
           :error,
           dgettext("default", "Please set a supplier before importing lines")
         )}

      %PhoenixKitWarehouse.SupplierOrder{status: "draft"} ->
        case SupplierOrders.import_from_internal_orders(
               order,
               selected_uuids,
               user_uuid,
               version_opts(socket)
             ) do
          {:ok, updated_order} ->
            source_refs = DocRefs.refs_for(updated_order.source_refs || [])

            {:noreply,
             socket
             |> assign_written(updated_order)
             |> assign(:lines, updated_order.lines)
             |> LineKeys.assign_saved(updated_order, "ordered_quantity")
             |> assign(:source_refs, source_refs)
             |> assign(:show_source_picker, false)
             |> assign(:source_picker_selected, [])
             |> put_flash(:info, dgettext("default", "Lines imported from internal order(s)"))}

          {:error, :no_supplier} ->
            {:noreply,
             socket
             |> assign(:show_source_picker, false)
             |> put_flash(
               :error,
               dgettext("default", "Please set a supplier before importing lines")
             )}

          {:error, :deleted} ->
            {:noreply, socket |> assign(:show_source_picker, false) |> trashed_meanwhile()}

          {:error, :stale} ->
            {:noreply, changed_elsewhere(socket)}

          {:error, _reason} ->
            {:noreply,
             socket
             |> assign(:show_source_picker, false)
             |> put_flash(:error, dgettext("default", "Failed to import lines"))}
        end

      _ ->
        {:noreply,
         socket
         |> assign(:show_source_picker, false)
         |> put_flash(:error, dgettext("default", "Cannot modify: document is not a draft"))}
    end
  end

  @impl true
  def handle_event("remove_source_ref", %{"type" => type, "uuid" => uuid}, socket) do
    order = socket.assigns.order

    case SupplierOrders.remove_source_ref(order, type, uuid, version_opts(socket)) do
      {:ok, updated_order} ->
        socket =
          socket
          |> assign_written(updated_order)
          |> assign(:source_refs, DocRefs.refs_for(updated_order.source_refs || []))

        {:noreply, socket}

      {:error, :deleted} ->
        {:noreply, trashed_meanwhile(socket)}

      {:error, :stale} ->
        {:noreply, changed_elsewhere(socket)}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, dgettext("default", "Failed to remove link"))}
    end
  end

  # ---------------------------------------------------------------------------
  # handle_info
  # ---------------------------------------------------------------------------

  @impl true
  def handle_info({:files_folder_result, {:ok, folder}}, socket) do
    {:noreply,
     socket
     |> assign(:files_scope_folder_uuid, folder.uuid)
     |> assign(:files_folder_loading, false)}
  end

  def handle_info({:files_folder_result, {:error, reason}}, socket) do
    {:noreply, FilesFolderError.put(socket, socket.assigns.order, reason)}
  end

  def handle_info({:comments_updated, _payload}, socket) do
    count =
      case socket.assigns.order do
        %{uuid: uuid} when not is_nil(uuid) ->
          Comments.count(:supplier_order, uuid)

        _ ->
          0
      end

    {:noreply, assign(socket, :comment_count, count)}
  end

  def handle_info({PhoenixKitWeb.Components.MediaBrowser, _action, _payload} = msg, socket) do
    MediaBrowser.handle_parent_info(msg, socket)
  end

  def handle_info(_msg, socket), do: {:noreply, socket}

  # ---------------------------------------------------------------------------
  # Render
  # ---------------------------------------------------------------------------

  @impl true
  def render(assigns) do
    assigns =
      assigns
      |> assign(:posted?, assigns.order && assigns.order.status == "posted")
      |> assign(:deleted?, !!(assigns.order && assigns.order.deleted_at))
      |> assign(:order_uuid, assigns.order && assigns.order.uuid)

    # Posted and trashed documents are shown, not edited.
    assigns = assign(assigns, :read_only?, assigns.posted? || assigns.deleted?)

    assigns = assign_new(assigns, :internal_order_ref, fn -> nil end)
    assigns = assign_new(assigns, :sub_order_ref, fn -> nil end)
    assigns = assign_new(assigns, :received_summary, fn -> %{} end)
    assigns = assign_new(assigns, :source_refs, fn -> [] end)
    assigns = assign_new(assigns, :child_goods_receipt_refs, fn -> [] end)

    ~H"""
    <PhoenixKitWeb.Components.LayoutWrapper.app_layout
      socket={@socket}
      flash={@flash}
      phoenix_kit_current_scope={assigns[:phoenix_kit_current_scope]}
      page_title={@page_title}
      current_path={
        assigns[:url_path] || assigns[:current_path] ||
          Routes.path("/admin/warehouse/supplier-orders")
      }
      current_locale={assigns[:current_locale]}
    >
    <div class="flex flex-col mx-auto max-w-none sm:px-4 py-2 sm:py-6 gap-4">
      <div class="flex flex-wrap items-center justify-end gap-2">
        <TrashAction.trash_button
          :if={@order && !@deleted?}
          id_prefix="so"
          reason={TrashActions.blocked_reason(@order)}
        />
        <%!-- Draft: Save draft + Post --%>
        <%= if !@read_only? and @active_tab in [:general, :lines] do %>
          <button type="button" phx-click="save_draft" class="btn btn-ghost btn-sm">
            {dgettext("default", "Save draft")}
          </button>
          <button type="button" phx-click="post" class="btn btn-primary btn-sm">
            <.icon name="hero-check" class="w-4 h-4" /> {dgettext("default", "Post")}
          </button>
        <% end %>
        <%!-- Posted + admin: correction --%>
        <%= if @posted? and not @deleted? and @admin? and @active_tab == :general do %>
          <button type="button" phx-click="save_correction" class="btn btn-ghost btn-sm">
            {dgettext("default", "Save correction")}
          </button>
        <% end %>
        <%!-- Posted: register receipt --%>
        <%= if @posted? and not @deleted? do %>
          <button type="button" phx-click="register_receipt" class="btn btn-secondary btn-sm">
            <.icon name="hero-inbox-arrow-down" class="w-4 h-4" /> {dgettext(
              "default",
              "Register receipt"
            )}
          </button>
        <% end %>
        <%!-- Posted badge --%>
        <%= if @posted? do %>
          <span class="badge badge-success badge-lg">{dgettext("default", "Posted")}</span>
        <% end %>
      </div>

      <%!-- Tab navigation --%>
      <div class="tabs tabs-border">
        <.link
          patch={Routes.path("/admin/warehouse/supplier-orders/#{@order_uuid}")}
          class={["tab", @active_tab == :general && "tab-active"]}
        >
          {dgettext("default", "General")}
        </.link>
        <.link
          :if={@order_uuid}
          patch={Routes.path("/admin/warehouse/supplier-orders/#{@order_uuid}/lines")}
          class={["tab", @active_tab == :lines && "tab-active"]}
        >
          {dgettext("default", "Lines")}
        </.link>
        <.link
          :if={@order_uuid && !@deleted?}
          patch={Routes.path("/admin/warehouse/supplier-orders/#{@order_uuid}/files")}
          class={["tab", @active_tab == :files && "tab-active"]}
        >
          {dgettext("default", "Files")}
        </.link>
        <.link
          :if={@order_uuid}
          patch={Routes.path("/admin/warehouse/supplier-orders/#{@order_uuid}/comments")}
          class={["tab", @active_tab == :comments && "tab-active"]}
        >
          {dgettext("default", "Comments")}
          <span :if={@comment_count > 0} class="badge badge-sm badge-ghost ml-1">
            {@comment_count}
          </span>
        </.link>
      </div>

      <%!-- Trashed document: say so, offer the way back (drafts only) --%>
      <TrashAction.trash_banner
        :if={@deleted?}
        id_prefix="so"
        document={@order}
        deleted_by={@deleted_by_name}
      />

      <%!-- Posted banner (non-admin) --%>
      <%= if @posted? and not @admin? do %>
        <div class="alert alert-success">
          <.icon name="hero-check-circle" class="w-5 h-5" />
          <span>{dgettext("default", "This supplier order has been posted and is now read-only.")}</span>
        </div>
      <% end %>

      <%!-- Tab: General --%>
      <%= if @active_tab == :general do %>
        <%!-- Note field (draft only) --%>
        <%= if !@read_only? do %>
          <div class="card bg-base-100 shadow-sm">
            <div class="card-body p-4">
              <form phx-change="set_note" phx-submit="set_note">
                <input
                  type="text"
                  id="so-note-input"
                  name="note"
                  value={@note}
                  placeholder={dgettext("default", "Note (optional)")}
                  class="input input-sm w-full max-w-lg"
                  phx-debounce="500"
                  phx-hook="InvEnterBlur"
                />
              </form>
            </div>
          </div>
        <% end %>

        <%!-- Supplier select (draft only) --%>
        <%= if !@read_only? and @order do %>
          <div class="card bg-base-100 shadow-sm">
            <div class="card-body p-4">
              <label class="text-base-content/60 font-medium text-sm block mb-1">
                {dgettext("default", "Supplier")}
              </label>
              <form phx-change="set_supplier" phx-submit="set_supplier">
                <select
                  name="supplier_uuid"
                  class="select select-sm w-full max-w-sm"
                  phx-debounce="0"
                >
                  <option value="">{dgettext("default", "— select supplier —")}</option>
                  <%= for supplier <- @suppliers do %>
                    <option
                      value={supplier.uuid}
                      selected={@order.supplier_uuid == supplier.uuid}
                    >
                      {supplier.name}
                    </option>
                  <% end %>
                </select>
              </form>
              <%= if is_nil(@order.supplier_uuid) do %>
                <p class="text-xs text-warning mt-1">
                  {dgettext("default", "A supplier is required before posting.")}
                </p>
              <% end %>
            </div>
          </div>
        <% end %>

        <%= if @order do %>
          <div class="card bg-base-100 shadow-sm">
            <div class="card-body p-4">
              <dl class="grid grid-cols-1 sm:grid-cols-2 gap-3 text-sm">
                <div>
                  <dt class="text-base-content/60 font-medium">{dgettext("default", "Number")}</dt>
                  <dd class="mt-0.5 font-mono">#SO-{@order.number}</dd>
                </div>
                <div>
                  <dt class="text-base-content/60 font-medium">{dgettext("default", "Status")}</dt>
                  <dd class="mt-0.5">
                    <span class={[
                      "badge badge-sm",
                      @order.status == "posted" && "badge-success",
                      @order.status == "draft" && "badge-warning"
                    ]}>
                      {@order.status}
                    </span>
                  </dd>
                </div>
                <div>
                  <dt class="text-base-content/60 font-medium">{dgettext("default", "Supplier")}</dt>
                  <dd class="mt-0.5">
                    <%= if @supplier_name do %>
                      {@supplier_name}
                    <% else %>
                      <span class="text-base-content/40">{dgettext("default", "— not set —")}</span>
                    <% end %>
                  </dd>
                </div>
                <div>
                  <dt class="text-base-content/60 font-medium">
                    {dgettext("default", "Warehouse (location)")}
                  </dt>
                  <dd class="mt-0.5">
                    <%= if @location_name do %>
                      {@location_name}
                    <% else %>
                      <span class="text-base-content/40">{dgettext("default", "— not set —")}</span>
                    <% end %>
                  </dd>
                </div>
                <%= if @order.inserted_at do %>
                  <div>
                    <dt class="text-base-content/60 font-medium">
                      {dgettext("default", "Created")}
                    </dt>
                    <dd class="mt-0.5">
                      {Calendar.strftime(@order.inserted_at, "%Y-%m-%d %H:%M")}
                    </dd>
                  </div>
                <% end %>
                <%= if @order.posted_at do %>
                  <div>
                    <dt class="text-base-content/60 font-medium">{dgettext("default", "Posted at")}</dt>
                    <dd class="mt-0.5">
                      {Calendar.strftime(@order.posted_at, "%Y-%m-%d %H:%M")}
                    </dd>
                  </div>
                <% end %>
                <%= if @internal_order_ref do %>
                  <div>
                    <dt class="text-base-content/60 font-medium">
                      {dgettext("default", "Internal Order")}
                    </dt>
                    <dd class="mt-0.5">
                      <.link
                        navigate={@internal_order_ref.path}
                        class="link link-primary font-mono text-sm"
                      >
                        {@internal_order_ref.label}
                      </.link>
                    </dd>
                  </div>
                <% end %>
                <%= if @sub_order_ref do %>
                  <div>
                    <dt class="text-base-content/60 font-medium">{dgettext("default", "Sub-Order")}</dt>
                    <dd class="mt-0.5">
                      <.link
                        navigate={@sub_order_ref.path}
                        class="link link-primary font-mono text-sm"
                      >
                        {@sub_order_ref.label}
                      </.link>
                    </dd>
                  </div>
                <% end %>
                <%= if @order.note && @read_only? do %>
                  <div>
                    <dt class="text-base-content/60 font-medium">
                      {dgettext("default", "Note")}
                    </dt>
                    <dd class="mt-0.5">{@order.note}</dd>
                  </div>
                <% end %>
              </dl>
              <%!-- Related documents (linked-from upstream + spawned downstream) --%>
              <RelatedDocuments.related_documents
                upstream={@source_refs}
                downstream={@child_goods_receipt_refs}
                upstream_label={dgettext("default", "Source documents")}
                downstream_label={dgettext("default", "Related documents")}
                read_only={@deleted?}
              />
              <%!-- Note edit on posted (admin only) --%>
              <%= if @posted? and not @deleted? and @admin? do %>
                <div class="divider my-1"></div>
                <div class="text-sm">
                  <label class="text-base-content/60 font-medium block mb-1">
                    {dgettext("default", "Note")}
                  </label>
                  <form phx-change="set_note" phx-submit="set_note">
                    <input
                      type="text"
                      id="so-note-posted-input"
                      name="note"
                      value={@note}
                      placeholder={dgettext("default", "Note (optional)")}
                      class="input input-sm w-full max-w-lg"
                      phx-debounce="500"
                      phx-hook="InvEnterBlur"
                    />
                  </form>
                </div>
              <% end %>
            </div>
          </div>
        <% end %>
      <% end %>

      <%!-- Tab: Lines --%>
      <%= if @active_tab == :lines do %>
        <div class="card bg-base-100 shadow-sm">
          <div class="card-body p-4">
            <div class="flex items-center justify-between gap-2 mb-2">
              <h2 class="card-title text-base">{dgettext("default", "Order Lines")}</h2>
              <div class="flex items-center gap-2">
                <%= if !@read_only? do %>
                  <button
                    type="button"
                    phx-click="open_source_picker"
                    class="btn btn-outline btn-sm"
                  >
                    <.icon name="hero-arrow-down-tray" class="w-4 h-4" />
                    {dgettext("default", "Import from internal order")}
                  </button>
                  <button
                    type="button"
                    phx-click="add_reserve"
                    class="btn btn-outline btn-sm"
                  >
                    {dgettext("default", "Add 10% reserve")}
                  </button>
                <% end %>
              </div>
            </div>
            <.supplier_order_lines_table
              lines={@lines}
              posted?={@read_only?}
              received_summary={@received_summary}
              saved={@saved_qty}
              redraw={@qty_redraw}
              notes={@qty_notes}
            />
            <LineExplanations.explanations
              id="supplier-order-explanations"
              lines={@lines}
              quantity_logic?={true}
            />
          </div>
        </div>
      <% end %>

      <%!-- Tab: Files --%>
      <%= if @active_tab == :files do %>
        <div class="card bg-base-100 shadow-sm">
          <div class="card-body p-4">
            <%= cond do %>
              <% @files_folder_loading -> %>
                <div class="flex justify-center p-8">
                  <span class="loading loading-spinner loading-md" />
                  <span class="ml-2">{dgettext("default", "Loading files...")}</span>
                </div>
              <% @deleted? or is_nil(@files_scope_folder_uuid) -> %>
                <div class="alert alert-warning">
                  {dgettext("default", "Files are not available for this supplier order yet.")}
                </div>
              <% true -> %>
                <.live_component
                  module={PhoenixKitWeb.Components.MediaBrowser}
                  id={"media-browser-so-#{@order_uuid}"}
                  scope_folder_id={@files_scope_folder_uuid}
                  parent_uploads={@uploads}
                  phoenix_kit_current_user={@current_user}
                />
            <% end %>
          </div>
        </div>
      <% end %>

      <%!-- Tab: Comments --%>
      <%= if @active_tab == :comments do %>
        <div class="card bg-base-100 shadow-sm">
          <div class="card-body p-4">
            <%= if @comments_available? do %>
              <CommentsPanel.panel
                kind={:supplier_order}
                resource_uuid={@order_uuid}
                current_user={@current_user}
                title={dgettext("default", "Comments")}
              />
            <% else %>
              <div class="alert alert-warning">
                {dgettext(
                  "default",
                  "Comments module is disabled. Enable it in PhoenixKit settings."
                )}
              </div>
            <% end %>
          </div>
        </div>
      <% end %>

      <%!-- Source picker modal: import lines from internal orders, or attach a manual link --%>
      <WarehouseBrowser.source_picker
        id="so-source-picker"
        show={@show_source_picker}
        title={picker_title(@picker_purpose)}
        on_close="close_source_picker"
        candidates={@source_picker_candidates}
        selected_uuids={@source_picker_selected}
        search_query={@source_picker_query}
      />

      <TrashAction.trash_confirm id_prefix="so" candidate={@trash_candidate} form />
    </div>
    </PhoenixKitWeb.Components.LayoutWrapper.app_layout>
    """
  end

  defp picker_title(:import), do: dgettext("default", "Import from internal order")
  defp picker_title(:link), do: dgettext("default", "Attach internal order")

  # ---------------------------------------------------------------------------
  # Function component: lines table
  # ---------------------------------------------------------------------------

  attr(:lines, :list, required: true)
  attr(:posted?, :boolean, required: true)
  attr(:saved, :map, required: true)
  attr(:redraw, :map, required: true)
  attr(:notes, :map, required: true)
  attr(:received_summary, :map, default: %{})

  defp supplier_order_lines_table(assigns) do
    ~H"""
    <div class="overflow-x-auto">
      <table class="table table-sm">
        <thead>
          <tr>
            <th>{dgettext("default", "Item")}</th>
            <th class="w-16 text-center">{dgettext("default", "Unit")}</th>
            <th class="w-24 text-right">{dgettext("default", "Required")}</th>
            <th class="w-24 text-right">{dgettext("default", "On Hand")}</th>
            <th class="w-24 text-right">{dgettext("default", "Shortfall")}</th>
            <th class="w-28 text-right">{dgettext("default", "Order qty")}</th>
            <th class="w-20 text-right">{dgettext("default", "Reserve")}</th>
            <th class="w-24 text-right">{dgettext("default", "Received")}</th>
            <th class="w-28 text-right">{dgettext("default", "Outstanding")}</th>
            <th class="w-28 text-right">{dgettext("default", "Catalogue base price")}</th>
          </tr>
        </thead>
        <tbody>
          <%= if @lines == [] do %>
            <tr>
              <td colspan="10" class="text-center text-base-content/50 py-4">
                {dgettext("default", "No lines yet")}
              </td>
            </tr>
          <% end %>
          <%= for {line, key} <- LineKeys.keyed(@lines) do %>
            <% ordered = StockLedger.to_decimal(line["ordered_quantity"] || "0") %>
            <% shortfall = StockLedger.to_decimal(line["shortfall_quantity"] || "0") %>
            <% reserve = Decimal.sub(ordered, shortfall) %>
            <% received = Map.get(@received_summary, line["item_uuid"]) || Decimal.new("0") %>
            <% outstanding = Decimal.max(Decimal.new("0"), Decimal.sub(ordered, received)) %>
            <tr class="hover">
              <td>
                <div class="font-medium">{line["name"] || "—"}</div>
                <div :if={line["sku"]} class="text-xs text-base-content/50 font-mono">
                  {line["sku"]}
                </div>
              </td>
              <td class="text-center text-xs text-base-content/60">
                {WarehouseBrowser.unit_label(line["unit"])}
              </td>
              <td class="text-right tabular-nums text-sm">
                {fmt_qty(line["required_quantity"])}
              </td>
              <td class="text-right tabular-nums text-sm">
                {fmt_qty(line["on_hand_quantity"])}
              </td>
              <td class="text-right tabular-nums text-sm">
                {fmt_qty(line["shortfall_quantity"])}
              </td>
              <td class="text-right">
                <%= if @posted? do %>
                  <span class="tabular-nums text-sm">{fmt_qty(line["ordered_quantity"])}</span>
                <% else %>
                  <form
                    id={"so-qty-form-#{key}"}
                    phx-change="set_ordered_qty"
                    phx-submit="set_ordered_qty"
                    phx-auto-recover="recover_ordered_qty"
                  >
                    <input type="hidden" name="line" value={key} />
                    <input type="hidden" name="saved" value={@saved[key]} />
                    <.decimal_input
                      id={LineKeys.input_id("so-qty", key, @redraw)}
                      name="ordered_quantity"
                      value={fmt_qty(line["ordered_quantity"])}
                      placeholder="0"
                      class="input-sm text-right tabular-nums"
                      wrapper_class="inline-block w-24"
                      phx-debounce="blur"
                      phx-hook="InvEnterBlur"
                      data-pkw-refused={LineKeys.refusal(@redraw, key)}
                      aria-describedby={@notes[key] && "so-qty-changed-#{key}"}
                    />
                    <LineKeys.line_note
                      id={"so-qty-changed-#{key}"}
                      note={@notes[key]}
                      stored={@saved[key]}
                    />
                  </form>
                <% end %>
              </td>
              <td class="text-right tabular-nums text-sm text-base-content/60">
                <%= if Decimal.compare(reserve, Decimal.new("0")) == :gt do %>
                  +{fmt_qty(reserve)}
                <% else %>
                  —
                <% end %>
              </td>
              <td class="text-right tabular-nums text-sm">
                {fmt_qty(received)}
              </td>
              <td class="text-right tabular-nums text-sm">
                {fmt_qty(outstanding)}
              </td>
              <td class="text-right tabular-nums text-sm text-base-content/60">
                {fmt_price(line["base_price"])}
              </td>
            </tr>
          <% end %>
        </tbody>
      </table>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # Private helpers
  # ---------------------------------------------------------------------------

  # Saves the buffer before a post; answers the version it wrote, the one the
  # post must find.
  defp ensure_saved(%PhoenixKitWarehouse.SupplierOrder{status: "draft"} = order, attrs, version) do
    with {:ok, saved} <- SupplierOrders.update_draft(order, attrs, expected_version: version) do
      {:ok, saved, SupplierOrders.draft_version(saved)}
    end
  end

  defp ensure_saved(%PhoenixKitWarehouse.SupplierOrder{} = order, _attrs, version) do
    {:ok, order, version}
  end

  defp post_failed(socket, :deleted), do: {:noreply, trashed_meanwhile(socket)}

  defp post_failed(socket, :stale), do: {:noreply, changed_elsewhere(socket)}

  defp post_failed(socket, :not_draft),
    do: {:noreply, put_flash(socket, :error, dgettext("default", "Document is already posted"))}

  # Likely a changeset with supplier_uuid required error
  defp post_failed(socket, changeset) when is_map(changeset),
    do:
      {:noreply,
       put_flash(socket, :error, dgettext("default", "Cannot post: please set a supplier first"))}

  defp post_failed(socket, _reason),
    do:
      {:noreply, put_flash(socket, :error, dgettext("default", "Failed to post supplier order"))}

  defp fmt_qty(nil), do: "—"
  defp fmt_qty(%Decimal{} = d), do: StockLedger.format_quantity(d)
  defp fmt_qty(v), do: to_string(v)

  defp fmt_price(nil), do: "—"
  defp fmt_price(%Decimal{} = d), do: Decimal.to_string(Decimal.round(d, 2), :normal)
  defp fmt_price(v), do: to_string(v)

  # Builds source picker candidates from posted internal orders.
  # Optionally filters by query string (case-insensitive match on number).
  defp build_io_candidates(query \\ "") do
    SupplierOrders.list_posted_internal_orders()
    |> then(fn orders ->
      if query != "" do
        q = String.downcase(query)

        Enum.filter(orders, fn io ->
          String.contains?(String.downcase("#IO-#{io.number}"), q) or
            String.contains?(String.downcase(io.note || ""), q)
        end)
      else
        orders
      end
    end)
    |> Enum.map(fn io ->
      %{
        uuid: io.uuid,
        label: "#IO-#{io.number}",
        label_prefix: dgettext("default", "posted"),
        note: io.note
      }
    end)
  end

  defp sub_order_uuid_of(%{source_refs: refs}) do
    Enum.find_value(refs || [], fn
      %{"type" => "sub_order", "uuid" => uuid} -> uuid
      _ -> nil
    end)
  end
end
