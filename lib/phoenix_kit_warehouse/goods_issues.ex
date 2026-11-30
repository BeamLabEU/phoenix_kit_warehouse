defmodule PhoenixKitWarehouse.GoodsIssues do
  @moduledoc """
  Context for managing goods issues (materials written off to production).

  A goods issue registers materials leaving the warehouse into production.
  It DECREASES warehouse stock when posted. There is NO repost —
  posting a goods issue is a conditional decrement operation. If any line has
  insufficient stock the ENTIRE Multi rolls back. Correction after posting is
  limited to note and storage_folder only.
  """

  use Gettext, backend: PhoenixKitWarehouse.Gettext

  import Ecto.Query

  alias PhoenixKitWarehouse.ActivityLog
  alias PhoenixKitWarehouse.CommittedQuantities
  alias PhoenixKitWarehouse.DraftTrash
  alias PhoenixKitWarehouse.GoodsIssue
  alias PhoenixKitWarehouse.InternalOrder
  alias PhoenixKitWarehouse.LineOptions
  alias PhoenixKitWarehouse.PostingSupport
  alias PhoenixKitWarehouse.SourceKinds
  alias PhoenixKitWarehouse.Stock
  alias PhoenixKitWarehouse.StockLedger

  defp repo, do: PhoenixKit.RepoHelper.repo()

  # ---------------------------------------------------------------------------
  # Reasons
  # ---------------------------------------------------------------------------

  @doc """
  `[{value, label}]` for every goods-issue reason, in display order, labels
  translated in the current Gettext locale.
  """
  def reason_options, do: Enum.map(GoodsIssue.reasons(), &{&1, reason_label(&1)})

  @doc "Translated label of a reason; an unknown value is returned as is."
  def reason_label("production"), do: dgettext("default", "Production")
  def reason_label("sale"), do: dgettext("default", "Sale")
  def reason_label("damage"), do: dgettext("default", "Damage")
  def reason_label("other"), do: dgettext("default", "Other")
  def reason_label(other), do: other

  # ---------------------------------------------------------------------------
  # Queries
  # ---------------------------------------------------------------------------

  @doc """
  Lists non-deleted goods issues ordered by number descending (newest first).

  `opts`:
    * `:trashed` (default `false`) - `true` lists the trashed issues instead
      (any status, same order), the content of the trash view.
  """
  def list_goods_issues(opts \\ []) do
    GoodsIssue
    |> DraftTrash.scope(Keyword.get(opts, :trashed, false))
    |> order_by([i], desc: i.number)
    |> repo().all()
  end

  @doc "Counts the trashed goods issues (any status)."
  @spec count_trashed_goods_issues() :: non_neg_integer()
  def count_trashed_goods_issues, do: DraftTrash.count_trashed(GoodsIssue)

  @doc "Returns the goods issue or raises."
  def get_goods_issue!(uuid), do: repo().get!(GoodsIssue, uuid)

  @doc "Returns `{:ok, issue}` or `{:error, :not_found}`."
  def get_goods_issue(uuid) do
    case repo().get(GoodsIssue, uuid) do
      nil -> {:error, :not_found}
      issue -> {:ok, issue}
    end
  end

  # ---------------------------------------------------------------------------
  # Draft CRUD
  # ---------------------------------------------------------------------------

  @doc """
  Creates a new draft goods issue.

  `location_uuid` defaults to the configured default warehouse when not given.
  `created_by_uuid` is set programmatically — not via cast.
  """
  def create_goods_issue(attrs) do
    location_uuid =
      Map.get(attrs, :location_uuid) || Map.get(attrs, "location_uuid") ||
        StockLedger.default_location_uuid()

    attrs = Map.put(attrs, :location_uuid, location_uuid)
    created_by_uuid = Map.get(attrs, :created_by_uuid) || Map.get(attrs, "created_by_uuid")

    %GoodsIssue{}
    |> GoodsIssue.changeset(attrs)
    |> Ecto.Changeset.put_change(:created_by_uuid, created_by_uuid)
    |> repo().insert()
  end

  @doc """
  Imports lines from one or more posted internal orders into an existing draft
  goods issue.

  Lines are merged by item and options (`LineOptions.line_key/1`, quantities
  summed). The primary internal
  order is taken as the first UUID in `io_uuids`; its own UUID is set on the
  goods issue when it currently has no `internal_order_uuid` set. Source
  references (`source_refs`) are enriched with the traceability chain — each
  selected internal order plus the customer order(s)/sub-order(s) that fed it
  (from its own `source_refs`) — deduplicating by `{type, uuid}`.

  `issued_quantity` is set to `required_quantity` (same as `create_from_internal_order/2`).
  `unit_value` is left nil.

  Returns `{:ok, updated_issue}` or `{:error, reason}`.
  """
  def import_from_internal_orders(
        %GoodsIssue{status: "draft"} = issue,
        io_uuids,
        _actor_uuid
      )
      when is_list(io_uuids) and io_uuids != [] do
    orders = load_posted_internal_orders(io_uuids)

    if orders == [] do
      {:error, :no_valid_orders}
    else
      committed =
        CommittedQuantities.compute(
          GoodsIssue,
          ["internal_order"],
          Enum.map(orders, & &1.uuid),
          "issued_quantity"
        )

      outstanding_by_io =
        Map.new(orders, fn io ->
          {io.uuid, outstanding_lines_for_io(io, Map.get(committed, io.uuid, %{}))}
        end)

      merged_lines = merge_lines_from_orders(issue.lines, orders, outstanding_by_io)

      primary = hd(orders)

      internal_order_uuid =
        if is_nil(issue.internal_order_uuid), do: primary.uuid, else: issue.internal_order_uuid

      top_refs = derive_top_refs(orders)

      source_refs_with_top =
        (issue.source_refs ++ top_refs)
        |> Enum.uniq_by(&{&1["type"], &1["uuid"]})

      # A ref without `"lines"` (as `create_from_internal_order/2` writes it)
      # was netted as the whole issue, which now holds the imported lines too,
      # so it stays as it is.
      updated_refs =
        Enum.reduce(orders, source_refs_with_top, fn io, acc_refs ->
          if CommittedQuantities.whole_document_ref?(acc_refs, "internal_order", io.uuid) do
            acc_refs
          else
            CommittedQuantities.merge_ref(
              acc_refs,
              "internal_order",
              io.uuid,
              remaining_by_item(Map.get(outstanding_by_io, io.uuid, []))
            )
          end
        end)

      attrs = %{
        lines: merged_lines,
        internal_order_uuid: internal_order_uuid,
        source_refs: updated_refs
      }

      update_draft(issue, attrs)
    end
  end

  def import_from_internal_orders(%GoodsIssue{status: "draft"}, [], _actor_uuid) do
    {:error, :no_valid_orders}
  end

  def import_from_internal_orders(%GoodsIssue{}, _io_uuids, _actor_uuid) do
    {:error, :not_draft}
  end

  # ---------------------------------------------------------------------------
  # Private helpers for import
  # ---------------------------------------------------------------------------

  defp load_posted_internal_orders(uuids) do
    uuids = Enum.filter(uuids, & &1)

    InternalOrder
    |> where([o], o.uuid in ^uuids and o.status == "posted" and is_nil(o.deleted_at))
    |> repo().all()
    |> Enum.sort_by(&Enum.find_index(uuids, fn u -> u == &1.uuid end))
  end

  # Customer order(s)/sub-order(s) that fed the given internal orders (from their
  # own source_refs) — purely informational chain display, not quantity-bearing.
  defp derive_top_refs(internal_orders) do
    internal_orders
    |> Enum.flat_map(fn io -> io.source_refs || [] end)
    |> Enum.filter(&(&1["type"] in ["order", "sub_order"]))
    |> Enum.uniq_by(&{&1["type"], &1["uuid"]})
  end

  # `[{line, Decimal}]`: what each line of this IO still lacks after netting
  # out the quantity already committed to other (or this) goods issue(s).
  defp outstanding_lines_for_io(io, committed_for_io) do
    io.lines
    |> Enum.uniq_by(&LineOptions.line_key/1)
    |> LineOptions.outstanding("required_quantity", committed_for_io)
  end

  # The `"lines"` of a source ref are per item.
  defp remaining_by_item(outstanding) do
    Enum.reduce(outstanding, %{}, fn {line, remaining}, acc ->
      Map.update(acc, line["item_uuid"], remaining, &Decimal.add(&1, remaining))
    end)
  end

  defp merge_lines_from_orders(existing_lines, orders, outstanding_by_io) do
    new_lines =
      orders
      |> Enum.flat_map(fn order ->
        outstanding_by_io
        |> Map.get(order.uuid, [])
        |> Enum.reject(fn {_line, remaining} -> Decimal.equal?(remaining, Decimal.new("0")) end)
        |> Enum.map(fn {line, remaining} -> issue_line(line, remaining) end)
      end)

    Enum.reduce(new_lines, existing_lines, fn new_line, acc ->
      line_key = LineOptions.line_key(new_line)
      existing_idx = Enum.find_index(acc, &(LineOptions.line_key(&1) == line_key))

      if existing_idx do
        List.update_at(acc, existing_idx, fn existing ->
          existing_qty = StockLedger.to_decimal(existing["issued_quantity"])
          new_qty = StockLedger.to_decimal(new_line["issued_quantity"])
          Map.put(existing, "issued_quantity", Decimal.add(existing_qty, new_qty))
        end)
      else
        acc ++ [new_line]
      end
    end)
  end

  # The goods-issue line of an internal order line.
  defp issue_line(line, issued_quantity) do
    LineOptions.carry(
      %{
        "item_uuid" => line["item_uuid"],
        "name" => line["name"],
        "sku" => line["sku"],
        "unit" => line["unit"],
        "catalogue_uuid" => line["catalogue_uuid"],
        "issued_quantity" => issued_quantity,
        "unit_value" => nil
      },
      line
    )
  end

  @doc """
  Creates a draft goods issue from a posted internal order.

  Lines are copied from the internal order with:
  - `issued_quantity` defaulting to the internal order line's `required_quantity`
    (the keeper adjusts down if fewer are actually available/needed).

  Sets `internal_order_uuid`, `location_uuid`, and propagates `source_refs`
  (the internal order's own registered-kind refs plus an `"internal_order"` ref
  for the source itself) so traceability is preserved.
  """
  def create_from_internal_order(internal_order, actor_uuid) do
    lines =
      internal_order.lines
      |> Enum.uniq_by(&LineOptions.line_key/1)
      |> Enum.map(&issue_line(&1, &1["required_quantity"] || Decimal.new("0")))

    source_refs =
      ([%{"type" => "internal_order", "uuid" => internal_order.uuid}] ++
         Enum.filter(internal_order.source_refs || [], &registered_kind?(&1["type"])))
      |> Enum.uniq_by(&{&1["type"], &1["uuid"]})

    attrs = %{
      internal_order_uuid: internal_order.uuid,
      location_uuid: internal_order.location_uuid || StockLedger.default_location_uuid(),
      lines: lines,
      source_refs: source_refs
    }

    %GoodsIssue{}
    |> GoodsIssue.changeset(attrs)
    |> Ecto.Changeset.put_change(:created_by_uuid, actor_uuid)
    |> repo().insert()
  end

  @doc """
  Creates a goods issue and posts it in ONE transaction. DECREASES warehouse
  stock.

  `attrs` takes `:location_uuid` (default warehouse when absent), `:lines`
  (each `%{"item_uuid" => uuid, "issued_quantity" => qty}`, plus the optional
  descriptive keys the form uses and `"options"`, see
  `PhoenixKitWarehouse.LineOptions`), `:reason` (default `"production"`),
  `:external_ref`, `:note` and `:created_by_uuid` (defaults to
  `performed_by_uuid`). Atom or string keys. Source references are either
  given as `:source_refs` (`[%{"type" => kind, "uuid" => id}]`, stored with the
  document in the same transaction; the kinds are not checked here) or attached
  afterwards with `add_source_ref/3`, which validates the kind.

  Everything that can be checked is checked BEFORE the document row is
  inserted: a failure leaves no draft behind and consumes no document number
  (the number is drawn by the INSERT, and a sequence is not rolled back).

  Returns:
  - `{:ok, posted_issue}`;
  - `{:ok, :already_posted, existing_issue}` when a posted, non-deleted goods
    issue already carries the same `external_ref` — nothing is written, and
    the lines are not compared with the existing document's;
  - `{:error, {:insufficient_stock, [%{item_uuid:, requested:, available:}]}}`
    listing EVERY short item, once each with the total of its lines, in line
    order, after locking the stock rows (the plain post path halts at the
    first line it cannot cover);
  - `{:error, {:duplicate_lines, item_uuids}}` when an item appears with the
    same options on more than one line (the plain post path silently keeps the
    first);
  - `{:error, {:invalid_quantity, item_uuids}}` for a negative, missing, blank
    or unparseable quantity;
  - `{:error, :no_lines | :invalid_lines}`;
  - `{:error, %Ecto.Changeset{}}` for an invalid `reason`, `external_ref`, etc.
  """
  def create_and_post(attrs, performed_by_uuid) when is_map(attrs) do
    PostingSupport.create_and_post(attrs, performed_by_uuid,
      schema: GoodsIssue,
      quantity_key: "issued_quantity",
      changeset: fn attrs, created_by_uuid ->
        %GoodsIssue{}
        |> GoodsIssue.changeset(attrs)
        |> Ecto.Changeset.put_change(:created_by_uuid, created_by_uuid)
      end,
      guard: fn repo, changeset ->
        check_stock(
          Ecto.Changeset.get_field(changeset, :lines),
          Ecto.Changeset.get_field(changeset, :location_uuid),
          repo
        )
      end,
      post: &apply_stock_and_post(&2, performed_by_uuid, &1)
    )
  end

  # Locks the stock rows of every line (in a stable order, so two concurrent
  # callers cannot deadlock) and reports ALL items whose lines together cannot
  # be covered.
  defp check_stock(lines, location_uuid, repo) do
    item_uuids = Enum.map(lines, & &1["item_uuid"])

    available =
      from(s in Stock,
        where: s.item_uuid in ^item_uuids and s.location_uuid == ^location_uuid,
        order_by: s.item_uuid,
        lock: "FOR UPDATE",
        select: {s.item_uuid, s.quantity}
      )
      |> repo.all()
      |> Map.new()

    totals = LineOptions.totals_by_item(lines, "issued_quantity")

    short =
      Enum.flat_map(Enum.uniq(item_uuids), fn item_uuid ->
        requested = totals[item_uuid]
        on_hand = Map.get(available, item_uuid, Decimal.new("0"))

        if Decimal.gt?(requested, 0) and Decimal.lt?(on_hand, requested) do
          [%{item_uuid: item_uuid, requested: requested, available: on_hand}]
        else
          []
        end
      end)

    case short do
      [] -> {:ok, :covered}
      _ -> {:error, {:insufficient_stock, short}}
    end
  end

  @doc """
  Updates a draft goods issue. Returns `{:error, :not_draft}` when not in
  draft status, `{:error, :deleted}` when it is in the trash.

  Locks the row FOR UPDATE and re-checks status == "draft" in the DB (not
  just the in-memory struct) so a stale tab cannot overwrite an issue that
  was posted concurrently by another tab/user.
  """
  def update_draft(%GoodsIssue{uuid: uuid}, attrs) do
    multi =
      uuid
      |> lock_status_step("draft", :not_draft)
      |> Ecto.Multi.update(:update, fn %{lock_status: locked} ->
        GoodsIssue.changeset(locked, attrs)
      end)

    case repo().transaction(multi) do
      {:ok, %{update: updated}} -> {:ok, updated}
      {:error, _op, reason, _changes} -> {:error, reason}
    end
  end

  @doc """
  Manually attaches a traceability reference to a goods issue.

  `"internal_order"` is always valid (intra-module). Any other `type` must be
  a kind registered via `PhoenixKitWarehouse.SourceKinds`.
  Pure metadata — does not touch `lines` and is not gated to draft status.
  A duplicate `{type, uuid}` pair is a no-op. Returns `{:error, :deleted}` for
  a document in the trash.
  """
  def add_source_ref(%GoodsIssue{} = issue, type, uuid) do
    if valid_ref_type?(type) do
      new_ref = %{"type" => type, "uuid" => uuid}

      refs =
        ((issue.source_refs || []) ++ [new_ref])
        |> Enum.uniq_by(&{&1["type"], &1["uuid"]})

      update_source_refs(issue, refs)
    else
      {:error, :invalid_ref_type}
    end
  end

  defp valid_ref_type?("internal_order"), do: true
  defp valid_ref_type?(type), do: registered_kind?(type)

  defp registered_kind?(type), do: type in Enum.map(SourceKinds.list_kinds(), & &1.kind)

  @doc """
  Detaches a traceability reference from a goods issue. No-op when the
  `{type, uuid}` pair isn't present. Returns `{:error, :deleted}` for a
  document in the trash.
  """
  def remove_source_ref(%GoodsIssue{} = issue, type, uuid) do
    refs = Enum.reject(issue.source_refs || [], &(&1["type"] == type and &1["uuid"] == uuid))

    update_source_refs(issue, refs)
  end

  # The trash is read from the row (locked), not from the struct, which may be
  # a tab behind.
  defp update_source_refs(issue, refs) do
    issue
    |> GoodsIssue.changeset(%{source_refs: refs})
    |> then(&DraftTrash.update_unless_trashed(GoodsIssue, &1))
  end

  # ---------------------------------------------------------------------------
  # Posting — DECREASES stock
  # ---------------------------------------------------------------------------

  @doc """
  Posts a goods issue in an `Ecto.Multi` transaction. DECREASES warehouse stock.

  - Locks the row FOR UPDATE and re-checks status == "draft" (prevents double-posting).
  - Deduplicates lines by item and options (`LineOptions.line_key/1`).
  - For each line with issued_quantity > 0:
    - Captures `previous_quantity` = the on-hand before this line, for audit
      (a second line of an item starts where the first ended).
    - Calls `StockLedger.issue_quantity/3` (conditional decrement — WHERE quantity >= qty).
    - If ANY line returns `{:error, {:insufficient_stock, _}}`, the WHOLE Multi
      rolls back: stock is unchanged and the document stays draft.
  - Lines with issued_quantity == 0 contribute no stock change.
  - Merges `previous_quantity` into the persisted lines (audit trail).
  - Flips status → "posted", sets posted_at and performed_by_uuid.

  Returns `{:error, :not_draft}` for non-draft issues and `{:error, :deleted}`
  for one in the trash.
  Returns `{:error, {:insufficient_stock, item_uuid}}` when any line cannot be
  fulfilled; the entire transaction is rolled back.
  """
  def post_goods_issue(%GoodsIssue{status: status}, _performed_by_uuid)
      when status != "draft" do
    {:error, :not_draft}
  end

  def post_goods_issue(%GoodsIssue{} = issue, performed_by_uuid) do
    multi =
      issue.uuid
      |> lock_status_step("draft", :not_draft)
      |> Ecto.Multi.run(:post, fn repo, %{lock_status: locked} ->
        apply_stock_and_post(locked, performed_by_uuid, repo)
      end)

    case repo().transaction(multi) do
      {:ok, %{post: posted}} -> {:ok, posted}
      {:error, _op, reason, _changes} -> {:error, reason}
    end
  end

  defp apply_stock_and_post(locked, performed_by_uuid, repo) do
    lines = Enum.uniq_by(locked.lines, &LineOptions.line_key/1)

    item_uuids = lines |> Enum.map(& &1["item_uuid"]) |> Enum.filter(& &1) |> Enum.uniq()

    stock_map =
      item_uuids
      |> StockLedger.stock_for_items_at_location(locked.location_uuid, repo)
      |> Map.new(&{&1.item_uuid, &1})

    case issue_lines(lines, stock_map, locked.location_uuid, repo) do
      {:ok, audited_lines} ->
        locked
        |> GoodsIssue.post_changeset(audited_lines, performed_by_uuid)
        |> repo.update()

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Each line's stock row is decremented (and so locked) in item order,
  # whatever the order of the document's lines — the order `create_and_post/2`
  # and goods receipts lock in — so a draft posted from the UI cannot deadlock
  # with them or with another draft that carries the same items in the opposite
  # order. The audited lines are returned in the document's own order.
  defp issue_lines(lines, stock_map, location_uuid, repo) do
    lines
    |> Enum.with_index()
    |> Enum.sort_by(fn {line, _index} -> String.downcase(line["item_uuid"] || "") end)
    |> Enum.reduce_while({:ok, [], %{}}, fn {line, index}, {:ok, acc, issued} ->
      item_uuid = line["item_uuid"]
      issued_qty = StockLedger.to_decimal(line["issued_quantity"])
      earlier = Map.get(issued, item_uuid, Decimal.new("0"))

      prior = Map.get(stock_map, item_uuid)
      on_hand = if prior, do: prior.quantity, else: Decimal.new("0")
      audited_line = Map.put(line, "previous_quantity", Decimal.sub(on_hand, earlier))
      issued = Map.put(issued, item_uuid, Decimal.add(earlier, issued_qty))

      case maybe_issue(item_uuid, issued_qty, location_uuid, repo) do
        :skip -> {:cont, {:ok, [{index, audited_line} | acc], issued}}
        {:ok, _new_qty} -> {:cont, {:ok, [{index, audited_line} | acc], issued}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, indexed, _issued} ->
        {:ok, indexed |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(&elem(&1, 1))}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp maybe_issue(item_uuid, issued_qty, location_uuid, repo) do
    if Decimal.equal?(issued_qty, Decimal.new("0")) do
      :skip
    else
      StockLedger.issue_quantity(item_uuid, issued_qty,
        location_uuid: location_uuid,
        repo: repo
      )
    end
  end

  # ---------------------------------------------------------------------------
  # Soft delete
  # ---------------------------------------------------------------------------

  @doc """
  Soft-deletes a draft goods issue (sends it to the trash).

  Locks the row and moves it only while it is still a live draft in the
  database, so a draft posted in another tab is not trashed from a stale
  struct. Returns `{:ok, issue}`, `{:error, :not_draft}` for posted documents,
  `{:error, :deleted}` when it is already in the trash and
  `{:error, :not_found}` for a row that no longer exists. Logged as
  `warehouse.goods_issue.trashed` after the commit.

  A trashed issue no longer holds its share of the internal orders it was
  imported from, so another issue can import it meanwhile; see
  `overcommitted_internal_orders/1` after a restore.
  """
  @spec soft_delete(GoodsIssue.t(), Ecto.UUID.t() | nil) ::
          {:ok, GoodsIssue.t()} | {:error, :not_draft | :deleted | :not_found}
  def soft_delete(%GoodsIssue{status: "draft", uuid: uuid}, actor_uuid) do
    with {:ok, trashed} <- DraftTrash.trash_one(GoodsIssue, uuid, actor_uuid) do
      ActivityLog.log_goods_issue_trashed(trashed, actor_uuid: actor_uuid, reason: "manual")
      {:ok, trashed}
    end
  end

  def soft_delete(%GoodsIssue{}, _actor_uuid), do: {:error, :not_draft}

  @doc """
  Brings a trashed draft goods issue back.

  Returns `{:ok, issue}`, `{:error, :not_deleted}` for a live one,
  `{:error, :not_draft}` for a trashed posted issue (legacy; it stays in the
  trash) or `{:error, :not_found}`. Logged as `warehouse.goods_issue.restored`
  after the commit. The restore is not refused and the lines are not cut when
  the internal orders are now over-reserved; ask
  `overcommitted_internal_orders/1` to warn about it.
  """
  @spec restore_goods_issue(GoodsIssue.t(), Ecto.UUID.t() | nil) ::
          {:ok, GoodsIssue.t()} | {:error, :not_deleted | :not_draft | :not_found}
  def restore_goods_issue(%GoodsIssue{uuid: uuid}, actor_uuid) do
    with {:ok, restored} <- DraftTrash.restore_one(GoodsIssue, uuid) do
      ActivityLog.log_goods_issue_restored(restored, actor_uuid: actor_uuid)
      {:ok, restored}
    end
  end

  @doc """
  The internal orders the issue refers to (its `"internal_order"` source refs)
  that are posted and not in the trash, and where on at least one line the
  quantity held by the live goods issues (drafts and posted ones, this issue
  included) is greater than the internal order's own quantity. Sorted by
  number.

  The held quantity is counted the way an import counts it
  (`CommittedQuantities`, from each ref's `"lines"`); only the internal
  order's own items are compared. Meant for the warning after
  `restore_goods_issue/2`.

  This is a known approximation: a legacy ref without `"lines"` counts every
  line of its goods issue against the internal order, so the warning can be
  a false one for such documents. An item on several lines of the internal
  order (different options) is compared by the total of those lines.
  """
  @spec overcommitted_internal_orders(GoodsIssue.t()) :: [InternalOrder.t()]
  def overcommitted_internal_orders(%GoodsIssue{source_refs: refs}) do
    io_uuids =
      for %{"type" => "internal_order", "uuid" => uuid} <- refs || [],
          is_binary(uuid),
          uniq: true,
          do: uuid

    case load_posted_internal_orders(io_uuids) do
      [] ->
        []

      orders ->
        committed =
          CommittedQuantities.compute(
            GoodsIssue,
            ["internal_order"],
            Enum.map(orders, & &1.uuid),
            "issued_quantity"
          )

        orders
        |> Enum.filter(&overcommitted?(&1, Map.get(committed, &1.uuid, %{})))
        |> Enum.sort_by(& &1.number)
    end
  end

  defp overcommitted?(%InternalOrder{lines: lines}, committed) do
    lines
    |> Enum.uniq_by(&LineOptions.line_key/1)
    |> LineOptions.totals_by_item("required_quantity")
    |> Enum.any?(fn {item_uuid, required} ->
      Decimal.gt?(Map.get(committed, item_uuid, Decimal.new("0")), required)
    end)
  end

  # ---------------------------------------------------------------------------
  # Correction (note + storage_folder on posted)
  # ---------------------------------------------------------------------------

  @doc """
  Corrects the note and/or storage_folder_uuid of a goods issue without
  changing status or lines. Works on documents in any status.
  Lines are immutable once posted.
  """
  def correct_goods_issue(%GoodsIssue{} = issue, attrs) do
    issue
    |> GoodsIssue.correction_changeset(attrs)
    |> repo().update()
  end

  # ---------------------------------------------------------------------------
  # Storage folder
  # ---------------------------------------------------------------------------

  @doc """
  Sets the `storage_folder_uuid` on a goods issue.
  Works on documents in any status.
  """
  def set_storage_folder(%GoodsIssue{} = issue, storage_folder_uuid) do
    issue
    |> GoodsIssue.storage_changeset(%{storage_folder_uuid: storage_folder_uuid})
    |> repo().update()
  end

  # ---------------------------------------------------------------------------
  # Private helpers
  # ---------------------------------------------------------------------------

  # Locks the row FOR UPDATE and asserts it is still in `expected_status` (a
  # draft also out of the trash: a trashed one answers `:deleted`).
  defp lock_status_step(uuid, expected_status, error),
    do: DraftTrash.lock_status_step(GoodsIssue, uuid, expected_status, error)
end
