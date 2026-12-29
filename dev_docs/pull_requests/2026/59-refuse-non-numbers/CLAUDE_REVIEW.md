# PR #59: Refuse a text that is not a number instead of reading it as zero

- **Author:** timujinne
- **Reviewed at:** `0e327b7`, 2026-12-29. PRs #57 to #60 build on each other, so they were reviewed and tested
  together, as they stand after #60.
- **Verdict:** good to merge.

## What was checked

- All quantity, minimum, count, price and sum fields go through `TypedNumber.parse/1`; negative numbers are refused
  there, which replaces the removed clamping that kept a negative transfer from adding stock.
- **A stocktake count of 0:** core empties a "0" when its field gets the focus, and an empty count is now refused.
  Core puts the zero back on Enter and on leaving the field, before anything is sent, so walking through zero counts
  does not cause refusals.
- The hold covers every posting button, and a second press posts, so nobody is locked out.

## Findings

### NITPICK: the hold may ask for one press more than needed (not changed)

A held line that gets an identical twin, or that disappears when source documents are added, changes its key, so its hold
is not lifted by a new number. The next press warns and the one after it posts. Nothing wrong is posted.

## Tests

The four PRs together with the fix described in the review of #57: 2829 tests on fresh databases, 0 failures, 19 script
tests, and `mix precommit` pass. The PRs were not tested one by one, and not opened in a browser in this review.
