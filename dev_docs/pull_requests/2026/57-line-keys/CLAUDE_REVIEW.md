# PR #57: Fix typed quantities moving to another line after a reconnect

- **Author:** timujinne
- **Reviewed at:** `ff6410a`, 2026-12-29. PRs #57 to #60 build on each other, so they were reviewed and tested
  together, as they stand after #60.
- **Verdict:** good to merge, with the performance fix below.

## What was checked

- Lines are named by item and options in the form, the input, the event and the remove button of all five documents.
  Identical lines are numbered "1of2", so removing one changes the other's key and a stale event matches nothing.
- Every place that reads the edit buffer from a document or writes it to one also updates the "saved" quantities.
- When posting is refused after the draft was saved, the saved quantities follow the save.

## Findings

### IMPROVEMENT - HIGH: a reconnect took seconds on a long document (fixed)

The browser sends every line's form after a reconnect, and `LineKeys.recover/5` read all stored lines again, two or three
times, for each. Measured for one reconnect with nothing typed: 500 lines 2.3 s, 1000 lines 9.4 s of server time, with
the page not answering meanwhile. The page already holds the same quantities in `saved_qty`, read with the edit buffer.
Recovery now uses those: 10 ms and 21 ms.

### Accepted, as the author describes

Identical lines are not restored, and the stocktake's fields are still named by position and not recovered.

## Tests

The four PRs together with the fix described in the review of #57: 2829 tests on fresh databases, 0 failures, 19 script
tests, and `mix precommit` pass. The PRs were not tested one by one, and not opened in a browser in this review.
