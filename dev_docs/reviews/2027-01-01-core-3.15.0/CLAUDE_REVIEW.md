# The merged PRs #54 to #60 and the package against core 3.15.0

- **Reviewed at:** `main` (`8fdcf66`) with PR #61, 2027-01-01. Each of these PRs has its own review; this one only looks
  at what core 3.14.1 → 3.15.0 changes for them.
- **Verdict:** nothing in them breaks, and none of them needed a fix.

## What was checked

| PRs | Core change | Result |
|---|---|---|
| #54, #55 (files folder, photo log) | `store_file_in_buckets/7` can now refuse with `:storage_unchecked`, or with a text when a file is deleted or edited during its upload | Refusals are logged by step and reason, and the person sees the same message as before |
| #54 (Files tab) | `MediaBrowser` sends its page a new message for an upload that did not arrive in full | All six document pages pass every `MediaBrowser` message on, so the refused file is shown |
| #56 to #60 (reconnect, typed numbers, focus) | Changes in `phoenix_kit.js` and `phoenix_kit_admin.js`, `<.decimal_input>` | The zero-clearing listener and number parsing are unchanged; `<.decimal_input>` only gained `wrap_label` |
| Column settings | `<.draggable_list>` has new options | All optional; the existing call is valid |
| Activity entries | `Activity.log/1` can answer `{:error, :rollback}` | The package ignores the answer, as intended |

## Changed

- `mix.lock` still listed `comeonin`, which `bcrypt_elixir` 4.0 no longer needs, so `mix precommit` failed on `main`.
  Removed.

## Possible follow-ups (not done)

`<.draggable_list>` can now be moved by keyboard (`keyboard`) and held before dragging on a touch screen
(`touch_delay`). The column settings dialog could use both.

Since 3.15.0 core's generator writes a shorter schema manifest that calls `ExpectedSchema.Object.materialize/2`.
`expected_schema.ex` keeps the older form, which gives the same results. The new form names core's module without an alias
on purpose, and `mix credo --strict` refuses that here, so the next regeneration needs an exception for the file.

## Tests

With PR #61 and the changes of its review, on core 3.15.0 from Hex: 2841 tests, 0 failures, and `mix precommit` passes.
Not opened in a browser in this review.
