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
end
