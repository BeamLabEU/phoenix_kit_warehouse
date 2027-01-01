defmodule PhoenixKitWarehouse.MigrationsVersionTest do
  @moduledoc """
  How the chain reads its installed version, through core's
  `PhoenixKit.Migrations.ModuleChain`: a missing table, each marker form, and a
  table without a marker. These are the answers the module's own reader gave
  before it moved to core, so an installed site reads the same version.
  """
  use PhoenixKitWarehouse.DataCase, async: false

  alias PhoenixKit.Migrations.ModuleChain.UnreadableError
  alias PhoenixKitWarehouse.Migrations, as: Chain
  alias PhoenixKitWarehouse.Test.Repo, as: VersionRepo

  @moduletag :integration

  @prefix "pk_mc_version_test"
  @table "phoenix_kit_warehouse_stock"

  # Repos whose catalog cannot be read: one answers an error, one's pool is dead.
  defmodule ErrorRepo do
    def query(_sql, _params, _opts), do: {:error, %DBConnection.ConnectionError{message: "down"}}
  end

  defmodule DeadPoolRepo do
    def query(_sql, _params, _opts), do: exit({:noproc, :pool})
  end

  setup do
    VersionRepo.query!("CREATE SCHEMA #{@prefix}")
    :ok
  end

  defp create_version_table(comment) do
    VersionRepo.query!("CREATE TABLE #{@prefix}.#{@table} (id integer)")

    if comment do
      VersionRepo.query!("COMMENT ON TABLE #{@prefix}.#{@table} IS '#{comment}'")
    end
  end

  test "a schema without the version table reads 0" do
    assert Chain.migrated_version_runtime(prefix: @prefix) == 0
    assert Chain.migrated_version_runtime(%{prefix: @prefix}) == 0
  end

  for {comment, expected} <- [
        {nil, 0},
        {"pkw_schema:3", 3},
        {"pkw_schema:0", 0},
        {"pkw_schema:-1", 0},
        {"pkw_schema:3 ", 0},
        {"3", 0},
        {"not a version", 0}
      ] do
    test "a version table commented #{inspect(comment)} reads #{expected}" do
      create_version_table(unquote(comment))
      assert Chain.migrated_version_runtime(prefix: @prefix) == unquote(expected)
    end
  end

  test "the test database's own install reads the current version" do
    assert Chain.migrated_version_runtime() == Chain.current_version()
  end

  test "an invalid prefix raises instead of reading 0" do
    assert_raise ArgumentError, fn -> Chain.migrated_version_runtime(prefix: "bad prefix") end
  end

  # `0` means "not installed": `mix phoenix_kit.update` would write a migration
  # that runs the chain again over live tables. The module's own reader used to
  # answer it for every failed read.
  for repo <- [ErrorRepo, DeadPoolRepo] do
    test "a catalog that cannot be read raises instead of reading 0 (#{inspect(repo)})" do
      previous = Application.fetch_env!(:phoenix_kit, :repo)
      on_exit(fn -> Application.put_env(:phoenix_kit, :repo, previous) end)
      Application.put_env(:phoenix_kit, :repo, unquote(repo))

      assert_raise UnreadableError, fn -> Chain.migrated_version_runtime() end
    end
  end
end
