# PR #51 review — The missing InvEnterBlur hook

**Reviewed:** 2026-12-05 · **Author:** timujinne · **Verdict:** merged; sound.
Commits `8598605`, `bc7e432`.

## Findings

### NITPICK: the CHANGELOG said "the core requirement is unchanged" — fixed

True of the PR, but the release also raises the core floor to 3.5.0
(`7c3e138`), so the phrase would mislead in the 0.8.0 notes. Removed; the
floor raise has its own ⚠️ entry.

## Checked and found sound

- The bundle defines only `window.PhoenixKitWarehouseHooks.InvEnterBlur`, the
  one name in `js_sources/0`'s `hooks:`; `js_hooks_test.exs` keeps the two in
  step with every `phx-hook` in `lib/`.
- The keydown listener is attached in `mounted` on the hook's own element, so
  it goes away with the element; no `destroyed` cleanup is needed.
- `preventDefault` before `blur` stops the implicit submit, so the value
  travels once through `phx-change` (`phx-debounce="blur"`); the `phx-submit`
  clauses remain for a page where the hook is not loaded.
- No inline handler or tag: `csp_inline_tags_test.exs` passes.
