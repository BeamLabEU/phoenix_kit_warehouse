# PR #58: Say at the line when a typed quantity changed elsewhere or was not restored

- **Author:** timujinne
- **Reviewed at:** `c522416`, 2026-12-29. PRs #57 to #60 build on each other, so they were reviewed and tested
  together, as they stand after #60.
- **Verdict:** good to merge.

## What was checked

- A line is marked only when the stored quantity is neither the one the old page had nor the typed one, or when an
  emptied field was not restored. The mark ends when the quantity really changes, the line goes, or the draft is saved.
- The message at the top uses the `:warning` flash, which core's layout shows.
- The mark is tied to its field with `aria-describedby`, and the texts are translated.

No findings.

## Tests

The four PRs together with the fix described in the review of #57: 2829 tests on fresh databases, 0 failures, 19 script
tests, and `mix precommit` pass. The PRs were not tested one by one, and not opened in a browser in this review.
