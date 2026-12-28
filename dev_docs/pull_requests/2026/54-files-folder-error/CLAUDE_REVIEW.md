# PR #54 review — Readable files folder errors on the document forms

**Reviewed:** 2026-12-28 at `b4be460` · **Author:** timujinne · **State:** merged 2026-12-28 (`41b88bf`) ·
**Verdict:** sound, no blocking findings. No code was changed by this review.

## Findings

### IMPROVEMENT - MEDIUM: a killed task still leaves the spinner — not fixed

`FilesFolderError.resolve_async/2` answers the form from inside the task, so a
task that dies without running its `rescue`/`catch` (an exit signal, a
`TaskSupervisor` restart) sends nothing and `files_folder_loading` stays true.
Raises, exits and throws, the real cases, are covered. `start_async/3` or a
monitor in the form would close the gap, but means another callback in all six
forms. Rare, and reopening the tab starts the lookup again, so recorded only.

### NITPICK: one refused folder writes two log lines, the one with the cause unnamed — not fixed

`StorageFolders.create_failed/1` logs the changeset errors or `:managed`
without the document; `FilesFolderError.put/3` then logs the document with only
`:create_folder_failed`. An operator has to pair them by time. Passing the
resource and document uuid down to `create_folder/3` would fix it.

### NITPICK: only the goods issue form has a test of its own task — not fixed

The other five forms are tested on `handle_info/2` alone. Their `resolve_async`
calls were read one by one: each passes its own document and its own
`ensure_for_*` function.

## Checked and found sound

- `{:error, :managed}` is what core's `Storage.create_folder/3` returns for a
  parent in a managed library (`Libraries.check_managed/2`); before this PR it
  was a `CaseClauseError` in the task.
- "Try again" is true advice: a failure clears the loading flag and leaves
  `files_scope_folder_uuid` nil, so opening the tab again starts a new lookup.
- `resolve_async/2` reads `self()` before starting the task.
- `FailureLog` keeps the photo runner's output, apart from the described change
  to frames of bare functions. No value of a document reaches the log.
- All six forms lost the old `%{reason}` msgid; en/et/ru/uk have the three new
  ones.

## Gate

Run on `main` (`1c3d2eb`) with #54 and #55 both merged in a scratch worktree
(no conflicts): `mix test` 2583 tests, 0 failures; compile with warnings as
errors, `format --check-formatted`, `credo --strict`, `deps.unlock
--check-unused`, `hex.audit` and dialyzer pass. The format failure the PR
describes on three other files does not occur on Elixir 1.19.6.
Not tried in a running application.
