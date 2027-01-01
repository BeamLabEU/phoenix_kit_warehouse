defmodule PhoenixKitWarehouse.Web.ListToolbarLiveTest do
  @moduledoc """
  The search field, the sort selector and the sortable headers are core's
  components on every list page. These tests pin what a page has to answer for
  them: the events they send and the query string that follows.
  """
  use PhoenixKitWarehouse.LiveCase, async: false

  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Roles
  alias PhoenixKit.Utils.Routes

  @pages [
    {"stock", "/admin/warehouse"},
    {"inv", "/admin/warehouse/inventories"},
    {"gr", "/admin/warehouse/goods-receipts"},
    {"gi", "/admin/warehouse/goods-issues"},
    {"io", "/admin/warehouse/internal-orders"},
    {"so", "/admin/warehouse/supplier-orders"},
    {"tr", "/admin/warehouse/transfers"}
  ]

  setup %{conn: conn} do
    {:ok, user} =
      Auth.register_user(%{
        "email" => "wh-#{System.unique_integer([:positive])}@example.com",
        "password" => "password123456789",
        "first_name" => "W",
        "last_name" => "A"
      })

    {:ok, user} = Auth.admin_confirm_user(user)
    {:ok, _} = Roles.promote_to_admin(user)
    token = Auth.generate_user_session_token(user)

    %{conn: conn |> Plug.Test.init_test_session(%{}) |> put_session(:user_token, token)}
  end

  # The stock page opens in its Grouped view, which has no such toolbar.
  defp open_list(conn, path) do
    {:ok, lv, _} = live(conn, Routes.path(path))
    flat = ~s([phx-click="set_stock_view"][phx-value-view="flat"])
    if has_element?(lv, flat), do: lv |> element(flat) |> render_click()
    lv
  end

  defp query(lv) do
    lv |> assert_patch() |> URI.parse() |> Map.get(:query) |> Kernel.||("") |> URI.decode_query()
  end

  for {prefix, path} <- @pages do
    describe "#{path}" do
      @prefix prefix
      @path path

      test "the direction button sets the direction it offers", %{conn: conn} do
        lv = open_list(conn, @path <> "?dir=asc")
        button = "##{@prefix}-sort button[phx-click=set_sort]"

        assert has_element?(lv, button <> "[phx-value-sort_dir=desc]")
        lv |> element(button) |> render_click()
        assert_patch(lv)

        assert has_element?(lv, button <> "[phx-value-sort_dir=asc]")

        # A second event for the direction already in effect changes nothing.
        render_click(lv, "set_sort", %{"sort_dir" => "desc"})
        assert has_element?(lv, button <> "[phx-value-sort_dir=asc]")
      end

      test "Enter searches, and the clear button empties the search", %{conn: conn} do
        lv = open_list(conn, @path)
        clear = "##{@prefix}-search button[phx-click]"
        refute has_element?(lv, clear)

        lv |> form("##{@prefix}-search", %{"search" => "bolt"}) |> render_submit()
        assert "bolt" in Map.values(query(lv))

        lv |> element(clear) |> render_click()
        refute "bolt" in Map.values(query(lv))
        refute has_element?(lv, clear)
      end

      test "a header sorts by its column and says so", %{conn: conn} do
        lv = open_list(conn, @path)

        [column | _] =
          lv
          |> render()
          |> LazyHTML.from_fragment()
          |> LazyHTML.query("th[aria-sort=none] button[phx-click=toggle_sort]")
          |> LazyHTML.attribute("phx-value-by")

        lv
        |> element("th button[phx-click=toggle_sort][phx-value-by=#{column}]")
        |> render_click()

        assert query(lv)["sort"] == column

        refute has_element?(lv, "th[aria-sort=none] button[phx-value-by=#{column}]")
        assert has_element?(lv, "th[aria-sort] button[phx-value-by=#{column}]")
      end
    end
  end
end
