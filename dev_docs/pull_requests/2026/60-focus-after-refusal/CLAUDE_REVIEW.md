# PR #60: Fix focus, posting hold and typed text after a refused value

- **Author:** timujinne
- **Reviewed at:** `c7b682f`, 2026-12-29. PRs #57 to #60 build on each other, so they were reviewed and tested
  together, as they stand after #60.
- **Verdict:** good to merge.

## What was checked

- The script moves the focus only when the person stayed in the field and nothing else has the focus. It copies typed text
  only into a field of the same form and name that the server marked as refused, so a reconnect never fills a field.
- The red message is removed only when it is the one this code wrote; other errors stay.
- The untouched minimum is compared with the row on the page, which also removes the one query per row noted in the
  review of #56.

## Findings

### Known limit, stated by the author (not changed)

After a refusal, a correct number typed but not yet left when the connection drops is replaced by the stored one. On a
goods issue the line carries no mark. Worth a follow-up.

## Tests

The four PRs together with the fix described in the review of #57: 2829 tests on fresh databases, 0 failures, 19 script
tests, and `mix precommit` pass. The PRs were not tested one by one, and not opened in a browser in this review.
