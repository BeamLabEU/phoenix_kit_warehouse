defmodule PhoenixKitWarehouse.LinesByOptionsTest do
  @moduledoc """
  Two lines of one item that differ in their `"options"` are two lines of a
  document; the stock stays one number per item and location, so every
  stock computation sums them.
  """

  use PhoenixKitWarehouse.DataCase, async: false

  import PhoenixKitWarehouse.Test.ApiFixtures, only: [catalogue!: 0, item!: 1]

  alias PhoenixKitWarehouse.CostProposals
  alias PhoenixKitWarehouse.Deficits
  alias PhoenixKitWarehouse.GoodsIssue
  alias PhoenixKitWarehouse.GoodsIssues
  alias PhoenixKitWarehouse.GoodsReceipts
  alias PhoenixKitWarehouse.InternalOrders
  alias PhoenixKitWarehouse.Inventories
  alias PhoenixKitWarehouse.StockLedger
  alias PhoenixKitWarehouse.SupplierOrders
  alias PhoenixKitWarehouse.Test.FakeOrderSources
  alias PhoenixKitWarehouse.Transfers
  alias PhoenixKitWarehouse.Turnover

  @location "00000000-0000-0000-0000-000000000001"
  @other "00000000-0000-0000-0000-000000000002"

  @m [%{"key" => "size", "value" => "m", "label" => "M"}]
  @l [%{"key" => "size", "value" => "l", "label" => "L"}]

  setup do
    %{item: Ecto.UUID.generate()}
  end

  defp seed!(item, quantity, location \\ @location) do
    {:ok, _} =
      StockLedger.upsert_quantity(item, Decimal.new(to_string(quantity)), location_uuid: location)

    :ok
  end

  defp qty(item, location \\ @location), do: StockLedger.get_quantity(item, location)

  defp line(item, field, quantity, options) do
    base = %{"item_uuid" => item, "name" => "Shirt", field => quantity}
    if options, do: Map.put(base, "options", options), else: base
  end

  defp dec(value), do: StockLedger.to_decimal(value)

  defp assert_quantities(lines, field, expected) do
    actual = Enum.map(lines, &Decimal.to_string(Decimal.normalize(dec(&1[field])), :normal))
    assert actual == expected
  end

  defp options_of(lines), do: Enum.map(lines, & &1["options"])

  defp attrs(lines, extra \\ %{}), do: Map.merge(%{location_uuid: @location, lines: lines}, extra)

  describe "goods issues" do
    test "create_and_post writes off both lines of one item; the audit runs line by line",
         %{item: item} do
      seed!(item, 10)

      assert {:ok, issue} =
               GoodsIssues.create_and_post(
                 attrs([
                   line(item, "issued_quantity", "2", @m),
                   line(item, "issued_quantity", "1", @l)
                 ]),
                 nil
               )

      assert Decimal.equal?(qty(item), 7)

      stored = Repo.get!(GoodsIssue, issue.uuid).lines
      assert options_of(stored) == [@m, @l]
      assert_quantities(stored, "previous_quantity", ["10", "8"])
    end

    test "the same item with the same options is still a duplicate", %{item: item} do
      seed!(item, 10)
      relabelled = [%{"key" => "size", "value" => "m", "label" => "Medium"}]

      assert {:error, {:duplicate_lines, [^item]}} =
               GoodsIssues.create_and_post(
                 attrs([
                   line(item, "issued_quantity", "1", @m),
                   line(item, "issued_quantity", "1", relabelled)
                 ]),
                 nil
               )

      assert Decimal.equal?(qty(item), 10)
    end

    test "options that are not a list of key/value maps are invalid lines", %{item: item} do
      assert {:error, :invalid_lines} =
               GoodsIssues.create_and_post(
                 attrs([line(item, "issued_quantity", "1", %{"size" => "m"})]),
                 nil
               )
    end

    test "the shortage is judged on the item's total and reported once", %{item: item} do
      seed!(item, 2)

      assert {:error, {:insufficient_stock, [short]}} =
               GoodsIssues.create_and_post(
                 attrs([
                   line(item, "issued_quantity", "2", @m),
                   line(item, "issued_quantity", "1", @l)
                 ]),
                 nil
               )

      assert short.item_uuid == item
      assert Decimal.equal?(short.requested, 3)
      assert Decimal.equal?(short.available, 2)
      assert Decimal.equal?(qty(item), 2)
    end

    test "posting a draft keeps both lines and still drops a repeated one", %{item: item} do
      seed!(item, 10)

      {:ok, draft} =
        GoodsIssues.create_goods_issue(
          attrs([
            line(item, "issued_quantity", "2", @m),
            line(item, "issued_quantity", "1", @l),
            line(item, "issued_quantity", "5", @m)
          ])
        )

      assert {:ok, posted} = GoodsIssues.post_goods_issue(draft, nil)
      assert options_of(posted.lines) == [@m, @l]
      assert Decimal.equal?(qty(item), 7)
    end

    test "a draft short on the item's total rolls back whole", %{item: item} do
      seed!(item, 2)

      {:ok, draft} =
        GoodsIssues.create_goods_issue(
          attrs([
            line(item, "issued_quantity", "2", @m),
            line(item, "issued_quantity", "1", @l)
          ])
        )

      assert {:error, {:insufficient_stock, ^item}} = GoodsIssues.post_goods_issue(draft, nil)
      assert Decimal.equal?(qty(item), 2)
    end
  end

  describe "option texts a caller must not be able to break a document with" do
    test "a NUL in a posted document is stripped, not a database error", %{item: item} do
      seed!(item, 10)

      assert {:ok, issue} =
               GoodsIssues.create_and_post(
                 attrs([
                   line(item, "issued_quantity", "1", [
                     %{"key" => "size", "value" => "m\u0000", "label" => "M\u0000"}
                   ])
                 ]),
                 nil
               )

      assert options_of(Repo.get!(GoodsIssue, issue.uuid).lines) == [@m]
    end

    test "options beyond the limits are refused and nothing is posted", %{item: item} do
      seed!(item, 10)
      long = [%{"key" => "size", "value" => String.duplicate("x", 256)}]

      assert {:error, :invalid_lines} =
               GoodsIssues.create_and_post(
                 attrs([line(item, "issued_quantity", "1", long)]),
                 nil
               )

      assert Decimal.equal?(qty(item), 10)
    end
  end

  describe "a draft written directly with options beyond the limits" do
    test "keeps both lines of the item when it is posted", %{item: item} do
      seed!(item, 10)
      long = String.duplicate("x", 300)
      sized = fn value -> [%{"key" => "size", "value" => value, "label" => long}] end

      {:ok, draft} =
        GoodsIssues.create_goods_issue(
          attrs([
            line(item, "issued_quantity", "2", sized.("m")),
            line(item, "issued_quantity", "1", sized.("l"))
          ])
        )

      assert {:ok, posted} = GoodsIssues.post_goods_issue(draft, nil)

      assert_quantities(posted.lines, "issued_quantity", ["2", "1"])
      assert options_of(posted.lines) == [sized.("m"), sized.("l")]
      assert Decimal.equal?(qty(item), 7)
    end

    test "keeps lines apart that differ only past the 20th option, or in a tab", %{item: item} do
      seed!(item, 10)
      shared = for n <- 10..29, do: %{"key" => "k#{n}", "value" => "v"}
      many = fn value -> shared ++ [%{"key" => "z", "value" => value}] end

      {:ok, draft} =
        GoodsIssues.create_goods_issue(
          attrs([
            line(item, "issued_quantity", "1", many.("a")),
            line(item, "issued_quantity", "1", many.("b")),
            line(item, "issued_quantity", "1", [%{"key" => "note", "value" => "a b"}]),
            line(item, "issued_quantity", "1", [%{"key" => "note", "value" => "a\tb"}])
          ])
        )

      assert {:ok, posted} = GoodsIssues.post_goods_issue(draft, nil)

      assert_quantities(posted.lines, "issued_quantity", ["1", "1", "1", "1"])
      assert Decimal.equal?(qty(item), 6)
    end
  end

  describe "a draft written directly with options that cannot be read" do
    test "keeps both lines of the item when it is posted", %{item: item} do
      seed!(item, 10)
      numeric = fn value -> [%{"key" => "size", "value" => value}] end
      unreadable = fn value -> [%{"key" => "size", "value" => %{"eu" => value}}] end

      {:ok, draft} =
        GoodsIssues.create_goods_issue(
          attrs([
            line(item, "issued_quantity", "2", numeric.(42)),
            line(item, "issued_quantity", "1", numeric.(43)),
            line(item, "issued_quantity", "1", unreadable.(44)),
            line(item, "issued_quantity", "1", unreadable.(45))
          ])
        )

      assert {:ok, posted} = GoodsIssues.post_goods_issue(draft, nil)

      assert_quantities(posted.lines, "issued_quantity", ["2", "1", "1", "1"])
      assert Decimal.equal?(qty(item), 5)
    end
  end

  describe "an import of supplier orders into a receipt with an item on two lines" do
    test "adds the ordered quantity to the first line of the item only" do
      item = item!(catalogue!())

      {:ok, supplier} =
        PhoenixKitCatalogue.Catalogue.create_supplier(%{
          name: "Supplier #{System.unique_integer([:positive])}",
          status: "active"
        })

      {:ok, order} =
        SupplierOrders.create_supplier_order(%{
          supplier_uuid: supplier.uuid,
          location_uuid: @location,
          lines: [line(item.uuid, "ordered_quantity", "10", nil)]
        })

      {:ok, order} = SupplierOrders.post_supplier_order(order, nil)

      {:ok, receipt} =
        GoodsReceipts.create_goods_receipt(
          attrs([
            line(item.uuid, "ordered_quantity", "1", @m),
            line(item.uuid, "ordered_quantity", "2", @l)
          ])
        )

      assert {:ok, receipt} =
               GoodsReceipts.import_from_supplier_orders(receipt, [order.uuid], nil)

      assert options_of(receipt.lines) == [@m, @l]
      assert_quantities(receipt.lines, "ordered_quantity", ["11", "2"])
    end
  end

  describe "goods receipts" do
    test "both lines add to the item's one stock row", %{item: item} do
      seed!(item, 1)

      assert {:ok, receipt} =
               GoodsReceipts.create_and_post(
                 attrs([
                   line(item, "received_quantity", "2", @m),
                   line(item, "received_quantity", "1", @l)
                 ]),
                 nil
               )

      assert Decimal.equal?(qty(item), 4)
      assert options_of(receipt.lines) == [@m, @l]
      assert_quantities(receipt.lines, "previous_quantity", ["1", "3"])
      assert_quantities(receipt.lines, "resulting_quantity", ["3", "4"])
    end

    test "price proposals name an item once, at the price the stock keeps", %{item: item} do
      lines = [
        Map.put(line(item, "received_quantity", "1", @m), "unit_value", "5"),
        Map.put(line(item, "received_quantity", "1", @l), "unit_value", "6"),
        Map.put(line(item, "received_quantity", "0", nil), "unit_value", "9")
      ]

      assert [proposal] =
               CostProposals.derive(lines, Ecto.UUID.generate(), fn _, _ ->
                 %{unit_cost: Decimal.new("1")}
               end)

      assert Decimal.equal?(proposal.receipt_price, 6)
    end
  end

  describe "stocktakes" do
    test "the counted quantity of an item is the sum of its lines", %{item: item} do
      seed!(item, 10)

      assert {:ok, doc} =
               Inventories.create_and_post(
                 attrs([
                   line(item, "counted_quantity", "3", @m),
                   line(item, "counted_quantity", "4", @l)
                 ]),
                 nil
               )

      assert Decimal.equal?(qty(item), 7)
      assert options_of(doc.lines) == [@m, @l]
      assert_quantities(doc.lines, "previous_quantity", ["10", "10"])
    end

    test "counting what is held, split over lines, changes nothing", %{item: item} do
      seed!(item, 7)

      assert {:error, :unchanged} =
               Inventories.create_and_post(
                 attrs([
                   line(item, "counted_quantity", "3", @m),
                   line(item, "counted_quantity", "4", @l)
                 ]),
                 nil,
                 skip_unchanged: true
               )
    end

    test "turnover reads one change per item of a stocktake" do
      # The report lists catalogue items only.
      item = item!(catalogue!()).uuid
      seed!(item, 10)

      {:ok, _} =
        Inventories.create_and_post(
          attrs([
            line(item, "counted_quantity", "3", @m),
            line(item, "counted_quantity", "4", @l)
          ]),
          nil
        )

      today = Date.utc_today()
      [row] = Turnover.compute(@location, today, today)

      assert Decimal.equal?(row.inflow, 0)
      assert Decimal.equal?(row.outflow, 3)
    end
  end

  describe "transfers" do
    test "shipping and receiving move the sum of the lines", %{item: item} do
      seed!(item, 5)

      {:ok, transfer} =
        Transfers.create_transfer(%{
          source_location_uuid: @location,
          destination_location_uuid: @other,
          lines: [
            line(item, "transfer_quantity", "2", @m),
            line(item, "transfer_quantity", "1", @l)
          ]
        })

      assert {:ok, shipped} = Transfers.ship_transfer(transfer, nil)
      assert Decimal.equal?(qty(item), 2)
      assert options_of(shipped.lines) == [@m, @l]
      assert_quantities(shipped.lines, "previous_source_quantity", ["5", "3"])

      assert {:ok, done} = Transfers.receive_transfer(shipped, nil)
      assert Decimal.equal?(qty(item, @other), 3)
      assert_quantities(done.lines, "previous_destination_quantity", ["0", "2"])
    end

    test "cancelling in transit gives the sum back", %{item: item} do
      seed!(item, 5)

      {:ok, transfer} =
        Transfers.create_transfer(%{
          source_location_uuid: @location,
          destination_location_uuid: @other,
          lines: [
            line(item, "transfer_quantity", "2", @m),
            line(item, "transfer_quantity", "1", @l)
          ]
        })

      {:ok, shipped} = Transfers.ship_transfer(transfer, nil)
      assert {:ok, cancelled} = Transfers.cancel_transfer(shipped, nil)

      assert Decimal.equal?(qty(item), 5)
      assert_quantities(cancelled.lines, "reversed_source_quantity", ["2", "4"])
    end
  end

  describe "internal orders and what follows from them" do
    setup %{item: item} do
      Application.put_env(:phoenix_kit_warehouse, :source_kinds, [FakeOrderSources.order_kind()])
      on_exit(fn -> Application.delete_env(:phoenix_kit_warehouse, :source_kinds) end)

      order_uuid = Ecto.UUID.generate()

      FakeOrderSources.put_order(%{
        uuid: order_uuid,
        label: "Order",
        lines: [
          line(item, "required_quantity", "2", @m),
          line(item, "required_quantity", "1", @l)
        ]
      })

      %{ref: %{"type" => "order", "uuid" => order_uuid}}
    end

    defp import!(ref) do
      {:ok, order} = InternalOrders.create_internal_order(%{location_uuid: @location})
      {:ok, order} = InternalOrders.import_from_sources(order, [ref], Ecto.UUID.generate())
      order
    end

    test "an import keeps a line per combination and a second import adds nothing",
         %{ref: ref} do
      order = import!(ref)

      assert options_of(order.lines) == [@m, @l]
      assert_quantities(order.lines, "required_quantity", ["2", "1"])

      again = import!(ref)
      assert_quantities(again.lines, "required_quantity", ["0", "0"])
    end

    test "a goods issue takes both lines, and a later import only what is left",
         %{ref: ref, item: item} do
      {:ok, order} = InternalOrders.post_internal_order(import!(ref), nil)
      assert options_of(order.lines) == [@m, @l]

      {:ok, issue} = GoodsIssues.create_from_internal_order(order, nil)
      assert options_of(issue.lines) == [@m, @l]
      assert_quantities(issue.lines, "issued_quantity", ["2", "1"])

      seed!(item, 10)
      {:ok, partial} = GoodsIssues.create_goods_issue(%{location_uuid: @location})
      {:ok, partial} = GoodsIssues.import_from_internal_orders(partial, [order.uuid], nil)

      assert partial.lines == [],
             "the first issue already holds the whole order"
    end

    test "an import into a goods issue distributes what is already held over the lines",
         %{ref: ref} do
      {:ok, order} = InternalOrders.post_internal_order(import!(ref), nil)
      item = hd(order.lines)["item_uuid"]

      {:ok, _held} =
        GoodsIssues.create_goods_issue(%{
          location_uuid: @location,
          lines: [line(item, "issued_quantity", "2", @m)],
          source_refs: [
            %{"type" => "internal_order", "uuid" => order.uuid, "lines" => %{item => "2"}}
          ]
        })

      {:ok, issue} = GoodsIssues.create_goods_issue(%{location_uuid: @location})
      {:ok, issue} = GoodsIssues.import_from_internal_orders(issue, [order.uuid], nil)

      assert options_of(issue.lines) == [@l]
      assert_quantities(issue.lines, "issued_quantity", ["1"])
      assert GoodsIssues.overcommitted_internal_orders(issue) == []
    end

    # What was issued is recorded per item, so the remainder can name the wrong
    # combination: M is what is left here, and the draft asks for L. The draft's
    # page carries a hint for exactly this.
    test "a remainder after a later combination went first asks for that one again",
         %{ref: ref} do
      {:ok, order} = InternalOrders.post_internal_order(import!(ref), nil)
      item = hd(order.lines)["item_uuid"]

      {:ok, _first} =
        GoodsIssues.create_goods_issue(%{
          location_uuid: @location,
          lines: [
            line(item, "issued_quantity", "1", @m),
            line(item, "issued_quantity", "1", @l)
          ],
          source_refs: [
            %{"type" => "internal_order", "uuid" => order.uuid, "lines" => %{item => "2"}}
          ]
        })

      {:ok, rest} = GoodsIssues.create_goods_issue(%{location_uuid: @location})
      {:ok, rest} = GoodsIssues.import_from_internal_orders(rest, [order.uuid], nil)

      assert options_of(rest.lines) == [@l]
    end

    test "an import copies an option beyond the limits as the source gives it", %{item: item} do
      uuid = Ecto.UUID.generate()
      long = %{"key" => "text", "value" => "t", "label" => String.duplicate("x", 256)}

      FakeOrderSources.put_order(%{
        uuid: uuid,
        label: "Order",
        lines: [line(item, "required_quantity", "2", [long | @m])]
      })

      order = import!(%{"type" => "order", "uuid" => uuid})

      assert options_of(order.lines) == [[long | @m]]
      assert_quantities(order.lines, "required_quantity", ["2"])
    end

    # A host's source may give options this module cannot read (here a value
    # that is a map). They are carried as given, so the two lines stay two
    # lines through the internal order and the goods issue, and both post.
    test "options a source gives in a shape that cannot be read survive to posting",
         %{item: item} do
      uuid = Ecto.UUID.generate()
      eu = fn size -> [%{"key" => "size", "value" => %{"eu" => size}}] end

      FakeOrderSources.put_order(%{
        uuid: uuid,
        label: "Order",
        lines: [
          line(item, "required_quantity", "2", eu.(42)),
          line(item, "required_quantity", "1", eu.(43))
        ]
      })

      {:ok, order} =
        InternalOrders.post_internal_order(import!(%{"type" => "order", "uuid" => uuid}), nil)

      assert_quantities(order.lines, "required_quantity", ["2", "1"])

      {:ok, issue} = GoodsIssues.create_from_internal_order(order, nil)
      assert options_of(issue.lines) == [eu.(42), eu.(43)]

      seed!(item, 10)
      assert {:ok, posted} = GoodsIssues.post_goods_issue(issue, nil)
      assert_quantities(posted.lines, "issued_quantity", ["2", "1"])
      assert Decimal.equal?(qty(item), 7)
    end

    test "the reservation of an item is its lines together, less what was issued",
         %{ref: ref, item: item} do
      {:ok, order} = InternalOrders.post_internal_order(import!(ref), nil)
      seed!(item, 10)

      assert Decimal.equal?(Deficits.reserved_by_item()[item], 3)

      {:ok, issue} =
        GoodsIssues.create_goods_issue(%{
          location_uuid: @location,
          lines: [line(item, "issued_quantity", "2", @m)],
          source_refs: [%{"type" => "internal_order", "uuid" => order.uuid}]
        })

      {:ok, _} = GoodsIssues.post_goods_issue(issue, nil)

      assert Decimal.equal?(Deficits.reserved_by_item()[item], 1)
    end
  end
end
