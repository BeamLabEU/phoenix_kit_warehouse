# PR #53 review — Per-line product options on warehouse documents

**Reviewed:** 2026-12-01 · **Author:** timujinne · **Verdict:** merged; two
follow-up fixes applied in this review (see below). Commits `7c6d341`,
`0b1f01a`, `3c9b13d`; audit fixes in `cecc88c`.

## What landed

A document line may carry `"options"` (`key`/`value` plus optional
`name`/`label`); two lines of one item differ when their key/value pairs
differ (`LineOptions.line_key/1`, order-insensitive). Posting deduplicates by
item+options (`Enum.uniq_by`, first wins on the plain path; `create_and_post`
refuses duplicates), while stock, shortages, reservations, turnover and
committed quantities still aggregate by item (`totals_by_item/2`,
`merge_by_item/2`). `create_and_post` and the API normalise options on write
(at most 20 per line, 255 characters per text, control characters removed —
`0b1f01a`); stored options are read whole (`3c9b13d`, so an over-limit stored
line is no longer collapsed into another and silently dropped at posting).

## Findings

### BUG - LOW (documentation): stale exactness comment on the issue audit — fixed in this review

`cecc88c` changed the issue audit to derive `previous_quantity` from the
quantity the atomic decrement returned (`new_qty + issued_qty`), but the
comment on `API.Write.change(:issue, …)` still credited the shortage-check row
lock. Corrected: `from` is exact because it comes from the atomic write
result, like receipts. (`lib/phoenix_kit_warehouse/api/write.ex`)

### IMPROVEMENT - LOW: `movement_balances/3` accepted two different result shapes per direction — fixed in this review

The `:out` clause matched the Decimal that `issue_quantity/3` returns while
`:in` pattern-matched the `%Stock{}` that `receive_quantity/3` returns; a
future mover returning the other shape would have crashed mid-transaction.
Both clauses now read either shape (`movement_quantity/1`).
(`lib/phoenix_kit_warehouse/transfers.ex`)

## Checked and found sound

- **Audit correctness (`cecc88c`)**: receipts, issues and all three transfer
  legs derive the audited previous balance from the atomic write result, and a
  following zero-quantity line of the same item uses the last known balance.
  `receipt_concurrency_test.exs` asserts the persisted
  `previous_quantity + received_quantity == resulting_quantity` for concurrent
  receipts; `lines_by_options_test.exs` locks `previous_quantity` `["10", "8"]`
  for two lines of one item; transfer ship/receive/cancel audits are covered in
  `transfers_test.exs`.
- **Result construction**: `posted_results/2` indexes `doc.lines` by
  `line_key/1` once (`Map.new` + `Map.fetch!/2`). The fetch cannot miss: every
  posting path dedupes with the same key, so each request line's key is present
  in the posted document. The test-only `line_change/3` keeps an
  `Enum.find` with a default.
- **Price proposals**: `CostProposals.last_priced_per_item/1` now rejects
  zero-received lines (`zero_received?/1`), so a skipped stock update can no
  longer supply a price; regression in `lines_by_options_test.exs` (a later,
  pricier zero-quantity line does not win).
- **Input handling**: `normalize_option/2` reads only the four supported
  fields in string or atom spelling (`Map.get(option, "key", option[:key])`),
  so an unrelated non-string key in an Elixir caller's map no longer raises in
  `to_string/1`; locked by a test with a tuple key.
- **Write/read split**: limits and control-character cleaning apply only on
  the write path (`normalize/1` via `PostingSupport.normalize_attrs/1` and the
  API); `get/1` reads stored options whole, so identity is stable. The API
  schema's option limits are sourced from `LineOptions.max_options/0` /
  `max_length/0`, one definition.
- **Aggregation points**: `turnover.ex`, `deficits.ex`,
  `committed_quantities.ex`, `internal_orders.ex` and `supplier_orders.ex` all
  go through `totals_by_item/2` / `merge_by_item/2`; supplier orders stay one
  line per item.

## On record

- Source commitments are stored per item, so a partial import allocates the
  outstanding quantity in source-line order; which option was fulfilled still
  needs the operator's confirmation (noted in the CODEX review, unchanged).
- Direct draft posting keeps first-wins for duplicate identities; only the
  strict `create_and_post` path rejects them.
