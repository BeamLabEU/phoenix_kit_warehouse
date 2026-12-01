defmodule PhoenixKitWarehouse.Transfers do
  @moduledoc """
  Context for managing transfers (stock moved between two warehouses).

  A transfer moves stock from a `source_location_uuid` warehouse to a
  `destination_location_uuid` warehouse via two separate atomic postings —
  not one shared transaction — because the goods physically leave the
  source and arrive at the destination at different points in time:

    * `ship_transfer/2` (draft -> in_transit) DECREASES stock at the source
      (conditional decrement — the whole Multi rolls back if any line has
      insufficient stock, mirroring `GoodsIssues.post_goods_issue/2`).
    * `receive_transfer/2` (in_transit -> done) INCREASES stock at the
      destination (additive delta, mirroring
      `GoodsReceipts.post_goods_receipt/2`).

  Both locations must be chosen and distinct before a transfer can ship —
  `ship_transfer/2` and `receive_transfer/2` return `{:error,
  :locations_required}` up front rather than silently falling back to the
  configured default warehouse.

  A transfer can also be cancelled via `cancel_transfer/2`, from `draft`
  (no postings — nothing moved yet) or from `in_transit` (credits stock back
  to the source, reversing `ship_transfer/2`). It cannot be cancelled once
  `done` (received) or already `cancelled`.

  Only a draft goes to the trash (`soft_delete_transfer/2`, back with
  `restore_transfer/2`). A transfer trashed in transit by older code can
  still be received or cancelled, so its goods do not stay in transit.
  """

  import Ecto.Query

  alias PhoenixKitWarehouse.ActivityLog
  alias PhoenixKitWarehouse.DraftTrash
  alias PhoenixKitWarehouse.LineOptions
  alias PhoenixKitWarehouse.SourceKinds
  alias PhoenixKitWarehouse.StockLedger
  alias PhoenixKitWarehouse.Transfer

  defp repo, do: PhoenixKit.RepoHelper.repo()

  # ---------------------------------------------------------------------------
  # Queries
  # ---------------------------------------------------------------------------

  @doc """
  Lists non-deleted transfers ordered by number descending (newest first).

  `opts`:
    * `:trashed` (default `false`) - `true` lists the trashed transfers
      instead (any status, same order), the content of the trash view.
  """
  def list_transfers(opts \\ []) do
    Transfer
    |> DraftTrash.scope(Keyword.get(opts, :trashed, false))
    |> order_by([t], desc: t.number)
    |> repo().all()
  end

  @doc "Counts the trashed transfers (any status)."
  @spec count_trashed_transfers() :: non_neg_integer()
  def count_trashed_transfers, do: DraftTrash.count_trashed(Transfer)

  @doc "Returns the transfer or raises."
  def get_transfer!(uuid), do: repo().get!(Transfer, uuid)

  @doc "Returns `{:ok, transfer}` or `{:error, :not_found}`."
  def get_transfer(uuid) do
    case repo().get(Transfer, uuid) do
      nil -> {:error, :not_found}
      transfer -> {:ok, transfer}
    end
  end

  # ---------------------------------------------------------------------------
  # Draft CRUD
  # ---------------------------------------------------------------------------

  @doc """
  Creates a new draft transfer.

  Unlike `GoodsIssues.create_goods_issue/1` and friends, `source_location_uuid`
  and `destination_location_uuid` do NOT default to the configured default
  warehouse — a transfer is meaningless without two *specific*, distinct
  warehouses, so both are left `nil` when not supplied in `attrs`. The UI
  requires both to be chosen before the transfer can be shipped (see
  `ship_transfer/2`).

  `created_by_uuid` is set programmatically — not via cast.
  """
  def create_transfer(attrs) do
    created_by_uuid = Map.get(attrs, :created_by_uuid) || Map.get(attrs, "created_by_uuid")

    %Transfer{}
    |> Transfer.changeset(attrs)
    |> Ecto.Changeset.put_change(:created_by_uuid, created_by_uuid)
    |> repo().insert()
  end

  @doc """
  Updates a draft transfer. Returns `{:error, :not_draft}` when not in draft
  status, `{:error, :deleted}` when it is in the trash. Locations may be
  left/set to `nil` — see `create_transfer/1`.

  Locks the row FOR UPDATE and re-checks status == "draft" in the DB (not
  just the in-memory struct) so a stale tab cannot overwrite a transfer that
  was shipped concurrently by another tab/user.
  """
  def update_draft(%Transfer{status: "draft", uuid: uuid}, attrs) do
    multi =
      uuid
      |> lock_status_step("draft", :not_draft)
      |> Ecto.Multi.update(:update, fn %{lock_status: locked} ->
        Transfer.changeset(locked, attrs)
      end)

    case repo().transaction(multi) do
      {:ok, %{update: updated}} -> {:ok, updated}
      {:error, _op, reason, _changes} -> {:error, reason}
    end
  end

  def update_draft(%Transfer{}, _attrs), do: {:error, :not_draft}

  @doc """
  Manually attaches a traceability reference to a transfer.

  `type` must be a kind registered via `PhoenixKitWarehouse.SourceKinds`.
  Pure metadata — does not touch `lines` and is not gated to draft status.
  A duplicate `{type, uuid}` pair is a no-op. Returns `{:error, :deleted}` for
  a document in the trash.
  """
  def add_source_ref(%Transfer{} = transfer, type, uuid) do
    if registered_kind?(type) do
      new_ref = %{"type" => type, "uuid" => uuid}

      refs =
        ((transfer.source_refs || []) ++ [new_ref])
        |> Enum.uniq_by(&{&1["type"], &1["uuid"]})

      update_source_refs(transfer, refs)
    else
      {:error, :invalid_ref_type}
    end
  end

  defp registered_kind?(type), do: type in Enum.map(SourceKinds.list_kinds(), & &1.kind)

  @doc """
  Detaches a traceability reference from a transfer. No-op when the
  `{type, uuid}` pair isn't present. Returns `{:error, :deleted}` for a
  document in the trash.
  """
  def remove_source_ref(%Transfer{} = transfer, type, uuid) do
    refs = Enum.reject(transfer.source_refs || [], &(&1["type"] == type and &1["uuid"] == uuid))

    update_source_refs(transfer, refs)
  end

  # The trash is read from the row (locked), not from the struct, which may be
  # a tab behind.
  defp update_source_refs(transfer, refs) do
    transfer
    |> Transfer.changeset(%{source_refs: refs})
    |> then(&DraftTrash.update_unless_trashed(Transfer, &1))
  end

  # ---------------------------------------------------------------------------
  # Shipping — DECREASES stock at the source
  # ---------------------------------------------------------------------------

  @doc """
  Ships a transfer in an `Ecto.Multi` transaction (draft -> in_transit).
  DECREASES stock at `source_location_uuid`.

  - Returns `{:error, :locations_required}` BEFORE touching the database
    when `source_location_uuid` or `destination_location_uuid` is `nil`, or
    when they're equal to each other — `StockLedger.issue_quantity/3` would
    otherwise silently fall back to the configured default warehouse for a
    `nil` location, a materially different (and wrong) outcome from "no
    location chosen yet".
  - Locks the row FOR UPDATE and re-checks status == "draft" (prevents
    double-shipping).
  - Deduplicates lines by item and options (`LineOptions.line_key/1`).
  - For each line with transfer_quantity > 0:
    - Captures `previous_source_quantity` = current on-hand at the source
      for audit.
    - Calls `StockLedger.issue_quantity/3` (conditional decrement).
    - If ANY line returns `{:error, {:insufficient_stock, _}}`, the WHOLE
      Multi rolls back: stock is unchanged and the document stays draft.
  - Lines with transfer_quantity == 0 contribute no stock change.
  - Flips status -> "in_transit", sets shipped_at and performed_by_uuid.

  Returns `{:error, :not_draft}` for non-draft transfers and
  `{:error, :deleted}` for a draft in the trash.
  """
  def ship_transfer(%Transfer{status: status}, _performed_by_uuid) when status != "draft" do
    {:error, :not_draft}
  end

  def ship_transfer(%Transfer{} = transfer, performed_by_uuid) do
    with :ok <- validate_locations(transfer) do
      multi =
        transfer.uuid
        |> lock_status_step("draft", :not_draft)
        |> Ecto.Multi.run(:ship, fn repo, %{lock_status: locked} ->
          apply_ship(locked, performed_by_uuid, repo)
        end)

      case repo().transaction(multi) do
        {:ok, %{ship: shipped}} -> {:ok, shipped}
        {:error, _op, reason, _changes} -> {:error, reason}
      end
    end
  end

  defp apply_ship(locked, performed_by_uuid, repo) do
    lines = Enum.uniq_by(locked.lines, &LineOptions.line_key/1)
    item_uuids = lines |> Enum.map(& &1["item_uuid"]) |> Enum.filter(& &1) |> Enum.uniq()

    stock_map =
      item_uuids
      |> StockLedger.stock_for_items_at_location(locked.source_location_uuid, repo)
      |> Map.new(&{&1.item_uuid, &1.quantity})

    mover = fn item_uuid, qty ->
      StockLedger.issue_quantity(item_uuid, qty,
        location_uuid: locked.source_location_uuid,
        repo: repo
      )
    end

    case apply_lines(lines, stock_map, "previous_source_quantity", mover, :out) do
      {:ok, audited_lines} ->
        locked
        |> Transfer.ship_changeset(audited_lines, performed_by_uuid)
        |> repo.update()

      {:error, reason} ->
        {:error, reason}
    end
  end

  # ---------------------------------------------------------------------------
  # Receiving — INCREASES stock at the destination
  # ---------------------------------------------------------------------------

  @doc """
  Receives a transfer in an `Ecto.Multi` transaction (in_transit -> done).
  INCREASES stock at `destination_location_uuid`.

  - Returns `{:error, :locations_required}` when either location is `nil`
    or they're equal to each other. Both are guaranteed to already be set at
    this stage (the transfer went through `ship_transfer/2` first), but the
    check is cheap and guards against manually-corrupted data.
  - Locks the row FOR UPDATE and re-checks status == "in_transit" (prevents
    double-receiving).
  - Deduplicates lines by item and options (`LineOptions.line_key/1`).
  - For each line with transfer_quantity > 0:
    - Captures `previous_destination_quantity` = current on-hand at the
      destination for audit.
    - Calls `StockLedger.receive_quantity/3` (additive stock delta — does
      NOT touch the source again).
  - Lines with transfer_quantity == 0 contribute no stock change.
  - Flips status -> "done", sets received_at and performed_by_uuid.

  Returns `{:error, :not_in_transit}` for transfers not in `in_transit` status.
  """
  def receive_transfer(%Transfer{status: status}, _performed_by_uuid)
      when status != "in_transit" do
    {:error, :not_in_transit}
  end

  def receive_transfer(%Transfer{} = transfer, performed_by_uuid) do
    with :ok <- validate_locations(transfer) do
      multi =
        transfer.uuid
        |> lock_status_step("in_transit", :not_in_transit)
        |> Ecto.Multi.run(:receive, fn repo, %{lock_status: locked} ->
          apply_receive(locked, performed_by_uuid, repo)
        end)

      case repo().transaction(multi) do
        {:ok, %{receive: received}} -> {:ok, received}
        {:error, _op, reason, _changes} -> {:error, reason}
      end
    end
  end

  defp apply_receive(locked, performed_by_uuid, repo) do
    lines = Enum.uniq_by(locked.lines, &LineOptions.line_key/1)
    item_uuids = lines |> Enum.map(& &1["item_uuid"]) |> Enum.filter(& &1) |> Enum.uniq()

    stock_map =
      item_uuids
      |> StockLedger.stock_for_items_at_location(locked.destination_location_uuid, repo)
      |> Map.new(&{&1.item_uuid, &1.quantity})

    mover = fn item_uuid, qty ->
      StockLedger.receive_quantity(item_uuid, qty,
        location_uuid: locked.destination_location_uuid,
        repo: repo
      )
    end

    case apply_lines(lines, stock_map, "previous_destination_quantity", mover, :in) do
      {:ok, audited_lines} ->
        locked
        |> Transfer.receive_changeset(audited_lines, performed_by_uuid)
        |> repo.update()

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Shared line-walker for all three transfer operations (ship, receive, and
  # cancel's reversal-from-in_transit leg): snapshots the prior on-hand
  # quantity (under `audit_key`) for every line, skips zero-quantity lines
  # (no stock call at all), and halts the whole reduction — returning
  # `{:error, reason}` — the moment `mover.(item_uuid, qty)` does. `mover` is
  # a 2-arity closure already carrying the location/repo for its leg
  # (`StockLedger.issue_quantity/3` for shipping, `receive_quantity/3` for
  # receiving and for cancel's source credit-back). `direction` is which way the
  # leg moves this location's stock, so that a second line of an item records
  # the quantity the first one left (`:out`) or reached (`:in`).
  defp apply_lines(lines, stock_map, audit_key, mover, direction) do
    result =
      Enum.reduce_while(lines, {:ok, [], stock_map}, fn line, {:ok, acc, balances} ->
        item_uuid = line["item_uuid"]
        qty = StockLedger.to_decimal(line["transfer_quantity"])

        case maybe_move(mover, item_uuid, qty) do
          :skip ->
            audited = Map.put(line, audit_key, Map.get(balances, item_uuid, Decimal.new(0)))
            {:cont, {:ok, [audited | acc], balances}}

          {:ok, result} ->
            {before, after_qty} = movement_balances(direction, result, qty)
            audited = Map.put(line, audit_key, before)
            {:cont, {:ok, [audited | acc], Map.put(balances, item_uuid, after_qty)}}

          {:error, reason} ->
            {:halt, {:error, reason}}
        end
      end)

    case result do
      {:ok, reversed, _moved} -> {:ok, Enum.reverse(reversed)}
      error -> error
    end
  end

  # `{before, after}` of one line's movement, from the quantity the atomic
  # write returned — exact even when another document moved the same stock in
  # between. The mover returns a Decimal (`issue_quantity/3`) or a `%Stock{}`
  # (`receive_quantity/3`); both shapes are read.
  defp movement_balances(direction, result, qty) do
    new_balance = movement_quantity(result)

    case direction do
      :out -> {Decimal.add(new_balance, qty), new_balance}
      :in -> {Decimal.sub(new_balance, qty), new_balance}
    end
  end

  defp movement_quantity(%{quantity: quantity}), do: StockLedger.to_decimal(quantity)
  defp movement_quantity(quantity), do: StockLedger.to_decimal(quantity)

  defp maybe_move(mover, item_uuid, qty) do
    if Decimal.equal?(qty, Decimal.new("0")) do
      :skip
    else
      mover.(item_uuid, qty)
    end
  end

  # Shared by ship_transfer/2 and receive_transfer/2 — both locations must be
  # set and distinct before stock can move in either direction.
  defp validate_locations(%Transfer{
         source_location_uuid: source_location_uuid,
         destination_location_uuid: destination_location_uuid
       }) do
    cond do
      is_nil(source_location_uuid) or is_nil(destination_location_uuid) ->
        {:error, :locations_required}

      source_location_uuid == destination_location_uuid ->
        {:error, :locations_required}

      true ->
        :ok
    end
  end

  # ---------------------------------------------------------------------------
  # Cancellation
  # ---------------------------------------------------------------------------

  @doc """
  Cancels a transfer.

  - From `draft`: NO stock postings — the goods never physically moved, so
    cancelling just locks the row FOR UPDATE (re-checking status == "draft",
    guarding against a concurrent ship) and flips status -> "cancelled" via
    `Transfer.cancel_changeset/2`. A draft in the trash answers
    `{:error, :deleted}`.
  - From `in_transit`: reverses the `ship_transfer/2` posting. Locks the row
    FOR UPDATE (re-checking status == "in_transit") and, for each line with
    transfer_quantity > 0, credits the quantity BACK to `source_location_uuid`
    via `StockLedger.receive_quantity/3` (additive — unlike issuing, this
    cannot fail on insufficient stock). Captures `reversed_source_quantity`
    (the source's on-hand quantity immediately before the credit) on each
    line for audit, mirroring `previous_source_quantity`/
    `previous_destination_quantity` on the other two legs. Does not touch
    the destination — nothing arrived there yet.
  - From `done` or already `cancelled`: returns `{:error, :not_cancellable}`
    — a completed transfer can't be un-received, and a cancelled transfer
    can't be cancelled twice.
  """
  def cancel_transfer(%Transfer{status: "draft"} = transfer, performed_by_uuid) do
    multi =
      transfer.uuid
      |> lock_status_step("draft", :not_cancellable)
      |> Ecto.Multi.run(:cancel, fn repo, %{lock_status: locked} ->
        locked
        |> Transfer.cancel_changeset(%{performed_by_uuid: performed_by_uuid})
        |> repo.update()
      end)

    case repo().transaction(multi) do
      {:ok, %{cancel: cancelled}} -> {:ok, cancelled}
      {:error, _op, reason, _changes} -> {:error, reason}
    end
  end

  def cancel_transfer(%Transfer{status: "in_transit"} = transfer, performed_by_uuid) do
    multi =
      transfer.uuid
      |> lock_status_step("in_transit", :not_cancellable)
      |> Ecto.Multi.run(:cancel, fn repo, %{lock_status: locked} ->
        apply_cancel(locked, performed_by_uuid, repo)
      end)

    case repo().transaction(multi) do
      {:ok, %{cancel: cancelled}} -> {:ok, cancelled}
      {:error, _op, reason, _changes} -> {:error, reason}
    end
  end

  def cancel_transfer(%Transfer{status: status}, _performed_by_uuid)
      when status in ["done", "cancelled"] do
    {:error, :not_cancellable}
  end

  # Reverses ship_transfer/2's source decrement: credits transfer_quantity
  # back to source_location_uuid for every line (skipping zero-quantity
  # lines), snapshotting the pre-credit source quantity under
  # "reversed_source_quantity".
  defp apply_cancel(locked, performed_by_uuid, repo) do
    lines = Enum.uniq_by(locked.lines, &LineOptions.line_key/1)
    item_uuids = lines |> Enum.map(& &1["item_uuid"]) |> Enum.filter(& &1) |> Enum.uniq()

    stock_map =
      item_uuids
      |> StockLedger.stock_for_items_at_location(locked.source_location_uuid, repo)
      |> Map.new(&{&1.item_uuid, &1.quantity})

    mover = fn item_uuid, qty ->
      StockLedger.receive_quantity(item_uuid, qty,
        location_uuid: locked.source_location_uuid,
        repo: repo
      )
    end

    case apply_lines(lines, stock_map, "reversed_source_quantity", mover, :in) do
      {:ok, audited_lines} ->
        locked
        |> Transfer.cancel_changeset(%{
          performed_by_uuid: performed_by_uuid,
          lines: audited_lines
        })
        |> repo.update()

      {:error, reason} ->
        {:error, reason}
    end
  end

  # ---------------------------------------------------------------------------
  # Soft delete
  # ---------------------------------------------------------------------------

  @doc """
  Soft-deletes a draft transfer (sends it to the trash).

  Locks the row and moves it only while it is still a live draft in the
  database, so a draft shipped in another tab is not trashed from a stale
  struct. Returns `{:ok, transfer}`, `{:error, :not_draft}` for shipped,
  received or cancelled transfers, `{:error, :deleted}` when it is already in
  the trash and `{:error, :not_found}` for a row that no longer exists.
  Logged as `warehouse.transfer.trashed` after the commit.
  """
  @spec soft_delete_transfer(Transfer.t(), Ecto.UUID.t() | nil) ::
          {:ok, Transfer.t()} | {:error, :not_draft | :deleted | :not_found}
  def soft_delete_transfer(%Transfer{status: "draft", uuid: uuid}, actor_uuid) do
    with {:ok, trashed} <- DraftTrash.trash_one(Transfer, uuid, actor_uuid) do
      ActivityLog.log_transfer_trashed(trashed, actor_uuid: actor_uuid, reason: "manual")
      {:ok, trashed}
    end
  end

  def soft_delete_transfer(%Transfer{}, _actor_uuid), do: {:error, :not_draft}

  @doc """
  Brings a trashed draft transfer back.

  Returns `{:ok, transfer}`, `{:error, :not_deleted}` for a live one,
  `{:error, :not_draft}` for a trashed transfer in another status (legacy; it
  stays in the trash) or `{:error, :not_found}`. Logged as
  `warehouse.transfer.restored` after the commit.
  """
  @spec restore_transfer(Transfer.t(), Ecto.UUID.t() | nil) ::
          {:ok, Transfer.t()} | {:error, :not_deleted | :not_draft | :not_found}
  def restore_transfer(%Transfer{uuid: uuid}, actor_uuid) do
    with {:ok, restored} <- DraftTrash.restore_one(Transfer, uuid) do
      ActivityLog.log_transfer_restored(restored, actor_uuid: actor_uuid)
      {:ok, restored}
    end
  end

  # ---------------------------------------------------------------------------
  # Correction (note + storage_folder, any status)
  # ---------------------------------------------------------------------------

  @doc """
  Corrects the note and/or storage_folder_uuid of a transfer without
  changing status or lines. Works on documents in any status.
  """
  def correct_transfer(%Transfer{} = transfer, attrs) do
    transfer
    |> Transfer.correction_changeset(attrs)
    |> repo().update()
  end

  # ---------------------------------------------------------------------------
  # Storage folder
  # ---------------------------------------------------------------------------

  @doc """
  Sets the `storage_folder_uuid` on a transfer. Works on documents in any status.
  """
  def set_storage_folder(%Transfer{} = transfer, storage_folder_uuid) do
    transfer
    |> Transfer.storage_changeset(%{storage_folder_uuid: storage_folder_uuid})
    |> repo().update()
  end

  # ---------------------------------------------------------------------------
  # Private helpers
  # ---------------------------------------------------------------------------

  # Locks the row FOR UPDATE and asserts it is still in `expected_status`. A
  # draft must also be out of the trash (a trashed one answers `:deleted`); an
  # in-transit transfer is not checked against the trash, so one trashed by
  # older code can still be received or cancelled.
  defp lock_status_step(uuid, expected_status, error),
    do: DraftTrash.lock_status_step(Transfer, uuid, expected_status, error)
end
