defmodule PhoenixKitWarehouse.Web.LineOptionsViewTest do
  @moduledoc "The document pages show a line's options under the item."
  use PhoenixKitWarehouse.LiveCase, async: false

  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Roles
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWarehouse.GoodsIssues
  alias PhoenixKitWarehouse.GoodsReceipts
  alias PhoenixKitWarehouse.InternalOrders
  alias PhoenixKitWarehouse.Inventories
  alias PhoenixKitWarehouse.StockLedger
  alias PhoenixKitWarehouse.Test.FakeOrderSources
  alias PhoenixKitWarehouse.Transfers

  @location "00000000-0000-0000-0000-000000000001"
  @other "00000000-0000-0000-0000-000000000002"

  setup %{conn: conn} do
    {:ok, admin} =
      Auth.register_user(%{
        "email" => "line-options-#{System.unique_integer([:positive])}@example.com",
        "password" => "password123456789",
        "first_name" => "Admin",
        "last_name" => "User"
      })

    {:ok, admin} = Auth.admin_confirm_user(admin)
    {:ok, _} = Roles.promote_to_admin(admin)
    token = Auth.generate_user_session_token(Auth.get_user!(admin.uuid))

    conn = conn |> Plug.Test.init_test_session(%{}) |> Plug.Conn.put_session(:user_token, token)

    %{conn: conn}
  end

  defp lines(field) do
    item = Ecto.UUID.generate()

    for {value, label} <- [{"m", "Medium-M"}, {"l", "Large-L"}] do
      %{
        "item_uuid" => item,
        "name" => "Shirt",
        "catalogue_uuid" => Ecto.UUID.generate(),
        field => "1",
        "options" => [%{"key" => "size", "value" => value, "name" => "Size", "label" => label}]
      }
    end
  end

  defp assert_options_shown(conn, path) do
    {:ok, _view, html} = live(conn, Routes.path(path))

    assert html =~ "Size: Medium-M"
    assert html =~ "Size: Large-L"
  end

  test "goods issue", %{conn: conn} do
    {:ok, doc} =
      GoodsIssues.create_goods_issue(%{
        location_uuid: @location,
        lines: lines("issued_quantity")
      })

    assert_options_shown(conn, "/admin/warehouse/goods-issues/#{doc.uuid}/lines")
  end

  test "goods receipt", %{conn: conn} do
    {:ok, doc} =
      GoodsReceipts.create_goods_receipt(%{
        location_uuid: @location,
        lines: lines("received_quantity")
      })

    assert_options_shown(conn, "/admin/warehouse/goods-receipts/#{doc.uuid}/lines")
  end

  test "transfer", %{conn: conn} do
    {:ok, doc} =
      Transfers.create_transfer(%{
        source_location_uuid: @location,
        destination_location_uuid: @other,
        lines: lines("transfer_quantity")
      })

    assert_options_shown(conn, "/admin/warehouse/transfers/#{doc.uuid}/items")
  end

  test "stocktake", %{conn: conn} do
    {:ok, doc} =
      Inventories.create_draft(%{location_uuid: @location, lines: lines("counted_quantity")})

    assert_options_shown(conn, "/admin/warehouse/inventory/#{doc.uuid}/items")
  end

  test "internal order", %{conn: conn} do
    {:ok, doc} =
      InternalOrders.create_internal_order(%{
        location_uuid: @location,
        lines: lines("required_quantity")
      })

    assert_options_shown(conn, "/admin/warehouse/internal-orders/#{doc.uuid}/items")
  end

  test "option texts are escaped", %{conn: conn} do
    [line | _] = lines("issued_quantity")

    hostile = %{
      "key" => "size",
      "value" => "m",
      "name" => "<b>Size",
      "label" => "<script>x</script>"
    }

    {:ok, doc} =
      GoodsIssues.create_goods_issue(%{
        location_uuid: @location,
        lines: [Map.put(line, "options", [hostile])]
      })

    {:ok, _view, html} =
      live(conn, Routes.path("/admin/warehouse/goods-issues/#{doc.uuid}/lines"))

    assert html =~ "&lt;b&gt;Size: &lt;script&gt;x&lt;/script&gt;"
    refute html =~ "<script>x</script>"
    refute html =~ "<b>Size"
  end

  describe "the stocktake count sheet" do
    defp stocktake_view(conn, lines) do
      {:ok, doc} = Inventories.create_draft(%{location_uuid: @location, lines: lines})
      {:ok, view, _html} = live(conn, Routes.path("/admin/warehouse/inventory/#{doc.uuid}/items"))
      view
    end

    test "says that the lines of one item add up", %{conn: conn} do
      view = stocktake_view(conn, lines("counted_quantity"))
      assert has_element?(view, "#count-lines-hint")
    end

    test "says nothing when every item is on one line", %{conn: conn} do
      view = stocktake_view(conn, Enum.take(lines("counted_quantity"), 1))
      refute has_element?(view, "#count-lines-hint")
    end
  end

  describe "a draft linked to a source, with option lines" do
    defp source_ref(type), do: %{"type" => type, "uuid" => Ecto.UUID.generate()}

    defp plain(lines), do: Enum.map(lines, &Map.delete(&1, "options"))

    defp hint?(conn, path) do
      {:ok, view, _html} = live(conn, Routes.path(path))
      has_element?(view, "#options-taken-hint")
    end

    defp issue_hint?(conn, lines, refs) do
      {:ok, doc} =
        GoodsIssues.create_goods_issue(%{
          location_uuid: @location,
          lines: lines,
          source_refs: refs
        })

      hint?(conn, "/admin/warehouse/goods-issues/#{doc.uuid}/lines")
    end

    test "a goods issue says that taken quantities are recorded per item", %{conn: conn} do
      one_line = Enum.take(lines("issued_quantity"), 1)

      assert issue_hint?(conn, one_line, [source_ref("internal_order")])
      refute issue_hint?(conn, plain(one_line), [source_ref("internal_order")])
      refute issue_hint?(conn, one_line, [])
    end

    test "a posted goods issue says nothing", %{conn: conn} do
      [line | _] = lines("issued_quantity")

      {:ok, _} =
        StockLedger.upsert_quantity(line["item_uuid"], Decimal.new(5), location_uuid: @location)

      {:ok, doc} =
        GoodsIssues.create_and_post(
          %{
            location_uuid: @location,
            lines: [line],
            source_refs: [source_ref("internal_order")]
          },
          nil
        )

      refute hint?(conn, "/admin/warehouse/goods-issues/#{doc.uuid}/lines")
    end

    test "an internal order says it for a registered source", %{conn: conn} do
      Application.put_env(:phoenix_kit_warehouse, :source_kinds, [FakeOrderSources.order_kind()])
      on_exit(fn -> Application.delete_env(:phoenix_kit_warehouse, :source_kinds) end)

      io_hint? = fn lines, refs ->
        {:ok, doc} =
          InternalOrders.create_internal_order(%{
            location_uuid: @location,
            lines: lines,
            source_refs: refs
          })

        hint?(conn, "/admin/warehouse/internal-orders/#{doc.uuid}/items")
      end

      one_line = Enum.take(lines("required_quantity"), 1)

      assert io_hint?.(one_line, [source_ref("order")])
      refute io_hint?.(plain(one_line), [source_ref("order")])
      refute io_hint?.(one_line, [])
    end
  end
end
