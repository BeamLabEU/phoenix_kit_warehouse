# PR #55 review — Log why an inventory photo was refused

**Reviewed:** 2026-12-28 at `e8e92c3` · **Author:** timujinne · **State:** merged 2026-12-28 (`84f5b06`) ·
**Verdict:** sound. One finding fixed after the merge in `78fed73`.

## Findings

### IMPROVEMENT - MEDIUM: the rescue and exit lines did not name the stocktake — fixed

As merged, `Photos.store/3` logs a returned refusal with the stocktake's uuid and the
step, but its `rescue` and `catch :exit` lines, a few lines below, still say
only "a photo could not be stored: <exception>" or "exit". `doc` is in scope in
both.

Fixed in `78fed73`: both lines name the stocktake, the kind of the failure and its
stack frames, through #54's `FailureLog`. The raise has a test; the exit goes
through the same helper and has none.

### NITPICK: cutting at the colon also drops the exception's name — not fixed

Core's `Manager` answers `"Error storing file: #{inspect(error)}"`, which is
logged as "Error storing file". That is right for privacy, but the exception
module is lost, and it cannot be recovered safely from the text.

### NITPICK: a reason of an unknown shape is a fixed phrase — not fixed

`FailureLog.kind/1` (#54) would print the tag of a tagged tuple. No current
path returns such a reason.

### NITPICK: with #54 merged, a folder that cannot be made is logged twice

Once by `StorageFolders` with the cause, once here with the stocktake. The two
lines complement each other.

## Checked and found sound

- The return value is unchanged for every `{:error, reason}`, so
  `InventoryAIPanel.store_uploads/2` behaves as before.
- The `else` clause covers what the three steps return:
  `ensure_for_inventory/2`, `store_file/4` (which folds `:duplicate` into
  `{:ok, file}`) and core's `attach_file_to_folder/3` (`:managed`,
  `:folder_unavailable`, `:other_library`, a changeset). Any other shape raises
  `WithClauseError` into the existing `rescue`.
- The texts core's store path returns hold no file name or path before their
  first colon.
- The tests disable or break buckets inside the sandbox, and reset the bucket
  cache.

## Gate

Run together with #54; see that review: 2583 tests, 0 failures, static checks
and dialyzer pass. Not tried in a running application.
