defmodule PhoenixKitWarehouse.Web.InventoryFormLive do
  @moduledoc """
  LiveView for creating and editing inventory documents.

  Handles:
  - `:new`      — creates a draft and push_navigate to :edit path.
  - `:edit`     — loads an existing document; :general tab.
  - `:items`    — count sheet + catalogue ItemSelectorModal (draft only), and
                  the photo inventory (`PhoenixKitWarehouse.Web.InventoryAIPanel`,
                  which this view only delegates to).
  - `:files`    — MediaBrowser; storage folder resolved asynchronously.
  - `:comments` — inventory comments thread.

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

  import PhoenixKitBilling.Web.Components.CurrencyDisplay, only: [currency_compact: 1]

  alias PhoenixKitWarehouse.ActivityLog
  alias PhoenixKitWarehouse.Comments
  alias PhoenixKitWarehouse.Inventories
  alias PhoenixKitWarehouse.InventoryAI
  alias PhoenixKitWarehouse.InventoryAI.Lines
  alias PhoenixKitWarehouse.LineOptions
  alias PhoenixKitWarehouse.StockLedger
  alias PhoenixKitWarehouse.StorageFolders
  alias PhoenixKitWarehouse.Web.Components.{CommentsPanel, TrashAction, WarehouseBrowser}
  alias PhoenixKitWarehouse.Web.FilesFolderError
  alias PhoenixKitWarehouse.Web.{InventoryAIPanel, ItemSelectorScope, TrashActions, TrashMessages}
  alias PhoenixKitWarehouse.Web.Refocus
  alias PhoenixKitWarehouse.Web.TypedNumber

  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitCatalogue.Catalogue
  alias PhoenixKitCatalogue.Web.Components.ItemSelectorModal

  # Events that change the stocktake (its count sheet, warehouse, responsible
  # people, posting). A stocktake in the trash answers none of them; the
  # buttons are hidden, this is for a stale event.
  @trash_blocked ~w(open_item_selector remove_line set_counted set_price set_sum
                    toggle_track_value set_location confirm_location_change set_responsibility
                    save_draft post save_correction repost)

  # ---------------------------------------------------------------------------
  # Lifecycle
  # ---------------------------------------------------------------------------

  @impl true
  def mount(_params, _session, socket) do
    locale = socket.assigns[:current_locale] || Gettext.get_locale()

    scope = socket.assigns[:phoenix_kit_current_scope]
    current_user = scope && Scope.user(scope)
    admin? = !!(scope && Scope.can_access_admin_area?(scope))

    comments_available? = Comments.available?()

    socket =
      socket
      |> assign(:locale, locale)
      |> assign(:current_user, current_user)
      |> assign(:admin?, admin?)
      |> assign(:warehouses, StockLedger.list_warehouses())
      |> assign(:stock_map, %{})
      |> assign(:show_item_selector, false)
      |> assign(:selector_scope, nil)
      |> assign(:show_location_confirm, false)
      |> assign(:pending_location_uuid, nil)
      |> assign(:pending_location_name, nil)
      # Will be set in handle_params
      |> assign(:doc, nil)
      |> assign(:lines, [])
      |> assign(:track_value, false)
      |> assign(:note, "")
      |> assign(:names, %{})
      |> assign(:count_redraw, %{})
      |> assign(:active_tab, :general)
      |> assign(:files_scope_folder_uuid, nil)
      |> assign(:files_folder_loading, false)
      |> assign(:comments_available?, comments_available?)
      |> assign(:inventory_comment_count, 0)
      |> assign(:comments_subscribed?, false)
      |> assign(:selectable_users, [])
      |> assign(:location_name, nil)
      |> assign(:page_title, dgettext("default", "Stocktake"))
      |> assign(:deleted_by_name, nil)
      |> assign(:trash_candidate, nil)
      # The fingerprint of the lines the edit buffer started from (spec §11.1):
      # taken only together with the buffer, passed to every write of the lines.
      |> assign(:base_fingerprint, nil)
      |> MediaBrowser.setup_uploads()
      # After MediaBrowser's: its setup does nothing once `uploads` exists.
      |> InventoryAIPanel.mount()

    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    locale = socket.assigns.locale
    action = socket.assigns.live_action

    socket =
      if socket.assigns.stock_map == %{} do
        assign(socket, :stock_map, StockLedger.stock_map())
      else
        socket
      end

    case action do
      :new ->
        handle_params_new(socket, locale)

      :edit ->
        uuid = params["uuid"]
        socket = load_doc_into_socket(socket, uuid, locale)

        socket =
          socket
          |> assign(:active_tab, :general)
          |> maybe_subscribe_and_refresh_comments()

        {:noreply, socket}

      :items ->
        uuid = params["uuid"]
        socket = load_doc_into_socket(socket, uuid, locale)

        socket =
          socket
          |> assign(:active_tab, :items)
          |> maybe_subscribe_and_refresh_comments()

        {:noreply, socket}

      :files ->
        uuid = params["uuid"]
        socket = load_doc_into_socket(socket, uuid, locale)

        socket =
          socket
          |> assign(:active_tab, :files)
          |> maybe_start_files_folder_resolution()
          |> maybe_subscribe_and_refresh_comments()

        {:noreply, socket}

      :comments ->
        uuid = params["uuid"]
        socket = load_doc_into_socket(socket, uuid, locale)

        socket =
          socket
          |> assign(:active_tab, :comments)
          |> maybe_subscribe_and_refresh_comments()

        {:noreply, socket}

      _ ->
        {:noreply, socket}
    end
  end

  # Subscribes once (idempotent flag) and refreshes comment count.
  # Safe to call from multiple handle_params clauses.
  defp maybe_subscribe_and_refresh_comments(socket) do
    doc = socket.assigns.doc

    if connected?(socket) and doc do
      socket =
        if socket.assigns.comments_subscribed? do
          socket
        else
          Comments.subscribe(:inventory, [doc.uuid])
          assign(socket, :comments_subscribed?, true)
        end

      count = Comments.count(:inventory, doc.uuid)
      assign(socket, :inventory_comment_count, count)
    else
      socket
    end
  end

  defp handle_params_new(socket, locale) do
    case StockLedger.default_location_uuid() do
      nil ->
        {:noreply,
         socket
         |> put_flash(
           :error,
           dgettext("default", "Set the default warehouse in the warehouse settings first.")
         )
         |> push_navigate(to: Routes.path("/admin/warehouse"))}

      location_uuid ->
        create_draft_at(socket, locale, location_uuid)
    end
  end

  defp create_draft_at(socket, locale, location_uuid) do
    scope = socket.assigns[:phoenix_kit_current_scope]
    current_user = scope && Scope.user(scope)
    user_uuid = current_user && current_user.uuid

    attrs = %{
      lines: Inventories.seed_lines(locale, location_uuid),
      location_uuid: location_uuid,
      created_by_uuid: user_uuid
    }

    case Inventories.create_draft(attrs) do
      {:ok, doc} ->
        ActivityLog.log_created(doc, actor: current_user)

        {:noreply,
         push_navigate(socket,
           to: Routes.path("/admin/warehouse/inventory/#{doc.uuid}")
         )}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, dgettext("default", "Failed to create draft"))}
    end
  end

  # Loads doc into socket assigns; also loads selectable_users for admin
  # (or the two specific referenced users for non-admins, for display-name resolution),
  # and the warehouse location name. The edit buffer (lines/track_value/note) is
  # only (re)initialised when first opening a document — see assign_edit_buffer/3.
  defp load_doc_into_socket(socket, uuid, locale) do
    same_doc? = match?(%{uuid: ^uuid}, socket.assigns[:doc])

    # The buffer is initialised below only when the document is first opened:
    # its fingerprint is read then, in the same query as its lines, and never
    # on a later tab switch, when the buffer is the old one.
    doc =
      if same_doc?,
        do: Inventories.get_document!(uuid),
        else: get_document_with_fingerprint!(uuid)

    selectable_users =
      if socket.assigns.admin? do
        # Staff assignable as responsible/creator: Owners + Admins. Always merge
        # in the users already referenced by the doc so the selects can render
        # the current value even when that user's role isn't Owner/Admin.
        staff =
          Auth.list_users_paginated(role: "Owner", page_size: 100).users ++
            Auth.list_users_paginated(role: "Admin", page_size: 100).users

        (staff ++ referenced_users(doc))
        |> Enum.uniq_by(& &1.uuid)
        |> Enum.sort_by(&String.downcase(&1.email || ""))
      else
        # Read-only mode: only the referenced users, for display-name resolution.
        referenced_users(doc)
      end

    socket =
      socket
      |> assign(:doc, doc)
      |> assign(:selectable_users, selectable_users)
      |> assign(:location_name, resolve_location_name(doc.location_uuid))
      |> assign(:stock_map, StockLedger.stock_map_for_location(doc.location_uuid))
      |> assign(:deleted_by_name, TrashActions.deleted_by_name(doc))
      |> assign(:page_title, dgettext("default", "Stocktake #%{n}", n: doc.number))

    # Initialise the edit buffer only when first opening this document. Preserves
    # unsaved edits (Track value toggle, note, entered counts, added/removed
    # lines) across tab navigation within the same document.
    socket = if same_doc?, do: socket, else: assign_edit_buffer(socket, doc, locale)
    InventoryAIPanel.load(socket)
  end

  defp get_document_with_fingerprint!(uuid) do
    case Inventories.get_document_with_fingerprint(uuid) do
      {:ok, doc} ->
        doc

      {:error, :not_found} ->
        raise Ecto.NoResultsError, queryable: PhoenixKitWarehouse.InventoryDocument
    end
  end

  # Reads the stocktake again, buffer included: what the person had typed is
  # not what the stored (possibly trashed) stocktake holds.
  defp reload_doc(socket) do
    uuid = socket.assigns.doc.uuid

    socket
    |> assign(:doc, nil)
    |> load_doc_into_socket(uuid, socket.assigns.locale)
  end

  # An event that changes the stocktake, on one in the trash.
  defp refuse_trashed(socket) do
    TrashActions.refuse_trashed(
      socket,
      :doc,
      &(&1 |> reset_location_confirm() |> reload_doc()),
      &resume_files_tab/1
    )
  end

  # A write found the stocktake in the trash: say so and draw the stored
  # stocktake, not the unsaved buffer.
  defp trashed_meanwhile(socket), do: TrashActions.trashed_meanwhile(socket, &reload_doc/1)

  # (Re)initialises the editable buffer from a document. Called on first open and
  # explicitly after repost (to pick up the freshly audited lines). The base
  # fingerprint comes with the lines (`nil` for a document read without one).
  defp assign_edit_buffer(socket, doc, locale) do
    socket
    |> assign(:base_fingerprint, doc.fingerprint)
    |> assign(:lines, doc.lines)
    |> assign(:track_value, doc.track_value)
    |> assign(:note, doc.note || "")
    |> assign(:names, build_names_map(doc.lines, locale))
  end

  # Users referenced by the doc (responsible + creator), fetched for display.
  defp referenced_users(doc) do
    [doc.performed_by_uuid, doc.created_by_uuid]
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Auth.get_users_by_uuids()
  end

  # Returns the display name for a location uuid, or a fallback string.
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

  # The Files tab skipped the folder lookup while the stocktake was in the
  # trash; a restore makes up for it, so the tab does not stay empty.
  defp resume_files_tab(socket),
    do: TrashActions.resume_files_tab(socket, &maybe_start_files_folder_resolution/1)

  defp maybe_start_files_folder_resolution(socket) do
    cond do
      not is_nil(socket.assigns.files_scope_folder_uuid) ->
        socket

      socket.assigns.doc.deleted_at != nil ->
        socket

      not connected?(socket) ->
        assign(socket, :files_folder_loading, true)

      true ->
        doc = socket.assigns.doc
        user_uuid = socket.assigns.current_user && socket.assigns.current_user.uuid

        FilesFolderError.resolve_async(doc, fn ->
          StorageFolders.ensure_for_inventory(doc, user_uuid)
        end)

        assign(socket, :files_folder_loading, true)
    end
  end

  # ---------------------------------------------------------------------------
  # A stocktake in the trash
  # ---------------------------------------------------------------------------

  @impl true
  def handle_event(event, _params, %{assigns: %{doc: %{deleted_at: %DateTime{}}}} = socket)
      when event in @trash_blocked,
      do: {:noreply, refuse_trashed(socket)}

  # Something typed was not taken: the person is told before anything is posted.
  def handle_event(event, params, %{assigns: %{unaccepted: unaccepted}} = socket)
      when event in ~w(post repost) and map_size(unaccepted) > 0,
      do: TypedNumber.hold_posting(socket, &handle_event(event, params, &1))

  # "Move to trash" of the form's own stocktake (TrashActions); the uuid is
  # the form's, not the browser's. After the move the form is drawn as trashed.
  def handle_event(event, _params, %{assigns: %{doc: nil}} = socket)
      when event in ~w(request_trash restore) do
    {:noreply, put_flash(socket, :error, TrashMessages.restore_error(:not_found))}
  end

  # The photo inventory's events: every one is refused in the trash.
  def handle_event(
        "inventory_ai_" <> _,
        _params,
        %{assigns: %{doc: %{deleted_at: %DateTime{}}}} = socket
      ),
      do: {:noreply, refuse_trashed(socket)}

  def handle_event("inventory_ai_" <> _ = event, params, socket),
    do: InventoryAIPanel.handle_event(event, params, socket, &apply_written/2)

  def handle_event("request_trash", _params, socket) do
    {:noreply,
     TrashActions.request_trash(socket, :inventory, socket.assigns.doc.uuid, &reload_doc/1)}
  end

  def handle_event("confirm_trash", _params, socket),
    do: {:noreply, TrashActions.confirm_trash(socket, :inventory, &reload_doc/1)}

  def handle_event("cancel_trash", _params, socket),
    do: {:noreply, TrashActions.cancel_trash(socket)}

  def handle_event("restore", _params, socket) do
    {:noreply,
     TrashActions.restore(
       socket,
       :inventory,
       socket.assigns.doc.uuid,
       &(&1 |> reload_doc() |> resume_files_tab())
     )}
  end

  # ---------------------------------------------------------------------------
  # MediaBrowser validate absorber
  # ---------------------------------------------------------------------------

  # MediaBrowser allows the `:media_files` upload on this parent LiveView
  # (see setup_uploads/1), so its `phx-change="validate"` channel fires here.
  # Absorb it to avoid a FunctionClauseError crash on file upload.
  @impl true
  def handle_event("validate", _params, socket), do: {:noreply, socket}

  # ---------------------------------------------------------------------------
  # Item selector modal handlers
  # ---------------------------------------------------------------------------

  @impl true
  def handle_event("open_item_selector", _params, socket) do
    posted? = socket.assigns.doc && socket.assigns.doc.status == "posted"
    editable? = !posted? || socket.assigns.admin?

    if editable? do
      {:noreply,
       socket
       |> assign(:selector_scope, ItemSelectorScope.build())
       |> assign(:show_item_selector, true)}
    else
      {:noreply, socket}
    end
  end

  # ---------------------------------------------------------------------------
  # Line editing events
  # ---------------------------------------------------------------------------

  @impl true
  def handle_event("remove_line", %{"index" => index_str}, socket) do
    socket = TypedNumber.release_line(socket, line_ref(socket, String.to_integer(index_str)))
    index = String.to_integer(index_str)
    lines = List.delete_at(socket.assigns.lines, index)

    {:noreply, assign(socket, :lines, lines)}
  end

  @impl true
  def handle_event("set_counted", params, socket) do
    index = String.to_integer(params["index"])

    case TypedNumber.parse(params["counted_quantity"]) do
      {:ok, qty} ->
        {:noreply, socket |> release_count_field(:counted, index) |> count_line(index, qty)}

      # A line has no "not counted" state - posting reads a missing count as
      # zero - so an emptied field keeps the count it had.
      :empty ->
        message =
          &dgettext(
            "default",
            "%{item}: an empty field is not a count. Enter 0 if there is none.",
            item: &1
          )

        {:noreply, refuse_count_field(socket, :counted, index, message)}

      reason ->
        message = &TypedNumber.refused_message(reason, &1)
        {:noreply, refuse_count_field(socket, :counted, index, message)}
    end
  end

  @impl true
  def handle_event("set_price", params, socket) do
    index = String.to_integer(params["index"])

    case TypedNumber.parse(params["unit_value"]) do
      {:ok, unit_value} ->
        {:noreply, socket |> release_count_field(:price, index) |> price_line(index, unit_value)}

      :empty ->
        {:noreply, socket |> release_count_field(:price, index) |> price_line(index, nil)}

      reason ->
        message = &TypedNumber.refused_message(reason, &1)
        {:noreply, refuse_count_field(socket, :price, index, message)}
    end
  end

  @impl true
  def handle_event("set_sum", params, socket) do
    index = String.to_integer(params["index"])
    line = Enum.at(socket.assigns.lines, index)
    counted = StockLedger.to_decimal(line && line["counted_quantity"])

    case TypedNumber.parse(params["sum"]) do
      {:ok, sum} ->
        if Decimal.compare(counted, Decimal.new(0)) == :gt do
          unit_value = Decimal.div(sum, counted) |> Decimal.round(2)

          lines =
            List.update_at(socket.assigns.lines, index, &Map.put(&1, "unit_value", unit_value))

          {:noreply, socket |> release_count_field(:sum, index) |> assign(:lines, lines)}
        else
          # Nothing counted to divide the sum by: the price stays.
          message =
            &dgettext("default", "%{item}: enter the count first, then the sum.", item: &1)

          {:noreply, refuse_count_field(socket, :sum, index, message)}
        end

      :empty ->
        message =
          &dgettext(
            "default",
            "%{item}: an empty field is not a sum. To drop the value, empty the price field.",
            item: &1
          )

        {:noreply, refuse_count_field(socket, :sum, index, message)}

      reason ->
        message = &TypedNumber.refused_message(reason, &1)
        {:noreply, refuse_count_field(socket, :sum, index, message)}
    end
  end

  @impl true
  def handle_event("toggle_track_value", _params, socket) do
    {:noreply, assign(socket, :track_value, !socket.assigns.track_value)}
  end

  @impl true
  def handle_event("set_note", %{"note" => note}, socket) do
    {:noreply, assign(socket, :note, note)}
  end

  # ---------------------------------------------------------------------------
  # Warehouse (location) selector — draft only.
  # Switching warehouse re-seeds the count sheet (T2), so the change is gated
  # behind a confirmation modal rather than applied immediately.
  # ---------------------------------------------------------------------------

  @impl true
  def handle_event("set_location", %{"location_uuid" => uuid}, socket) do
    doc = socket.assigns.doc

    cond do
      is_nil(doc) or doc.status != "draft" ->
        {:noreply,
         put_flash(socket, :error, dgettext("default", "Cannot modify: document is not a draft"))}

      uuid == doc.location_uuid ->
        {:noreply, socket}

      true ->
        {:noreply,
         socket
         |> assign(:pending_location_uuid, uuid)
         |> assign(:pending_location_name, resolve_location_name(uuid))
         |> assign(:show_location_confirm, true)}
    end
  end

  def handle_event("confirm_location_change", _params, socket) do
    locale = socket.assigns.locale

    # The new seed is the most destructive write of the lines: from a tab
    # whose lines are old it is refused, and the photo runs read for the old
    # warehouse are closed after it (spec §11.1, §11.5).
    case Inventories.update_draft(
           socket.assigns.doc,
           %{location_uuid: socket.assigns.pending_location_uuid, locale: locale},
           base_fingerprint: socket.assigns.base_fingerprint
         ) do
      {:ok, updated_doc} ->
        {:noreply,
         socket
         |> load_doc_into_socket(updated_doc.uuid, locale)
         |> assign_edit_buffer(updated_doc, locale)
         |> InventoryAIPanel.close_open_runs("location_changed")
         |> reset_location_confirm()
         |> put_flash(:info, dgettext("default", "Warehouse changed — count sheet re-seeded"))}

      {:error, :deleted} ->
        {:noreply, socket |> reset_location_confirm() |> trashed_meanwhile()}

      {:error, :stale} ->
        {:noreply,
         socket
         |> reset_location_confirm()
         |> put_flash(:error, InventoryAI.error_message(:stale))}

      {:error, _changeset} ->
        {:noreply,
         socket
         |> reset_location_confirm()
         |> put_flash(:error, dgettext("default", "Failed to change warehouse"))}
    end
  end

  def handle_event("cancel_location_change", _params, socket) do
    {:noreply, reset_location_confirm(socket)}
  end

  # ---------------------------------------------------------------------------
  # Responsibility update (admin-only, server-side guard)
  # ---------------------------------------------------------------------------

  @impl true
  def handle_event("set_responsibility", _params, %{assigns: %{admin?: false}} = socket) do
    {:noreply, put_flash(socket, :error, dgettext("default", "Not authorized"))}
  end

  def handle_event("set_responsibility", params, socket) do
    doc = socket.assigns.doc
    attrs = Map.take(params, ["created_by_uuid", "performed_by_uuid"])

    case Inventories.update_responsibility(doc, attrs) do
      {:ok, updated_doc} ->
        changes =
          %{}
          |> maybe_add_responsibility_change(
            :created_by,
            doc.created_by_uuid,
            updated_doc.created_by_uuid
          )
          |> maybe_add_responsibility_change(
            :performed_by,
            doc.performed_by_uuid,
            updated_doc.performed_by_uuid
          )

        ActivityLog.log_responsibility_changed(updated_doc, changes,
          actor: socket.assigns.current_user
        )

        {:noreply, assign(socket, :doc, updated_doc)}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, dgettext("default", "Failed to update"))}
    end
  end

  # ---------------------------------------------------------------------------
  # Save draft
  # ---------------------------------------------------------------------------

  @impl true
  def handle_event("save_draft", _params, socket) do
    attrs = %{
      track_value: socket.assigns.track_value,
      note: socket.assigns.note,
      lines: socket.assigns.lines
    }

    case socket.assigns.doc do
      %PhoenixKitWarehouse.InventoryDocument{status: "draft"} = doc ->
        changes = diff_doc_changes(doc, attrs)

        case Inventories.update_draft(doc, attrs,
               base_fingerprint: socket.assigns.base_fingerprint
             ) do
          {:ok, updated_doc} ->
            ActivityLog.log_draft_saved(updated_doc, changes, actor: socket.assigns.current_user)

            # The buffer is what was written: its fingerprint is the new base.
            {:noreply,
             socket
             |> assign(:doc, updated_doc)
             |> assign(:base_fingerprint, updated_doc.fingerprint)
             |> put_flash(:info, dgettext("default", "Draft saved"))}

          {:error, :deleted} ->
            {:noreply, trashed_meanwhile(socket)}

          {:error, :stale} ->
            {:noreply, put_flash(socket, :error, InventoryAI.error_message(:stale))}

          {:error, _changeset} ->
            {:noreply, put_flash(socket, :error, dgettext("default", "Failed to save draft"))}
        end

      _ ->
        {:noreply,
         put_flash(socket, :error, dgettext("default", "Cannot save: document is not a draft"))}
    end
  end

  # ---------------------------------------------------------------------------
  # Post
  # ---------------------------------------------------------------------------

  @impl true
  def handle_event("post", _params, socket) do
    current_user = socket.assigns.current_user
    user_uuid = current_user && current_user.uuid

    save_attrs = %{
      track_value: socket.assigns.track_value,
      note: socket.assigns.note,
      lines: socket.assigns.lines
    }

    case ensure_saved(socket.assigns.doc, save_attrs, user_uuid, socket.assigns.base_fingerprint) do
      {:ok, saved_doc} ->
        # The save is the tab's own write: its document and fingerprint are
        # the tab's base, also when the posting after it fails.
        socket
        |> assign(:doc, saved_doc)
        |> assign(:base_fingerprint, saved_doc.fingerprint)
        |> post_saved(saved_doc, current_user)

      error ->
        {:noreply, post_failed(socket, error)}
    end
  end

  # ---------------------------------------------------------------------------
  # Save correction (admin-only)
  # ---------------------------------------------------------------------------

  @impl true
  def handle_event("save_correction", _params, %{assigns: %{admin?: false}} = socket) do
    {:noreply, put_flash(socket, :error, dgettext("default", "Not authorized"))}
  end

  def handle_event("save_correction", _params, socket) do
    doc = socket.assigns.doc

    attrs = %{
      track_value: socket.assigns.track_value,
      note: socket.assigns.note,
      lines: socket.assigns.lines
    }

    changes = diff_doc_changes(doc, attrs)

    case Inventories.correct_document(doc, attrs) do
      {:ok, corrected_doc} ->
        ActivityLog.log_corrected(corrected_doc, changes, actor: socket.assigns.current_user)

        {:noreply,
         socket
         |> assign(:doc, corrected_doc)
         |> put_flash(:info, dgettext("default", "Correction saved"))}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, dgettext("default", "Failed to save correction"))}
    end
  end

  # ---------------------------------------------------------------------------
  # Repost (admin-only)
  # ---------------------------------------------------------------------------

  @impl true
  def handle_event("repost", _params, %{assigns: %{admin?: false}} = socket) do
    {:noreply, put_flash(socket, :error, dgettext("default", "Not authorized"))}
  end

  def handle_event("repost", _params, socket) do
    current_user = socket.assigns.current_user
    user_uuid = current_user && current_user.uuid
    doc = socket.assigns.doc

    pending_attrs = %{
      track_value: socket.assigns.track_value,
      note: socket.assigns.note,
      lines: socket.assigns.lines
    }

    with {:ok, corrected_doc} <- Inventories.correct_document(doc, pending_attrs),
         {:ok, reposted_doc} <- Inventories.repost_document(corrected_doc, user_uuid) do
      ActivityLog.log_reposted(reposted_doc, actor: current_user)

      locale = socket.assigns.locale

      socket =
        socket
        |> load_doc_into_socket(reposted_doc.uuid, locale)
        |> assign_edit_buffer(reposted_doc, locale)

      {:noreply,
       socket
       |> put_flash(:info, dgettext("default", "Stocktake re-conducted"))}
    else
      {:error, :not_posted} ->
        {:noreply, put_flash(socket, :error, dgettext("default", "Document is not posted"))}

      {:error, _reason} ->
        {:noreply,
         put_flash(socket, :error, dgettext("default", "Failed to re-conduct stocktake"))}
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
    {:noreply, FilesFolderError.put(socket, socket.assigns.doc, reason)}
  end

  def handle_info({:comments_updated, _payload}, socket) do
    count =
      case socket.assigns.doc do
        %{uuid: uuid} when not is_nil(uuid) ->
          Comments.count(:inventory, uuid)

        _ ->
          0
      end

    {:noreply, assign(socket, :inventory_comment_count, count)}
  end

  # Delegate MediaBrowser parent messages to the canonical handler.
  def handle_info({PhoenixKitWeb.Components.MediaBrowser, _action, _payload} = msg, socket) do
    MediaBrowser.handle_parent_info(msg, socket)
  end

  # ItemSelectorModal contract (PhoenixKitCatalogue.Web.Components.ItemSelectorModal):
  # fired on Confirm with the batch of picks (uuid + Decimal qty); each pick
  # becomes a new count-sheet line seeded with the picked quantity as
  # counted_quantity — re-adding an already-present item is a no-op.
  # `posted?`/`editable?` aren't socket assigns (computed in render/1), so
  # they're re-derived here, same as add_position did.
  def handle_info({:items_selected, %{picks: picks}}, socket) do
    posted? = socket.assigns.doc && socket.assigns.doc.status == "posted"
    editable? = !posted? || socket.assigns.admin?

    socket =
      if editable? do
        add_picks_to_lines(socket, picks)
      else
        socket
      end

    {:noreply, assign(socket, :show_item_selector, false)}
  end

  def handle_info({:item_selector_closed, %{id: _}}, socket) do
    {:noreply, assign(socket, :show_item_selector, false)}
  end

  # The photo inventory's messages: a run's broadcast, the monitor of a run's
  # task, the item picker of a proposal row.
  def handle_info({:inventory_ai_run, _payload} = msg, socket),
    do: InventoryAIPanel.handle_info(msg, socket)

  def handle_info({:item_picker_select, "inventory-ai-picker-" <> _, _item} = msg, socket),
    do: InventoryAIPanel.handle_info(msg, socket)

  def handle_info({:DOWN, _ref, :process, _pid, _reason} = msg, socket) do
    case InventoryAIPanel.handle_info(msg, socket) do
      :unhandled -> {:noreply, socket}
      reply -> reply
    end
  end

  # Catch-all: silently drop any unmatched process message (e.g. stale PubSub
  # broadcasts, unexpected CommentsComponent payloads after a library upgrade).
  # Prevents a FunctionClauseError from crashing the LiveView.
  def handle_info(_msg, socket), do: {:noreply, socket}

  # ---------------------------------------------------------------------------
  # Render
  # ---------------------------------------------------------------------------

  @impl true
  def render(assigns) do
    assigns =
      assigns
      |> assign(:posted?, assigns.doc && assigns.doc.status == "posted")
      |> assign(:deleted?, !!(assigns.doc && assigns.doc.deleted_at))
      |> assign(:doc_uuid, assigns.doc && assigns.doc.uuid)

    # Posted stocktakes stay editable for an admin; trashed ones are shown, not
    # edited.
    assigns =
      assigns
      |> assign(:read_only?, assigns.posted? || assigns.deleted?)
      |> assign(:editable?, (!assigns.posted? || assigns.admin?) && !assigns.deleted?)

    # Grand total value across all lines (shown next to the Count sheet title
    # only when track_value is on).
    assigns =
      assign(
        assigns,
        :items_value_total,
        Enum.reduce(assigns.lines, Decimal.new(0), fn line, acc ->
          case StockLedger.to_decimal_or_nil(line["unit_value"]) do
            nil ->
              acc

            uv ->
              Decimal.add(acc, Decimal.mult(StockLedger.to_decimal(line["counted_quantity"]), uv))
          end
        end)
      )

    ~H"""
    <PhoenixKitWeb.Components.LayoutWrapper.app_layout
      socket={@socket}
      flash={@flash}
      phoenix_kit_current_scope={assigns[:phoenix_kit_current_scope]}
      page_title={@page_title}
      current_path={
        assigns[:url_path] || assigns[:current_path] ||
          Routes.path("/admin/warehouse/inventories")
      }
      current_locale={assigns[:current_locale]}
    >
    <div class="flex flex-col mx-auto max-w-none sm:px-4 py-2 sm:py-6 gap-4">
      <div class="flex flex-wrap items-center justify-end gap-2">
        <TrashAction.trash_button
          :if={@doc && !@deleted?}
          id_prefix="inv"
          reason={TrashActions.blocked_reason(@doc)}
        />
        <%!-- Draft state: Save draft + Conduct --%>
        <%= if !@read_only? and @active_tab in [:general, :items] do %>
          <button
            type="button"
            phx-click="save_draft"
            class="btn btn-ghost btn-sm"
          >
            {dgettext("default", "Save draft")}
          </button>
          <button
            type="button"
            phx-click="post"
            class="btn btn-primary btn-sm"
          >
            <.icon name="hero-check" class="w-4 h-4" />
            {dgettext("default", "Conduct")}
          </button>
        <% end %>
        <%!-- Posted + admin: correction + repost + badge --%>
        <%= if @posted? and not @deleted? and @admin? and @active_tab in [:general, :items] do %>
          <button
            type="button"
            phx-click="save_correction"
            class="btn btn-ghost btn-sm"
          >
            {dgettext("default", "Save correction")}
          </button>
          <button
            type="button"
            phx-click="repost"
            class="btn btn-warning btn-sm"
          >
            <.icon name="hero-arrow-path" class="w-4 h-4" />
            {dgettext("default", "Re-conduct")}
          </button>
        <% end %>
        <%!-- Posted badge (always shown when posted) --%>
        <%= if @posted? do %>
          <span class="badge badge-success badge-lg">
            {dgettext("default", "Conducted")}
          </span>
        <% end %>
      </div>

      <%!-- Before Conduct: what the photos counted below the stock, open batches --%>
      <InventoryAIPanel.conduct_summary
        :if={!@read_only? and @active_tab in [:general, :items]}
        lines={@lines}
        stock_map={@stock_map}
        names={@names}
        ai={@ai}
      />

      <%!-- Tab navigation --%>
      <div class="tabs tabs-border">
        <.link
          patch={Routes.path("/admin/warehouse/inventory/#{@doc_uuid}")}
          class={["tab", @active_tab == :general && "tab-active"]}
        >
          {dgettext("default", "General")}
        </.link>
        <.link
          :if={@doc_uuid}
          patch={Routes.path("/admin/warehouse/inventory/#{@doc_uuid}/items")}
          class={["tab", @active_tab == :items && "tab-active"]}
        >
          {dgettext("default", "Items")}
        </.link>
        <.link
          :if={@doc_uuid && !@deleted?}
          patch={Routes.path("/admin/warehouse/inventory/#{@doc_uuid}/files")}
          class={["tab", @active_tab == :files && "tab-active"]}
        >
          {dgettext("default", "Files")}
        </.link>
        <.link
          :if={@doc_uuid}
          patch={Routes.path("/admin/warehouse/inventory/#{@doc_uuid}/comments")}
          class={["tab", @active_tab == :comments && "tab-active"]}
        >
          {dgettext("default", "Comments")}
          <span :if={@inventory_comment_count > 0} class="badge badge-sm badge-ghost ml-1">
            {@inventory_comment_count}
          </span>
        </.link>
      </div>

      <%!-- Trashed stocktake: say so, offer the way back (drafts only) --%>
      <TrashAction.trash_banner
        :if={@deleted?}
        id_prefix="inv"
        document={@doc}
        deleted_by={@deleted_by_name}
      />

      <%!-- Posted info banner (non-admin only: admin can still edit) --%>
      <%= if @posted? and not @admin? and @active_tab == :general do %>
        <div class="alert alert-success">
          <.icon name="hero-check-circle" class="w-5 h-5" />
          <span>
            {dgettext("default", "This stocktake has been conducted and is now read-only.")}
          </span>
        </div>
      <% end %>

      <%!-- Tab: General --%>
      <%= if @active_tab == :general do %>
        <%= if @editable? do %>
          <div class="card bg-base-100 shadow-sm">
            <div class="card-body p-4 flex flex-col gap-3">
              <div class="flex flex-wrap items-center gap-4">
                <%!-- Track value toggle --%>
                <label class="flex items-center gap-2 cursor-pointer">
                  <span class="text-sm font-medium">{dgettext("default", "Track value")}</span>
                  <input
                    type="checkbox"
                    class="toggle toggle-sm toggle-primary"
                    phx-click="toggle_track_value"
                    checked={@track_value}
                  />
                </label>
              </div>
              <%!-- Note --%>
              <div>
                <form phx-change="set_note" phx-submit="set_note">
                  <input
                    type="text"
                    id="inv-note-input"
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
          </div>
        <% end %>

        <%!-- Document info --%>
        <%= if @doc do %>
          <div class="card bg-base-100 shadow-sm">
            <div class="card-body p-4">
              <dl class="grid grid-cols-1 sm:grid-cols-2 gap-3 text-sm">
                <div>
                  <dt class="text-base-content/60 font-medium">{dgettext("default", "Number")}</dt>
                  <dd class="mt-0.5">{@doc.number}</dd>
                </div>
                <div>
                  <dt class="text-base-content/60 font-medium">{dgettext("default", "Status")}</dt>
                  <dd class="mt-0.5">
                    <span class={[
                      "badge badge-sm",
                      @doc.status == "posted" && "badge-success",
                      @doc.status == "draft" && "badge-warning"
                    ]}>
                      {@doc.status}
                    </span>
                  </dd>
                </div>
                <%= if @doc.inserted_at do %>
                  <div>
                    <dt class="text-base-content/60 font-medium">
                      {dgettext("default", "Created")}
                    </dt>
                    <dd class="mt-0.5">
                      {Calendar.strftime(@doc.inserted_at, "%Y-%m-%d %H:%M")}
                    </dd>
                  </div>
                <% end %>
                <%= if @doc.posted_at do %>
                  <div>
                    <dt class="text-base-content/60 font-medium">
                      {dgettext("default", "Conducted at")}
                    </dt>
                    <dd class="mt-0.5">
                      {Calendar.strftime(@doc.posted_at, "%Y-%m-%d %H:%M")}
                    </dd>
                  </div>
                <% end %>
                <div>
                  <dt class="text-base-content/60 font-medium">
                    {dgettext("default", "Warehouse (location)")}
                  </dt>
                  <dd class="mt-0.5">
                    <%= if !@read_only? and warehouse_options?(@warehouses) do %>
                      <form phx-change="set_location" phx-submit="set_location">
                        <select name="location_uuid" class="select select-sm">
                          <%= for warehouse <- @warehouses do %>
                            <option
                              value={warehouse.uuid}
                              selected={@doc.location_uuid == warehouse.uuid}
                            >
                              {warehouse.name}
                            </option>
                          <% end %>
                        </select>
                      </form>
                    <% else %>
                      <%= if @location_name do %>
                        {@location_name}
                      <% else %>
                        <span class="text-base-content/40">{dgettext("default", "— not set —")}</span>
                      <% end %>
                    <% end %>
                  </dd>
                </div>
              </dl>

              <%!-- Responsibility fields --%>
              <div class="divider my-1"></div>
              <div class="grid grid-cols-1 sm:grid-cols-2 gap-3 text-sm">
                <.responsibility_field
                  label={dgettext("default", "Responsible")}
                  field_name="performed_by_uuid"
                  selected_uuid={@doc.performed_by_uuid}
                  admin?={@admin? and not @deleted?}
                  selectable_users={@selectable_users}
                />
                <.responsibility_field
                  label={dgettext("default", "Creator")}
                  field_name="created_by_uuid"
                  selected_uuid={@doc.created_by_uuid}
                  admin?={@admin? and not @deleted?}
                  selectable_users={@selectable_users}
                />
              </div>
            </div>
          </div>
        <% end %>
      <% end %>

      <%!-- Tab: Items --%>
      <%= if @active_tab == :items do %>
        <div class="card bg-base-100 shadow-sm">
          <div class="card-body p-4">
            <div id="inventory-items-header" class="flex flex-wrap items-center justify-between gap-2 mb-2">
              <h2 class="card-title text-base min-w-0 break-words">
                {dgettext("default", "Count sheet")}
                <span
                  :if={@track_value}
                  class="ml-2 text-sm font-normal text-base-content/50 tabular-nums"
                >
                  {dgettext("default", "Total")}: <.currency_compact amount={@items_value_total} currency="EUR" />
                </span>
              </h2>
              <%!-- Add item button (draft or admin on posted) — in the header row --%>
              <div class="flex flex-wrap items-center gap-2">
                <InventoryAIPanel.open_button ai={@ai} doc={@doc} />
                <%= if @editable? do %>
                  <button type="button" phx-click="open_item_selector" class="btn btn-primary btn-sm">
                    <.icon name="hero-plus" class="w-4 h-4" />
                    {dgettext("default", "Add item")}
                  </button>
                <% end %>
              </div>
            </div>
            <InventoryAIPanel.panel
              ai={@ai}
              doc={@doc}
              uploads={@uploads}
              lines={@lines}
              stock_map={@stock_map}
              locale={@locale}
            />
            <WarehouseBrowser.count_sheet
              lines={@lines}
              track_value={@track_value}
              names={@names}
              stock_map={@stock_map}
              locale={@locale}
              editable={@editable?}
              redraw={@count_redraw}
            />
          </div>
        </div>

        <%!-- `show_tray: true`: catalogue 0.19+ defaults the cart-count button
        off; explicit here to keep the review-list affordance this form's
        tests (and UX) rely on. --%>
        <.live_component
          :if={@show_item_selector}
          module={ItemSelectorModal}
          id="inventory-item-selector"
          current_user={@current_user}
          scope={@selector_scope}
          selected={selected_items(@lines)}
          locale={@locale}
          qty_precision={6}
          include_internal={true}
          show_tray={true}
        />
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
                  {dgettext("default", "Files are not available for this inventory yet.")}
                </div>
              <% true -> %>
                <.live_component
                  module={PhoenixKitWeb.Components.MediaBrowser}
                  id={"media-browser-inventory-#{@doc_uuid}"}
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
                kind={:inventory}
                resource_uuid={@doc_uuid}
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

      <%!-- Warehouse-change confirmation (re-seeds the count sheet) --%>
      <.modal show={@show_location_confirm} on_close="cancel_location_change" max_width="md">
        <:title>{dgettext("default", "Change warehouse?")}</:title>
        <p class="py-2 text-sm text-base-content/70">
          {dgettext(
            "default",
            "Switching the warehouse resets the counted quantities to the current stock of the new warehouse. Continue?"
          )}
        </p>
        <InventoryAIPanel.location_warning lines={@lines} ai={@ai} />
        <:actions>
          <button type="button" phx-click="cancel_location_change" class="btn btn-sm btn-ghost">
            {dgettext("default", "Cancel")}
          </button>
          <button type="button" phx-click="confirm_location_change" class="btn btn-sm btn-primary">
            {dgettext("default", "Change warehouse")}
          </button>
        </:actions>
      </.modal>

      <TrashAction.trash_confirm id_prefix="inv" candidate={@trash_candidate} form />
    </div>
    </PhoenixKitWeb.Components.LayoutWrapper.app_layout>
    """
  end

  # ---------------------------------------------------------------------------
  # Private helpers
  # ---------------------------------------------------------------------------

  # ItemSelectorModal confirm: one pick per selected item (uuid + Decimal
  # qty). Each lands as a new count-sheet line, seeded with the picked
  # quantity as counted_quantity; re-adding an already-present item is a
  # no-op (dedup by item_uuid), same as the add_picker it replaces.
  defp add_picks_to_lines(socket, picks) do
    Enum.reduce(picks, socket, fn pick, socket ->
      add_item_to_lines(socket, pick.uuid, pick.qty)
    end)
  end

  defp add_item_to_lines(socket, item_uuid, qty) do
    lines = socket.assigns.lines
    locale = socket.assigns.locale

    already_present? = Enum.any?(lines, &(&1["item_uuid"] == item_uuid))

    lines =
      if already_present? do
        lines
      else
        case Catalogue.get_item(item_uuid) do
          nil ->
            lines

          item ->
            stock_entry = Map.get(socket.assigns.stock_map, item_uuid)

            unit_value =
              (stock_entry && stock_entry.unit_value) ||
                StockLedger.to_decimal_or_nil(item.base_price)

            new_line = %{
              "item_uuid" => item_uuid,
              "name" => WarehouseBrowser.localized_name(item, locale),
              "sku" => item.sku,
              "category_uuid" => item.category_uuid,
              "catalogue_uuid" => item.catalogue_uuid,
              "unit" => item.unit,
              "counted_quantity" => StockLedger.to_decimal(qty),
              "unit_value" => unit_value,
              "counted_by" => "manual"
            }

            lines ++ [new_line]
        end
      end

    names = build_names_map(lines, locale)

    socket
    |> assign(:lines, lines)
    |> assign(:names, names)
  end

  defp build_names_map(lines, locale) do
    item_uuids = lines |> Enum.map(& &1["item_uuid"]) |> Enum.filter(& &1) |> Enum.uniq()

    catalogue_uuids =
      lines |> Enum.map(& &1["catalogue_uuid"]) |> Enum.filter(& &1) |> Enum.uniq()

    category_uuids = lines |> Enum.map(& &1["category_uuid"]) |> Enum.filter(& &1) |> Enum.uniq()

    items =
      if item_uuids == [],
        do: [],
        else: Catalogue.list_items_by_uuids(item_uuids)

    item_names =
      Map.new(items, fn item ->
        {item.uuid, WarehouseBrowser.localized_name(item, locale)}
      end)

    catalogues =
      if catalogue_uuids == [] do
        []
      else
        Catalogue.list_catalogues()
        |> Enum.filter(&(&1.uuid in catalogue_uuids))
      end

    catalogue_names =
      Map.new(catalogues, fn cat ->
        {cat.uuid,
         WarehouseBrowser.localized_name(cat, locale) |> WarehouseBrowser.strip_prefix()}
      end)

    wanted_category_uuids = MapSet.new(category_uuids)

    categories =
      Enum.flat_map(catalogue_uuids, fn cat_uuid ->
        Catalogue.list_categories_for_catalogue(cat_uuid)
        |> Enum.filter(&MapSet.member?(wanted_category_uuids, &1.uuid))
      end)

    category_names =
      Map.new(categories, fn cat ->
        {cat.uuid, WarehouseBrowser.localized_name(cat, locale)}
      end)

    Map.merge(item_names, Map.merge(catalogue_names, category_names))
  end

  defp ensure_saved(
         %PhoenixKitWarehouse.InventoryDocument{status: "draft"} = doc,
         attrs,
         _user_uuid,
         base_fingerprint
       ) do
    Inventories.update_draft(doc, attrs, base_fingerprint: base_fingerprint)
  end

  defp ensure_saved(%PhoenixKitWarehouse.InventoryDocument{} = doc, _attrs, _user_uuid, _base) do
    {:ok, doc}
  end

  defp post_saved(socket, saved_doc, current_user) do
    # Posted is the version the save wrote: lines another tab applied between
    # the two transactions are not posted unseen.
    case Inventories.post_document(saved_doc, current_user && current_user.uuid,
           base_fingerprint: saved_doc.fingerprint
         ) do
      {:ok, posted_doc} ->
        ActivityLog.log_posted(posted_doc, actor: current_user)

        # The photo runs still open are closed: the document is no draft now.
        InventoryAI.close_open_runs(posted_doc.uuid, current_user, "posted")

        {:noreply,
         socket
         |> put_flash(:info, dgettext("default", "Stocktake conducted"))
         |> push_navigate(to: Routes.path("/admin/warehouse"))}

      error ->
        {:noreply, post_failed(socket, error)}
    end
  end

  defp post_failed(socket, {:error, :not_draft}),
    do: put_flash(socket, :error, dgettext("default", "Document is already conducted"))

  defp post_failed(socket, {:error, :deleted}), do: trashed_meanwhile(socket)

  defp post_failed(socket, {:error, :stale}),
    do: put_flash(socket, :error, InventoryAI.error_message(:stale))

  defp post_failed(socket, {:error, _reason}),
    do: put_flash(socket, :error, dgettext("default", "Failed to conduct stocktake"))

  # The photo inventory applied a proposal (`InventoryAI.apply_run/6` read the
  # document back): the written lines are the new buffer, their fingerprint
  # the new base - together.
  defp apply_written(socket, doc) do
    socket
    |> assign(:doc, doc)
    |> assign(:lines, doc.lines)
    |> assign(:names, build_names_map(doc.lines, socket.assigns.locale))
    |> assign(:base_fingerprint, doc.fingerprint)
  end

  # Produces a compact change-map comparing submitted attrs vs current doc fields.
  # Only includes fields that actually changed.
  defp diff_doc_changes(doc, attrs) do
    %{}
    |> maybe_add_scalar_change(:note, doc.note || "", attrs[:note] || attrs["note"] || "")
    |> maybe_add_scalar_change(
      :track_value,
      doc.track_value,
      Map.get(attrs, :track_value, Map.get(attrs, "track_value", doc.track_value))
    )
    |> maybe_add_lines_change(doc.lines, attrs[:lines] || attrs["lines"] || [])
  end

  defp maybe_add_scalar_change(acc, _key, same, same), do: acc

  defp maybe_add_scalar_change(acc, key, from, to) do
    Map.put(acc, key, %{from: to_string(from), to: to_string(to)})
  end

  defp reset_location_confirm(socket) do
    socket
    |> assign(:show_location_confirm, false)
    |> assign(:pending_location_uuid, nil)
    |> assign(:pending_location_name, nil)
  end

  defp maybe_add_responsibility_change(acc, _key, same, same), do: acc

  defp maybe_add_responsibility_change(acc, key, from, to) do
    Map.put(acc, key, {from, to})
  end

  defp maybe_add_lines_change(acc, old_lines, new_lines) do
    if length(old_lines) != length(new_lines) do
      Map.put(acc, :line_count, %{from: length(old_lines), to: length(new_lines)})
    else
      acc
    end
  end

  # ItemSelectorModal's `selected` attr: %{uuid => qty} for every line already
  # on the count sheet, so an already-added item shows in the modal's tray
  # instead of being re-added as a duplicate.
  defp selected_items(lines) do
    Enum.reduce(lines, %{}, fn
      %{"item_uuid" => uuid} = line, acc when is_binary(uuid) ->
        quantity = StockLedger.to_decimal(line["counted_quantity"])
        Map.update(acc, uuid, quantity, &Decimal.add(&1, quantity))

      _, acc ->
        acc
    end)
  end

  # A number typed by a person is their count (spec §10.4): `manual`, the base
  # of the line, the parts of the photo runs kept as history only.
  defp count_line(socket, index, qty) do
    lines =
      List.update_at(socket.assigns.lines, index, fn line ->
        line
        |> Lines.manual_edit(qty)
        |> Map.put("_sum", line_value(qty, StockLedger.to_decimal_or_nil(line["unit_value"])))
      end)

    assign(socket, :lines, lines)
  end

  defp price_line(socket, index, unit_value) do
    lines =
      List.update_at(socket.assigns.lines, index, fn line ->
        qty = StockLedger.to_decimal(line["counted_quantity"])

        line
        |> Map.put("unit_value", unit_value)
        |> Map.put("_sum", line_value(qty, unit_value))
      end)

    assign(socket, :lines, lines)
  end

  defp line_value(_qty, nil), do: nil
  defp line_value(qty, unit_value), do: qty |> Decimal.mult(unit_value) |> Decimal.round(2)

  # Draws one field of the count sheet anew, with what its line holds.
  # Only a refusal draws a count sheet field anew.
  defp redraw_count_field(socket, field, index),
    do: update(socket, :count_redraw, &Map.put(&1, {field, index}, Refocus.refused()))

  # A value that was not taken: the field is drawn anew, to be focused, the
  # person is told and the posting button is held once.
  defp refuse_count_field(socket, field, index, message) do
    item = line_name(socket, index)

    socket =
      socket
      |> redraw_count_field(field, index)
      |> TypedNumber.hold({line_ref(socket, index), field}, item)
      |> TypedNumber.say(message.(item))

    id = WarehouseBrowser.count_input_id(field, index, socket.assigns.count_redraw)
    Refocus.push(socket, id)
  end

  defp release_count_field(socket, field, index),
    do: TypedNumber.release(socket, {line_ref(socket, index), field})

  # A line by what it is, not by its position, which a removal shifts.
  defp line_ref(socket, index) do
    line = Enum.at(socket.assigns.lines, index)
    line && LineOptions.line_key(line)
  end

  defp line_name(socket, index) do
    line = Enum.at(socket.assigns.lines, index) || %{}
    Map.get(socket.assigns.names, line["item_uuid"]) || line["name"] || "—"
  end

  defp warehouse_options?(nil), do: false
  defp warehouse_options?([]), do: false
  defp warehouse_options?(_), do: true

  # Returns user email for display; falls back to uuid fragment when not found.
  defp user_display_name(nil, _users), do: dgettext("default", "— not set —")

  defp user_display_name(uuid, users) do
    case Enum.find(users, &(&1.uuid == uuid)) do
      %{email: email} -> email
      nil -> String.slice(uuid, 0, 8) <> "…"
    end
  end

  # ---------------------------------------------------------------------------
  # Function component: responsibility field (admin = select, non-admin = span)
  # Extracted to enable unit testing of both rendering branches independently.
  # ---------------------------------------------------------------------------

  @doc false
  attr(:label, :string, required: true)
  attr(:field_name, :string, required: true)
  attr(:selected_uuid, :string, default: nil)
  attr(:admin?, :boolean, required: true)
  attr(:selectable_users, :list, required: true)

  def responsibility_field(assigns) do
    ~H"""
    <div>
      <label class="text-base-content/60 font-medium block mb-1">
        {@label}
      </label>
      <%= if @admin? do %>
        <%!-- Never submitted: the change event saves. An empty JS command makes
             LiveView cancel a submit and do nothing (no inline `onsubmit`, which a
             nonce-based Content-Security-Policy blocks). --%>
        <form phx-change="set_responsibility" phx-submit={%Phoenix.LiveView.JS{}}>
          <select
            name={@field_name}
            class="select select-sm w-full"
          >
            <option value="">{dgettext("default", "— not set —")}</option>
            <%= for user <- @selectable_users do %>
              <option value={user.uuid} selected={@selected_uuid == user.uuid}>
                {user.email}
              </option>
            <% end %>
          </select>
        </form>
      <% else %>
        <span class="text-base-content/80">
          {user_display_name(@selected_uuid, @selectable_users)}
        </span>
      <% end %>
    </div>
    """
  end
end
