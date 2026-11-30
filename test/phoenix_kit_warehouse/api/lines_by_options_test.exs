defmodule PhoenixKitWarehouse.API.LinesByOptionsTest do
  @moduledoc """
  The write tools accept `options` on a line, store them, answer them, and
  tell two combinations of one product apart.
  """
  use PhoenixKitWarehouse.DataCase, async: false

  import PhoenixKitWarehouse.Test.ApiFixtures

  alias PhoenixKitWarehouse.API.Schemas
  alias PhoenixKitWarehouse.API.Write
  alias PhoenixKitWarehouse.GoodsIssue

  @m [%{"key" => "size", "value" => "m", "name" => "Size", "label" => "M"}]
  @l [%{"key" => "size", "value" => "l", "name" => "Size", "label" => "L"}]

  setup do
    %{locations: [first, _second]} = warehouses!(2)
    item = item!(shop_catalogue!())
    seed!(item.uuid, "10", first.uuid)
    %{first: first, item: item, ctx: ctx(user!())}
  end

  defp line(item, quantity, options \\ nil) do
    base = %{"ref" => %{"id" => item.uuid}, "quantity" => quantity}
    if options, do: Map.put(base, "options", options), else: base
  end

  defp input(lines, extra \\ %{}),
    do: Map.merge(%{"reason" => "sale", "lines" => lines}, extra)

  test "the input schemas allow options on a line, closed", %{} do
    for schema <- [
          Schemas.issue_stock_input(),
          Schemas.receive_stock_input(),
          Schemas.set_stock_input()
        ] do
      option = get_in(schema, ["properties", "lines", "items", "properties", "options", "items"])

      assert option["additionalProperties"] == false
      assert option["required"] == ["key", "value"]
    end
  end

  test "options are stored and answered, and the lines run one after the other",
       %{first: first, item: item, ctx: ctx} do
    assert {:ok, body} =
             Write.issue_stock(input([line(item, "2", @m), line(item, "1", @l)]), ctx)

    assert [
             %{"from" => "10", "to" => "8", "options" => @m},
             %{"from" => "8", "to" => "7", "options" => @l}
           ] = body["results"]

    stored = Repo.get!(GoodsIssue, body["document"]["id"])
    assert Enum.map(stored.lines, & &1["options"]) == [@m, @l]
    assert Decimal.equal?(quantity(item.uuid, first.uuid), 7)
  end

  test "a line without options answers none", %{item: item, ctx: ctx} do
    assert {:ok, %{"results" => [result]}} = Write.issue_stock(input([line(item, "1")]), ctx)
    refute Map.has_key?(result, "options")
  end

  test "the same product and options twice is a duplicate line", %{item: item, ctx: ctx} do
    assert {:error, :validation_failed, _, %{errors: [error]}} =
             Write.issue_stock(input([line(item, "1", @m), line(item, "1", @m)]), ctx)

    assert %{code: "duplicate_line", path: "lines[1]", first_line: 0} = error
  end

  test "options that are not key/value pairs are refused", %{item: item, ctx: ctx} do
    assert {:error, :validation_failed, _, %{errors: [error]}} =
             Write.issue_stock(input([line(item, "1", [%{"key" => "size"}])]), ctx)

    assert error.path == "lines[0].options"
  end

  test "a shortage of the product's total names it once", %{item: item, ctx: ctx} do
    assert {:error, :insufficient_stock, _, %{lines: [short]}} =
             Write.issue_stock(input([line(item, "6", @m), line(item, "5", @l)]), ctx)

    assert short.requested == "11"
    assert short.available == "10"

    assert {:error, :insufficient_stock, _, %{lines: [_]}} =
             Write.issue_stock(
               input([line(item, "6", @m), line(item, "5", @l)]),
               %{ctx | dry_run?: true}
             )
  end

  test "a dry run projects the lines one after the other", %{item: item, ctx: ctx} do
    assert {:preview, body, _} =
             Write.issue_stock(
               input([line(item, "2", @m), line(item, "1", @l)]),
               %{ctx | dry_run?: true}
             )

    assert [%{"from" => "10", "to" => "8"}, %{"from" => "8", "to" => "7"}] = body["results"]
  end

  test "a retry is skipped when the combinations match and refused when they do not",
       %{item: item, ctx: ctx} do
    first = input([line(item, "2", @m), line(item, "1", @l)], %{"external_ref" => "R-1"})
    assert {:ok, %{"status" => "posted"}} = Write.issue_stock(first, ctx)

    reordered = input([line(item, "1", @l), line(item, "2", @m)], %{"external_ref" => "R-1"})

    assert {:ok, %{"status" => "skipped", "results" => results}} =
             Write.issue_stock(reordered, ctx)

    assert Enum.map(results, & &1["options"]) == [@m, @l]

    swapped = input([line(item, "1", @m), line(item, "2", @l)], %{"external_ref" => "R-1"})

    assert {:error, :validation_failed, _, %{errors: [%{code: "external_ref_lines_differ"}]}} =
             Write.issue_stock(swapped, ctx)

    dropped = input([line(item, "3")], %{"external_ref" => "R-1"})

    assert {:error, :validation_failed, _, %{errors: [%{code: "external_ref_lines_differ"}]}} =
             Write.issue_stock(dropped, ctx)
  end

  test "set_stock sets the product to the sum of its lines", %{
    first: first,
    item: item,
    ctx: ctx
  } do
    assert {:ok, body} =
             Write.set_stock(%{"lines" => [line(item, "3", @m), line(item, "4", @l)]}, ctx)

    assert [
             %{"from" => "10", "to" => "7", "options" => @m},
             %{"from" => "10", "to" => "7", "options" => @l}
           ] = body["results"]

    assert Decimal.equal?(quantity(item.uuid, first.uuid), 7)

    assert {:ok, %{"status" => "unchanged", "results" => [%{"from" => "7"} | _]}} =
             Write.set_stock(%{"lines" => [line(item, "3", @m), line(item, "4", @l)]}, ctx)
  end

  test "receive_stock adds every combination", %{first: first, item: item, ctx: ctx} do
    assert {:ok, %{"results" => results}} =
             Write.receive_stock(%{"lines" => [line(item, "2", @m), line(item, "1", @l)]}, ctx)

    assert [%{"from" => "10", "to" => "12"}, %{"from" => "12", "to" => "13"}] = results
    assert Decimal.equal?(quantity(item.uuid, first.uuid), 13)
  end
end
