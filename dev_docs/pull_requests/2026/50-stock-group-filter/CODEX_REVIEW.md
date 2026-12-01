# PR #50 review — Grouped stock filter

Reviewed `d857145`. The group picker uses the URL, unknown groups fall back to the full sheet, and selecting a category opens it. The category header keeps the deficit indicator visible when collapsed. The LiveView tests exercise these states, including invalid toggle keys.

**Performance improvement.** Each expand or collapse event regrouped and sorted the entire stock catalogue to validate one key. The handler now scans for a matching section and stops at the first match.
