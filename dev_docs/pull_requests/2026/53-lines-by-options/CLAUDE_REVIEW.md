# PR #53 review — Per-line product options (and the 0.8.0 release scope)

**Reviewed:** 2026-12-05 · **Author:** timujinne · **Verdict:** merged; one
bug fixed in this review. Commits `7c6d341`, `0b1f01a`, `3c9b13d`, follow-ups
`cecc88c`, `370c8c3`. Read alongside CODEX_REVIEW.md and VIBE_REVIEW.md; this
review does not repeat what they settled.

This file also carries the release-wide pass over everything since the 0.7.0
tag (PRs #50–#53 plus the direct commits `4d238d8`, `7c3e138`, `a545bff`,
`5e6ef09`, `70e7fd0`, `704186f`), since it is the last review before 0.8.0.

## Findings

### BUG - MEDIUM: a draft line whose options cannot be read was silently dropped at posting — fixed

`LineOptions.identity/1` was built from `get/1`, which drops any stored entry
it cannot read. Drafts written directly and drafts filled by an import (a
host's `SourceKinds.build_lines/3`) store options *as given*, so a host that
sends `%{"key" => "size", "value" => 42}` — a number, not a string — produced
lines whose identity was `[]`. Two lines of one item, sizes `42` and `43`,
then shared a `line_key/1`; every posting path dedupes with
`Enum.uniq_by(&LineOptions.line_key/1)` (first wins), so the second line was
dropped and its stock never moved. The internal-order import also merged such
lines into one under the first line's options. This is the same class of loss
`3c9b13d` fixed for options beyond the limits; it survived for unreadable
entries.

Fix (`lib/phoenix_kit_warehouse/line_options.ex`):

- `identity/1` keeps an entry it cannot read as `{:unreadable, entry}` (and a
  non-list `"options"` value as `[{:unreadable, value}]`) instead of dropping
  it, so lines that differ only there stay apart; identical unreadable entries
  still dedupe, as a genuine repeat should. Readable options give the same
  identity as before, so API request keys, `posted_results/2`'s
  `Map.fetch!/2` and the retry comparison are unaffected (they only ever see
  normalised options).
- A stored number reads as its text (`stored_text/1`), so an import's
  `42` is shown as "Size: 42" and keys the same as `"42"`. The write path
  (`normalize/1`: `create_and_post`, the API) stays strict — `written_text/1`
  no longer falls back to the stored reader, and still refuses a number, as
  the existing test asserts.

- `carry/2` (internal order line → goods-issue line) copied options through
  `get/1`, so it stripped the same unreadable entries and made the derived
  lines identical again — `create_from_internal_order/2` would then lose the
  second one at posting. It now copies the stored value as it is, so the
  derived line keeps its source's identity. The internal-order import's
  self-`carry` (which existed only to clean options and caused the same
  merge) is gone; the import stores options as the source gives them, as the
  moduledoc already promised.

Tests: `line_options_test.exs` (unreadable entries keep lines apart; a number
reads as text but is still refused on write; `carry/2` keeps the identity)
and `lines_by_options_test.exs` ("a draft written directly with options that
cannot be read" posts all four lines; "options a source gives in a shape that
cannot be read survive to posting" goes source order → internal order → goods
issue → posted, both lines and the whole quantity).

### IMPROVEMENT - MEDIUM: the Unreleased CHANGELOG missed three host-visible changes — fixed

- The core floor raise (`7c3e138`, then to 3.10.0 below) — a host on an
  older core can no longer resolve the package — had no entry, and the #48/#49 entries
  even said "the core requirement is unchanged". Added a ⚠️ Changed entry and
  removed the contradicting phrases.
- #50 (group picker, collapsible categories) had no entry. Added.
- `cecc88c`'s two fixes that also apply to documents without options (exact
  audited previous quantities under concurrent postings; no price proposal
  from a zero-received receipt line) had no entry. Added under Fixed.

### NITPICK — fixed

- `CostProposals` moduledoc had an unwrapped 130-column line after
  `cecc88c`; rewrapped and reworded.
- AGENTS.md's CSP section said "the published core has no
  `PhoenixKitWeb.CSP`"; core 3.10.0 ships it.

### Decision: core floor raised to 3.10.0 for the release

At the maintainer's request the floor went from `>= 3.5.0` (`7c3e138`) to
`>= 3.10.0 and < 4.0.0`, the core the lock and the whole suite use. Nothing in
`lib/` worked around a pre-3.10 core, so the change is the pin, the
conformance test's admit/reject lists, the `js_sources/0` comment (no
"core without an admin bundle" case left), AGENTS.md's CSP section (call
`PhoenixKitWeb.CSP.nonce/1` directly; `data-pk-*` exists), README's
install snippet (also stale at `~> 0.3`, now `~> 0.8`) and the CHANGELOG.

## Checked and found sound

- **Index-addressed form events.** Every line-editing event in the six form
  LiveViews uses a `phx-value-index` / hidden `index`, never `item_uuid`, so
  two lines of one item are edited independently. The `item_uuid` lookups that
  remain (`add_item_to_lines` dedupe, the insufficient-stock flash name) are
  correct per item.
- **Photo inventory.** `InventoryAI.Apply.find_line/2` and `Review.line/3`
  refuse a row whose item is on several lines (`:repeated`) instead of
  guessing which one to change.
- **Stocktake value.** With several lines of an item on a valued stocktake,
  the last stated unit value wins (`counts_by_item/1`), documented.
- **Count sheet totals.** `catalogue_stock_total` dedupes by item inside each
  category; an item has one category, so the stock is counted once.
- **Core floor cleanup (`7c3e138`).** `@impl`/`@behaviour` now declared for
  callbacks the floor ships; `API.tools/0` no longer feature-detects the
  confirmation flow, which every supported core has.
- **db_connection advisory (#52).** Lock-only; `mix hex.audit` clean.

## On record

- Supplier orders, committed quantities and source-ref `"lines"` remain per
  item by design; the draft hints (`LineOptionsText.taken_hint/1`, the count
  sheet note) tell the keeper so.
- A stored line with the same option key twice is read (and shown) with its
  first value only, while its identity keeps both pairs; such a line can only
  come from a direct write, and keeping more lines apart is the safe side.
