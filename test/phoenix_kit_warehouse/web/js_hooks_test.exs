defmodule PhoenixKitWarehouse.Web.JSHooksTest do
  @moduledoc """
  The hooks the templates name and the bundle `js_sources/0` declares
  (`priv/static/assets/phoenix_kit_warehouse.js`, hand-written, shipped as it
  is). A `phx-hook` name nothing defines is only a console error in the
  browser, so it is checked here. Also runs the bundle's own tests
  (`test/js/*.cjs`, `node --test`), skipped where node is not installed.
  """
  use ExUnit.Case, async: true

  @root Path.expand("../../..", __DIR__)
  @node System.find_executable("node")
  @node_skip if(@node, do: false, else: "node is not installed")

  # A tag or component call, `{…}` attribute values (which may hold `>`) included.
  @opening ~r/<[.:]?[A-Za-z](?:[^<>{}"]|"[^"]*"|\{(?:[^{}]|\{(?:[^{}]|\{[^{}]*\})*\})*\})*>/s

  @tag skip: @node_skip
  test "the JS tests pass" do
    tests = Path.wildcard(Path.join(@root, "test/js/*.cjs"))
    refute Enum.empty?(tests), "no test/js/*.cjs files found"

    {output, status} = System.cmd(@node, ["--test" | tests], cd: @root, stderr_to_stdout: true)

    assert status == 0, output
  end

  test "js_sources/0 declares the admin bundle, and the file ships in priv/" do
    assert [
             %{
               app: :phoenix_kit_warehouse,
               file: "static/assets/phoenix_kit_warehouse.js",
               global: "PhoenixKitWarehouseHooks",
               scope: :admin,
               hooks: ["InvEnterBlur"]
             } = entry
           ] = PhoenixKitWarehouse.js_sources()

    assert File.regular?(Path.join([@root, "priv", entry.file]))
  end

  # Core puts a stub under each name in `hooks:`; an exported hook missing from
  # the list can never be mounted.
  @tag skip: @node_skip
  test "hooks: lists exactly what the bundle exports" do
    [%{file: file, global: global, hooks: hooks}] = PhoenixKitWarehouse.js_sources()

    script = """
    const window = {};
    new Function("window", require("fs").readFileSync(process.argv[1], "utf8"))(window);
    console.log(Object.keys(window[process.argv[2]]).join(","));
    """

    {output, 0} =
      System.cmd(@node, ["-e", script, Path.join([@root, "priv", file]), global])

    assert output |> String.trim() |> String.split(",") |> Enum.sort() == Enum.sort(hooks)
  end

  test "every phx-hook named in lib/ is one the bundle declares" do
    [%{hooks: hooks}] = PhoenixKitWarehouse.js_sources()

    unknown =
      for {path, tag} <- hooked_tags(),
          name = hook_name(tag),
          name not in hooks,
          do: "#{path}: #{inspect(name)}"

    assert unknown == []
  end

  test "every element with phx-hook has an id, which LiveView requires" do
    tags = hooked_tags()

    # Guards the scan itself: a pattern that stopped matching would pass vacuously.
    assert length(tags) == count_in_sources(~r/phx-hook=/)

    without_id =
      for {path, tag} <- tags, not (tag =~ ~r/\sid=["{]/), do: "#{path}:\n#{tag}"

    assert without_id == []
  end

  # `phx-hook={…}` has no literal name to check, so it is reported as unknown.
  defp hook_name(tag) do
    case Regex.run(~r/phx-hook="([^"]*)"/, tag) do
      [_, name] -> name
      nil -> :dynamic
    end
  end

  defp hooked_tags do
    for path <- sources(),
        [tag] <- Regex.scan(@opening, File.read!(path)),
        tag =~ "phx-hook=",
        do: {Path.relative_to(path, @root), tag}
  end

  defp count_in_sources(pattern) do
    Enum.sum(for path <- sources(), do: length(Regex.scan(pattern, File.read!(path))))
  end

  defp sources, do: Path.wildcard(Path.join(@root, "lib/**/*.{ex,heex}"))
end
