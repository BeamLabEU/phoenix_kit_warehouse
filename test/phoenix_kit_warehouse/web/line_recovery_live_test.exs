defmodule PhoenixKitWarehouse.Web.LineRecoveryLiveTest do
  @moduledoc """
  Quantities typed into a document's lines and not saved, across a reconnect:
  each must stay on its own line, on every document that has such a field.
  """

  use PhoenixKitWarehouse.LiveCase, async: false

  import PhoenixKitWarehouse.Test.FormRecovery

  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Roles
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitCatalogue.Catalogue
  alias PhoenixKitWarehouse.GoodsIssues
  alias PhoenixKitWarehouse.GoodsReceipts
  alias PhoenixKitWarehouse.InternalOrders
  alias PhoenixKitWarehouse.StockLedger
  alias PhoenixKitWarehouse.SupplierOrders
  alias PhoenixKitWarehouse.Test.FakeOrderSources
  alias PhoenixKitWarehouse.Test.Fixtures
  alias PhoenixKitWarehouse.Transfers

  @location "00000000-0000-0000-0000-000000000001"

  setup %{conn: conn} do
    {:ok, user} =
      Auth.register_user(%{
        "email" => "line-recovery-#{System.unique_integer([:positive])}@example.com",
        "password" => "password123456789",
        "first_name" => "Admin",
        "last_name" => "User"
      })

    {:ok, user} = Auth.admin_confirm_user(user)
    {:ok, _} = Roles.promote_to_admin(user)
    admin = Auth.get_user!(user.uuid)

    token = Auth.generate_user_session_token(admin)
    conn = conn |> Plug.Test.init_test_session(%{}) |> Plug.Conn.put_session(:user_token, token)

    {:ok, conn: conn, admin: admin}
  end

  defp line(item, field, quantity),
    do: %{"item_uuid" => item, "name" => "Item", field => quantity}

  # How long after the warning a second press counts; read by the page's process.
  defp confirm_after(ms) do
    Application.put_env(:phoenix_kit_warehouse, :posting_confirm_after_ms, ms)
    on_exit(fn -> Application.delete_env(:phoenix_kit_warehouse, :posting_confirm_after_ms) end)
  end

  # The button that posts each document.
  defp post_event(:internal_order), do: "conduct"
  defp post_event(:transfer), do: "ship"
  defp post_event(_kind), do: "post"

  # What was typed and not taken, as the page keeps it.
  defp held(view), do: :sys.get_state(view.pid).socket.assigns[:unaccepted] || %{}

  # What each document's page calls its quantity, and how the test writes and
  # reads the stored one.
  defp document(:internal_order) do
    %{
      segment: "internal-orders",
      prefix: "io-qty",
      tab: "items",
      field: "required_quantity",
      event: "set_required_qty",
      create: &InternalOrders.create_internal_order(%{location_uuid: @location, lines: &1}),
      get: &InternalOrders.get_internal_order!/1,
      save: &InternalOrders.update_draft(&1, %{lines: &2}),
      trash: &InternalOrders.soft_delete_internal_order/2
    }
  end

  defp document(:transfer) do
    %{
      segment: "transfers",
      prefix: "tr-qty",
      tab: "items",
      field: "transfer_quantity",
      event: "set_transfer_qty",
      create: &Transfers.create_transfer(%{lines: &1}),
      get: &Transfers.get_transfer!/1,
      save: &Transfers.update_draft(&1, %{lines: &2}),
      trash: &Transfers.soft_delete_transfer/2
    }
  end

  defp document(:goods_issue) do
    %{
      segment: "goods-issues",
      prefix: "gi-iss",
      tab: "lines",
      field: "issued_quantity",
      event: "set_issued_qty",
      create: &GoodsIssues.create_goods_issue(%{location_uuid: @location, lines: &1}),
      get: &GoodsIssues.get_goods_issue!/1,
      save: &GoodsIssues.update_draft(&1, %{lines: &2}),
      trash: &GoodsIssues.soft_delete/2
    }
  end

  defp document(:goods_receipt) do
    %{
      segment: "goods-receipts",
      prefix: "gr-rcv",
      tab: "lines",
      field: "received_quantity",
      event: "set_received_qty",
      create: &GoodsReceipts.create_goods_receipt(%{location_uuid: @location, lines: &1}),
      get: &GoodsReceipts.get_goods_receipt!/1,
      save: &GoodsReceipts.update_draft(&1, %{lines: &2}),
      trash: &GoodsReceipts.soft_delete/2
    }
  end

  defp document(:supplier_order) do
    {:ok, supplier} =
      Catalogue.create_supplier(%{
        name: "Recovery Supplier #{System.unique_integer([:positive])}",
        status: "active"
      })

    %{
      segment: "supplier-orders",
      prefix: "so-qty",
      tab: "lines",
      field: "ordered_quantity",
      event: "set_ordered_qty",
      create:
        &SupplierOrders.create_supplier_order(%{
          supplier_uuid: supplier.uuid,
          location_uuid: @location,
          lines: &1
        }),
      get: &SupplierOrders.get_supplier_order!/1,
      save: &SupplierOrders.update_draft(&1, %{lines: &2}),
      trash: &SupplierOrders.soft_delete_supplier_order/2
    }
  end

  # A draft with one line per quantity; `items` repeats an item to repeat a line.
  defp draft(kind, quantities, items \\ nil) do
    doc = document(kind)
    items = items || Enum.map(quantities, fn _ -> Ecto.UUID.generate() end)
    lines = Enum.zip_with(items, quantities, &line(&1, doc.field, &2))
    {:ok, record} = doc.create.(lines)

    Map.merge(doc, %{
      record: record,
      items: items,
      lines: lines,
      path: Routes.path("/admin/warehouse/#{doc.segment}/#{record.uuid}/#{doc.tab}"),
      general: Routes.path("/admin/warehouse/#{doc.segment}/#{record.uuid}")
    })
  end

  defp open(conn, doc) do
    {:ok, view, _html} = live(conn, doc.path)

    if doc.get.(doc.record.uuid).status == "draft",
      do: assert(has_element?(view, ~s(form[phx-change="#{doc.event}"])))

    view
  end

  # The stored quantities in line order, as `[{item_uuid, "quantity"}]`.
  defp stored(doc) do
    for line <- doc.get.(doc.record.uuid).lines do
      {line["item_uuid"], StockLedger.format_quantity(line[doc.field])}
    end
  end

  # Opens `doc`, lets `write` put something into it, and reconnects after
  # somebody else has saved 10 to the first line: 10 must stay.
  defp written_then_overtaken(conn, doc, write) do
    [a | _] = doc.items
    view = open(conn, doc)
    write.(view)
    old = render(view)
    {:ok, _} = doc.save.(doc.record, [line(a, doc.field, "10")])

    view = open(conn, doc)
    reconnect(old, view)
    save(view)

    assert stored(doc) == [{a, "10"}]
  end

  defp save_other(doc, quantity) do
    [a] = doc.items
    {:ok, _} = doc.save.(doc.record, [line(a, doc.field, quantity)])
  end

  # The warning at the line `item` names.
  defp changed(doc, item), do: "##{doc.prefix}-changed-#{item}"

  # Lines `a` and `b` hold 3 and 4; the page types 9 into `a`, then somebody
  # else saves `others` while the page is away.
  defp typed_and_away(conn, kind, others) do
    doc = draft(kind, ["3", "4"])
    [a, b] = doc.items
    view = open(conn, doc)
    type(view, doc.event, 0, doc.field, "9")
    old = render(view)

    [qa, qb] = others
    {:ok, _} = doc.save.(doc.record, [line(a, doc.field, qa), line(b, doc.field, qb)])

    view = open(conn, doc)
    reconnect(old, view)
    {view, doc}
  end

  defp away_again(view, conn, doc) do
    old = render(view)
    view = open(conn, doc)
    reconnect(old, view)
    view
  end

  # A recovery event made up by hand, as a typed number would look.
  defp forge_recovery(view, doc, item) do
    event = String.replace_prefix(doc.event, "set_", "recover_")
    render_hook(view, event, %{"line" => item, "saved" => "1", doc.field => "9"})
  end

  defp save(view) do
    render_click(view, "save_draft")
    view
  end

  test "the first press after a refused quantity says so, the second posts", %{conn: conn} do
    doc = draft(:goods_receipt, ["3"])
    [a] = doc.items
    view = open(conn, doc)

    type(view, doc.event, 0, doc.field, "abc")

    assert render_click(view, "post") =~ "Item: what was typed was not accepted"
    assert doc.get.(doc.record.uuid).status == "draft"

    confirm_after(0)
    render_click(view, "post")

    assert doc.get.(doc.record.uuid).status == "posted"
    assert stored(doc) == [{a, "3"}]
    assert Decimal.equal?(StockLedger.get_quantity(a, @location), Decimal.new("3"))
  end

  for {kind, button} <- [goods_receipt: "receive_all", supplier_order: "add_reserve"] do
    test "#{kind}: #{button} writes every quantity, so nothing stays held", %{conn: conn} do
      doc = draft(unquote(kind), ["3"])
      view = open(conn, doc)

      type(view, doc.event, 0, doc.field, "abc")
      assert map_size(held(view)) == 1
      render_click(view, unquote(button))

      assert held(view) == %{}
    end
  end

  for kind <- ~w(internal_order transfer)a do
    test "#{kind}: a removed line no longer holds the button", %{conn: conn} do
      doc = draft(unquote(kind), ["3", "4"])
      view = open(conn, doc)

      type(view, doc.event, 0, doc.field, "abc")
      assert map_size(held(view)) == 1
      render_click(view, "remove_line", click_params(view, "remove_line", 0))

      assert held(view) == %{}
    end
  end

  for kind <- ~w(internal_order transfer goods_issue goods_receipt supplier_order)a do
    describe "#{kind}: a reconnect" do
      @kind kind

      test "refuses a text that is not a quantity, draws the number back and names the item",
           %{conn: conn} do
        doc = draft(@kind, ["3", "4"])
        [a, b] = doc.items

        {:ok, _} =
          doc.save.(doc.record, [
            Map.put(line(a, doc.field, "3"), "name", "Hinge"),
            Map.put(line(b, doc.field, "4"), "name", "Handle")
          ])

        view = open(conn, doc)

        for bad <- ["abc", "12шт", "-5"] do
          before = input_id(render(view), doc.field, 1)
          html = type(view, doc.event, 1, doc.field, bad)

          assert html =~ "Handle: enter a number", inspect(bad)
          drawn = input_id(html, doc.field, 1)
          refute drawn == before, inspect(bad)
          assert has_element?(view, ~s(input##{drawn}[value="4"]))
        end

        save(view)
        assert stored(doc) == [{a, "3"}, {b, "4"}]
      end

      test "holds the posting button once after a refused text, without saving", %{conn: conn} do
        doc = draft(@kind, ["3"])
        [a] = doc.items
        view = open(conn, doc)

        type(view, doc.event, 0, doc.field, "9")
        type(view, doc.event, 0, doc.field, "abc")
        html = render_click(view, post_event(@kind))

        assert html =~ "Item: what was typed was not accepted"
        assert doc.get.(doc.record.uuid).status == "draft"
        assert stored(doc) == [{a, "3"}]
        assert map_size(held(view)) == 1
      end

      test "names the field drawn anew after a refusal, to be focused", %{conn: conn} do
        doc = draft(@kind, ["3"])
        view = open(conn, doc)

        type(view, doc.event, 0, doc.field, "abc")

        assert_push_event(view, "phoenix_kit_warehouse:refocus", %{id: id})
        assert has_element?(view, filled_by_the_script() <> ~s([id="#{id}"]))
      end

      test "moves no focus for a text that was not restored", %{conn: conn} do
        doc = draft(@kind, ["3"])
        old = conn |> open(doc) |> render()

        view = open(conn, doc)
        reconnect(old, view, &%{&1 | doc.field => "abc"})

        refute_push_event(view, "phoenix_kit_warehouse:refocus", %{})
      end

      test "stays held when the field sends the number the line has", %{conn: conn} do
        doc = draft(@kind, ["3"])
        view = open(conn, doc)

        type(view, doc.event, 0, doc.field, "abc")
        type(view, doc.event, 0, doc.field, "3")

        assert map_size(held(view)) == 1
        render_click(view, post_event(@kind))
        assert doc.get.(doc.record.uuid).status == "draft"
      end

      test "drops the red message once another number is taken", %{conn: conn} do
        doc = draft(@kind, ["3", "4"])
        view = open(conn, doc)

        type(view, doc.event, 0, doc.field, "abc")
        type(view, doc.event, 1, doc.field, "abc")

        assert type(view, doc.event, 1, doc.field, "6") =~ "enter a number"
        refute type(view, doc.event, 0, doc.field, "5") =~ "enter a number"

        html = render_click(view, "save_draft")
        assert html =~ "Draft saved"
        refute html =~ "enter a number"
      end

      test "does not post on a press made at once after the warning", %{conn: conn} do
        confirm_after(60_000)
        doc = draft(@kind, ["3"])
        view = open(conn, doc)

        type(view, doc.event, 0, doc.field, "abc")
        render_click(view, post_event(@kind))
        render_click(view, post_event(@kind))

        assert doc.get.(doc.record.uuid).status == "draft"
        assert map_size(held(view)) == 1

        confirm_after(0)

        # Let through: the page leaves, or it stays with nothing held.
        case render_click(view, post_event(@kind)) do
          {:error, {:live_redirect, _}} -> :ok
          html when is_binary(html) -> assert held(view) == %{}
        end
      end

      test "lets the button go once the same field took a value", %{conn: conn} do
        doc = draft(@kind, ["3"])
        view = open(conn, doc)

        type(view, doc.event, 0, doc.field, "abc")
        assert map_size(held(view)) == 1
        type(view, doc.event, 0, doc.field, "8")

        assert held(view) == %{}
      end

      test "saves a draft at once after a refused text", %{conn: conn} do
        doc = draft(@kind, ["3", "4"])
        [a, b] = doc.items
        view = open(conn, doc)

        type(view, doc.event, 1, doc.field, "9")
        type(view, doc.event, 0, doc.field, "abc")
        save(view)

        assert stored(doc) == [{a, "3"}, {b, "9"}]
      end

      test "holds the button after a text that was not restored", %{conn: conn} do
        doc = draft(@kind, ["3"])
        old = conn |> open(doc) |> render()

        view = open(conn, doc)
        reconnect(old, view, &%{&1 | doc.field => "abc"})

        assert map_size(held(view)) == 1
      end

      test "says that a number is too large and keeps the line", %{conn: conn} do
        doc = draft(@kind, ["3"])
        [a] = doc.items
        view = open(conn, doc)

        assert type(view, doc.event, 0, doc.field, "1000000000000") =~ "the number is too large"
        save(view)

        assert stored(doc) == [{a, "3"}]
      end

      test "takes an emptied field for zero", %{conn: conn} do
        doc = draft(@kind, ["3"])
        [a] = doc.items
        view = open(conn, doc)

        type(view, doc.event, 0, doc.field, "")
        save(view)

        assert stored(doc) == [{a, "0"}]
      end

      test "does not restore a text that is not a quantity, and says it once", %{conn: conn} do
        doc = draft(@kind, ["3", "0"])
        [a, b] = doc.items
        old = conn |> open(doc) |> render()

        view = open(conn, doc)
        first = render(view)

        reconnect(old, view, fn fields ->
          %{fields | doc.field => if(fields["line"] == a, do: "abc", else: "-5")}
        end)

        html = render(view)
        refute html =~ "enter a number"
        assert html =~ "Check the marked lines"

        # Each field holds the refused text until it is drawn anew, the one
        # saved as zero too.
        for {item, nth} <- [{a, 0}, {b, 1}] do
          assert has_element?(view, changed(doc, item), "not restored")
          refute input_id(html, doc.field, nth) == input_id(first, doc.field, nth)
        end

        save(view)
        assert stored(doc) == [{a, "3"}, {b, "0"}]
      end

      test "keeps what was typed and not saved", %{conn: conn} do
        doc = draft(@kind, ["1", "2", "3"])
        [a, b, c] = doc.items
        view = open(conn, doc)

        type(view, doc.event, 0, doc.field, "11")
        type(view, doc.event, 2, doc.field, "33")
        old = render(view)

        view = open(conn, doc)
        reconnect(old, view)
        save(view)

        assert stored(doc) == [{a, "11"}, {b, "2"}, {c, "33"}]
      end

      test "keeps a quantity on its line when the stored lines have changed", %{conn: conn} do
        doc = draft(@kind, ["1", "2"])
        [_a, b] = doc.items
        view = open(conn, doc)

        type(view, doc.event, 1, doc.field, "9")
        old = render(view)
        {:ok, _} = doc.save.(doc.record, [Enum.at(doc.lines, 1)])

        view = open(conn, doc)
        reconnect(old, view)
        save(view)

        assert stored(doc) == [{b, "9"}]
      end

      test "does not send a field nobody typed in over a newer quantity", %{conn: conn} do
        doc = draft(@kind, ["1", "0"])
        [a, b] = doc.items
        old = conn |> open(doc) |> render()

        {:ok, _} =
          doc.save.(doc.record, [line(a, doc.field, "100"), line(b, doc.field, "50")])

        view = open(conn, doc)

        # A field showing zero is cleared when it gets focus.
        reconnect(old, view, fn fields ->
          if fields[doc.field] == "0", do: %{fields | doc.field => ""}, else: fields
        end)

        save(view)

        assert stored(doc) == [{a, "100"}, {b, "50"}]
      end

      test "does not guess between two lines of one item, and says so", %{conn: conn} do
        item = Ecto.UUID.generate()
        doc = draft(@kind, ["1", "2"], [item, item])
        view = open(conn, doc)

        type(view, doc.event, 0, doc.field, "9")
        old = render(view)

        view = open(conn, doc)
        assert reconnect(old, view) =~ "were not restored"
        save(view)

        assert stored(doc) == [{item, "1"}, {item, "2"}]
      end

      test "a focused field left untouched does not bring the old number back", %{conn: conn} do
        doc = draft(@kind, ["3"])
        [a] = doc.items
        first = conn |> open(doc) |> render()

        {:ok, _} = doc.save.(doc.record, [line(a, doc.field, "10")])

        view = open(conn, doc)
        reconnect(first, view)
        second = render(view)
        refute has_element?(view, filled_by_the_script())

        # The browser does not redraw a focused field: unless it got a new id,
        # it still holds what it held, next to the new "saved" value.
        held =
          if input_id(second, doc.field) == input_id(first, doc.field),
            do: &%{&1 | doc.field => "3"},
            else: & &1

        view = open(conn, doc)
        reconnect(second, view, held)
        save(view)

        assert stored(doc) == [{a, "10"}]
      end

      test "takes the same number written another way for untouched", %{conn: conn} do
        doc = draft(@kind, ["5"])
        [a] = doc.items
        old = conn |> open(doc) |> render()

        {:ok, _} = doc.save.(doc.record, [line(a, doc.field, "8")])

        view = open(conn, doc)
        reconnect(old, view, &%{&1 | doc.field => "5,000"})
        save(view)

        assert stored(doc) == [{a, "8"}]
      end

      test "does not move a twin's number onto the line left of the pair", %{conn: conn} do
        item = Ecto.UUID.generate()
        doc = draft(@kind, ["1", "2"], [item, item])
        view = open(conn, doc)

        type(view, doc.event, 0, doc.field, "9")
        old = render(view)
        {:ok, _} = doc.save.(doc.record, [Enum.at(doc.lines, 1)])

        view = open(conn, doc)
        reconnect(old, view)
        save(view)

        assert stored(doc) == [{item, "2"}]
      end

      test "writes nothing to a document in the trash", %{conn: conn, admin: admin} do
        doc = draft(@kind, ["1"])
        [a] = doc.items
        {:ok, _} = doc.trash.(doc.record, admin.uuid)
        {:ok, view, _html} = live(conn, doc.path)
        lines = :sys.get_state(view.pid).socket.assigns.lines

        assert forge_recovery(view, doc, a) =~ "trash"
        assert :sys.get_state(view.pid).socket.assigns.lines == lines
        assert stored(doc) == [{a, "1"}]
      end

      test "changes nothing for a line that is not there", %{conn: conn} do
        doc = draft(@kind, ["1"])
        [a] = doc.items
        view = open(conn, doc)

        render_hook(view, doc.event, %{"line" => Ecto.UUID.generate(), doc.field => "9"})
        save(view)

        assert stored(doc) == [{a, "1"}]
      end
    end
  end

  for kind <- ~w(internal_order transfer goods_issue goods_receipt supplier_order)a do
    describe "#{kind}: the number a form was loaded with" do
      @kind kind

      test "is not taken for a typed one after a tab switch", %{conn: conn} do
        doc = draft(@kind, ["3"])
        [a] = doc.items
        view = open(conn, doc)

        save_other(doc, "10")
        render_patch(view, doc.general)
        render_patch(view, doc.path)
        old = render(view)

        view = open(conn, doc)
        reconnect(old, view)
        save(view)

        assert stored(doc) == [{a, "10"}]
      end

      test "moves with what this page saves", %{conn: conn} do
        doc = draft(@kind, ["3"])

        written_then_overtaken(conn, doc, fn view ->
          type(view, doc.event, 0, doc.field, "9")
          save(view)
        end)
      end
    end
  end

  for {kind, event, params} <- [
        {:goods_issue, "set_location", %{"location_uuid" => @location}},
        {:goods_issue, "set_reason", %{"reason" => "sale"}},
        {:goods_receipt, "set_location", %{"location_uuid" => @location}},
        {:transfer, "set_source_location", %{"location_uuid" => @location}}
      ] do
    @kind kind
    @other_event event
    @params params

    test "#{kind}: #{event} does not make the old number a typed one", %{conn: conn} do
      doc = draft(@kind, ["3"])
      [a] = doc.items
      view = open(conn, doc)

      save_other(doc, "10")
      render_hook(view, @other_event, @params)
      old = render(view)

      view = open(conn, doc)
      reconnect(old, view)
      save(view)

      assert stored(doc) == [{a, "10"}]
    end
  end

  test "goods_receipt: \"receive all\" moves the loaded numbers", %{conn: conn} do
    doc = draft(:goods_receipt, ["1"])
    [a] = doc.items

    {:ok, _} =
      doc.save.(doc.record, [Map.put(line(a, doc.field, "1"), "ordered_quantity", "7")])

    written_then_overtaken(conn, doc, &render_click(&1, "receive_all"))
  end

  test "supplier_order: the 10% reserve moves the loaded numbers", %{conn: conn} do
    doc = draft(:supplier_order, ["3"])
    [a] = doc.items

    {:ok, _} =
      doc.save.(doc.record, [Map.put(line(a, doc.field, "3"), "shortfall_quantity", "10")])

    written_then_overtaken(conn, doc, &render_click(&1, "add_reserve"))
  end

  test "supplier_order: a change of supplier writes the quantities", %{conn: conn} do
    doc = draft(:supplier_order, ["3"])

    {:ok, other} =
      Catalogue.create_supplier(%{
        name: "Other #{System.unique_integer([:positive])}",
        status: "active"
      })

    written_then_overtaken(conn, doc, fn view ->
      type(view, doc.event, 0, doc.field, "9")
      render_hook(view, "set_supplier", %{"supplier_uuid" => other.uuid})
    end)
  end

  test "goods_issue: a post refused for stock still wrote the quantities", %{conn: conn} do
    doc = draft(:goods_issue, ["3"])

    written_then_overtaken(conn, doc, fn view ->
      type(view, doc.event, 0, doc.field, "9")
      assert render_click(view, "post") =~ "Insufficient stock"
    end)
  end

  test "transfer: a refused shipment still wrote the quantities", %{conn: conn} do
    doc = draft(:transfer, ["3"])

    written_then_overtaken(conn, doc, fn view ->
      type(view, doc.event, 0, doc.field, "9")
      assert render_click(view, "ship") =~ "two different warehouses"
    end)
  end

  test "goods_issue: imported lines are loaded numbers too", %{conn: conn} do
    doc = draft(:goods_issue, ["3"])
    [a] = doc.items

    {:ok, io} =
      InternalOrders.create_internal_order(%{
        location_uuid: @location,
        lines: [line(Ecto.UUID.generate(), "required_quantity", "2")]
      })

    {:ok, io} = InternalOrders.post_internal_order(io, nil)

    written_then_overtaken(conn, doc, fn view ->
      # The tab switch reads the newer quantity into the document, which the
      # import then writes and draws.
      save_other(doc, "5")
      render_patch(view, doc.general)
      render_patch(view, doc.path)
      render_click(view, "open_io_picker")
      render_click(view, "source_picker_toggle", %{"uuid" => io.uuid})
      render_click(view, "source_picker_confirm")
      assert [{^a, "5"}, _imported] = stored(doc)
    end)
  end

  # Picks one source in the page's import dialog and imports it.
  defp import_from(view, uuid) do
    render_click(view, "open_source_picker")
    render_click(view, "source_picker_toggle", %{"uuid" => uuid})
    render_click(view, "source_picker_confirm")
  end

  test "goods_receipt: imported lines are loaded numbers too", %{conn: conn} do
    doc = draft(:goods_receipt, ["3"])
    [a] = doc.items

    {:ok, supplier} =
      Catalogue.create_supplier(%{
        name: "Imported #{System.unique_integer([:positive])}",
        status: "active"
      })

    {:ok, so} =
      SupplierOrders.create_supplier_order(%{
        supplier_uuid: supplier.uuid,
        location_uuid: @location,
        lines: [line(Ecto.UUID.generate(), "ordered_quantity", "2")]
      })

    {:ok, so} = SupplierOrders.post_supplier_order(so, nil)

    written_then_overtaken(conn, doc, fn view ->
      save_other(doc, "5")
      render_patch(view, doc.general)
      render_patch(view, doc.path)
      import_from(view, so.uuid)
      assert [{^a, "5"}, _imported] = stored(doc)
    end)
  end

  test "internal_order: an import that adds to a line moves its loaded number", %{conn: conn} do
    doc = draft(:internal_order, ["3"])
    [a] = doc.items
    source = Fixtures.insert_order!()

    FakeOrderSources.put_order(%{
      uuid: source.uuid,
      label: "Source",
      lines: [line(a, "required_quantity", "2")]
    })

    written_then_overtaken(conn, doc, fn view ->
      import_from(view, source.uuid)
      assert stored(doc) == [{a, "5"}]
    end)
  end

  test "supplier_order: an import that adds to a line moves its loaded number", %{conn: conn} do
    doc = draft(:supplier_order, ["3"])
    supplier = doc.record.supplier_uuid
    unique = System.unique_integer([:positive])

    {:ok, maker} = Catalogue.create_manufacturer(%{name: "Maker #{unique}", status: "active"})
    Catalogue.link_manufacturer_supplier(maker.uuid, supplier)
    {:ok, catalogue} = Catalogue.create_catalogue(%{name: "Cat #{unique}", status: "active"})

    {:ok, item} =
      Catalogue.create_item(%{
        name: "Item #{unique}",
        catalogue_uuid: catalogue.uuid,
        status: "active",
        manufacturer_uuid: maker.uuid
      })

    doc = %{doc | items: [item.uuid]}
    save_other(doc, "3")

    {:ok, io} =
      InternalOrders.create_internal_order(%{
        location_uuid: @location,
        lines: [line(item.uuid, "required_quantity", "2")]
      })

    {:ok, io} = InternalOrders.post_internal_order(io, nil)

    written_then_overtaken(conn, doc, fn view ->
      import_from(view, io.uuid)
      assert stored(doc) == [{item.uuid, "5"}]
    end)
  end

  test "goods_receipt: a refused post still wrote the quantities", %{conn: conn} do
    doc = draft(:goods_receipt, ["3"])
    [a] = doc.items

    # A line without an item cannot be received, so the post is refused.
    {:ok, _} =
      doc.save.(doc.record, [line(a, doc.field, "3"), line(nil, doc.field, "1")])

    written_then_overtaken(conn, doc, fn view ->
      type(view, doc.event, 0, doc.field, "9")
      assert render_click(view, "post") =~ "Failed to post goods receipt"
    end)
  end

  test "internal_order: a refused conduct still wrote the quantities", %{conn: conn} do
    doc = draft(:internal_order, ["3"])
    repo = PhoenixKit.RepoHelper.repo()
    table = "phoenix_kit_warehouse_internal_orders"

    # Somebody else conducts the order between the page's save and its conduct.
    repo.query!("""
    CREATE FUNCTION pkw_test_conducted() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      UPDATE #{table} SET status = 'posted' WHERE uuid = NEW.uuid;
      RETURN NULL;
    END $$
    """)

    repo.query!("""
    CREATE TRIGGER pkw_test_conducted AFTER UPDATE OF lines ON #{table}
    FOR EACH ROW EXECUTE FUNCTION pkw_test_conducted()
    """)

    written_then_overtaken(conn, doc, fn view ->
      type(view, doc.event, 0, doc.field, "9")
      assert render_click(view, "conduct") =~ "Document is already conducted"
      repo.query!("DROP TRIGGER pkw_test_conducted ON #{table}")
      repo.query!("UPDATE #{table} SET status = 'draft'")
    end)
  end

  test "supplier_order: a refused post still wrote the quantities", %{conn: conn} do
    doc = draft(:supplier_order, ["3"])
    {:ok, _} = SupplierOrders.update_draft(doc.record, %{supplier_uuid: nil})

    written_then_overtaken(conn, doc, fn view ->
      type(view, doc.event, 0, doc.field, "9")
      assert render_click(view, "post") =~ "Cannot post: please set a supplier first"
    end)
  end

  for kind <- ~w(internal_order transfer goods_issue goods_receipt supplier_order)a do
    describe "#{kind}: a line somebody else changed while the page was away" do
      @kind kind

      test "is warned about at the line, with the stored quantity", %{conn: conn} do
        {view, doc} = typed_and_away(conn, @kind, ["10", "4"])
        [a, b] = doc.items

        assert has_element?(view, changed(doc, a), "10")
        refute has_element?(view, changed(doc, b))
        save(view)
        assert stored(doc) == [{a, "9"}, {b, "4"}]
      end

      test "is not warned about when it was another line", %{conn: conn} do
        {view, doc} = typed_and_away(conn, @kind, ["3", "10"])
        [a, b] = doc.items

        refute has_element?(view, changed(doc, a))
        refute has_element?(view, changed(doc, b))
      end

      test "is not warned about when the other change is the typed number", %{conn: conn} do
        {view, doc} = typed_and_away(conn, @kind, ["9", "4"])
        [a, _b] = doc.items

        refute has_element?(view, changed(doc, a))
      end

      test "keeps the warning over a second reconnect, until Save", %{conn: conn} do
        {view, doc} = typed_and_away(conn, @kind, ["10", "4"])
        [a, _b] = doc.items
        view = away_again(view, conn, doc)

        assert has_element?(view, changed(doc, a), "10")
        save(view)
        refute has_element?(view, changed(doc, a))
      end

      test "says at the line that an emptied field was not restored", %{conn: conn} do
        doc = draft(@kind, ["3"])
        [a] = doc.items
        view = open(conn, doc)
        type(view, doc.event, 0, doc.field, "0")
        old = render(view)

        view = open(conn, doc)
        # A field showing zero is cleared when it gets focus.
        reconnect(old, view, &%{&1 | doc.field => ""})
        refute has_element?(view, filled_by_the_script())

        assert has_element?(view, changed(doc, a), "not restored")
        assert has_element?(view, changed(doc, a), "3")
        view = away_again(view, conn, doc)
        assert has_element?(view, changed(doc, a), "not restored")
        save(view)
        refute has_element?(view, changed(doc, a))
        assert stored(doc) == [{a, "3"}]
      end

      test "says nothing about a zero that was only cleared on focus", %{conn: conn} do
        doc = draft(@kind, ["0"])
        [a] = doc.items
        old = conn |> open(doc) |> render()

        view = open(conn, doc)
        reconnect(old, view, &%{&1 | doc.field => ""})

        refute has_element?(view, changed(doc, a))
      end

      test "keeps the warning when the field sends the same number again", %{conn: conn} do
        {view, doc} = typed_and_away(conn, @kind, ["10", "4"])
        [a, _b] = doc.items

        # Leaving a field sends what it holds once more.
        type(view, doc.event, 0, doc.field, "9")
        type(view, doc.event, 0, doc.field, "9.0")

        assert has_element?(view, changed(doc, a), "10")
      end

      test "keeps the emptied warning when the stored number is sent", %{conn: conn} do
        doc = draft(@kind, ["3"])
        [a] = doc.items
        view = open(conn, doc)
        type(view, doc.event, 0, doc.field, "0")
        old = render(view)

        view = open(conn, doc)
        reconnect(old, view, &%{&1 | doc.field => ""})
        refute has_element?(view, filled_by_the_script())
        # Drawing the focused field anew makes the browser send the new one.
        type(view, doc.event, 0, doc.field, "3")

        assert has_element?(view, changed(doc, a), "not restored")
      end

      test "says it at the top as well, and ties the warning to its field", %{conn: conn} do
        {view, doc} = typed_and_away(conn, @kind, ["10", "4"])
        [a, _b] = doc.items

        assert render(view) =~ "Check the marked lines"
        assert has_element?(view, ~s(input[aria-describedby="#{doc.prefix}-changed-#{a}"]))
      end

      test "drops the warning once the person changes the quantity", %{conn: conn} do
        {view, doc} = typed_and_away(conn, @kind, ["10", "4"])
        [a, _b] = doc.items

        type(view, doc.event, 0, doc.field, "8")

        refute has_element?(view, changed(doc, a))
        refute view |> away_again(conn, doc) |> has_element?(changed(doc, a))
      end
    end
  end

  for kind <- ~w(internal_order transfer)a do
    describe "#{kind}: a line removed or added and not saved" do
      @kind kind

      test "a removed line takes its warning with it", %{conn: conn} do
        {:ok, catalogue} =
          Catalogue.create_catalogue(%{name: "Cat #{System.unique_integer([:positive])}"})

        {:ok, item} =
          Catalogue.create_item(%{
            name: "Readded",
            catalogue_uuid: catalogue.uuid,
            status: "active"
          })

        doc = draft(@kind, ["3"], [item.uuid])
        view = open(conn, doc)
        type(view, doc.event, 0, doc.field, "9")
        old = render(view)
        {:ok, _} = doc.save.(doc.record, [line(item.uuid, doc.field, "10")])
        view = open(conn, doc)
        reconnect(old, view)
        assert has_element?(view, changed(doc, item.uuid))

        render_click(view, "remove_line", %{"line" => item.uuid})
        send(view.pid, {:items_selected, %{picks: [%{uuid: item.uuid, qty: Decimal.new("1")}]}})

        assert has_element?(view, ~s(input[name="#{doc.field}"]))
        refute has_element?(view, changed(doc, item.uuid))
      end

      test "a removed line comes back and the others keep their quantities", %{conn: conn} do
        doc = draft(@kind, ["1", "2", "3"])
        [a, b, c] = doc.items
        view = open(conn, doc)

        type(view, doc.event, 0, doc.field, "11")
        type(view, doc.event, 2, doc.field, "33")
        render_click(view, "remove_line", click_params(view, "remove_line", 1))
        old = render(view)

        view = open(conn, doc)
        reconnect(old, view)
        save(view)

        assert stored(doc) == [{a, "11"}, {b, "2"}, {c, "33"}]
      end

      test "a second click on a removed line removes nothing more", %{conn: conn} do
        doc = draft(@kind, ["1", "2", "3"])
        [a, _b, c] = doc.items
        view = open(conn, doc)
        params = click_params(view, "remove_line", 1)

        render_click(view, "remove_line", params)
        render_click(view, "remove_line", params)
        save(view)

        assert stored(doc) == [{a, "1"}, {c, "3"}]
      end

      test "a second click on a removed twin leaves the other one", %{conn: conn} do
        item = Ecto.UUID.generate()
        doc = draft(@kind, ["1", "2"], [item, item])
        view = open(conn, doc)
        params = click_params(view, "remove_line", 0)

        render_click(view, "remove_line", params)
        render_click(view, "remove_line", params)
        save(view)

        assert stored(doc) == [{item, "2"}]
      end

      test "an added line is gone, and its quantity goes nowhere else", %{conn: conn} do
        {:ok, catalogue} =
          Catalogue.create_catalogue(%{name: "Recovery #{System.unique_integer([:positive])}"})

        {:ok, item} =
          Catalogue.create_item(%{
            name: "Added item",
            catalogue_uuid: catalogue.uuid,
            status: "active"
          })

        doc = draft(@kind, ["1"])
        [a] = doc.items
        view = open(conn, doc)

        render_click(view, "remove_line", click_params(view, "remove_line", 0))
        send(view.pid, {:items_selected, %{picks: [%{uuid: item.uuid, qty: Decimal.new(3)}]}})
        type(view, doc.event, 0, doc.field, "5")
        old = render(view)

        view = open(conn, doc)
        reconnect(old, view)
        save(view)

        assert stored(doc) == [{a, "1"}]
      end
    end
  end

  test "a posted document and the stock stay as they are", %{conn: conn, admin: admin} do
    doc = draft(:goods_issue, ["1"])
    [a] = doc.items
    {:ok, _} = StockLedger.upsert_quantity(a, Decimal.new("10"), location_uuid: @location)

    view = open(conn, doc)
    type(view, doc.event, 0, doc.field, "4")
    old = render(view)

    {:ok, _} = GoodsIssues.post_goods_issue(doc.get.(doc.record.uuid), admin.uuid)

    view = open(conn, doc)
    reconnect(old, view)

    refute has_element?(view, ~s(form[phx-change="#{doc.event}"]))

    forge_recovery(view, doc, a)
    save(view)

    assert stored(doc) == [{a, "1"}]

    assert [%{quantity: left}] = StockLedger.stock_for_items_at_location([a], @location)
    assert Decimal.equal?(left, Decimal.new("9"))
  end
end
