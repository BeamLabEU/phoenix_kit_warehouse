# PR #51 review — The missing InvEnterBlur hook

**Reviewed:** 2026-12-01 · **Author:** timujinne · **Verdict:** merged; sound.
Commits `8598605`, `bc7e432`.

## What landed

Twenty inline inputs declared `phx-hook="InvEnterBlur"` with no such hook
shipped. The hook now exists in the package's own bundle
`priv/static/assets/phoenix_kit_warehouse.js` under
`window.PhoenixKitWarehouseHooks`, declared by `js_sources/0`
(`scope: :admin`, `hooks: ["InvEnterBlur"]`). On a plain Enter (outside IME
composition — `isComposing`/`keyCode 229` — and without Ctrl/Meta/Alt) it
cancels the implicit submit (`preventDefault`) and blurs the field, so a
pending `phx-debounce` value is sent once through `phx-change`.

## Checked and found sound

- **CSP**: no inline `<script>`/`<style>`, no inline event handlers; the bundle
  is served from `priv/static`. `csp_inline_tags_test.exs` (added here) fails
  on a new inline handler or an unstamped inline tag, and `js_hooks_test.exs`
  fails on a `phx-hook` that neither the bundle nor core declares — so the
  hook list in `js_sources/0` cannot drift from the shipped file.
- **Key handling**: Enter during composition (Safari reports the confirming
  Enter as key code 229 after `compositionend`) and Ctrl/Meta/Alt+Enter are
  left to the browser; only a plain (or Shift) Enter blurs.
- **Tests**: `test/js/inv_enter_blur.test.cjs` (`node --test`, also run by
  `mix test`) covers plain and modified Enter, unrelated keys and IME
  composition.
- **Docs**: the Unreleased CHANGELOG entry states what Enter does and what
  the host needs (the `:phoenix_kit_js_sources` compiler and the
  `phoenix_kit_modules.js` script tag).

## On record

- The hook is module-prefixed by convention (`Inv…`); new hooks go into the
  same bundle with their name in the entry's `hooks:` list (AGENTS.md).
