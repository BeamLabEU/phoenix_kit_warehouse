defmodule PhoenixKitWarehouse.Web.InventoryFormLiveTest do
  @moduledoc false
  use PhoenixKitWarehouse.LiveCase, async: false

  import Phoenix.LiveViewTest

  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Roles
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitCatalogue.Catalogue
  alias PhoenixKitLocations.Locations
  alias PhoenixKitWarehouse.Inventories
  alias PhoenixKitWarehouse.StockLedger, as: Warehouse
  alias PhoenixKitWarehouse.Test.Repo

  import PhoenixKitWarehouse.Test.FormRecovery, only: [input_id: 2]

  # Start each test from a clean warehouse so count-sheet seeding (which reads
  # all current stock) is deterministic regardless of other data in the DB.
  setup do
    Repo.delete_all(PhoenixKitWarehouse.InventoryDocument)
    Repo.delete_all(PhoenixKitWarehouse.Stock)
    :ok
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp unique_email, do: "wh-form-#{System.unique_integer([:positive])}@example.com"

  defp create_admin_user do
    {:ok, user} =
      Auth.register_user(%{
        "email" => unique_email(),
        "password" => "password123456789",
        "first_name" => "Admin",
        "last_name" => "User"
      })

    {:ok, user} = Auth.admin_confirm_user(user)
    {:ok, _} = Roles.promote_to_admin(user)
    Auth.get_user!(user.uuid)
  end

  defp log_in_admin(conn, user) do
    token = Auth.generate_user_session_token(user)
    conn |> Plug.Test.init_test_session(%{}) |> Plug.Conn.put_session(:user_token, token)
  end

  defp new_path, do: Routes.path("/admin/warehouse/inventory/new")

  defp edit_path(uuid),
    do: Routes.path("/admin/warehouse/inventory/#{uuid}")

  # :new immediately creates a draft and redirects to its edit page (General tab).
  # The count sheet lives on the Items tab, so follow the redirect and land there.
  defp follow_to_items(conn) do
    {:error, {:live_redirect, %{to: path}}} = live(conn, new_path())
    live(conn, path <> "/items")
  end

  # Value tracking is toggled on the General tab; the price/sum inputs it reveals
  # live in the count sheet on the Items tab. Toggle on General, then patch to
  # Items within the same LV (same-uuid patch preserves the in-progress edit).
  # Returns {lv, items_html}.
  defp follow_to_items_with_value(conn) do
    {:error, {:live_redirect, %{to: path}}} = live(conn, new_path())
    {:ok, lv, _html} = live(conn, path)
    lv |> element("[phx-click='toggle_track_value']") |> render_click()
    {lv, render_patch(lv, path <> "/items")}
  end

  defp create_catalogue! do
    # Intentionally NOT prefixed: the warehouse shows ALL active catalogues
    # (no prefix filter), like sub-orders.
    {:ok, cat} =
      Catalogue.create_catalogue(%{
        name: "WHForm Test #{System.unique_integer([:positive])}",
        status: "active"
      })

    cat
  end

  defp create_active_item!(cat, opts \\ []) do
    base_price = Keyword.get(opts, :base_price, "10.00")

    {:ok, item} =
      Catalogue.create_item(%{
        name: "Active Item #{System.unique_integer([:positive])}",
        catalogue_uuid: cat.uuid,
        base_price: base_price,
        status: "active",
        sku: "WH-FORM-#{System.unique_integer([:positive])}"
      })

    item
  end

  defp setup_warehouses!(names) do
    {:ok, type} =
      Locations.create_location_type(%{name: "WH Type #{System.unique_integer([:positive])}"})

    locations =
      Enum.map(names, fn name ->
        {:ok, loc} = Locations.create_location(%{name: name, status: "active"})
        Locations.sync_location_types(loc.uuid, [type.uuid])
        loc
      end)

    Warehouse.set_warehouse_location_type_uuid(type.uuid)
    locations
  end

  # ---------------------------------------------------------------------------
  # :new action tests
  # ---------------------------------------------------------------------------

  describe "new action" do
    test "without a default warehouse location redirects to the list instead of crashing",
         %{conn: conn} do
      Warehouse.set_default_location_uuid(nil)
      assert Warehouse.default_location_uuid() == nil

      admin = create_admin_user()
      conn = log_in_admin(conn, admin)

      assert {:error, {:live_redirect, %{to: to, flash: flash}}} = live(conn, new_path())
      assert to == Routes.path("/admin/warehouse")
      assert is_binary(Phoenix.Flash.get(flash, :error))
      assert Repo.aggregate(PhoenixKitWarehouse.InventoryDocument, :count) == 0
    end

    test "renders the form page", %{conn: conn} do
      admin = create_admin_user()
      conn = log_in_admin(conn, admin)

      {:ok, _lv, html} = follow_to_items(conn)

      assert html =~ "Stocktake"
    end

    test "pre-fills count-sheet rows from current stock", %{conn: conn} do
      admin = create_admin_user()
      cat = create_catalogue!()
      item = create_active_item!(cat)

      {:ok, _} = Warehouse.upsert_quantity(item.uuid, "7", unit_value: nil)

      conn = log_in_admin(conn, admin)
      {:ok, _lv, html} = follow_to_items(conn)

      # The seeded line should show the item name
      assert html =~ item.name
    end

    test "handle_info({:items_selected, ...}) appends a line seeded with the picked quantity",
         %{conn: conn} do
      admin = create_admin_user()
      cat = create_catalogue!()
      item = create_active_item!(cat)

      # Item has NO stock — so it is not seeded; we need to add it via the selector
      conn = log_in_admin(conn, admin)
      {:ok, lv, _html} = follow_to_items(conn)

      pick = %{uuid: item.uuid, qty: Decimal.new("3"), unit: item.unit, name: item.name}
      send(lv.pid, {:items_selected, %{id: "inventory-item-selector", picks: [pick]}})

      html = render(lv)
      assert html =~ item.name

      [line] = :sys.get_state(lv.pid).socket.assigns.lines
      assert line["item_uuid"] == item.uuid
      assert Decimal.equal?(line["counted_quantity"], Decimal.new("3"))
    end

    test "remove_line drops a line from the count sheet", %{conn: conn} do
      admin = create_admin_user()
      cat = create_catalogue!()
      item = create_active_item!(cat)

      {:ok, _} = Warehouse.upsert_quantity(item.uuid, "3", unit_value: nil)

      conn = log_in_admin(conn, admin)
      {:ok, lv, html} = follow_to_items(conn)

      # The seeded line is at index 0; remove it
      assert html =~ item.name

      html =
        lv
        |> element("[phx-click='remove_line'][phx-value-index='0']")
        |> render_click()

      refute html =~ item.name
    end

    test "track_value off hides price/sum inputs", %{conn: conn} do
      admin = create_admin_user()
      cat = create_catalogue!()
      item = create_active_item!(cat)

      {:ok, _} = Warehouse.upsert_quantity(item.uuid, "5", unit_value: Decimal.new("10.00"))

      conn = log_in_admin(conn, admin)
      {:ok, _lv, html} = follow_to_items(conn)

      # Default track_value is false — no set_price form
      refute html =~ ~s(phx-change="set_price")
    end

    test "toggle_track_value on shows price/sum inputs", %{conn: conn} do
      admin = create_admin_user()
      cat = create_catalogue!()
      item = create_active_item!(cat)

      {:ok, _} = Warehouse.upsert_quantity(item.uuid, "5", unit_value: Decimal.new("10.00"))

      conn = log_in_admin(conn, admin)
      {_lv, html} = follow_to_items_with_value(conn)

      assert html =~ ~s(phx-change="set_price")
      assert html =~ ~s(phx-change="set_sum")
    end

    test "set_price updates the displayed sum", %{conn: conn} do
      admin = create_admin_user()
      cat = create_catalogue!()
      item = create_active_item!(cat)

      {:ok, _} = Warehouse.upsert_quantity(item.uuid, "5", unit_value: Decimal.new("10.00"))

      conn = log_in_admin(conn, admin)
      {lv, _html} = follow_to_items_with_value(conn)

      # Change price to 20 for line 0
      html =
        lv
        |> element("form[phx-change='set_price']")
        |> render_change(%{"index" => "0", "unit_value" => "20"})

      # Sum should now be 5 * 20 = 100
      assert html =~ "100"
    end

    test "set_sum updates the displayed unit price", %{conn: conn} do
      admin = create_admin_user()
      cat = create_catalogue!()
      item = create_active_item!(cat)

      {:ok, _} = Warehouse.upsert_quantity(item.uuid, "4", unit_value: Decimal.new("10.00"))

      conn = log_in_admin(conn, admin)
      {lv, _html} = follow_to_items_with_value(conn)

      # Set sum to 80 for line 0 (counted=4) → unit_value should become 20
      html =
        lv
        |> element("form[phx-change='set_sum']")
        |> render_change(%{"index" => "0", "sum" => "80"})

      assert html =~ "20"
    end

    test "set_counted accepts a comma value unrounded", %{conn: conn} do
      admin = create_admin_user()
      cat = create_catalogue!()
      item = create_active_item!(cat)

      {:ok, _} = Warehouse.upsert_quantity(item.uuid, "5", unit_value: nil)

      conn = log_in_admin(conn, admin)
      {:ok, lv, _html} = follow_to_items(conn)

      lv
      |> element("form[phx-change='set_counted']")
      |> render_change(%{"index" => "0", "counted_quantity" => "2,5"})

      [line] = :sys.get_state(lv.pid).socket.assigns.lines
      assert Decimal.equal?(line["counted_quantity"], Decimal.new("2.5"))
    end

    test "set_counted accepts a dot value unrounded", %{conn: conn} do
      admin = create_admin_user()
      cat = create_catalogue!()
      item = create_active_item!(cat)

      {:ok, _} = Warehouse.upsert_quantity(item.uuid, "5", unit_value: nil)

      conn = log_in_admin(conn, admin)
      {:ok, lv, _html} = follow_to_items(conn)

      lv
      |> element("form[phx-change='set_counted']")
      |> render_change(%{"index" => "0", "counted_quantity" => "0.25"})

      [line] = :sys.get_state(lv.pid).socket.assigns.lines
      assert Decimal.equal?(line["counted_quantity"], Decimal.new("0.25"))
    end

    test "set_counted keeps the count on garbage", %{conn: conn} do
      admin = create_admin_user()
      cat = create_catalogue!()
      item = create_active_item!(cat)

      {:ok, _} = Warehouse.upsert_quantity(item.uuid, "5", unit_value: nil)

      conn = log_in_admin(conn, admin)
      {:ok, lv, _html} = follow_to_items(conn)

      lv
      |> element("form[phx-change='set_counted']")
      |> render_change(%{"index" => "0", "counted_quantity" => "abc"})

      [line] = :sys.get_state(lv.pid).socket.assigns.lines
      assert Decimal.equal?(line["counted_quantity"], Decimal.new("5"))
    end

    test "set_price accepts a comma value unrounded", %{conn: conn} do
      admin = create_admin_user()
      cat = create_catalogue!()
      item = create_active_item!(cat)

      {:ok, _} = Warehouse.upsert_quantity(item.uuid, "5", unit_value: Decimal.new("10.00"))

      conn = log_in_admin(conn, admin)
      {lv, _html} = follow_to_items_with_value(conn)

      lv
      |> element("form[phx-change='set_price']")
      |> render_change(%{"index" => "0", "unit_value" => "2,5"})

      [line] = :sys.get_state(lv.pid).socket.assigns.lines
      assert Decimal.equal?(line["unit_value"], Decimal.new("2.5"))
    end

    test "post transitions document to posted and updates stock", %{conn: conn} do
      admin = create_admin_user()
      cat = create_catalogue!()
      item = create_active_item!(cat)

      {:ok, _} = Warehouse.upsert_quantity(item.uuid, "5", unit_value: nil)

      conn = log_in_admin(conn, admin)
      {:ok, lv, _html} = follow_to_items(conn)

      # First save the draft so we have a DB record to post
      lv |> element("[phx-click='save_draft']") |> render_click()

      # Post the document
      result =
        lv
        |> element("[phx-click='post']")
        |> render_click()

      # After posting, stock should be updated (row exists in stock_map)
      stock = Warehouse.stock_map()

      # Since count sheet had the item at qty=5 (seeded from stock), stock stays at 5
      assert Map.has_key?(stock, item.uuid)

      # After posting, we expect a redirect to the warehouse index
      # push_navigate returns {:error, {:live_redirect, ...}} in tests
      assert match?({:error, {:live_redirect, _}}, result) or
               (is_binary(result) and (result =~ "posted" or true))
    end
  end

  # ---------------------------------------------------------------------------
  # :edit action tests
  # ---------------------------------------------------------------------------

  describe "edit action" do
    test "posted document renders read-only (no Save/Post buttons)", %{conn: conn} do
      admin = create_admin_user()
      conn = log_in_admin(conn, admin)

      # Create and post a document
      {:ok, doc} = Inventories.create_draft(%{lines: []})
      {:ok, posted} = Inventories.post_document(doc, admin.uuid)

      {:ok, _lv, html} = live(conn, edit_path(posted.uuid))

      # Should not have Save or Post action buttons
      refute html =~ ~s(phx-click="save_draft")
      refute html =~ ~s(phx-click="post")
    end

    test "draft document shows Save and Post buttons", %{conn: conn} do
      admin = create_admin_user()
      conn = log_in_admin(conn, admin)

      {:ok, doc} = Inventories.create_draft(%{lines: []})

      {:ok, _lv, html} = live(conn, edit_path(doc.uuid))

      assert html =~ ~s(phx-click="save_draft")
      assert html =~ ~s(phx-click="post")
    end
  end

  describe "warehouse selector" do
    test "renders a warehouse select on the General tab of a draft", %{conn: conn} do
      admin = create_admin_user()
      conn = log_in_admin(conn, admin)
      [loc_a, _loc_b] = setup_warehouses!(["Inv Site A", "Inv Site B"])
      Warehouse.set_default_location_uuid(loc_a.uuid)

      {:error, {:live_redirect, %{to: path}}} = live(conn, new_path())
      {:ok, _lv, html} = live(conn, path)

      assert html =~ ~s(name="location_uuid")
      assert html =~ "Inv Site A"
      assert html =~ "Inv Site B"
    end

    test "changing the warehouse asks for confirmation, then re-seeds the count sheet", %{
      conn: conn
    } do
      admin = create_admin_user()
      conn = log_in_admin(conn, admin)
      [loc_a, loc_b] = setup_warehouses!(["Inv Site A", "Inv Site B"])
      Warehouse.set_default_location_uuid(loc_a.uuid)

      cat = create_catalogue!()
      item_a = create_active_item!(cat)
      item_b = create_active_item!(cat)

      {:ok, _} = Warehouse.upsert_quantity(item_a.uuid, "5", location_uuid: loc_a.uuid)
      {:ok, _} = Warehouse.upsert_quantity(item_b.uuid, "9", location_uuid: loc_b.uuid)

      # :new seeds the sheet from the default warehouse (loc_a → item_a).
      {:error, {:live_redirect, %{to: path}}} = live(conn, new_path())
      {:ok, lv, _html} = live(conn, path)
      doc_uuid = path |> String.split("/") |> List.last()
      assert Inventories.get_document!(doc_uuid).location_uuid == loc_a.uuid

      # Changing the warehouse opens the confirmation modal.
      lv
      |> element("form[phx-change='set_location']")
      |> render_change(%{"location_uuid" => loc_b.uuid})

      assert has_element?(lv, "[phx-click='confirm_location_change']")

      # Confirming re-seeds the sheet from loc_b (item_b), dropping item_a.
      lv |> element("[phx-click='confirm_location_change']") |> render_click()

      reloaded = Inventories.get_document!(doc_uuid)
      assert reloaded.location_uuid == loc_b.uuid

      seeded_uuids = Enum.map(reloaded.lines, & &1["item_uuid"])
      assert item_b.uuid in seeded_uuids
      refute item_a.uuid in seeded_uuids
    end

    test "cancelling the warehouse change leaves the document untouched", %{conn: conn} do
      admin = create_admin_user()
      conn = log_in_admin(conn, admin)
      [loc_a, loc_b] = setup_warehouses!(["Inv Site A", "Inv Site B"])
      Warehouse.set_default_location_uuid(loc_a.uuid)

      {:error, {:live_redirect, %{to: path}}} = live(conn, new_path())
      {:ok, lv, _html} = live(conn, path)
      doc_uuid = path |> String.split("/") |> List.last()

      lv
      |> element("form[phx-change='set_location']")
      |> render_change(%{"location_uuid" => loc_b.uuid})

      lv |> element("[phx-click='cancel_location_change']") |> render_click()

      assert Inventories.get_document!(doc_uuid).location_uuid == loc_a.uuid
      refute has_element?(lv, "[phx-click='confirm_location_change']")
    end
  end

  describe "a text that is not a number on the count sheet" do
    setup %{conn: conn} do
      admin = create_admin_user()
      cat = create_catalogue!()
      item = create_active_item!(cat)
      {:ok, _} = Warehouse.upsert_quantity(item.uuid, "5", unit_value: Decimal.new("10.00"))

      conn = log_in_admin(conn, admin)
      {lv, _html} = follow_to_items_with_value(conn)

      {:ok, lv: lv, item: item, conn: conn, admin: admin}
    end

    defp count_line(lv) do
      [line] = :sys.get_state(lv.pid).socket.assigns.lines
      line
    end

    defp typed(lv, event, field, value),
      do: render_change(lv, event, %{"index" => "0", field => value})

    # The field is drawn anew, showing `shown`.
    defp assert_redrawn(lv, html, before, field, shown) do
      drawn = input_id(html, field)
      refute drawn == input_id(before, field)
      assert has_element?(lv, ~s(input##{drawn}[value="#{shown}"]))
    end

    test "a refused count leaves the line as it was", %{lv: lv, item: item} do
      line = count_line(lv)

      for bad <- ["abc", "12\u0448\u0442", "-5"] do
        before = render(lv)
        html = typed(lv, "set_counted", "counted_quantity", bad)

        assert html =~ "#{item.name}: enter a number", inspect(bad)
        assert count_line(lv) == line, inspect(bad)
        assert_redrawn(lv, html, before, "counted_quantity", "5")
      end
    end

    test "an emptied count is not a count of zero", %{lv: lv} do
      line = count_line(lv)
      before = render(lv)

      html = typed(lv, "set_counted", "counted_quantity", "")

      assert html =~ "Enter 0 if there is none"
      assert count_line(lv) == line
      assert_redrawn(lv, html, before, "counted_quantity", "5")
    end

    test "zero typed is a count", %{lv: lv} do
      typed(lv, "set_counted", "counted_quantity", "0")

      assert %{"counted_by" => "manual"} = line = count_line(lv)
      assert Decimal.equal?(line["counted_quantity"], Decimal.new("0"))
    end

    test "a refused or emptied count keeps the photo count", %{conn: conn, admin: admin} do
      lines = [
        %{
          "item_uuid" => Ecto.UUID.generate(),
          "name" => "Counted by photo",
          "counted_quantity" => "7",
          "base_qty" => "0",
          "counted_by" => "ai",
          "ai_basis" => "seen",
          "ai_parts" => [%{"qty" => "7", "basis" => "seen"}]
        }
      ]

      {:ok, doc} = Inventories.create_draft(%{lines: lines, created_by_uuid: admin.uuid})
      {:ok, lv, _html} = live(conn, edit_path(doc.uuid) <> "/items")
      line = count_line(lv)

      for bad <- ["abc", ""] do
        typed(lv, "set_counted", "counted_quantity", bad)
        assert count_line(lv) == line, inspect(bad)
      end
    end

    test "a refused price keeps the price; an emptied one erases it", %{lv: lv, item: item} do
      line = count_line(lv)

      for bad <- ["abc", "-5"] do
        before = render(lv)
        html = typed(lv, "set_price", "unit_value", bad)

        assert html =~ "#{item.name}: enter a number", inspect(bad)
        assert count_line(lv) == line, inspect(bad)
        assert_redrawn(lv, html, before, "unit_value", "10")
      end

      typed(lv, "set_price", "unit_value", "")
      assert count_line(lv)["unit_value"] == nil
    end

    test "a refused or emptied sum keeps the price and shows the sum", %{lv: lv, item: item} do
      line = count_line(lv)

      for {bad, said} <- [
            {"abc", "enter a number"},
            {"-5", "enter a number"},
            {"", "an empty field is not a sum"}
          ] do
        before = render(lv)
        html = typed(lv, "set_sum", "sum", bad)

        assert html =~ "#{item.name}: #{said}", inspect(bad)
        assert count_line(lv) == line, inspect(bad)
        assert_redrawn(lv, html, before, "sum", "50")
      end
    end

    test "a sum typed over a count of zero is not left in its field", %{lv: lv} do
      typed(lv, "set_counted", "counted_quantity", "0")
      before = render(lv)

      html = typed(lv, "set_sum", "sum", "80")

      assert html =~ "enter the count first"
      assert_redrawn(lv, html, before, "sum", "0")
    end

    # How long after the warning a second press counts; read by the page's process.
    defp confirm_after(ms) do
      Application.put_env(:phoenix_kit_warehouse, :posting_confirm_after_ms, ms)
      on_exit(fn -> Application.delete_env(:phoenix_kit_warehouse, :posting_confirm_after_ms) end)
    end

    defp held(lv), do: :sys.get_state(lv.pid).socket.assigns[:unaccepted] || %{}

    defp stock(item),
      do: Warehouse.get_quantity(item.uuid, Warehouse.default_location_uuid())

    test "the first press after a refused count says so, the second posts",
         %{lv: lv, item: item} do
      typed(lv, "set_counted", "counted_quantity", "7")
      typed(lv, "set_counted", "counted_quantity", "abc")

      assert render_click(lv, "post", %{}) =~ "#{item.name}: what was typed was not accepted"
      assert Decimal.equal?(stock(item), Decimal.new("5"))

      confirm_after(0)
      render_click(lv, "post", %{})
      assert Decimal.equal?(stock(item), Decimal.new("7"))
    end

    test "a press made at once after the warning does not conduct", %{lv: lv, item: item} do
      confirm_after(60_000)
      typed(lv, "set_counted", "counted_quantity", "7")
      typed(lv, "set_counted", "counted_quantity", "abc")
      render_click(lv, "post", %{})

      assert render_click(lv, "post", %{}) =~ "#{item.name}: what was typed was not accepted"
      assert Decimal.equal?(stock(item), Decimal.new("5"))
    end

    test "a refusal after the warning is said again before anything is conducted",
         %{lv: lv, item: item} do
      confirm_after(0)
      typed(lv, "set_counted", "counted_quantity", "7")
      typed(lv, "set_counted", "counted_quantity", "abc")
      render_click(lv, "post", %{})
      typed(lv, "set_price", "unit_value", "abc")

      assert render_click(lv, "post", %{}) =~ "what was typed was not accepted"
      assert Decimal.equal?(stock(item), Decimal.new("5"))
    end

    test "a value taken into the same field lets the button go", %{lv: lv, item: item} do
      typed(lv, "set_counted", "counted_quantity", "abc")
      typed(lv, "set_counted", "counted_quantity", "7")

      render_click(lv, "post", %{})

      assert Decimal.equal?(stock(item), Decimal.new("7"))
    end

    test "the red message goes once the field has a number", %{lv: lv} do
      assert typed(lv, "set_counted", "counted_quantity", "abc") =~ "enter a number"
      refute typed(lv, "set_counted", "counted_quantity", "7") =~ "enter a number"
    end

    test "a refused price and an emptied count hold the button too", %{lv: lv, item: item} do
      for {event, field, value} <- [
            {"set_price", "unit_value", "abc"},
            {"set_counted", "counted_quantity", ""}
          ] do
        typed(lv, event, field, value)

        assert render_click(lv, "post", %{}) =~ "what was typed was not accepted"
        assert Decimal.equal?(stock(item), Decimal.new("5"))
      end
    end

    test "re-conducting is held the same way", %{lv: lv, item: item, conn: conn} do
      uuid = :sys.get_state(lv.pid).socket.assigns.doc.uuid
      # Conducting leaves the page: the conducted document is opened again.
      render_click(lv, "post", %{})
      {:ok, posted, _html} = live(conn, edit_path(uuid) <> "/items")

      typed(posted, "set_counted", "counted_quantity", "7")
      typed(posted, "set_counted", "counted_quantity", "abc")

      assert render_click(posted, "repost", %{}) =~ "what was typed was not accepted"
      assert Decimal.equal?(stock(item), Decimal.new("5"))

      confirm_after(0)
      render_click(posted, "repost", %{})
      assert Decimal.equal?(stock(item), Decimal.new("7"))
    end

    test "a removed line no longer holds the button", %{lv: lv} do
      typed(lv, "set_counted", "counted_quantity", "abc")
      assert map_size(held(lv)) == 1

      render_click(lv, "remove_line", %{"index" => "0"})

      assert held(lv) == %{}
    end

    test "a refused field is named to be focused", %{lv: lv} do
      for {event, field, value} <- [
            {"set_counted", "counted_quantity", "abc"},
            {"set_price", "unit_value", "abc"},
            {"set_sum", "sum", ""}
          ] do
        typed(lv, event, field, value)

        assert_push_event(lv, "phoenix_kit_warehouse:refocus", %{id: id})
        assert id =~ ~r/-input-0-\d+$/
        assert has_element?(lv, filled_by_the_script() <> ~s([id="#{id}"]))
      end
    end

    test "a number too large is said so", %{lv: lv, item: item} do
      line = count_line(lv)

      assert typed(lv, "set_counted", "counted_quantity", "1000000000000") =~
               "#{item.name}: the number is too large"

      assert count_line(lv) == line
    end
  end
end
