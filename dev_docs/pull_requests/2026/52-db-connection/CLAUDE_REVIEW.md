# PR #52 review — db_connection 2.10.3 (security advisory EEF-CVE-2026-133555)

**Reviewed:** 2026-12-05 · **Author:** timujinne · **Verdict:** merged; sound,
no change.

`mix.lock` only. The lock is not part of the Hex package, so hosts pick their
own `db_connection`; the bump protects this repo's CI and dev builds. Later
lock refreshes (`70e7fd0`, `704186f`) keep it at ≥ 2.10.3, and `mix hex.audit`
(run by `mix precommit`) reports no retired package or advisory.
