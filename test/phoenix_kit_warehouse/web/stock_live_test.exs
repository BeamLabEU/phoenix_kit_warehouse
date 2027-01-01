defmodule PhoenixKitWarehouse.Web.StockLiveTest do
  use PhoenixKitWarehouse.LiveCase, async: false
  import Phoenix.LiveViewTest

  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Roles
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitCatalogue.Catalogue
  alias PhoenixKitLocations.Locations
  alias PhoenixKitWarehouse.MinStockSettings
  alias PhoenixKitWarehouse.StockLedger
  alias PhoenixKitWarehouse.SupplierOrders
  alias PhoenixKitWarehouse.Web.Components.WarehouseBrowser
  alias PhoenixKitWarehouse.Web.StockLive

  defp email, do: "wh-#{System.unique_integer([:positive])}@example.com"

  defp admin do
    {:ok, u} =
      Auth.register_user(%{
        "email" => email(),
        "password" => "password123456789",
        "first_name" => "W",
        "last_name" => "A"
      })

    {:ok, u} = Auth.admin_confirm_user(u)
    {:ok, _} = Roles.promote_to_admin(u)
    Auth.get_user!(u.uuid)
  end

  defp login(conn, u) do
    t = Auth.generate_user_session_token(u)
    conn |> Plug.Test.init_test_session(%{}) |> Plug.Conn.put_session(:user_token, t)
  end

  defp path, do: Routes.path("/admin/warehouse")

  defp create_catalogue! do
    {:ok, cat} =
      Catalogue.create_catalogue(%{
        name: "Stock Scope Test #{System.unique_integer([:positive])}"
      })

    cat
  end

  defp create_item!(cat, name) do
    {:ok, item} =
      Catalogue.create_item(%{
        name: name,
        catalogue_uuid: cat.uuid,
        base_price: "10.00",
        status: "active",
        sku: "SK-#{System.unique_integer([:positive])}"
      })

    item
  end

  # Creates real Location records tagged with a fresh warehouse LocationType and
  # marks that type as the warehouse type. The per-test sandbox rolls both the
  # rows and the setting back, so no manual cleanup is needed.
  defp setup_warehouses!(names) do
    {:ok, type} =
      Locations.create_location_type(%{
        name: "Stock WH Type #{System.unique_integer([:positive])}"
      })

    locations =
      Enum.map(names, fn name ->
        {:ok, loc} = Locations.create_location(%{name: name, status: "active"})
        Locations.sync_location_types(loc.uuid, [type.uuid])
        loc
      end)

    StockLedger.set_warehouse_location_type_uuid(type.uuid)
    locations
  end

  test "default view is grouped — no parity toolbar", %{conn: conn} do
    {:ok, _lv, html} = live(login(conn, admin()), path())
    refute html =~ ~s(phx-click="show_column_modal")
  end

  test "switching to flat reveals the parity toolbar and persists the choice", %{conn: conn} do
    a = admin()
    {:ok, lv, _} = live(login(conn, a), path())
    html = render_click(element(lv, ~s([phx-click="set_stock_view"][phx-value-view="flat"])))
    assert html =~ ~s(phx-change="search")
    assert html =~ ~s(phx-click="show_column_modal")

    cfg = PhoenixKitWarehouse.ViewConfigs.get_view_config(a.uuid, "warehouse_stock")
    assert Map.get(cfg, "stock_view") == "flat"

    # persisted: a fresh mount opens directly in flat
    {:ok, _lv2, html2} = live(login(conn, a), path())
    assert html2 =~ ~s(phx-click="show_column_modal")
  end

  test "column modal save persists columns under warehouse_stock", %{conn: conn} do
    a = admin()
    {:ok, lv, _} = live(login(conn, a), path())
    render_click(element(lv, ~s([phx-click="set_stock_view"][phx-value-view="flat"])))
    render_click(lv, "add_column", %{"column_id" => "sku"})

    render_click(lv, "update_table_columns", %{
      "column_order" => "item,catalogue,quantity,total_value,sku"
    })

    cfg = PhoenixKitWarehouse.ViewConfigs.get_view_config(a.uuid, "warehouse_stock")
    assert "sku" in Map.get(cfg, "columns", [])
  end

  describe "a reconnect" do
    test "saves a warehouse picked meanwhile, not the one the page only showed", %{conn: conn} do
      a = admin()
      [loc_a, loc_b] = setup_warehouses!(["Stock Scope A", "Stock Scope B"])
      {:ok, lv, _html} = live(login(conn, a), path())

      form = "#stock-warehouse-scope"
      assert has_element?(lv, ~s(#{form}[phx-auto-recover="recover_warehouse_scope"]))
      assert has_element?(lv, ~s(#{form} input[type="hidden"][name="shown"][value=""]))

      saved = fn ->
        PhoenixKitWarehouse.ViewConfigs.get_view_config(a.uuid, "warehouse_stock")
        |> Map.get("warehouse_scope")
      end

      # Chosen in another tab while this page was disconnected.
      {:ok, _} =
        PhoenixKitWarehouse.ViewConfigs.merge_view_config(a.uuid, "warehouse_stock", %{
          "warehouse_scope" => loc_b.uuid
        })

      refute render(lv) =~ ~r/id="stock-warehouse-scope-select\d/

      render_hook(lv, "recover_warehouse_scope", %{"location_uuid" => "", "shown" => ""})
      assert saved.() == loc_b.uuid

      # Drawn anew: a focused select would keep the old page's choice otherwise.
      assert render(lv) =~ ~r/id="stock-warehouse-scope-select\d/

      # A page opened before the form carried "shown".
      render_hook(lv, "recover_warehouse_scope", %{"location_uuid" => loc_a.uuid})
      assert saved.() == loc_b.uuid

      render_hook(lv, "recover_warehouse_scope", %{"location_uuid" => loc_a.uuid, "shown" => ""})
      assert saved.() == loc_a.uuid
    end

    test "draws a warehouse that could not be saved back to the saved one", %{conn: conn} do
      a = admin()
      [loc_a] = setup_warehouses!(["Stock Scope A"])

      # The saved view is one setting of limited length: this one leaves no room
      # for a warehouse.
      {:ok, _} =
        PhoenixKitWarehouse.ViewConfigs.merge_view_config(a.uuid, "warehouse_stock", %{
          "filler" => String.duplicate("a", 975)
        })

      {:ok, lv, _html} = live(login(conn, a), path())

      saved = fn ->
        PhoenixKitWarehouse.ViewConfigs.get_view_config(a.uuid, "warehouse_stock")
        |> Map.get("warehouse_scope")
      end

      select = "#stock-warehouse-scope-select"
      assert has_element?(lv, select)

      html =
        lv
        |> element("#stock-warehouse-scope")
        |> render_change(%{"location_uuid" => loc_a.uuid, "shown" => ""})

      assert html =~ "Failed to change warehouse"
      assert saved.() == nil

      # Drawn anew with the saved choice, so a reconnect has nothing to send.
      refute has_element?(lv, select)
      assert html =~ ~r/id="stock-warehouse-scope-select\d/
      assert has_element?(lv, ~s(#stock-warehouse-scope input[name="shown"][value=""]))
      refute has_element?(lv, ~s(#stock-warehouse-scope option[value="#{loc_a.uuid}"][selected]))

      render_hook(lv, "recover_warehouse_scope", %{"location_uuid" => "", "shown" => ""})
      assert saved.() == nil
    end

    test "refuses a minimum that is not a number; an emptied one is zero", %{conn: conn} do
      cat = create_catalogue!()
      item = create_item!(cat, "Alpha Widget")
      {:ok, _} = StockLedger.upsert_quantity(item.uuid, "4")
      {:ok, _} = MinStockSettings.set_min_quantity(item.uuid, "5")

      user = admin()
      {:ok, lv, _html} = live(login(conn, user), path())
      render_click(element(lv, ~s([phx-click="set_stock_view"][phx-value-view="flat"])))
      add_flat_column(lv, "min_quantity", "item,catalogue,quantity,total_value,min_quantity")

      type = fn value ->
        lv
        |> element("#stock-min-form-#{item.uuid}")
        |> render_change(%{"item_uuid" => item.uuid, "min_quantity" => value})
      end

      stored? = fn value ->
        Decimal.equal?(MinStockSettings.get_min_quantity(item.uuid), Decimal.new(value))
      end

      for bad <- ["abc", "12\u0448\u0442"] do
        assert type.(bad) =~ "Alpha Widget: enter a number", inspect(bad)
        assert stored?.("5"), inspect(bad)
      end

      # During recovery: nothing written, one general message.
      {:ok, other_tab, _html} = live(login(conn, user), path())

      html =
        render_hook(other_tab, "recover_min_quantity", %{
          "item_uuid" => item.uuid,
          "min_quantity" => "abc",
          "shown" => "5"
        })

      assert html =~ "Some minimum quantities were not restored"
      refute html =~ "enter a number"
      assert stored?.("5")

      type.("")
      assert stored?.("0")
    end

    test "draws a refused minimum back to the saved one, in its row only", %{conn: conn} do
      cat = create_catalogue!()
      item = create_item!(cat, "Alpha Widget")
      other = create_item!(cat, "Beta Widget")
      {:ok, _} = StockLedger.upsert_quantity(item.uuid, "4")
      {:ok, _} = StockLedger.upsert_quantity(other.uuid, "4")
      {:ok, _} = MinStockSettings.set_min_quantity(item.uuid, "5")

      {:ok, lv, _html} = live(login(conn, admin()), path())
      render_click(element(lv, ~s([phx-click="set_stock_view"][phx-value-view="flat"])))
      add_flat_column(lv, "min_quantity", "item,catalogue,quantity,total_value,min_quantity")

      input_id = fn uuid ->
        Regex.run(~r/id="(stock-min-#{uuid}\d*)"/, render(lv)) |> List.last()
      end

      type = fn value ->
        lv
        |> element("#stock-min-form-#{item.uuid}")
        |> render_change(%{"item_uuid" => item.uuid, "min_quantity" => value})
      end

      stored? = fn value ->
        Decimal.equal?(MinStockSettings.get_min_quantity(item.uuid), Decimal.new(value))
      end

      first = input_id.(item.uuid)
      neighbour = input_id.(other.uuid)

      assert type.("-1") =~ "Alpha Widget: enter a number"
      assert stored?.("5")
      second = input_id.(item.uuid)
      refute second == first
      assert has_element?(lv, ~s(##{second}[value="5"]))
      assert input_id.(other.uuid) == neighbour

      # An accepted value leaves the field alone.
      type.("8")
      assert stored?.("8")
      assert input_id.(item.uuid) == second

      # A refusal during recovery draws it anew too.
      render_hook(lv, "recover_min_quantity", %{
        "item_uuid" => item.uuid,
        "min_quantity" => "-2",
        "shown" => "8"
      })

      assert stored?.("8")
      refute input_id.(item.uuid) == second
    end

    test "writes a minimum the person changed, not one the page only showed", %{conn: conn} do
      cat = create_catalogue!()
      item = create_item!(cat, "Alpha Widget")
      {:ok, _} = StockLedger.upsert_quantity(item.uuid, "4")

      {:ok, lv, _html} = live(login(conn, admin()), path())
      render_click(element(lv, ~s([phx-click="set_stock_view"][phx-value-view="flat"])))
      add_flat_column(lv, "min_quantity", "item,catalogue,quantity,total_value,min_quantity")

      form = "#stock-min-form-#{item.uuid}"
      assert has_element?(lv, ~s(#{form}[phx-auto-recover="recover_min_quantity"]))
      assert has_element?(lv, ~s(#{form} input[type="hidden"][name="shown"][value="0"]))

      # Set elsewhere while this page was disconnected.
      {:ok, _} = MinStockSettings.set_min_quantity(item.uuid, "7")

      untouched = %{"item_uuid" => item.uuid, "min_quantity" => "0", "shown" => "0"}
      render_hook(lv, "recover_min_quantity", untouched)
      assert Decimal.equal?(MinStockSettings.get_min_quantity(item.uuid), Decimal.new("7"))

      typed = %{untouched | "min_quantity" => "3"}
      render_hook(lv, "recover_min_quantity", typed)
      assert Decimal.equal?(MinStockSettings.get_min_quantity(item.uuid), Decimal.new("3"))
    end

    test "writes nothing for a field nobody typed a new number into", %{conn: conn} do
      cat = create_catalogue!()
      item = create_item!(cat, "Alpha Widget")
      {:ok, _} = StockLedger.upsert_quantity(item.uuid, "4")
      {:ok, _} = MinStockSettings.set_min_quantity(item.uuid, "7")

      {:ok, lv, _html} = live(login(conn, admin()), path())

      for {field, shown} <- [
            # focusing a zero clears it, with nothing typed
            {"", "0"},
            {"", "5"},
            {"5,0", "5"},
            {"abc", "5"}
          ] do
        render_hook(lv, "recover_min_quantity", %{
          "item_uuid" => item.uuid,
          "min_quantity" => field,
          "shown" => shown
        })

        assert Decimal.equal?(MinStockSettings.get_min_quantity(item.uuid), Decimal.new("7")),
               "#{inspect(field)} over shown #{inspect(shown)} was written"
      end

      # A page opened before the form carried "shown".
      render_hook(lv, "recover_min_quantity", %{"item_uuid" => item.uuid, "min_quantity" => "5"})
      assert Decimal.equal?(MinStockSettings.get_min_quantity(item.uuid), Decimal.new("7"))
    end

    test "draws a field anew when the stored minimum is not what the old page had", %{conn: conn} do
      cat = create_catalogue!()
      item = create_item!(cat, "Alpha Widget")
      {:ok, _} = StockLedger.upsert_quantity(item.uuid, "4")
      {:ok, _} = MinStockSettings.set_min_quantity(item.uuid, "10")

      conn = login(conn, admin())
      {:ok, lv, _html} = live(conn, path())
      render_click(element(lv, ~s([phx-click="set_stock_view"][phx-value-view="flat"])))
      add_flat_column(lv, "min_quantity", "item,catalogue,quantity,total_value,min_quantity")

      input_id = fn lv ->
        [[_, id]] = Regex.scan(~r/id="(stock-min-#{item.uuid}\d*)"/, render(lv))
        id
      end

      recover = fn lv, fields ->
        render_hook(lv, "recover_min_quantity", Map.put(fields, "item_uuid", item.uuid))
      end

      first = input_id.(lv)
      recover.(lv, %{"min_quantity" => "10", "shown" => "10"})
      assert input_id.(lv) == first

      # Set elsewhere while the connection is down. The page opened after it is
      # drawn from the new number, but a focused field keeps the old one while
      # "shown" follows the stored one, unless it is drawn anew.
      {:ok, _} = MinStockSettings.set_min_quantity(item.uuid, "55")
      {:ok, lv, _html} = live(conn, path())
      first = input_id.(lv)
      recover.(lv, %{"min_quantity" => "10", "shown" => "10"})
      second = input_id.(lv)
      refute second == first
      assert has_element?(lv, ~s(input[id="#{second}"][value="55"]))
      refute has_element?(lv, filled_by_the_script())
      assert Decimal.equal?(MinStockSettings.get_min_quantity(item.uuid), Decimal.new("55"))

      # The same for a zero cleared by focus.
      recover.(lv, %{"min_quantity" => "", "shown" => "0"})
      third = input_id.(lv)
      refute third in [first, second]
      refute has_element?(lv, filled_by_the_script())
      assert Decimal.equal?(MinStockSettings.get_min_quantity(item.uuid), Decimal.new("55"))

      # A typed number is written and the field is left alone, also over a rebuild
      # of the rows.
      recover.(lv, %{"min_quantity" => "12", "shown" => "55"})
      assert input_id.(lv) == third
      assert Decimal.equal?(MinStockSettings.get_min_quantity(item.uuid), Decimal.new("12"))

      recover.(lv, %{"min_quantity" => "12"})
      assert input_id.(lv) == third
      recover.(lv, %{"min_quantity" => "13"})
      refute input_id.(lv) == third
      assert Decimal.equal?(MinStockSettings.get_min_quantity(item.uuid), Decimal.new("12"))
    end

    test "does not let a person without the right write a minimum" do
      item = Ecto.UUID.generate()

      socket = %Phoenix.LiveView.Socket{
        assigns: %{__changed__: %{}, flash: %{}, admin?: false, min_redraw: %{}}
      }

      {:noreply, socket} =
        StockLive.handle_event(
          "recover_min_quantity",
          %{"item_uuid" => item, "min_quantity" => "3", "shown" => "0"},
          socket
        )

      assert socket.assigns.flash["error"] == "Not authorized"
      assert Decimal.equal?(MinStockSettings.get_min_quantity(item), Decimal.new("0"))
      # The refused number does not stay in the field.
      assert Map.has_key?(socket.assigns.min_redraw, item)
    end
  end

  describe "warehouse scope selector" do
    test "a saved warehouse that is no longer one stays selected, not shown as All", %{
      conn: conn
    } do
      a = admin()
      setup_warehouses!(["Stock Scope A"])
      gone = Ecto.UUID.generate()

      {:ok, _} =
        PhoenixKitWarehouse.ViewConfigs.merge_view_config(a.uuid, "warehouse_stock", %{
          "warehouse_scope" => gone
        })

      {:ok, lv, _html} = live(login(conn, a), path())

      assert has_element?(
               lv,
               ~s(#stock-warehouse-scope option[value="#{gone}"][selected]),
               "Deleted warehouse"
             )
    end

    test "a former warehouse leaves the list once another one is chosen", %{conn: conn} do
      a = admin()
      [loc_a] = setup_warehouses!(["Stock Scope A"])
      gone = Ecto.UUID.generate()

      {:ok, _} =
        PhoenixKitWarehouse.ViewConfigs.merge_view_config(a.uuid, "warehouse_stock", %{
          "warehouse_scope" => gone
        })

      {:ok, lv, _html} = live(login(conn, a), path())
      former = ~s(#stock-warehouse-scope option[value="#{gone}"])
      assert has_element?(lv, former)

      lv
      |> element("#stock-warehouse-scope")
      |> render_change(%{"location_uuid" => loc_a.uuid, "shown" => gone})

      refute has_element?(lv, former)
    end

    test "a saved location that lost the warehouse type is listed by its name", %{conn: conn} do
      a = admin()
      setup_warehouses!(["Stock Scope A"])
      {:ok, former} = Locations.create_location(%{name: "Former Depot", status: "active"})

      {:ok, _} =
        PhoenixKitWarehouse.ViewConfigs.merge_view_config(a.uuid, "warehouse_stock", %{
          "warehouse_scope" => former.uuid
        })

      {:ok, lv, _html} = live(login(conn, a), path())

      assert has_element?(
               lv,
               ~s(#stock-warehouse-scope option[value="#{former.uuid}"][selected]),
               "Former Depot"
             )
    end

    test "no warehouse select when no warehouse location type is configured", %{conn: conn} do
      StockLedger.set_warehouse_location_type_uuid(nil)
      {:ok, _lv, html} = live(login(conn, admin()), path())
      refute html =~ ~s(phx-change="set_warehouse_scope")
    end

    test "renders a select with an All warehouses option plus configured warehouses", %{
      conn: conn
    } do
      [loc_a, loc_b] = setup_warehouses!(["Stock Scope A", "Stock Scope B"])

      {:ok, _lv, html} = live(login(conn, admin()), path())

      assert html =~ ~s(phx-change="set_warehouse_scope")
      assert html =~ "All warehouses"
      assert html =~ loc_a.name
      assert html =~ loc_b.name
    end

    test "selecting a warehouse scopes the Grouped view to that location's items only", %{
      conn: conn
    } do
      a = admin()
      [loc_a, loc_b] = setup_warehouses!(["Stock Scope A", "Stock Scope B"])
      cat = create_catalogue!()
      item_a = create_item!(cat, "Alpha Widget")
      item_b = create_item!(cat, "Beta Widget")

      {:ok, _} = StockLedger.upsert_quantity(item_a.uuid, "4", location_uuid: loc_a.uuid)
      {:ok, _} = StockLedger.upsert_quantity(item_b.uuid, "6", location_uuid: loc_b.uuid)

      {:ok, lv, _html} = live(login(conn, a), path())
      html = expand_stock_groups(lv)
      assert html =~ "Alpha Widget"
      assert html =~ "Beta Widget"

      html =
        lv
        |> element("form[phx-change='set_warehouse_scope']")
        |> render_change(%{"location_uuid" => loc_a.uuid})

      assert html =~ "Alpha Widget"
      refute html =~ "Beta Widget"

      cfg = PhoenixKitWarehouse.ViewConfigs.get_view_config(a.uuid, "warehouse_stock")
      assert Map.get(cfg, "warehouse_scope") == loc_a.uuid

      # persisted: a fresh mount opens already scoped to loc_a
      {:ok, lv2, _html} = live(login(conn, a), path())
      html2 = expand_stock_groups(lv2)
      assert html2 =~ "Alpha Widget"
      refute html2 =~ "Beta Widget"
    end

    test "the flat view reflects the same warehouse scope as the grouped view", %{conn: conn} do
      a = admin()
      [loc_a, loc_b] = setup_warehouses!(["Stock Scope A", "Stock Scope B"])
      cat = create_catalogue!()
      item_a = create_item!(cat, "Alpha Widget")
      item_b = create_item!(cat, "Beta Widget")

      {:ok, _} = StockLedger.upsert_quantity(item_a.uuid, "4", location_uuid: loc_a.uuid)
      {:ok, _} = StockLedger.upsert_quantity(item_b.uuid, "6", location_uuid: loc_b.uuid)

      {:ok, lv, _html} = live(login(conn, a), path())

      lv
      |> element("form[phx-change='set_warehouse_scope']")
      |> render_change(%{"location_uuid" => loc_b.uuid})

      html = render_click(element(lv, ~s([phx-click="set_stock_view"][phx-value-view="flat"])))

      assert html =~ "Beta Widget"
      refute html =~ "Alpha Widget"
    end

    test "choosing All warehouses again clears the scope and restores every item", %{conn: conn} do
      a = admin()
      [loc_a, loc_b] = setup_warehouses!(["Stock Scope A", "Stock Scope B"])
      cat = create_catalogue!()
      item_a = create_item!(cat, "Alpha Widget")
      item_b = create_item!(cat, "Beta Widget")

      {:ok, _} = StockLedger.upsert_quantity(item_a.uuid, "4", location_uuid: loc_a.uuid)
      {:ok, _} = StockLedger.upsert_quantity(item_b.uuid, "6", location_uuid: loc_b.uuid)

      {:ok, lv, _html} = live(login(conn, a), path())
      expand_stock_groups(lv)

      lv
      |> element("form[phx-change='set_warehouse_scope']")
      |> render_change(%{"location_uuid" => loc_a.uuid})

      html =
        lv
        |> element("form[phx-change='set_warehouse_scope']")
        |> render_change(%{"location_uuid" => ""})

      assert html =~ "Alpha Widget"
      assert html =~ "Beta Widget"

      cfg = PhoenixKitWarehouse.ViewConfigs.get_view_config(a.uuid, "warehouse_stock")
      assert Map.get(cfg, "warehouse_scope") == ""
    end
  end

  describe "search (flat view)" do
    # Regression coverage for the search handler now re-slicing the cached
    # :stock_items instead of re-querying build_stock_items/1 on every
    # keystroke — the pipeline (enrich_stock -> apply_global_search -> ...)
    # itself must still filter correctly against that cache.
    test "search filters the flat table down to matching items", %{conn: conn} do
      a = admin()
      cat = create_catalogue!()
      match = create_item!(cat, "Searchable Bolt")
      other = create_item!(cat, "Unrelated Widget")
      {:ok, _} = StockLedger.upsert_quantity(match.uuid, "3")
      {:ok, _} = StockLedger.upsert_quantity(other.uuid, "3")

      {:ok, lv, _html} = live(login(conn, a), path())
      render_click(element(lv, ~s([phx-click="set_stock_view"][phx-value-view="flat"])))

      html =
        lv
        |> element(~s(#stock-search input[name="search"]))
        |> render_change(%{"search" => "Bolt"})

      assert html =~ "Searchable Bolt"
      refute html =~ "Unrelated Widget"
    end
  end

  # ---------------------------------------------------------------------------
  # Deficit tracking (§5, full variant) — T19
  # ---------------------------------------------------------------------------

  describe "deficit tracking" do
    # Adds a column to the Flat table and persists it, same two-step sequence
    # as the "column modal save persists columns" test above.
    defp add_flat_column(lv, column_id, order_csv) do
      render_click(lv, "add_column", %{"column_id" => column_id})
      render_click(lv, "update_table_columns", %{"column_order" => order_csv})
    end

    test "inline-editing Min. quantity in the Flat view persists via MinStockSettings", %{
      conn: conn
    } do
      a = admin()
      cat = create_catalogue!()
      item = create_item!(cat, "Deficit Widget")
      {:ok, _} = StockLedger.upsert_quantity(item.uuid, "10")

      {:ok, lv, _html} = live(login(conn, a), path())
      render_click(element(lv, ~s([phx-click="set_stock_view"][phx-value-view="flat"])))
      add_flat_column(lv, "min_quantity", "item,catalogue,quantity,total_value,min_quantity")

      html =
        lv
        |> element("#stock-min-form-#{item.uuid}")
        |> render_change(%{"item_uuid" => item.uuid, "min_quantity" => "6"})

      assert Decimal.equal?(MinStockSettings.get_min_quantity(item.uuid), Decimal.new("6"))
      assert html =~ ~s(value="6")
    end

    test "inline-editing Min. quantity accepts a comma value unrounded", %{conn: conn} do
      a = admin()
      cat = create_catalogue!()
      item = create_item!(cat, "Deficit Widget")
      {:ok, _} = StockLedger.upsert_quantity(item.uuid, "10")

      {:ok, lv, _html} = live(login(conn, a), path())
      render_click(element(lv, ~s([phx-click="set_stock_view"][phx-value-view="flat"])))
      add_flat_column(lv, "min_quantity", "item,catalogue,quantity,total_value,min_quantity")

      lv
      |> element("#stock-min-form-#{item.uuid}")
      |> render_change(%{"item_uuid" => item.uuid, "min_quantity" => "1,5"})

      assert Decimal.equal?(MinStockSettings.get_min_quantity(item.uuid), Decimal.new("1.5"))
    end

    test "inline-editing Min. quantity accepts a dot value unrounded", %{conn: conn} do
      a = admin()
      cat = create_catalogue!()
      item = create_item!(cat, "Deficit Widget")
      {:ok, _} = StockLedger.upsert_quantity(item.uuid, "10")

      {:ok, lv, _html} = live(login(conn, a), path())
      render_click(element(lv, ~s([phx-click="set_stock_view"][phx-value-view="flat"])))
      add_flat_column(lv, "min_quantity", "item,catalogue,quantity,total_value,min_quantity")

      lv
      |> element("#stock-min-form-#{item.uuid}")
      |> render_change(%{"item_uuid" => item.uuid, "min_quantity" => "0.25"})

      assert Decimal.equal?(MinStockSettings.get_min_quantity(item.uuid), Decimal.new("0.25"))
    end

    test "an item below its configured minimum is badge-flagged and shown by the Deficit filter",
         %{conn: conn} do
      a = admin()
      cat = create_catalogue!()
      low_item = create_item!(cat, "Low Widget")
      ok_item = create_item!(cat, "OK Widget")
      {:ok, _} = StockLedger.upsert_quantity(low_item.uuid, "5")
      {:ok, _} = StockLedger.upsert_quantity(ok_item.uuid, "3")
      # ok_item has no configured minimum — never a deficit, however low its stock.
      {:ok, _} = MinStockSettings.set_min_quantity(low_item.uuid, "10")

      {:ok, lv, _html} = live(login(conn, a), path())
      render_click(element(lv, ~s([phx-click="set_stock_view"][phx-value-view="flat"])))

      # add_column + toggle_filter build up :temp_selected_columns /
      # :temp_active_filters; only the final update_table_columns commits
      # them to :selected_columns / :active_filters (what rendering and
      # set_filter_value actually read) — same modal flow ColumnModal drives,
      # done here in one shot instead of two (unlike add_flat_column/3 above,
      # which commits after every single column and would reset the filter
      # toggle before it's ever persisted).
      render_click(lv, "add_column", %{"column_id" => "available"})
      render_click(lv, "add_column", %{"column_id" => "deficit"})
      render_click(lv, "toggle_filter", %{"column_id" => "deficit"})

      html =
        render_click(lv, "update_table_columns", %{
          "column_order" => "item,catalogue,quantity,total_value,available,deficit"
        })

      assert html =~ "Low Widget"
      assert html =~ "OK Widget"
      assert html =~ "badge-error"

      filtered =
        lv
        |> element("form[phx-change='set_filter_value']")
        |> render_change(%{"column_id" => "deficit", "value" => "yes"})

      assert filtered =~ "Low Widget"
      refute filtered =~ "OK Widget"
    end

    test "the quantity numeric_range filter accepts a comma min value", %{conn: conn} do
      a = admin()
      cat = create_catalogue!()
      low_item = create_item!(cat, "Low Qty Widget")
      high_item = create_item!(cat, "High Qty Widget")
      {:ok, _} = StockLedger.upsert_quantity(low_item.uuid, "1")
      {:ok, _} = StockLedger.upsert_quantity(high_item.uuid, "5")

      {:ok, lv, _html} = live(login(conn, a), path())
      render_click(element(lv, ~s([phx-click="set_stock_view"][phx-value-view="flat"])))
      render_click(lv, "toggle_filter", %{"column_id" => "quantity"})

      render_click(lv, "update_table_columns", %{
        "column_order" => "item,catalogue,quantity,total_value"
      })

      html =
        lv
        |> element("form[phx-change='set_filter_value']")
        |> render_change(%{"column_id" => "quantity", "value" => %{"min" => "1,5"}})

      refute html =~ "Low Qty Widget"
      assert html =~ "High Qty Widget"
    end

    test "the Grouped view shows a warning icon next to items below their minimum", %{
      conn: conn
    } do
      a = admin()
      cat = create_catalogue!()
      item = create_item!(cat, "Grouped Deficit Widget")
      {:ok, _} = StockLedger.upsert_quantity(item.uuid, "1")
      {:ok, _} = MinStockSettings.set_min_quantity(item.uuid, "5")

      {:ok, lv, _html} = live(login(conn, a), path())
      html = expand_stock_groups(lv)

      assert html =~ "Grouped Deficit Widget"
      assert html =~ "hero-exclamation-triangle"
    end

    test "the Create supplier order button appears only on the deficit row", %{conn: conn} do
      a = admin()
      cat = create_catalogue!()
      low_item = create_item!(cat, "Deficit Button Widget")
      ok_item = create_item!(cat, "Fine Button Widget")
      {:ok, _} = StockLedger.upsert_quantity(low_item.uuid, "1")
      {:ok, _} = StockLedger.upsert_quantity(ok_item.uuid, "20")
      {:ok, _} = MinStockSettings.set_min_quantity(low_item.uuid, "5")

      {:ok, lv, _html} = live(login(conn, a), path())
      render_click(element(lv, ~s([phx-click="set_stock_view"][phx-value-view="flat"])))

      assert has_element?(
               lv,
               ~s(button[phx-click="create_supplier_order_from_deficit"][phx-value-item_uuid="#{low_item.uuid}"])
             )

      refute has_element?(
               lv,
               ~s(button[phx-click="create_supplier_order_from_deficit"][phx-value-item_uuid="#{ok_item.uuid}"])
             )
    end

    test "an item with a configured minimum but no Stock row at all still shows as a deficit",
         %{conn: conn} do
      a = admin()
      cat = create_catalogue!()
      # No StockLedger.upsert_quantity call at all — this item has never had
      # a Stock row, the sharpest possible deficit (0 available against a
      # real minimum).
      zero_item = create_item!(cat, "Never Stocked Widget")
      {:ok, _} = MinStockSettings.set_min_quantity(zero_item.uuid, "5")

      {:ok, lv, _html} = live(login(conn, a), path())
      html = render_click(element(lv, ~s([phx-click="set_stock_view"][phx-value-view="flat"])))

      assert html =~ "Never Stocked Widget"

      assert has_element?(
               lv,
               ~s(button[phx-click="create_supplier_order_from_deficit"][phx-value-item_uuid="#{zero_item.uuid}"])
             )
    end

    test "clicking Create supplier order creates a draft SO from the deficit and navigates to it",
         %{conn: conn} do
      a = admin()
      cat = create_catalogue!()
      item = create_item!(cat, "SO Deficit Widget")
      {:ok, _} = StockLedger.upsert_quantity(item.uuid, "2")
      {:ok, _} = MinStockSettings.set_min_quantity(item.uuid, "7")
      StockLedger.set_default_location_uuid(Ecto.UUID.generate())

      {:ok, lv, _html} = live(login(conn, a), path())
      render_click(element(lv, ~s([phx-click="set_stock_view"][phx-value-view="flat"])))

      assert {:error, {:live_redirect, %{to: redirect_to}}} =
               lv
               |> element(
                 ~s(button[phx-click="create_supplier_order_from_deficit"][phx-value-item_uuid="#{item.uuid}"])
               )
               |> render_click()

      assert String.contains?(redirect_to, "/admin/warehouse/supplier-orders/")

      so_uuid = redirect_to |> String.split("/") |> List.last()
      {:ok, so} = SupplierOrders.get_supplier_order(so_uuid)

      assert so.status == "draft"
      assert so.supplier_uuid == nil
      assert [line] = so.lines
      assert line["item_uuid"] == item.uuid
      assert Decimal.equal?(StockLedger.to_decimal(line["ordered_quantity"]), Decimal.new("5"))
      assert Decimal.equal?(StockLedger.to_decimal(line["on_hand_quantity"]), Decimal.new("2"))
    end
  end

  describe "group filter (Grouped view)" do
    defp create_category!(cat, name) do
      {:ok, category} = Catalogue.create_category(%{name: name, catalogue_uuid: cat.uuid})
      category
    end

    # An item with a stock balance of 1, optionally filed under `category`.
    defp stocked_item!(cat, category, name, opts \\ []) do
      {:ok, item} =
        Catalogue.create_item(%{
          name: name,
          catalogue_uuid: cat.uuid,
          category_uuid: category && category.uuid,
          base_price: "10.00",
          status: "active",
          sku: "SK-#{System.unique_integer([:positive])}"
        })

      {:ok, _} = StockLedger.upsert_quantity(item.uuid, "1", opts)
      item
    end

    defp row?(lv, item), do: has_element?(lv, ~s(tr[phx-value-uuid="#{item.uuid}"]))

    defp section(cat, category),
      do: "#stock-group-#{WarehouseBrowser.stock_group_key(cat, category)}"

    defp toggle(lv, cat, category),
      do:
        lv
        |> element("#{section(cat, category)} [phx-click='toggle_stock_group']")
        |> render_click()

    defp option?(lv, value, text),
      do: has_element?(lv, ~s(#stock-group-select option[value="#{value}"]), text)

    # Two categories (2 + 1 items) and 3 uncategorised items in one catalogue.
    defp seed_groups! do
      cat = create_catalogue!()
      bolts = create_category!(cat, "Grp Bolts")
      nuts = create_category!(cat, "Grp Nuts")

      %{
        cat: cat,
        bolts: bolts,
        nuts: nuts,
        bolt_1: stocked_item!(cat, bolts, "Grp Bolt One"),
        bolt_2: stocked_item!(cat, bolts, "Grp Bolt Two"),
        nut: stocked_item!(cat, nuts, "Grp Nut"),
        loose: Enum.map(1..3, &stocked_item!(cat, nil, "Grp Loose #{&1}"))
      }
    end

    test "lists All, No category and every category with item counts", %{conn: conn} do
      g = seed_groups!()
      {:ok, lv, _html} = live(login(conn, admin()), path())

      assert has_element?(lv, "#stock-group-filter")
      assert option?(lv, "", "(6)")
      assert option?(lv, "none", "(3)")
      assert option?(lv, g.bolts.uuid, "Grp Bolts")
      assert option?(lv, g.bolts.uuid, "(2)")
      assert option?(lv, g.nuts.uuid, "(1)")
      # one catalogue: categories are not wrapped in a per-catalogue optgroup
      refute has_element?(lv, "#stock-group-select optgroup")
    end

    test "without a group every category is listed collapsed, with its count and totals", %{
      conn: conn
    } do
      g = seed_groups!()
      {:ok, lv, _html} = live(login(conn, admin()), path())

      for category <- [g.bolts, g.nuts, nil],
          do: assert(has_element?(lv, section(g.cat, category)))

      assert has_element?(lv, section(g.cat, g.bolts), "Grp Bolts")
      assert has_element?(lv, "#{section(g.cat, g.bolts)} .badge", "2")
      assert has_element?(lv, "#{section(g.cat, g.bolts)} .tabular-nums", "2")
      assert has_element?(lv, "#{section(g.cat, g.bolts)}.collapse-close")

      for item <- [g.bolt_1, g.bolt_2, g.nut | g.loose], do: refute(row?(lv, item))
    end

    test "clicking a category header opens and closes it", %{conn: conn} do
      g = seed_groups!()
      {:ok, lv, _html} = live(login(conn, admin()), path())

      toggle(lv, g.cat, g.bolts)

      assert has_element?(lv, "#{section(g.cat, g.bolts)}.collapse-open")
      assert row?(lv, g.bolt_1) and row?(lv, g.bolt_2)
      refute row?(lv, g.nut)

      toggle(lv, g.cat, g.bolts)

      assert has_element?(lv, "#{section(g.cat, g.bolts)}.collapse-close")
      refute row?(lv, g.bolt_1)
    end

    test "the category header is a button carrying aria-expanded and aria-controls", %{
      conn: conn
    } do
      g = seed_groups!()
      {:ok, lv, _html} = live(login(conn, admin()), path())
      button = "#{section(g.cat, g.bolts)} button[type=button][phx-click='toggle_stock_group']"

      assert has_element?(lv, "#{button}[aria-expanded=false]:not([disabled])")
      refute has_element?(lv, "#{section(g.cat, g.bolts)} .collapse-title.cursor-default")
      refute has_element?(lv, "#{button}[aria-controls]")

      toggle(lv, g.cat, g.bolts)

      content_id = "#{String.replace_prefix(section(g.cat, g.bolts), "#", "")}-content"
      assert has_element?(lv, "#{button}[aria-expanded=true][aria-controls='#{content_id}']")
      assert has_element?(lv, "##{content_id}")
    end

    test "a chosen group is open and its header is not a control", %{conn: conn} do
      g = seed_groups!()
      {:ok, lv, _html} = live(login(conn, admin()), path() <> "?group=#{g.bolts.uuid}")

      assert has_element?(
               lv,
               "#{section(g.cat, g.bolts)}.collapse-open .collapse-title.cursor-default"
             )

      assert row?(lv, g.bolt_1)
      refute has_element?(lv, "#{section(g.cat, g.bolts)} button")
      refute has_element?(lv, "#{section(g.cat, g.bolts)} [aria-expanded]")
      refute has_element?(lv, "#{section(g.cat, g.bolts)} [phx-click='toggle_stock_group']")
    end

    test "the header button covers the whole title", %{conn: conn} do
      g = seed_groups!()
      {:ok, lv, _html} = live(login(conn, admin()), path())

      assert has_element?(
               lv,
               "#{section(g.cat, g.bolts)} .collapse-title.relative > button.after\\:absolute.after\\:inset-0"
             )
    end

    test "a closed category still shows how many of its items are below minimum", %{
      conn: conn
    } do
      g = seed_groups!()
      {:ok, _} = MinStockSettings.set_min_quantity(g.bolt_1.uuid, "5")
      {:ok, _} = MinStockSettings.set_min_quantity(g.bolt_2.uuid, "5")
      {:ok, lv, _html} = live(login(conn, admin()), path())

      assert has_element?(lv, "#{section(g.cat, g.bolts)}.collapse-close")
      refute row?(lv, g.bolt_1)

      count = "#{section(g.cat, g.bolts)} button .text-error"
      assert has_element?(lv, "#{count} .hero-exclamation-triangle")
      assert has_element?(lv, "#{count} .sr-only", "Below minimum stock")
      # lifted above the button's stretched ::after, so its tooltip stays hoverable
      assert has_element?(lv, "#{count}.relative.z-10[title]")

      assert lv
             |> element("#{section(g.cat, g.bolts)}-below-min")
             |> render()
             |> LazyHTML.from_fragment()
             |> LazyHTML.text()
             |> String.trim() == "2"

      refute has_element?(lv, "#{section(g.cat, g.nuts)} .hero-exclamation-triangle")
    end

    test "toggling a key that is not a section of the sheet is ignored", %{conn: conn} do
      g = seed_groups!()
      {:ok, lv, _html} = live(login(conn, admin()), path())

      render_click(lv, "toggle_stock_group", %{"key" => "no-such-section"})

      assert has_element?(lv, "#{section(g.cat, g.bolts)}.collapse-close")
      toggle(lv, g.cat, g.bolts)
      assert has_element?(lv, "#{section(g.cat, g.bolts)}.collapse-open")
    end

    test "the uncategorised block is a collapsible section too", %{conn: conn} do
      g = seed_groups!()
      {:ok, lv, _html} = live(login(conn, admin()), path())

      toggle(lv, g.cat, nil)

      assert Enum.all?(g.loose, &row?(lv, &1))
      refute row?(lv, g.bolt_1)
    end

    test "opened sections stay open across re-renders", %{conn: conn} do
      g = seed_groups!()
      {:ok, lv, _html} = live(login(conn, admin()), path())
      toggle(lv, g.cat, g.bolts)

      # Flat and back, a patch through the group picker and back
      render_click(element(lv, ~s([phx-click="set_stock_view"][phx-value-view="flat"])))
      render_click(element(lv, ~s([phx-click="set_stock_view"][phx-value-view="grouped"])))
      assert row?(lv, g.bolt_1)

      lv |> element("#stock-group-filter") |> render_change(%{"group" => g.nuts.uuid})
      lv |> element("#stock-group-filter") |> render_change(%{"group" => ""})

      assert has_element?(lv, "#{section(g.cat, g.bolts)}.collapse-open")
      assert row?(lv, g.bolt_1)
      refute row?(lv, g.nut)
    end

    test "?group=<category uuid> shows only that category", %{conn: conn} do
      g = seed_groups!()
      {:ok, lv, _html} = live(login(conn, admin()), path() <> "?group=#{g.bolts.uuid}")

      assert row?(lv, g.bolt_1)
      assert row?(lv, g.bolt_2)
      refute row?(lv, g.nut)
      refute Enum.any?(g.loose, &row?(lv, &1))
      assert has_element?(lv, ~s(#stock-group-select option[value="#{g.bolts.uuid}"][selected]))

      # a chosen group is shown open, with no toggle to close it
      assert has_element?(lv, "#{section(g.cat, g.bolts)}.collapse-open")
      refute has_element?(lv, "#{section(g.cat, g.bolts)} [phx-click='toggle_stock_group']")
    end

    test "?group=none shows only uncategorised items", %{conn: conn} do
      g = seed_groups!()
      {:ok, lv, _html} = live(login(conn, admin()), path() <> "?group=none")

      assert Enum.all?(g.loose, &row?(lv, &1))
      refute row?(lv, g.bolt_1)
      refute row?(lv, g.nut)
      assert has_element?(lv, ~s(#stock-group-select option[value="none"][selected]))
    end

    test "an unknown group falls back to showing everything", %{conn: conn} do
      g = seed_groups!()

      conn = login(conn, admin())

      for bogus <- ["garbage", Ecto.UUID.generate()] do
        {:ok, lv, _html} = live(conn, path() <> "?group=#{bogus}")

        for category <- [g.bolts, g.nuts, nil],
            do: assert(has_element?(lv, section(g.cat, category)))

        assert has_element?(lv, "#{section(g.cat, g.bolts)} [phx-click='toggle_stock_group']")
        assert has_element?(lv, ~s(#stock-group-select option[value=""][selected]))
      end
    end

    test "picking a group patches the URL and filters the sheet", %{conn: conn} do
      g = seed_groups!()
      {:ok, lv, _html} = live(login(conn, admin()), path())

      lv |> element("#stock-group-filter") |> render_change(%{"group" => g.nuts.uuid})

      assert_patch(lv, path() <> "?group=#{g.nuts.uuid}")
      assert row?(lv, g.nut)
      refute row?(lv, g.bolt_1)
      refute has_element?(lv, section(g.cat, g.bolts))

      lv |> element("#stock-group-filter") |> render_change(%{"group" => ""})

      assert_patch(lv, path())
      assert has_element?(lv, section(g.cat, g.bolts))
    end

    test "with several catalogues the categories are grouped under their catalogue", %{
      conn: conn
    } do
      g = seed_groups!()
      other = create_catalogue!()
      washers = create_category!(other, "Grp Washers")
      washer = stocked_item!(other, washers, "Grp Washer")

      {:ok, lv, _html} = live(login(conn, admin()), path())

      assert has_element?(lv, ~s(#stock-group-select optgroup[label="#{g.cat.name}"]))
      assert has_element?(lv, ~s(#stock-group-select optgroup[label="#{other.name}"]))
      assert option?(lv, washers.uuid, "(1)")
      assert option?(lv, "", "(7)")

      lv |> element("#stock-group-filter") |> render_change(%{"group" => washers.uuid})

      assert row?(lv, washer)
      refute row?(lv, g.nut)
    end

    test "an item without a catalogue is listed under an Uncategorized optgroup" do
      shelf = %{uuid: "11111111-1111-1111-1111-111111111111", name: "Shelf A"}
      bin = %{uuid: "22222222-2222-2222-2222-222222222222", name: "Loose bin"}

      entry = fn catalogue, category ->
        %{
          item: %{uuid: Ecto.UUID.generate(), catalogue: catalogue, category: category},
          quantity: Decimal.new(1),
          unit_value: nil
        }
      end

      html =
        render_component(&WarehouseBrowser.stock_group_filter/1,
          stock_items: [entry.(shelf, shelf), entry.(nil, bin)],
          locale: "en",
          group: ""
        )

      doc = LazyHTML.from_fragment(html)

      assert doc |> LazyHTML.query(~s(optgroup[label="Uncategorized"] option)) |> Enum.count() ==
               1

      assert doc |> LazyHTML.query(~s(optgroup[label="Shelf A"] option)) |> Enum.count() == 1
    end

    test "counts follow the selected warehouse", %{conn: conn} do
      [loc_a, loc_b] = setup_warehouses!(["Stock Group A", "Stock Group B"])
      cat = create_catalogue!()
      bolts = create_category!(cat, "Grp Bolts")
      in_a = stocked_item!(cat, bolts, "Grp In A", location_uuid: loc_a.uuid)
      _in_b = stocked_item!(cat, bolts, "Grp In B", location_uuid: loc_b.uuid)
      _loose_b = stocked_item!(cat, nil, "Grp Loose B", location_uuid: loc_b.uuid)

      {:ok, lv, _html} = live(login(conn, admin()), path())
      assert option?(lv, "", "(3)")
      assert option?(lv, bolts.uuid, "(2)")

      lv
      |> element("form[phx-change='set_warehouse_scope']")
      |> render_change(%{"location_uuid" => loc_a.uuid})

      assert option?(lv, "", "(1)")
      assert option?(lv, bolts.uuid, "(1)")
      refute has_element?(lv, ~s(#stock-group-select option[value="none"]))
      assert expand_stock_groups(lv) =~ "Grp In A"
      assert row?(lv, in_a)
    end

    test "a group with nothing in the selected warehouse falls back to everything", %{
      conn: conn
    } do
      [loc_a, loc_b] = setup_warehouses!(["Stock Group A", "Stock Group B"])
      cat = create_catalogue!()
      bolts = create_category!(cat, "Grp Bolts")
      nuts = create_category!(cat, "Grp Nuts")
      bolt = stocked_item!(cat, bolts, "Grp Bolt A", location_uuid: loc_a.uuid)
      _nut = stocked_item!(cat, nuts, "Grp Nut B", location_uuid: loc_b.uuid)

      {:ok, lv, _html} = live(login(conn, admin()), path() <> "?group=#{nuts.uuid}")

      lv
      |> element("form[phx-change='set_warehouse_scope']")
      |> render_change(%{"location_uuid" => loc_a.uuid})

      expand_stock_groups(lv)
      assert row?(lv, bolt)
      assert has_element?(lv, ~s(#stock-group-select option[value=""][selected]))
    end

    test "the group select is a Grouped-view control only", %{conn: conn} do
      seed_groups!()
      {:ok, lv, _html} = live(login(conn, admin()), path())

      render_click(element(lv, ~s([phx-click="set_stock_view"][phx-value-view="flat"])))

      refute has_element?(lv, "#stock-group-filter")
    end
  end

  describe "a refusal" do
    @refocus "phoenix_kit_warehouse:refocus"

    defp with_minimum(conn) do
      cat = create_catalogue!()
      item = create_item!(cat, "Alpha Widget")
      {:ok, _} = StockLedger.upsert_quantity(item.uuid, "4")
      {:ok, _} = MinStockSettings.set_min_quantity(item.uuid, "5")

      {:ok, lv, _html} = live(login(conn, admin()), path())
      render_click(element(lv, ~s([phx-click="set_stock_view"][phx-value-view="flat"])))
      add_flat_column(lv, "min_quantity", "item,catalogue,quantity,total_value,min_quantity")
      {lv, item}
    end

    # The saved view is one setting of limited length: this leaves no room.
    defp fill_view_config(user) do
      {:ok, _} =
        PhoenixKitWarehouse.ViewConfigs.merge_view_config(user.uuid, "warehouse_stock", %{
          "filler" => String.duplicate("a", 975)
        })
    end

    test "of a view that cannot be saved still changes it, and says so", %{conn: conn} do
      user = admin()
      fill_view_config(user)
      {:ok, lv, _html} = live(login(conn, user), path())

      html = render_click(element(lv, ~s([phx-click="set_stock_view"][phx-value-view="flat"])))

      assert html =~ "The view is changed, but the choice could not be saved."
      assert html =~ ~s(phx-click="show_column_modal")
    end

    test "of a minimum names the field drawn anew, to be focused", %{conn: conn} do
      {lv, item} = with_minimum(conn)

      lv
      |> element("#stock-min-form-#{item.uuid}")
      |> render_change(%{"item_uuid" => item.uuid, "min_quantity" => "abc"})

      assert_push_event(lv, @refocus, %{id: id})
      assert has_element?(lv, filled_by_the_script() <> ~s(##{id}[name="min_quantity"]))
    end

    test "of a warehouse names the select drawn anew", %{conn: conn} do
      user = admin()
      [loc_a] = setup_warehouses!(["Stock Scope A"])
      fill_view_config(user)
      {:ok, lv, _html} = live(login(conn, user), path())

      lv
      |> element("#stock-warehouse-scope")
      |> render_change(%{"location_uuid" => loc_a.uuid, "shown" => ""})

      assert_push_event(lv, @refocus, %{id: "stock-warehouse-scope-select" <> _ = id})
      assert has_element?(lv, "select##{id}")
    end

    test "made while restoring a minimum moves no focus", %{conn: conn} do
      {lv, item} = with_minimum(conn)

      render_hook(lv, "recover_min_quantity", %{
        "item_uuid" => item.uuid,
        "min_quantity" => "abc",
        "shown" => "5"
      })

      refute_push_event(lv, @refocus, %{})
    end

    test "an untouched minimum is compared without a query", %{conn: conn} do
      {lv, item} = with_minimum(conn)
      field = "input#stock-min-#{item.uuid}"
      assert has_element?(lv, field)
      tell_minimum_queries(lv.pid)

      render_hook(lv, "recover_min_quantity", %{
        "item_uuid" => item.uuid,
        "min_quantity" => "5",
        "shown" => "5"
      })

      refute_received :minimum_query
      assert has_element?(lv, field)

      # The counter does see the page's queries: a write reads the table.
      render_hook(lv, "set_min_quantity", %{"item_uuid" => item.uuid, "min_quantity" => "6"})
      assert_received :minimum_query
    end

    # Ecto emits a query's event in the process that ran it.
    defp tell_minimum_queries(pid) do
      test = self()
      handler = "minimum-queries-#{System.unique_integer([:positive])}"

      :telemetry.attach(
        handler,
        [:phoenix_kit_warehouse, :test, :repo, :query],
        fn _event, _measurements, meta, _config ->
          if self() == pid and meta.source == "phoenix_kit_warehouse_min_stock",
            do: send(test, :minimum_query)
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)
    end
  end
end
