# PR #50 review — Group filter and collapsible categories in the Grouped stock view

**Reviewed:** 2026-12-05 · **Author:** timujinne · **Verdict:** merged; sound,
no code change. Commits `377e57e`, `c386a70`, `e0adbfd`, `0736e5e`,
`d857145`, follow-up `cecc88c`.

## Findings

### IMPROVEMENT - LOW: no CHANGELOG entry — fixed

The feature was missing from the Unreleased section; added under Added (see
the 0.8.0 notes in `53-lines-by-options/CLAUDE_REVIEW.md`).

## Checked and found sound

- `set_group` pushes the raw client value to the URL only; it is resolved at
  render (`resolve_stock_group/2`) against the items actually loaded, so a
  forged or stale value shows the whole sheet, never an empty one or a crash.
- `toggle_stock_group` validates the key against the loaded items
  (`stock_group?/2`) before touching the `MapSet`, so the per-mount open set
  cannot grow with arbitrary client strings; before the items load
  (`stock_items == []`) every toggle is a no-op.
- No database work moved into `mount/3`; the open state is plain assigns.
- The header button's stretched `::after` and the `z-10` deficit badge keep the
  tooltip hoverable; a chosen group renders a `div`, with no `aria-expanded`
  on something that cannot toggle.
