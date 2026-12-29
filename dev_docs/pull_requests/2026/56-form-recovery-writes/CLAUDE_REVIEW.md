# PR #56: Fix saved values being overwritten by form recovery after a reconnect

- **Author:** timujinne
- **Reviewed at:** `5d86c3b`, 2026-12-29, up to date with `main` (`7c13a9f`)
- **Verdict:** good to merge as it is. No code changes were needed.

## What was checked

- **Against LiveView's own recovery code** (`view.ts`): the browser sends a copy of the old page's form, so "shown" is the
  value the old page rendered, while the event name comes from the newly rendered form. The comparison therefore works,
  and a page opened before the change sends no "shown" and writes nothing.
- **Rights and document state:** the recovery events write only through `set_min_quantity`, `set_reason` and
  `set_warehouse_scope`, so their checks (right to edit, draft, trashed) apply.
- **Redrawing while someone types:** a half-typed or unreadable number is not refused by the server, so the field is
  redrawn only for a negative one, and only in its own row.
- **A saved warehouse that is not a valid id** gives "Deleted warehouse" from the name lookup rather than an error.
- **Other forms:** sorting and searching only change the URL, and the settings, note and location forms have no `id`, so
  LiveView does not recover them. The quantity fields of document lines are the known gap the author leaves to another PR.
- Translations of the new text are present in all four languages.

## Findings

### NITPICK: recovery reads the stored minimum once per visible row (not changed)

One small query for each row, after a reconnect only. Before, each row was a write and a rebuild of the whole list.

### NITPICK, not from this PR: a stocktake order test failed on a fresh database (fixed)

`InventoriesLiveTabsTest` looked for "#3" anywhere in the page. With small document numbers that also matches other text,
such as a color. It now looks for the documents' uuids.

## Tests

Full suite in four parts on fresh databases: 2598 tests, one failure (the test above; its file passes after the fix).
`mix precommit` passes. Not opened in a browser in this review. The author checked the main cases in Chromium, but not
the redrawing after a refused write.
