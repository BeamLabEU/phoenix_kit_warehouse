defmodule PhoenixKitWarehouse.LiveCase do
  @moduledoc """
  Test case for LiveView tests. Wires up the test Endpoint, imports
  `Phoenix.LiveViewTest` helpers, and sets up an Ecto SQL sandbox
  connection. Tests using this case are tagged `:integration` and get
  excluded when the test DB isn't available, matching the rest of the
  suite (`PhoenixKitWarehouse.DataCase`'s convention).

  Unlike `PhoenixKitCatalogue.LiveCase`, this case does **not** short-circuit
  authentication with a fake scope — every ported warehouse LiveView reads
  `phoenix_kit_current_scope` (not just `phoenix_kit_current_user`) and
  calls `PhoenixKit.Users.Auth.Scope.can_access_admin_area?/1`, so tests use the real
  register/confirm/promote/login flow via `PhoenixKit.Users.Auth`, exactly
  as the host application's original tests did — this module only provides the
  Endpoint/sandbox plumbing, not a login shortcut.

  ## Example

      defmodule PhoenixKitWarehouse.Web.StockLiveTest do
        use PhoenixKitWarehouse.LiveCase

        test "renders", %{conn: conn} do
          {:ok, view, html} = live(conn, "/en/admin/warehouse")
          assert html =~ "In stock"
        end
      end
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      @moduletag :integration
      @endpoint PhoenixKitWarehouse.Test.Endpoint

      import Plug.Conn
      import Phoenix.ConnTest
      import Phoenix.LiveViewTest

      import PhoenixKitWarehouse.LiveCase,
        only: [expand_stock_groups: 1, filled_by_the_script: 0]
    end
  end

  import Phoenix.LiveViewTest

  @doc """
  A selector of the fields the package's script writes a typed text into, read
  from the script itself. A field a recovery draws anew must not be one: it is
  drawn to show the stored number.
  """
  def filled_by_the_script do
    bundle = Path.expand("../../priv/static/assets/phoenix_kit_warehouse.js", __DIR__)
    [_, attribute] = Regex.run(~r/querySelectorAll\("\[(data-[a-z-]+)\]"\)/, File.read!(bundle))
    "input[#{attribute}]"
  end

  @doc """
  Opens every category section of the Grouped stock sheet (they start
  collapsed) so a test can see the item rows. Returns the rendered HTML.
  """
  def expand_stock_groups(lv) do
    lv
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(~s([phx-click="toggle_stock_group"]))
    |> LazyHTML.attribute("phx-value-key")
    |> Enum.each(&render_click(lv, "toggle_stock_group", %{"key" => &1}))

    render(lv)
  end

  alias Ecto.Adapters.SQL.Sandbox
  alias PhoenixKitWarehouse.Test.Repo, as: TestRepo

  setup tags do
    pid = Sandbox.start_owner!(TestRepo, shared: not tags[:async])
    on_exit(fn -> Sandbox.stop_owner(pid) end)

    conn =
      Phoenix.ConnTest.build_conn()
      |> Plug.Test.init_test_session(%{})

    {:ok, conn: conn}
  end
end
