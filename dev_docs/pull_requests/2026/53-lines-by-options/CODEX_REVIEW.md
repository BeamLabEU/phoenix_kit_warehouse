# PR #53 review — Per-line product options

Reviewed `3c9b13d`. Posting distinguishes lines by item and option key/value pairs. Inventory counts, reservations, shortages, and turnover still aggregate by item. The changelog merge retains both the option changes and #51's keyboard fix.

- **Audit correctness.** A concurrent posting could change stock between the initial read and a successful movement. Receipt, issue, and transfer audits now derive the previous balance from the database write result. A following zero-quantity line uses the last known balance. The concurrent receipt regression checks the persisted previous balance for every receipt.
- **Purchase price correctness.** A zero-quantity receipt line could supply a price proposal even though posting skipped its stock update. Price selection now skips those lines. The regression covers a later, more expensive option with zero units received.
- **Input handling.** Converting every map key to a string could raise on an unrelated key in an Elixir caller's option map. Normalization now looks up only the four supported fields and accepts their string and atom spellings.
- **Result construction.** The API indexes posted lines by item and option identity once, avoiding a full scan for each result.

Source commitments are stored per item. A partial import allocates the outstanding quantity in source-line order, so the operator still needs to confirm which option was fulfilled. Direct draft posting also preserves the existing first-line behavior for duplicate identities. The strict create-and-post path rejects duplicates.
