# PR #51 review — Enter in inline fields

Reviewed `bc7e432`. The admin hook reaches the decimal input through its forwarded attributes. It cancels implicit submission before blurring the field, allowing LiveView to deliver a pending change once. The JavaScript tests cover plain and modified Enter, unrelated keys, and IME composition.

**Test improvement.** If the core hook scan stops finding its known hooks, the assertion now identifies the expected hooks and the installed asset path. Verified the hook with the Node test suite. Browser interaction was not independently rerun.
