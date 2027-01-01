# PR #62: Use core components in place of hand-built ones

- **Author:** mdon
- **Reviewed at:** `a448b43`, 2027-01-01, against the released core 3.15.0
- **Verdict:** good to merge, together with the changes below.

## What was checked

- **The events still match.** Core's search input sends `search` with a `search` field, also on Enter; the sort selector
  sends either `sort_by` or `sort_dir`, never both, so each `set_sort` clause gets its own event; the header sends
  `toggle_sort` with `by`.
- **Column ids are strings**, which `<.sort_header_cell>` takes since 3.15.0, the floor on `main`.
- **Quantities print the same.** `format_quantity/1` still turns `nil` and unreadable text into `0` before core's
  `format_decimal/1` prints it.
- **Badge colours and labels** are the module's own, passed to `<.status_badge>`.
- **Translations.** The texts that now come from core exist there in et, ru and uk.

## Findings

### IMPROVEMENT - MEDIUM: the search field lost its clear button (fixed)

The old field was `type="search"`, which has a built-in ✕ in Chrome and Safari. Core's is `type="text"`. All seven
toolbars now pass `clearable`, which shows core's own ✕ in every browser.

### IMPROVEMENT - MEDIUM: the direction button flipped the current order instead of setting the one it offers (fixed)

The button sends the direction it will switch to, and the pages ignored it. An event arriving twice, or after the order
had already changed, went the wrong way. The seven pages now use the value sent.

### IMPROVEMENT - MEDIUM: three empty tables were left hand-built (fixed)

Supplier orders, transfers and the turnover report now use `<.empty_state>` like the other five. The `so-trash-empty`
and `tr-trash-empty` ids are kept.

### IMPROVEMENT - MEDIUM: no test covered the new controls (fixed)

`list_toolbar_live_test.exs` checks the direction button, Enter, the clear button and the sortable headers on all seven
pages.

### NITPICK: long one-line component calls (fixed)

`mix format` does not format templates in this package, so the new calls are now broken up by hand like the code around
them.

### Not changed

- The posted/draft badges on the other list pages and forms are still hand-built. They have no colour helper to replace,
  which is what finding G1-05 was about.
- "Ascending" and "Descending" are no longer used in `priv/gettext`. They do no harm and go with the next
  `mix gettext.extract --merge`.

## Tests

With the changes above, on core 3.15.0 from Hex: 2862 tests, 0 failures, and `mix precommit` passes. Not opened in a
browser in this review.
