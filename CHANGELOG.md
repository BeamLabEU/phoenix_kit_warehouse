# Changelog

All notable changes to this project will be documented in this file.

## 0.9.0 - 2027-01-01

### Fixed

- **A page that reconnects no longer writes its old values over newer ones** (#56). After a server restart or a laptop waking up, an open page saved its old minimum quantities, goods issue reason and warehouse choice again. Now only what the person changed is saved.
- **A typed quantity stays on its own line after a reconnect** (#57). On the five documents with quantity lines (internal orders, supplier orders, goods receipts, goods issues, transfers) it could land on a neighbouring line if the lines had changed meanwhile. Quantities of two lines with the same item and options are not restored; the page says to check them.
- **Text that is not a number is refused instead of being read as zero** (#59). "abc" or "12 pcs" used to set a minimum quantity, a stocktake count or a line's quantity to zero, and erased a price. Negative and too large numbers are refused too. The field shows its previous value again, and a message names the item.
- **A minimum, reason or warehouse choice that could not be saved is no longer shown as saved** (#56, #60), and a saved warehouse that has since been deleted stays selected in the list, under its name or as "Deleted warehouse".
- **The keyboard focus returns to a field whose value was refused** (#60), and what was typed there meanwhile is kept.
- **`mix phoenix_kit.update` no longer takes an unreadable database for a missing installation** (#61). The migration version is read through core's `ModuleChain`, which raises when it cannot read it.

### Added

- **A line says when its quantity was changed elsewhere while the page was disconnected**, or when what was typed there could not be restored, with the saved quantity (#58).

### Changed

- ⚠️ **Core floor raised to 3.15.0** (`>= 3.15.0 and < 4.0.0`, was `>= 3.14.1`), the first core with `ModuleChain`; a host on an older core keeps 0.8.1. No migration.
- **The first press on a posting button after a refused value does not post** (#59). It names the items to check; a second press, a second or more later, posts what the page shows. Saving a draft is not affected.
- **An emptied stocktake count is refused**, with a message to enter 0 (#59). An emptied quantity on another document still means zero.
- Pages left open during the update do not restore typed quantities the first time they reconnect; reload them.
- **The list pages use core's components** (#62): the search field with its clear button, the sort selector, the column headers, the status badges and the empty rows.

## 0.8.1 - 2026-12-28

### Fixed

- **A files folder that cannot be opened says so in plain words** (#54). All six document forms showed the raw Elixir term (`Could not open files folder: :create_folder_failed`); they now show a translated message (en, et, ru, uk), and the reason goes to the log.
- **The Files tab no longer spins forever when opening the folder fails** (#54): a raise, an exit or a throw in the folder lookup now ends the loading with a message. A parent folder in a managed library, which crashed that lookup, is an ordinary refusal.
- **A photo refused by the photo inventory leaves its reason in the log** (#55), with the stocktake and the step (`folder`, `file` or `link`) that refused it. A crash while storing one names the stocktake too, with the kind of the failure and where it happened. These lines, and those of the files folder, carry no values of the document or the upload.

### Changed

- ⚠️ **Core floor raised to 3.14.1** (`>= 3.14.1 and < 4.0.0`, was `>= 3.10.0`), the core this release is built and tested against; a host on an older core keeps 0.8.0. No migration.
- JSON is read and written with Elixir's own `JSON` module instead of Jason.

## 0.8.0 - 2026-12-05

### Fixed

- **The `InvEnterBlur` hook exists** (#49): twenty inline fields named it, nothing defined it, so LiveView logged an unknown hook for each. It ships in the package's first JavaScript bundle, `priv/static/assets/phoenix_kit_warehouse.js`, declared by `js_sources/0`. **The host needs** the `:phoenix_kit_js_sources` compiler and the `phoenix_kit_modules.js` script tag in its root layout (`mix phoenix_kit.update` sets up both).
- **Enter in those fields now commits by leaving the field**, instead of submitting the form: a changed value is sent once, and an untouched field sends nothing. So Enter on an untouched stocktake count, seeded from stock or counted from a photo, no longer marks it as counted by hand, and Enter on an untouched sum no longer recomputes the unit price from the rounded sum on screen. Typing a value still does both.
- **The audited previous quantity of a posted receipt, goods issue or transfer is exact under concurrent postings.** It used to be the stock read at the start of the posting, so another document that moved the same stock in between left a wrong `previous_quantity` (or `previous_source_quantity` / `previous_destination_quantity` / `reversed_source_quantity`) on the line. It now comes from the result of the stock write itself.
- **A receipt line with nothing received no longer proposes its price** for the catalogue: the posting skips such a line, so the price never reached the stock.

### Added

- **The Grouped stock view has a group picker and collapsible categories** (#50). The picker next to the view toggle narrows the sheet to one category, or to the items without one (the choice is in the `?group=` URL; an unknown value shows everything). Each category is a section that starts closed and opens from its header (a real button, so the keyboard works). The header shows the item count, the quantity and value totals, and, with their count, the items below their minimum stock, so a closed category still shows them.
- **A document line may carry `"options"`** (size, colour: `key`, `value`, and optional `name`, `label`), so one item can be on several lines that differ in them; the document pages show them under the item, and `receive_stock`, `set_stock` and `issue_stock` accept and answer them. `create_and_post` and the API take at most 20 per line and 255 characters per text and remove control characters; drafts written directly or filled by an import store them as given (a number there reads as its text, and an entry that cannot be read is not shown but still tells its line apart, so posting never takes two such lines for one). Keys and values are compared exactly. No migration. Stock stays per item and location: the new count sheet and draft hints say so.

### Changed

- ⚠️ **Core floor raised to 3.10.0** (`>= 3.10.0 and < 4.0.0`, was `>= 2.65.0`), the core this release is built and tested against; a host on an older core keeps 0.7.0. The feature detection that only older cores needed is gone: `media_reorganizer/0` and `api_tools/0` carry `@impl PhoenixKit.Module`, `MediaReorganizer` declares core's `Reorganizer.Source` behaviour, and the three API write tools are always offered (core holds a dangerous call for confirmation). No migration.
- **The lines of one item are added up wherever stock or a quantity per item is worked out.** A stocktake sets an item to the total of its lines. The insufficient-stock error reports one entry per item, with the item's total. Supplier orders stay one line per item.
- **An item that a source kind gives on several lines is now summed**, with or without options, in the internal order import, reservations, committed quantities and proposed purchase prices. Before, the last line won or each line was netted against the whole committed quantity.
- **A repeated line is judged by item and options**, not by item, when a document is posted.
- **No inline event handler is left** (#48), so the module works under a nonce-based Content-Security-Policy (`script-src 'self' 'nonce-…'`). The responsibility select of a stocktake said `onsubmit="return false"`; it now carries `phx-submit={%Phoenix.LiveView.JS{}}`, an empty command with which LiveView cancels a submit and sends nothing. LiveView alone does it, so it needs nothing from core. `test/phoenix_kit_warehouse/web/csp_inline_tags_test.exs` fails on a new inline handler, or an inline `<script>`/`<style>` without a nonce, in `lib/`.

## 0.7.0 - 2026-10-27

### Changed

- **Core pin widened to `>= 2.65.0 and < 4.0.0`:** works with core 3.x (core 3.0 stops creating the module tables; this module's own chain builds its tables). The floor is the first core with the `file_references/0` and `expected_schema/0` callbacks, which now carry `@impl PhoenixKit.Module`.

### Added

- **The module supplies the manifest of its 9 tables** (`expected_schema/0`, `PhoenixKitWarehouse.ExpectedSchema`), so `mix phoenix_kit.repair` and `mix phoenix_kit.doctor` check and repair them again, now from the module's own chain instead of core's manifest. Generated from `PhoenixKitWarehouse.Migrations` by core's `dev_docs/squash/generate_module_manifest.exs`, never edited by hand. Core uses it from the first release after 2.64.1; before that nothing reads it. Repair is additive (it creates what is missing and reports the rest) and checks the tables only while the database is at the chain's current version. No migration.

## 0.6.0 - 2026-10-24

### Added

- **Photo inventory** (#43, #44) — **Count from photos** on a draft stocktake's
  Items tab uploads the photos of one place (up to
  `warehouse_inventory_ai_max_photos`, 10 by default, 20 MB each, HEIC
  included); one `PhoenixKitAI.describe_image/3` call per batch, run in a
  background task, proposes the catalogue items seen and how many. The person
  reviews and corrects the proposal as a table and applies the ticked rows;
  nothing reaches the lines without Apply. Pieces are counted through
  transparent bags (one entry per kind in a mixed bag), packages and their fill
  are turned into the item's unit, an item kept in packs is counted in packs,
  objects no catalogue line fits are listed, and a typed quantity far below the
  stock is unticked and flagged. Runs are kept with their photos (in the
  stocktake's Storage folder), model, answer and who applied what in
  `phoenix_kit_warehouse_inventory_ai_runs`, added by migration chain V3 — run
  `mix phoenix_kit.update`; rolling back only re-stamps the marker and keeps
  the table. A failed run can be retried on the same photos and a late answer
  is shown on request.
  Settings: `warehouse_inventory_ai_endpoint_uuid` (chosen only by an `ai`
  permission holder or an administrator), `_prompt_uuid` (the module's own
  prompt, never overwritten once edited), `_max_photos`, `_max_items` (3000).
  The module declares its AI task (`ai_tasks/0`) for phoenix_kit_ai's task
  guard where the ai has one, with its purpose translated (#45). Thanks to
  timujinne.
- **Lines record who gave each number** (`"counted_by"`: `stock`, `manual`,
  `ai`, plus `"ai_parts"` per photographed place), kept on posting.
- **Move to trash and a Trash view for every warehouse document** (#39, #41) —
  internal and supplier orders, goods receipts, goods issues, stocktakes and
  transfers: draft-only, with restore, a banner on a trashed document's form
  and activity entries. `trashed: true` list option and `count_trashed_*`
  counters.
- **One draft per source** (#39) — `config :phoenix_kit_warehouse,
  one_draft_per_source: true` (off by default) sends the live drafts of the
  same internal order (or internal order and supplier) to the trash when a new
  one is made, and restore can swap.
- **Supplier order preview and plan** (#47) — `SupplierOrderPlan` shows the
  supplier of every line and why, and the quantity still to order (required −
  issued − on hand − already ordered), before generating. Generation appends to
  a supplier's existing live draft instead of replacing it, under the internal
  order's lock; draft writes take `expected_version:` so a form opened before an
  append cannot wipe it.
- **Line explanations** are carried from internal orders into supplier orders
  and shown on the forms (#40).
- `Inventories.fingerprint/2` and `base_fingerprint:` on `update_draft/3` and
  `post_document/3`: a stocktake tab whose warehouse or lines another tab has
  changed is refused (`{:error, :stale}`) instead of writing over them.

### Changed

- **⚠️ Requires `phoenix_kit ~> 2.57`** (was `~> 2.26 and >= 2.26.1`): the photo
  inventory prepares each photo with
  `PhoenixKit.Modules.Storage.ImageProcessor.preview_jpeg/3`, first shipped in
  2.57.0.
- **⚠️ Requires `phoenix_kit_catalogue ~> 0.46`** (was `~> 0.18`): the photo
  inventory lists only goods (the `item_types` filter) and counts in the pack,
  kilogram, litre and cubic metre units, both first shipped in 0.46.0.
- **New direct dependency `phoenix_kit_ai ~> 0.25`** (`describe_image/3` with a
  strict `schema:`). The catalogue already requires it, so no new package is
  installed; it is not in `required_modules/0` — with the ai module off, the
  photo inventory button is simply not shown.
- **`warehouse.set_stock` with every line already at the counted quantity**
  answers `"unchanged"` and posts no document (no number drawn), and a
  stocktake whose counted lines are all unchanged posts nothing (#37).
- The item pickers of the stocktake, internal order and transfer forms show
  internal-category items (`include_internal`, honoured by catalogue 0.49+)
  (#38).
- Whole-document refs are kept when importing an internal order into a draft,
  a combined draft or a goods issue; the draft a line already lies in
  preselects its supplier.
- "Internal order" is "sisetellimus" throughout the Estonian translation (#42).
- Dependencies refreshed to PhoenixKit 2.64.1 and phoenix_kit_ai 0.26.1.

### Fixed

- **The photo inventory's settings offered no endpoint with `phoenix_kit_ai`
  0.26.** ai 0.26's `Tasks.endpoint_options/1` answers
  `%{endpoint: _, fitness: _}` per endpoint, a shape the endpoint list did not
  read, so the list came out empty and no model could be chosen. It now reads
  it (and still falls back to every enabled endpoint on an ai without the
  guard).
- Conduct saved and posted in two transactions without comparing anything, so
  an Apply from another tab landing in between was posted unseen; the post now
  checks the fingerprint its save returned.
- The stocktake fingerprint includes the warehouse, so counts from a tab on the
  old warehouse cannot reach the new one; changing the warehouse no longer
  closes a run just started for the new one.
- The supplier order plan reads only the goods receipts that can count for the
  order instead of every posted receipt, under its locks.

## 0.5.4 - 2026-10-17

### Added

- **Warehouse admin API tools** (#36) — five tools offered to API keys through
  `api_tools/0`: `warehouse.list_locations` and `warehouse.get_stock` (read),
  and `warehouse.receive_stock`, `warehouse.set_stock` and
  `warehouse.issue_stock` (one document with up to 500 lines, created and
  posted in one transaction). Atomic: every problem of a request is reported
  and nothing is posted if any line is wrong; `issue_stock` lists every short
  line. `dry_run` previews, an Activity entry per posted document
  (`via: api`) and `external_ref` retries answered from the posted document are
  included; see the README. The tools need a core that ships the tool registry;
  the write tools also need its confirmation flow. On an older core
  `api_tools/0` offers the read tools or none, and nothing else changes.
- **`:source_refs` accepted by `create_and_post/2`** and a `resulting_quantity`
  recorded on receipt lines that moved stock (#36).
- **Activity entries for posted goods receipts and goods issues**
  (`warehouse.goods_receipt.posted`, `warehouse.goods_issue.posted`) when posted
  through the API (#36).

### Fixed

- **A retry of a posted `external_ref` with a trashed product could hide a
  changed request** — a changed quantity, unit value or duplicate on another
  line was answered `skipped`. The retry now recovers the missing product from
  the posted document and compares every line; an unchanged retry is still
  answered `skipped` with an `external_ref_lines_unverified` effect.
- **An unknown `external_id` passed for a stored product** on such a retry. A
  missing ref must now match a stored UUID, a unique stored SKU or a unique
  stored external ID; documents posted through the API keep the external ID of
  each line. For older documents retry with the product UUID.
- **`mix precommit` was red against the published core** (dialyzer could not
  find `PhoenixKit.API.Tool.new!/1`); a justified ignore for `api.ex` covers it.

## 0.5.3 - 2026-10-11

### Added

- **Goods issue reason and `external_ref`** (#33) — migration chain V2 adds
  `goods_issues.reason` (`production | sale | damage | other`, existing rows
  read `production`) and a nullable `external_ref` on goods issues, goods
  receipts and inventory documents, each with a partial unique index over
  posted, non-deleted rows. The reason is editable on a draft goods issue and
  both fields are list columns. Run `mix phoenix_kit.update` to pick up V2;
  rolling back never drops the columns.
- **`create_and_post/2`** on `GoodsIssues`, `GoodsReceipts` and `Inventories`
  (#33) — create and post in one transaction, validating before the INSERT so
  a refusal consumes no document number. A repeated `external_ref` answers
  `{:ok, :already_posted, existing}`; a short goods issue reports every
  short line.
- **Module-declared source kinds** (#33) — a PhoenixKit module exporting
  `warehouse_source_kinds/0` contributes kinds to `SourceKinds.list_kinds/0`
  alongside the host's config.
- **Setup notice** (#34) — the Warehouse pages show a warning with links to
  Locations and the settings page while the warehouse location type, a
  warehouse location or the default warehouse is missing.
- **Ukrainian (`uk`) translation** (#35).

### Changed

- Inventory posting reads and writes the stock rows under one row lock, and
  posts the lines of the row read under the status lock; goods receipts write
  their stock rows in item order (#33).
- Inventory "new" with no default warehouse flashes and returns to the list
  instead of creating a draft without a location (#33).

### Fixed

- **Goods issues write their stock rows in item order** — a draft posted from
  the UI could deadlock with `create_and_post/2` or another draft carrying the
  same items in the opposite order.
- **The setup notice can no longer take a page down** — a malformed warehouse
  setting, an unmigrated Locations table or an unreachable database hides the
  notice instead of failing the page on mount.
- **The `uk` catalogue was missing 15 strings** added by #33 and #34; a test
  now pins every `default.pot` msgid as translated.

## 0.5.2 - 2026-09-16

### Changed

- **Quantity, price and sum inputs use core's `<.decimal_input>`** (#32) —
  both a comma and a dot work, and nothing is rounded or swallowed by the
  browser's number control. The comma-tolerant parsers (`StockLedger`,
  `CostProposals`, `ColumnConfig`, the inventory browser) now delegate to
  `PhoenixKit.Utils.Number.parse_decimal/2`.
- **Core floor raised to phoenix_kit 2.26.1**, the first release with the
  decimal input and exponent-free `parse_decimal/2`.

### Fixed

- **Internal order quantities are stored normalised and clamped to zero** —
  typed text (`"2,5"`, `"abc"`) is no longer stored as typed, and a
  negative required quantity can no longer turn into a goods issue that adds
  stock when posted.
- **Decimal inputs keep their width** — widths moved to `wrapper_class`,
  because the component's own `w-full` overrode `w-20`/`w-24` and stretched
  the controls across their table cells.

## 0.5.1 - 2026-09-16

### Added

- **Media reorganizer plan source** (#31) — `PhoenixKitWarehouse.MediaReorganizer`,
  registered via `media_reorganizer/0` and picked up by core's
  `mix phoenix_kit.media.reorganize` (phoenix_kit ≥ 2.24.0). For all six
  document kinds it plans moving each live document's folder under the
  `:storage_parent_folder` hook's parent, back-filling `storage_folder_uuid`
  where needed, and reports duplicates, relocated stray copies, hook
  failures, hook-answered-root folders and orphaned legacy folders instead
  of guessing. No hook configured → reports only, nothing moves.
  `StorageFolders.folder_name/3` is now shared (`@doc false`).

### Fixed

- **Reorganizer pointer back-fill no longer overwrites a pointer changed
  since plan time** — `after_move` returns `{:error, :pointer_changed}`
  (the engine rolls the action back) when a document's `storage_folder_uuid`
  was re-set between plan and apply, e.g. by a form caching a fresh folder,
  so uploads into that folder are never stranded.
- **`:relocated` reports name the third-party parent folder** (name and
  uuid, one batched lookup) instead of a bare "under a different parent".

## 0.5.0 - 2026-09-15

### Changed

- **`phoenix_kit_warehouse`'s future shape now belongs to a module-owned
  migration chain**, `PhoenixKitWarehouse.Migrations`, marker
  `pkw_schema:<N>` (anchored on `phoenix_kit_warehouse_stock`, core's
  first-created, FK-free table — none of the other 7 tables carry a marker
  of their own), following the canonical dual-reader protocol documented by
  `phoenix_kit_hello_world` (`migrated_version/1` for migration context,
  `migrated_version_runtime/1` for `mix phoenix_kit.update`; `up/1` re-reads
  the version before changing anything). Varchar widths (`status`, on the
  six document-shaped tables) are sourced from each schema's own
  `column_widths/0` — the single shape authority — never restated as a
  second number.

  Ownership unfolds in three phases:

    * **Phase 0 (this release)** — V1 is an **adoption of all 8 tables, not
      a create**: core's V140/V144 baseline still creates
      `phoenix_kit_warehouse_stock`, `_goods_receipts`, `_goods_issues`,
      `_internal_orders`, `_supplier_orders`, `_inventory_documents`,
      `_transfers`, and `_min_stock` on every install, and V1 re-asserts
      that exact shape idempotently (under core's exact object names —
      sequences, columns, primary keys, check constraints, unique and plain
      indexes, foreign keys) and stamps the marker. Because no shape changes, core's
      `ExpectedSchema` stays accurate — **no core release is required and
      there is no release-ordering hazard**.
    * **Phase 1 (a future V2+)** — the first real shape change to any of the
      8 tables requires first adding the altered objects to core's manifest
      generator's `@excluded_exact` and regenerating `ExpectedSchema`, then
      raising this package's core floor to that release.
    * **Phase 2 (a future core baseline squash)** — once core stops creating
      these tables for fresh installs, V1's `CREATE TABLE` statements become
      the only thing that ever creates them from scratch, which is why
      `up/1` already ensures `uuid_generate_v7()` (and its `pgcrypto`
      extension) exist rather than assuming core's chain provided them.

  **`down/1` can never drop a table or a row, for any target including 0.**
  It unstamps (or re-stamps) the marker on the anchor table and nothing
  else — the rows are live stock balances and document history. Test-pinned
  — no statement in either direction may match `DROP`/`TRUNCATE`/`DELETE`.
  There is deliberately no automated uninstall path; README.md's new
  "Removing this module" section gives the operator manual SQL instead.

  Existing hosts: upgrade, then `mix phoenix_kit.update`; it generates a
  `warehouse_update_v00_to_v01.exs` migration that stamps `pkw_schema:1` and
  nothing else changes. New hosts and hosts without this module: unchanged.

  Same adoption pattern as `phoenix_kit_billing` (V4, ten adopted tables)
  and `phoenix_kit_dashboards` (one adopted table).

### Fixed

- README "Removing this module" SQL now also drops the six document-number
  sequences — they are not `OWNED BY` their columns, so `DROP TABLE` alone
  left them behind. A test runs the README's SQL block and asserts no
  `phoenix_kit_warehouse_*` relation survives.
- Test suite applies `phoenix_kit_locations`' own migration chain.
  `phoenix_kit_locations` 0.5.0 added `owner_uuid` to `phoenix_kit_locations`
  through `PhoenixKitLocations.Migrations`, which core's `ensure_current/2`
  does not carry — so after the 0.5.1 bump every LiveView test that loaded a
  warehouse location failed with `column p0.owner_uuid does not exist`
  (181 errors). Runtime code was unaffected; a host runs
  `mix phoenix_kit.update`, which applies that chain.

## 0.4.3 - 2026-09-14

### Added

- **Document folders can live under a host-configured parent folder.**
  `config :phoenix_kit_warehouse, :storage_parent_folder, {MyApp.Media, :for_warehouse}`
  is called as `for_warehouse(resource, actor_uuid)` (`resource` one of
  `:goods_issue | :goods_receipt | :inventory | :supplier_order |
  :internal_order | :transfer`) and returns `{:ok, parent_folder_uuid}` or
  `nil` for the storage root. Without the config folders stay at the root.
  Existing root-level document folders — including ones already linked to
  a document — are moved under the parent the next time the document's
  Files panel opens, so they keep their files. A hook that raises or
  returns a non-UUID is logged and treated as the root instead of hanging
  the Files panel.

### Fixed

- **Folder name lookup ignores trashed folders.** A trashed folder sharing
  a live folder's name (allowed by core's unique index) made the lookup
  raise `Ecto.MultipleResultsError`, leaving the Files panel spinning.

## 0.4.2 - 2026-09-13

### Fixed

- **Internal order and transfer forms now open the item picker with the
  catalogue tree.** Both passed the catalogue's `ItemSelectorModal` a scope
  of just `%{statuses: ["active"]}`, which the modal renders as a flat
  search box with no group navigation (its category tree is only built for
  a scope that names its catalogues). The stocktake form had already been
  fixed to pass every catalogue; the same scope now comes from one shared
  `PhoenixKitWarehouse.Web.ItemSelectorScope.build/0` in all three forms,
  and the two forms also pass `current_user`, so the picker's per-user view
  preferences persist there too.
- **`StockLive`'s product-card click is guarded** like every other context
  read in the LiveViews: a catalogue lookup that raises leaves the card
  closed and logs at `:debug` instead of crashing the stock page.

### Changed

- **The six document column registries share their column definitions.**
  `number`, `status`, `date`, `posted_at`, `lines_count`, `note`,
  `created_by`, `performed_by`, `supplier`, `internal_order` and
  `location` were byte-identical copies across `column_config/*.ex`; they
  are now constructors in `PhoenixKitWarehouse.ColumnConfig` (imported by
  `use`), and each registry only spells out its own columns and their
  order. Column ids, defaults, sort keys and filters are unchanged.
- **One `sort_header` component** (`Web.Components.SortHeader`) replaces
  the identical private copy each of the seven list LiveViews carried.
- **`Web.UserNames` uses core's `User.display_name/1`** instead of its own
  name-resolution rules, so a user reads the same in a warehouse list as
  in every other PhoenixKit admin list. A uuid with no matching user still
  renders as a short stub. The stocktake form's referenced-user lookup now
  fetches both users in one query.
- Regenerated the gettext catalogue: eleven msgids left over from the
  warehouse-local item picker removed in 0.4.0 are gone. No live string
  changed.

## 0.4.1 - 2026-09-11

### Fixed

- **Test router now gates admin routes like production** (#27). The test
  router's `live_session :warehouse_test` wired the public
  `:phoenix_kit_mount_current_scope` on_mount instead of the
  `:phoenix_kit_ensure_admin` every real deployment uses for plugin admin
  tabs, so a non-admin user reached admin-only LiveViews in tests only.
  Fixing the gate surfaced a latent fixture-ordering bug (the first user
  registered in a sandboxed transaction becomes Owner, so a "regular" user
  fixture created before the admin fixture was silently promoted) — both
  fixed together, with one test rewritten to assert the real redirect
  behavior instead of a successful read-only render.
- **Module identity tests caught up with the warehouse UI pass** (#28):
  `admin_tabs/0`'s count (38 → 39), the root tab's `match` (`:exact` →
  `:prefix`), and `ColumnConfig.Inventories.all_column_ids/0` (missing the
  `created_by`/`performed_by` columns). Also registers `"In stock"` in
  `translatable_labels/0` — the new root subtab's label, otherwise
  invisible to `mix gettext.extract` and silently rendered in raw English.
- **Restored the item-selector's cart-count tray**, lost silently when
  `phoenix_kit_catalogue` flipped `ItemSelectorModal`'s `show_tray` default
  to `false`. All three embeds (inventory, internal order, and transfer
  forms) now pass `show_tray={true}` explicitly.
- **`mix test`'s catalogue tables were missing `phoenix_kit_catalogue`
  0.19+'s own migration chain** (the per-language `slug` column), because
  `test/test_helper.exs` only replayed core's versioned migrations.
  144 of 813 tests were failing on every catalogue item insert. Added
  `test/support/catalogue_migration.ex` to run catalogue's chain through
  `Ecto.Migrator`, mirroring `phoenix_kit_crm`'s test-boot pattern.
- **`mix precommit` was actually red** (`credo --strict` exit 8): six
  `ColumnConfig.*.columns/0` functions exceeded the cyclomatic-complexity
  ceiling after the `created_by`/`performed_by` columns landed. Nobody
  caught it because checking with `mix precommit | tail` reports `tail`'s
  exit code, not `mix`'s. Fixed by extracting each column literal into its
  own named function across all six `column_config/*.ex` modules — no
  behavior change.

## 0.4.0 - 2026-08-22

### Added

- **Item adding on internal orders, stocktakes, and transfers now goes
  through the catalogue's `ItemSelectorModal`** (#23). The warehouse-local
  `add_picker/1` (tree/search/add UI that never touched a stock-specific
  field) is gone. Confirming a selection seeds each new line with the
  picked quantity instead of always starting at zero; re-adding an
  already-present item is still a no-op.

### Changed

- **⚠️ Requires `phoenix_kit_catalogue ~> 0.18`.** `ItemSelectorModal`
  first shipped in catalogue 0.18.0. The previous `~> 0.13` pin would
  still resolve 0.13–0.17, which this package cannot compile against.
  Locked in with `test/catalogue_pin_conformance_test.exs`.
- **Documentation now matches the actual dependency contract.** The
  `PhoenixKitWarehouse` moduledoc claimed `PhoenixKitComments` "stays optional
  (guarded via `Code.ensure_loaded?/1`)", and `AGENTS.md` said the same. Neither
  was true: `phoenix_kit_comments` is not declared `optional:` in `mix.exs`, and
  six form LiveViews `use PhoenixKitComments.Embed`, which is macro expansion at
  compile time and cannot be guarded. All four sibling packages are now
  described as hard dependencies, with the distinction a reader actually needs
  spelled out — a hard *package* dependency is not a required *module*, and
  `required_modules/0` lists only `"catalogue"` and `"locations"`. The moduledoc
  also no longer implies billing is enablement-checked; it isn't, its component
  is imported unconditionally.
- `PhoenixKitWarehouse.Comments`' moduledoc now states what "unavailable" covers
  (installed-but-disabled) and what it does not (version skew — `available?/0`
  returns `true` against comments 0.2.6/0.2.7, where `subscribe/2` and the batch
  `count_comments/2` do not yet exist; the `>= 0.2.8` floor is what closes that,
  not any guard in the module). The `Code.ensure_loaded?/1` check and the
  `@compile {:no_warn_undefined, ...}` attribute are labelled as the always-true
  residue they are.
- Dependency updates (`phoenix_kit` 2.13.6, `phoenix_kit_catalogue` 0.18.0,
  `rustler` 0.38.0).

### Fixed

- **`mdex_native` force-builds under `MDEX_NATIVE_BUILD=1`** (#20). Declares
  `rustler` as an optional Hex dep, matching `phoenix_kit`'s own `mix.exs`,
  so a clean checkout of this repo can compile the NIF from source on OTP
  28 (no precompiled artefact). A host application still has to declare
  `rustler` itself — optional deps of deps are never resolved.
- **Supplier names on goods receipts and supplier orders resolve through
  CRM when the local row is linked** (#21). `Catalogue.resolve_supplier/1`
  replaces `get_supplier/1` on the two form LiveViews, so a
  `crm_company_uuid` link shows the party's current name instead of the
  local snapshot. Post-merge: the two *index* LiveViews had the same stale
  snapshot (they used `list_suppliers/0`); both now call
  `resolve_suppliers/1`.
- **Eight top-level admin tabs set `visible: true` explicitly** (#22).
  Core 2.6.0 made an unset `Tab.visible` mean "auto" (`nil`), and this
  module's own test was reading the raw field, so the 8 nav tabs looked
  hidden to the suite. The rendered sidebar was never affected. Also
  corrects the hardcoded tab count 37 → 38 (Turnover).
- **ItemSelectorModal host wiring** (review of #23): already-counted
  stocktake lines round-tripped through JSONB as strings were dropped from
  the modal's `selected` map (Decimal-only match), so they looked pickable
  again; all three LiveViews now coerce through `StockLedger.to_decimal/1`.
  Scope is `%{statuses: ["active"]}` (warehouse never stocks inactive
  items). Locale and `qty_precision: 6` are passed through so the modal
  matches the warehouse `@locale` and `step="any"` quantity inputs. A
  pick whose catalogue row is gone is skipped instead of crashing the
  LiveView via `get_item!/1`.

## 0.3.2 - 2026-08-16

### Fixed

- **Permission-matrix and admin-tab labels stay translated regardless of
  unrelated wording changes elsewhere** (#18). Pins all eight admin-tab
  labels and the `permission_metadata/0` label/description as gettext
  msgids via a new `translatable_labels/0`, so they no longer depend on
  `Web.WarehouseHeader`/`Web.TurnoverReportLive` happening to use the same
  English strings. Before this, rewording either file would have silently
  reverted eight admin tabs to English with no compile error and no failing
  test — locked in with new test coverage.

### Changed

- Dependency updates (`phoenix_kit` 2.8.0, `phoenix_kit_catalogue` 0.16.1,
  `ecto` 3.14.2, `grpc`/`grpc_core` 1.0.4, `beamlab_countries` 1.2.0,
  `etcher` 0.12.1, `quic` 1.8.1).

## 0.3.1 - 2026-08-11

### Fixed

- **`priv/` is now shipped in the Hex package** (#17). It was missing from the
  `files:` list, so `priv/gettext` never reached anyone installing from Hex and
  every string rendered as its English msgid no matter what locale the host was
  in. The translations were only ever working for people running from a
  checkout of this repo.

### Changed

- Dependency updates (`phoenix_kit` 2.2.0, `phoenix_kit_catalogue` 0.14.0,
  `phoenix_kit_comments` 0.4.0, `phoenix_kit_locations` 0.4.1, `phoenix`
  1.8.10, `hackney` 4.7.3).

## 0.3.0 - 2026-08-10

### Changed

- **⚠️ Requires `phoenix_kit ~> 2.0`.** The core pin moved to `~> 2.0`, so this
  release no longer resolves against core 1.7.

  Core 2.0.0 squashes the migration chain into a single `V135` baseline and makes
  V135 the chain's floor: `mix ecto.migrate` now *refuses* on a database below it
  rather than migrating. Check `mix phoenix_kit.status` **before** upgrading. A
  host below V135 must install `phoenix_kit 1.7.236` — the migration bridge, the
  last release carrying the full pre-squash chain — migrate until the reported
  version is at least V135, and only then move to 2.0.

  This package does not call migration internals, so the change is the pin
  itself.

- Sibling pins raised in step, each to that package's first release requiring
  core 2.0: `phoenix_kit_billing` → `~> 0.7`, `phoenix_kit_catalogue` → `~> 0.13`,
  `phoenix_kit_comments` → `~> 0.3`, `phoenix_kit_locations` → `~> 0.4`.
  `phoenix_kit_comments` 0.3.0 is a **security release** (stored XSS in comment
  bodies); see its CHANGELOG.

### Changed

- **Stops calling the deprecated `Scope.admin?/1` (PR #13).** Core renamed it to
  `can_access_admin_area?/1` in 1.7.214 and kept the old name as a
  `@deprecated` delegate, so this is a pure rename with no behaviour change — it
  silences a deprecation warning host apps were eating on every compile with no
  way to fix it themselves.

### Added

- **Gettext keys in `permission_metadata` (PR #14)** so the permissions-matrix
  rows render translated labels instead of falling back to a raw key, plus a
  test pinning the metadata shape — a missing key degrades silently into an
  untranslated label rather than an error.

## 0.2.7 - 2026-08-06

### Fixed

- **Dependency floor raised to `phoenix_kit ~> 1.7.231`** (PR #12, from
  `~> 1.7.214`) — seven index LiveViews `use PhoenixKitWeb.Live.UrlState`, which
  first shipped in core 1.7.231. The old requirement declared a contract that
  permitted a core without that module, so a consumer whose resolution landed
  below 1.7.231 would fail to compile this package. `mix.lock` already carried
  1.7.231, so this corrects the published contract, not the current build.
- **Dependency floor raised to `phoenix_kit_comments ~> 0.2 and >= 0.2.8`**
  (post-merge review of PR #12, from `~> 0.2`) — the same class of defect PR #12
  fixed for core, left in place three lines below it. Six form LiveViews `use
  PhoenixKitComments.Embed`, which first shipped in comments 0.2.6; a `use` is
  macro expansion at compile time and cannot be guarded. `PhoenixKitWarehouse.
  Comments` additionally calls `subscribe/2`, `unsubscribe/2` and the list form
  of `count_comments/2`, all three of which arrived in 0.2.8 — and its
  `available?/0` guard only covers `PhoenixKitComments` being absent entirely,
  not an older release that is present but missing those functions. The ceiling
  stays `< 1.0.0` rather than becoming `~> 0.2.8`'s `< 0.3.0`, so a future
  comments 0.3.0 still resolves.
- **The `—` placeholder never appeared in the read-only price and sum cells of
  the inventory count sheet.** They rendered `format_input_decimal(value) ||
  "—"`, but `format_input_decimal/1` returns `""` — never `nil` — for a missing
  value, and `""` is truthy, so the cell went blank instead. Now goes through an
  explicit `blank_to_dash/1`.

### Changed

- **`mix precommit` passes for the first time.** It had been failing on `main`
  for a long time, on findings spread across the whole codebase rather than any
  recent change. Cleared all 291 `mix credo --strict` issues (248
  `Design.AliasUsage`, 37 `Readability.AliasOrder`, 2 `WithSingleClause`, plus
  `PreferImplicitTry`, `StringSigils`, `CyclomaticComplexity` and `Nesting`) and
  all four actionable dialyzer warnings.
- `SupplierOrders.import_from_internal_orders/3` is split into
  `load_posted_internal_orders/1`, `load_items_by_uuid/1`,
  `collect_import_lines/2`, `import_line/6`, `sole_supplier?/2` and
  `merge_import_lines/2` — behaviour preserved exactly, cyclomatic complexity 16
  → under the limit and nesting depth 5 → 3.
- `StorageFolders` drops the `parent_uuid` parameter that both call sites always
  passed as `nil`; the folder lookup is now explicitly root-scoped. Dead
  `pick_name/1` fallback clauses removed from `Inventories` and
  `Web.Components.WarehouseBrowser` — `safe_get_translation/2` already rescues
  to `%{}`, which is the real defensive layer.
- New `.dialyzer_ignore.exs` documents the six `Ecto.Multi` opaqueness warnings
  (one per context's `lock_status_step/3`), which are an artefact of Ecto's
  `@opaque t()` and have no code-level fix. Wired up with
  `list_unused_filters: true` so a stale filter is reported.

## 0.2.6 - 2026-08-05

### Added

- **Warehouse list search and sort now live in the URL** (PR #11) — all seven
  index screens (`stock`, `inventories`, `internal_orders`, `supplier_orders`,
  `goods_receipts`, `goods_issues`, `transfers`) adopt core's
  `PhoenixKitWeb.Live.UrlState` in `:patch` mode, exposing `?q=`, `?sort=` and
  `?dir=`. A filtered list is now a real URL: shareable, reload-proof, and Back
  returns to the previous query instead of leaving the page. List loading moves
  from `handle_params/3` to the `handle_url_state/2` callback, so one code path
  serves the first render, a shared link and the Back button. The debounced
  search box patches with `replace: true`, leaving one history entry rather
  than one per pause in typing. `stock_view` and `warehouse_scope` stay
  per-user `ViewConfig` preferences and are deliberately **not** in the URL.
- `StockLive` caches its ledger snapshot per mount behind an explicit
  `:stock_items_loaded?` flag, so search and sort re-slice the loaded list
  instead of re-running `Deficits.available_by_item/0`, the min-stock map and
  the Catalogue load on every keystroke.

### Fixed

- **Hiding the active sort column could leave the list stale** — when a column
  save hid the column being sorted by, `__view_config_changed__/1` re-picked
  `List.first(selected_columns)`, which is the first *visible* column and need
  not be **sortable** (`sub_order`, `supplier_order`, `location`,
  `source_location`, `destination_location` never are, and column order is
  user-controlled). `push_url_state/3` sanitizes anything outside the declared
  `in:` whitelist back to the default, so the re-pick silently collapsed to
  `"number"` / `"item"` — and when that was already the active sort, the URL
  state did not move at all, `handle_url_state/2` never re-ran, and the column
  or filter change that triggered it was never applied to the table. All seven
  screens now pick the first visible column that is actually sortable and
  refresh in place when the re-pick resolves to the current column.
- `mix.lock` carried eight unused entries (`igniter`, `sourceror`, `spitfire`,
  `rewrite`, `owl`, `text_diff`, `ex_ast`, `glob_ex`) left over from the
  dependency bump in 0.2.5, which `mix deps.unlock --check-unused` rejects.

### Testing

- New DB-less unit test pins each index LiveView's `?sort=` whitelist to the
  `sortable?: true` columns of its `ColumnConfig` — the two are the same fact
  written twice, and drift is silent: a sortable column left out of the
  whitelist cannot be sorted by at all. Also asserts each declared default sort
  column is itself sortable and that `?dir=` stays `cast: :atom` restricted to
  `[:asc, :desc]`.

## 0.2.5 - 2026-07-27

### Changed

- **Stop calling the deprecated `PhoenixKit.Users.Auth.Scope.admin?/1`.** All 7
  call sites — one per form/stock LiveView (`stock_live`,
  `goods_receipt_form_live`, `goods_issue_form_live`,
  `internal_order_form_live`, `transfer_form_live`,
  `supplier_order_form_live`, `inventory_form_live`) — now call
  `Scope.can_access_admin_area?/1`, the name core renamed it to in phoenix_kit
  1.7.214. The old name is a pure `@deprecated` delegate, so **no behavior
  change** — this only silences the deprecation warning host apps were eating
  on every compile of this library, with no way to fix it themselves. The
  `test/support/live_case.ex` doc comment was updated to match.
- **Dependency floor raised to `phoenix_kit ~> 1.7.214`** (from `~> 1.7.190`) —
  `can_access_admin_area?/1` does not exist below it, so an older core would be
  an `UndefinedFunctionError` at call time rather than a warning. This was not
  hypothetical: the lockfile was resolving 1.7.205.
- Dependency lockfile bumps: `phoenix_kit` 1.7.205 → 1.7.216, `phoenix_kit_ai`
  0.16.0 → 0.17.1, `phoenix_kit_catalogue` 0.12.1 → 0.12.3,
  `phoenix_kit_comments` 0.2.14 → 0.2.15, `phoenix_live_view` 1.2.7 → 1.2.8,
  `etcher` 0.8.1 → 0.9.0, `ex_ast` 0.12.10 → 0.13.1, `bandit` 1.12.0 → 1.12.4,
  `grpc`/`grpc_core` 1.0.2 → 1.0.3, `igniter` 0.8.2 → 0.8.3, `leaf` 0.3.0 →
  0.3.2, `plug_crypto` 2.1.1 → 2.2.0, `glob_ex` 0.1.11 → 0.1.12.

## 0.2.4 - 2026-07-20

### Fixed

- **Row-link overlay escaped its row on Safari/iPad** (PR #10) — Safari
  doesn't honor `position: relative` on `<tr>`, so the whole-row-clickable
  `::after` overlay on every index table (goods issues, goods receipts,
  internal orders, supplier orders, stocktakes, transfers) escaped to the
  `<table>`'s containing block; every row's overlay covered the entire
  table and the last row won hit-testing, so any row tap on iOS/iPadOS
  navigated to the last item. Fixed by adding Tailwind's `transform-gpu`
  utility alongside the existing `relative` class on each row — WebKit does
  honor a `transform` as a containing block on table rows. Reviewed: no
  affected file was missed, and the fix doesn't interact badly with the
  per-row `⋮` action menu (which portals to `<body>` on open) or any
  pinned/sticky table variant.

### Changed (review of PR #9)

- **`permission_metadata/0`'s attempted gettext declaration was reverted**
  — PR #9 added `gettext_backend`/`gettext_domain` to the warehouse's
  `permission_metadata/0`, intending to translate its label in the admin
  permissions matrix the same way `admin_tabs/0` already translates sidebar
  labels. Against the dependency actually pinned in `mix.lock`
  (`phoenix_kit` 1.7.205, published 2026-07-19, before core's
  `localized_module_label/1` work landed), no code reads those two keys —
  the permissions matrix still renders through the plain, untranslated
  `Permissions.module_label/1` — so the addition was inert in production
  and only introduced a new `mix dialyzer` `callback_type_mismatch`
  against the published `permission_meta()` behaviour type. Reverted
  `permission_metadata/0` to its original 4-key shape. Re-adding the two
  keys is the correct follow-up once `phoenix_kit` publishes a Hex release
  containing the localized-permission-labels feature and this repo's pin
  is bumped to it — `admin_tabs/0`'s per-tab gettext declarations are
  unaffected (that feature is real and already published). Full findings:
  `dev_docs/pull_requests/2026/9-permission-label-i18n/CLAUDE_REVIEW.md`
  and `dev_docs/pull_requests/2026/10-safari-row-link/CLAUDE_REVIEW.md`.

### Maintenance

- Removed a stale, unused `mix.lock` entry (`beamlab_ex_aws_sqs`, hex
  package v4.0.0) left over from the prior `phoenix_kit` 1.7.199 → 1.7.205
  bump, which renamed the dependency's key to `ex_aws_sqs` (same hex
  package, v5.0.0) and made the old lock entry unreferenced. Caught by
  `mix deps.unlock --check-unused`.

## 0.2.3 - 2026-07-16

### Changed

- **`resolve_suppliers/1` gained a guarded junction-primary fallback clause**
  (PR #6), sitting between the `primary_supplier_uuid` scalar check and
  manufacturer resolution: a `Code.ensure_loaded?`/`function_exported?`-guarded
  call to `PhoenixKitCatalogue.Catalogue.Suppliers.primary_for_item/1` (the
  catalogue V151 junction `is_primary` row), falling back to manufacturer
  resolution (with a warning) when the primary row's supplier isn't locally
  resolvable. The guard is correctly written — no crash risk against a
  dependency that doesn't export the function.

### Fixed (review of PR #6)

- **Neither `resolve_suppliers/1` non-manufacturer clause is actually reachable
  against the currently pinned `phoenix_kit_catalogue ~> 0.10` dependency** —
  corrected during review, not a new bug from this PR. `phoenix_kit_catalogue`
  0.10.0 (still Hex's latest as of this release) never shipped
  `primary_supplier_uuid` *or* `Suppliers.primary_for_item/1`: both were added
  and (in the scalar's case) removed entirely in catalogue commits *after*
  0.10.0 was tagged, and remain unpublished. This also means the 0.2.2
  changelog entry below and PR #5's review overstated the scalar's status —
  it was never live in any published catalogue release, not just removed by a
  later one. `resolve_suppliers/1` today is functionally equivalent to
  manufacturer-only resolution for every item. Rewrote the misleading code
  comments to state this plainly (with the mechanism activating automatically,
  no code change needed, once catalogue publishes the junction release and
  this repo's `mix.lock` picks it up), and replaced two pre-existing tests
  that asserted unreachable scalar-based behavior (and would have failed
  against the real dependency) with tests that lock in the real,
  currently-shipping fallback behavior. Full findings:
  `dev_docs/pull_requests/2026/6-junction-primary-fallback/CLAUDE_REVIEW.md`.

### Notes

- **Dependency lockfile advance** (no `mix.exs` constraint change):
  `hackney` 4.5.2 → 4.6.0.

## 0.2.2 - 2026-07-14

### Added

- **Goods receipt lines can now set stock `unit_value` on posting** (PR #5).
  When a receipt line carries a `"unit_value"` field, posting writes it to
  `phoenix_kit_warehouse_stock.unit_value` for that item/location via
  `StockLedger.receive_quantity/3`'s existing `:unit_value` option (last
  posted receipt wins). Absent/`nil` leaves the existing value untouched.

### Fixed

- **`resolve_suppliers/1` stopped honoring `item.primary_supplier_uuid`** (PR
  #5 fix, applied during review). PR #5 rewrote supplier resolution to prefer
  a `PhoenixKitCatalogue.Catalogue.Suppliers.primary_for_item/1` junction
  lookup, on the premise that core's V149 migration removed the
  `primary_supplier_uuid` scalar. It didn't: V149 is a purely additive
  per-supplier-pricing junction table, and the scalar remains the item's
  documented default supplier. Against the pinned `phoenix_kit_catalogue ~>
  0.10` dependency, `primary_for_item/1` doesn't exist, so the new code
  silently fell through to manufacturer-only resolution — any item that
  relied on `primary_supplier_uuid` (generic/unbranded materials with no
  manufacturer, or breaking a tie between a manufacturer's multiple linked
  suppliers) stopped auto-assigning a supplier during
  `generate_from_internal_order/2`. Reverted `resolve_suppliers/1` to check
  `primary_supplier_uuid` first, manufacturer as fallback — the original
  pre-PR behavior. Full findings:
  `dev_docs/pull_requests/2026/5-parties-resolver-unit-value/CLAUDE_REVIEW.md`.

## 0.2.1 - 2026-07-14

### Fixed

- **Stale `V143` migration references renumbered to `V144`** (PR #4). When core's
  consolidation PR merged, the migration creating `phoenix_kit_warehouse_transfers`
  and `phoenix_kit_warehouse_min_stock` was renumbered upstream — core's own V143
  slot went to the new-login-security-alerts migration instead. Every `V143`
  reference in this package (`AGENTS.md`, `min_stock_settings.ex` moduledoc,
  `mix.exs` comments) now points to `V144`, and the `phoenix_kit` dependency pin is
  tightened to `~> 1.7.190` (1.7.189 tops out at V142 and does not carry the
  tables).
- **This CHANGELOG's own 0.2.0 entry still referenced `V143`/`>= 1.7.189` after
  PR #4 landed** — corrected post-release as part of reviewing that PR (see
  `dev_docs/pull_requests/2026/4-v144-renumber-and-pin/CLAUDE_REVIEW.md`).

## 0.2.0 - 2026-07-13

Wave 1: multi-warehouse, transfers, deficit control, turnover.

### Added

- **Multi-warehouse stock scope**: per-location stock balances
  (`StockLedger.stock_map_for_location/1`, `get_quantity/2`), a warehouse
  selector on goods receipt/issue/inventory drafts, and a "per warehouse /
  all warehouses" scope toggle on the Stock page (persisted per user).
- **Transfers**: new document type with a draft → in_transit → done
  lifecycle, atomic ship/receive stock postings, and cancellation (draft:
  void; in_transit: reverses the ship posting back to the source
  warehouse).
- **Deficit control**: per-item minimum stock, an available-quantity
  calculation (on-hand minus posted reserves — draft documents don't
  reserve), zero-stock deficits surfaced even with no `Stock` row, and a
  "create supplier order" action from a deficit row.
- **Turnover report**: aggregated in/out/balance per item over a date
  range, optionally scoped to one warehouse; `balance` is documented as
  current on-hand, not a historical balance as of the end date.
- **Related documents**: a shared upstream/downstream linked-documents
  list component on Internal Order / Supplier Order cards.
- `Transfer`/`MinStock` tables now ship in core `phoenix_kit`'s migration
  V144 instead of this package's own migrator (which is retired); this
  package defines schemas only and owns no DDL.

### Fixed

- `StockLedger.stock_map/0`, `Deficits`, `Inventories`, `GoodsReceipts`,
  `GoodsIssues` previous-quantity audit snapshots, and the `SourceKinds`
  link picker in the goods receipt/issue forms were all made
  warehouse-aware or corrected for multi-location stock (see
  [`dev_docs/pull_requests/2026/3-wave-1-multi-warehouse/CLAUDE_REVIEW.md`](dev_docs/pull_requests/2026/3-wave-1-multi-warehouse/CLAUDE_REVIEW.md)
  for the full list, plus this release's own post-merge fixes below).
- Post-merge review fixes: `SupplierOrders.generate_from_internal_order/2`
  and `import_from_internal_orders/3` now read on-hand stock from the
  internal order's own warehouse instead of an arbitrary one;
  `TransferFormLive`'s quantity input is now clamped non-negative
  (a negative value could otherwise inflate source-warehouse stock and
  permanently stall the transfer); `TurnoverReportLive` no longer queries
  the database in `mount/3` (was doubling the report query on every page
  load); `Transfer`/`MinStock` schemas now use `PhoenixKit.SchemaPrefix`,
  matching every other table-backed schema in this package.

### Requires

- `phoenix_kit >= 1.7.190` — `Transfer`/`MinStock` tables ship in core
  migration V144 (renumbered from a provisional V143 before publish;
  1.7.189 tops out at V142, so it does *not* satisfy this pin — corrected
  post-release, see PR #4).

## 0.1.0 - 2026-07-10

Initial release.

### Added

- **Inventory & stock**: `Stock` balances per item/location, `StockLedger`
  context (upsert/receive/issue with an atomic, non-negative-guarded
  conditional decrement), and stocktakes (`InventoryDocument`) that count
  and post adjustments.
- **Goods receipts & goods issues**: transactional posting (`Ecto.Multi` +
  `FOR UPDATE` compare-and-swap on status) that additively increases
  (receipts) or conditionally decreases (issues) warehouse stock, with a
  per-line `previous_quantity` audit trail.
- **Supplier orders & internal orders**: draft → posted document lifecycle,
  many-to-many traceability via a generic `source_refs` / `SourceKinds`
  registry (host apps can register their own linkable "order" kinds),
  committed-quantity netting to avoid re-ordering already-requested stock.
- **Admin UI**: index + form LiveViews for every document type, a shared
  `ColumnConfig` engine (sortable/filterable/configurable columns, per-user
  view persistence), file attachments via `StorageFolders`, and comments
  via `PhoenixKitComments` (optional — degrades gracefully when absent).
- Activity logging, i18n (en/et/ru), and the `PhoenixKit.Module` admin-tab
  integration (`module_key: "warehouse"`).
- Project scaffold: `mix.exs` (with the `pk_dep/3` helper, `quality` /
  `quality.ci` / `precommit` aliases, and dialyzer config), `config/`,
  `.formatter.exs`, `.credo.exs`, `.gitignore`, `LICENSE`, and `AGENTS.md`.

### Requires

- `phoenix_kit >= 1.7.182` — the warehouse DB tables ship in core migration
  V140, first published in that core release.

### Known issues

See [`dev_docs/pull_requests/2026/1-warehouse-module/CLAUDE_REVIEW.md`](dev_docs/pull_requests/2026/1-warehouse-module/CLAUDE_REVIEW.md)
for the full review. Notably: stocktake posting can clobber stock movements
that happened between opening the count and posting it (absolute-SET
semantics), and "Generate supplier orders" doesn't record `source_refs`, so
re-importing the same internal order into a second supplier order can
double the ordered quantity. Both need a maintainer decision on intended
semantics before being fixed.
