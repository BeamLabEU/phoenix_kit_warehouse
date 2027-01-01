# PR #61: Read the migration version through core's ModuleChain

- **Author:** mdon
- **Reviewed at:** `e496409`, 2027-01-01, merged with `main` (`8fdcf66`) and against the released core 3.15.0
- **Verdict:** good to merge, now that core 3.15.0 has `ModuleChain`, together with the changes below.

## What was checked

- **Same version read.** The marker is still `pkw_schema:<N>`. Missing table, no comment, foreign comment, negative
  number and trailing text all read `0`, as before.
- **A failed read raises.** Core's updater reports a module whose reader raises as unreadable and writes no migration
  for it. Nothing else in this package calls the reader.
- **The prefix rules** are still core's (`Helpers.validate_prefix!/1`), now without the fallback for a core that lacks them.

The PR says a rollback of the chain drops the tables. That is true of other modules, not of this one: `down/1` only
changes the marker. Here a wrong `0` cost an unneeded migration file.

## Findings

### BUG - HIGH: the package allowed a core without `ModuleChain` (fixed)

The requirement was `>= 3.14.1`, and 3.14.1 and 3.14.x have no such module: the package would compile with a warning and
`mix phoenix_kit.update` would fail. The PR asked for the floor to follow the core release. It is now
`>= 3.15.0 and < 4.0.0` in `mix.exs`, the README, `AGENTS.md` and the pin test, which also rejects 3.14.1 and 3.14.9.

### IMPROVEMENT - MEDIUM: the new tests were skipped by default (fixed)

They carried `:needs_unreleased_core`. The tag and its exclusion are gone, so they always run.

### IMPROVEMENT - MEDIUM: no test for the point of the PR (fixed)

Nothing checked that an unreadable catalog raises. Two tests do now: a query error and a dead connection pool.

### NITPICK: the marker text was still built by hand in two places (fixed)

Both now use `ModuleChain.version_comment/3`, so the writer and the reader share one format. The text is the same.

### Not changed: the three blocks that guard a constraint

`ModuleChain.guarded_constraint/4` does the same, but its SQL text differs, and a test keeps V1's published statements
frozen. It is the helper to use in a future version.

### NITPICK: `AGENTS.md` still described the old reader (fixed)

It said a failed read gives `0`.

## Tests

See `dev_docs/reviews/2027-01-01-core-3.15.0/CLAUDE_REVIEW.md`.
