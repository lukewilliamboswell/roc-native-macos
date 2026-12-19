---
title: Select several rows of a list
area: collections
kind: feature
size: M
depends_on: ["Let the app own which list row is selected", "Take roc-signals engine 0.10.0 and own the platform's services", "Give every app the standard App, File, Edit, View, Window and Help menus", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/ListWords.roc, host/elements/Rows.swift, host/elements/Lists.swift, host/app/Host.swift, host/window/Views.swift, host/driver/Spec.swift, host/driver/Dump.swift, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, examples/contacts, examples/contacts/logic, examples/contacts/tests/star, bench/rows, tests/apps/builders, docs/ui.adoc, docs/lists.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/search-config.tsv, models/list_selection.qnt, tests/star/collections, host/tests/ListSelectionModelTests.swift]
---

A user can Command-click and Shift-click rows of a list to select several, and choose Edit > Select All. The app holds the set of selected keys and each row reads whether it belongs to that set. Today `ListBox` never sets `allowsMultipleSelection`, and a row's `select` event carries no change kind (`host/elements/Lists.swift`).

## Proposed API

```roc
## How a row's selection changed: it replaced the whole selection, it
## joined the selection, or it left it.
SelectChange : [Replaced, Added, Removed]

RowProps(ctx) := {
	selected : Signal(ctx, RowSelection),
	on_select : HandlerOf(ctx, SelectChange),
	on_activate : [Ignored, Handled(Handler(ctx))] ?? Ignored,
	spacing : U32 ?? 8,
	padding : Insets ?? Zero,
	align : VerticalAlign ?? Center,
}

## Multi-selection options on a list.
ManySelection(ctx) := {
	on_select_all : [Ignored, Handled(Handler(ctx))] ?? Ignored,
}

## How many rows a list lets the user select.
ListSelection(ctx) : [One, Many(ManySelection(ctx))]

ListProps(ctx) := {
	selection : ListSelection(ctx) ?? One,
	# and existing ListProps(ctx) fields
}
```

```roc
picked = Engine.keyed_table(cells.picked, |held| if (held.is_ok()) Selected else Unselected)

row = |key, contact|
	Ui.row(
		{
			selected: picked.select(),
			on_select: Engine.handle_by(
				key,
				|id, change|
					match change {
						Replaced => [cells.picked.set(Table.empty({}).insert(id, {}))]
						Added => [cells.picked.update(|table| table.insert(id, {}))]
						Removed => [cells.picked.update(|table| table.remove(id))]
					},
			),
		},
		[Ui.text(contact.signal().map(|c| c.name), {})],
	)
```

In a list with `selection: One`, every `on_select` event carries `Replaced`, so single-selection handlers can ignore the payload.

Unlike `roc-native-windows/platform/Ui.roc:1926-1929`, where `list_view` receives the whole set of keys, a windowed macOS table follows `roc-native-windows/platform/FluentDataGrid.roc:747-753`: it sends one typed `SelectChange` to each changed row's handler and keeps `on_select_all` as a separate list event.

## Wire encoding (`platform/ListWords.roc`)

- `selection_mode_word : ListSelection(ctx) -> Str`: `One` -> `"one"`, `Many(_)` -> `"many"`.
- `parse_select_change : Str -> Try(SelectChange, [BadSelectChange(Str)])`: `"replaced"` -> `Ok(Replaced)`, `"added"` -> `Ok(Added)`, `"removed"` -> `Ok(Removed)`, anything else -> `Err(BadSelectChange(s))`.

## Host work

- `selection` attribute on `ui-list`: `"one"` or `"many"` (`fatal` on any other value). Sets `table.allowsMultipleSelection`. In `"one"` mode, two held rows with `selected == "true"` stays a `fatal` error; in `"many"` mode, any subset of held rows may be `"true"`.
- Selection diffing (`tableViewSelectionDidChange`): Guarded by `!quiet && !host.applying`. Compare AppKit's new `table.selectedRowIndexes` against the held rows whose `selected` attribute is `"true"`:
  - `newSet.isEmpty`: send `deselect` on `ui-list` (if `on_deselect` is `Handled`).
  - `newSet.count == 1` and click was a plain replace (not Command-click adding/removing while keeping others): send `replaced` at that row.
  - Otherwise, emit `removed` for each held row that left `selected` and `added` for each held row that joined `selected`, batched through `Host.send(_ events:as:)` (`host/app/Host.swift` / `TurnQueue`) so each event is one turn in order with a single `sync` layout pass after the last.
  - Immediately restore `table.selectedRowIndexes` under `quiet = true` to match current `selected` attributes until the engine's turns update them.
- Shift-click range & 10,000-row cap:
  - `RowModel` tracks `anchorRow: Int?` (the last plain-clicked or Command-clicked held row). If `anchorRow` scrolls out of the window, is deleted, or stops being selectable, `anchorRow` becomes `nil`, and a subsequent Shift-click acts as a plain click (`replaced`).
  - When a Shift-click spans rows outside the held window, compute the clamped range `[low...high]` toward `clicked`: if `clicked >= anchor`, `low = max(anchor, clicked - 9_999)` and `high = clicked`; if `clicked < anchor`, `low = clicked` and `high = min(anchor, clicked + 9_999)`. Cap is 10,000 rows (`maxRangeRows = 10_000`).
  - Request a window covering `[low...high]` via `window` event (superseding any earlier pending range request if the user Shift-clicks again before the window arrives), and once `finish(_:)` holds those rows, dispatch `added` for held rows in `[low...high]` not already `selected` (skipping non-selectable section headers). Rows materialized only as `LazyRow` nodes cost 1 small node each and zero views until scrolled into sight.
- Off-window selected rows: Rows scrolled out of the window leave AppKit's `selectedRowIndexes` while remaining in the app's `Table`; when scrolled back into the window, `finish(_:)` restores their highlight from `selected`.
- Select All: `selectAll(_:)` on `ListBox` (reached from Edit > Select All in `menus/01-standard-menus.md`) selects nothing in AppKit itself and dispatches `select-all` on `ui-list` even when the list is empty (`total == 0`). With `on_select_all: Ignored`, nothing changes.

With `Engine.keyed_table`, each `added`/`removed` turn evaluates only the one row whose state changed. Everything runs on `@MainActor`. No `host/interfaces.json` changes.

## Modelling

Quint. Extend `models/list_selection.qnt` to multi-row selection.

- State added: `mode` (`One` | `Many`), `anchor` (`None` | index), `pendingRange` (`None` | `{ low, high, clicked }`).
- Actions added: `userCommandClick`, `userShiftClick`, `rangeAsksWindow`, `engineWindow`, `sendRange`, `userSelectAll`, `windowDropsRows`.
- Invariants added:
  - `invEventsAreTheDifference`: dispatched `added`/`removed`/`replaced` events equal the symmetric difference between AppKit's `highlight` and held `wants`, with at most one event per row.
  - `invAddedAtHeldRow`: `added` fires only for rows currently held in `rows`.
  - `invRangeBounded`: `pendingRange` width never exceeds `10_000` (`high - low + 1 <= 10_000`) and always includes `clicked`.
  - `invAnchorHeld`: `anchor` is `None` or inside the held window.
  - `invSelectAllSelectsNothing`: `userSelectAll` changes `highlight` only via subsequent engine `selected` updates.
- Witness runs: `shiftPastWindowTest`, `commandClickRemovesTest`, `selectAllIgnoredTest`, `anchorScrolledAwayTest`, `reverseShiftClampedTest` (`clicked < anchor` over `> 10_000` rows).

Host replay test: `host/tests/ListSelectionModelTests.swift` adds multi-select traces, all five witnesses, and a seeded walk on `ListBox` (`@MainActor`).

roc-star.

- `tests/star/collections/correctness.roc`: `select-change-words` verifies `selection_mode_word` and `parse_select_change` round-trip and error cases.
- `examples/contacts/tests/star/correctness.roc`: state-machine property on `Book.apply_change` comparing against a list-based reference across random sequences of `Replaced`, `Added`, and `Removed` (no duplicate keys; removing an absent key is a no-op).
- `examples/contacts/tests/star/perf.roc`: `apply 1 change` (`max_growth: Constant` / `Logarithmic`) and `select all shown` (`max_growth: Linear` in contacts).

## Tests

Extend `(select LOC)` in `cli/{Spec,SpecRun}.roc` and `scripts/src/{Spec,SpecRun}.roc` with optional `:command` and `:shift` modifiers, and add `(select-all)` for the single list. `(expect-selected LOC true|false)` works per row. Contacts' spec selects a range, removes one item with Command-click, and verifies the summary count. `tests/apps/builders` covers `selection: Many({})` with `Ignored` Select All and empty-list Select All. `bench/rows` adds a spec Shift-clicking row 1 to row 3,000 at 200,000 rows (bounding created nodes to the range plus one window), and a second spec Shift-clicking 50,000 rows and expecting `10_000` selected.

## Documentation

- `docs/ui.adoc`, "Lists" and "Events" (reference): `SelectChange`, `ManySelection`, `ListSelection`, `on_select_all`, `select-all`, the 10,000-row Shift-range cap, anchor scope, and off-window key retention. Add `SelectChange`, `ManySelection`, `ListSelection` to `docs/search-config.tsv`.
- `docs/lists.adoc`, "Show rows in a table" (how-to): add "Select several rows" covering `Engine.keyed_table` and `SelectChange`.
- `docs/architecture-views.adoc`, "Lists" and "The vocabulary on the wire" (explanation & reference): multi-row diffing, `Host.send` turn batching, cross-window Shift-click fetch, `selection` attribute, and `select` / `select-all` wire formats.
- `docs/specs.adoc` (reference): `(select LOC :command|:shift)` and `(select-all)`.
- Release note: "Lists select several rows with `selection: Many(..)`; a row's `on_select` now receives a `SelectChange`."

## Examples

Home: Contacts (`examples/contacts`). Users can select multiple contacts, see "3 contacts selected" in the detail pane, delete them together, and press Command-A to select all matching contacts. `bench/rows` covers the cross-window 10,000-row Shift-range cap.

## Decisions

- Emit one `on_select` event per changed row rather than a single list event of text keys: Typed row handlers keep the app's key type out of wire strings and unify single- and multi-selection handlers; `Engine.keyed_table` keeps each turn's cost at one row, and capping Shift ranges at 10,000 rows bounds worst-case turns.
- Cap Shift-click ranges at 10,000 rows nearest the clicked row: A Shift-click from row 0 to row 200,000 must not materialize 200,000 nodes; 10,000 matches a large mounted `Ui.list` and keeps range selection predictable.

## Acceptance Criteria

- [ ] `platform/Ui.roc` defines `SelectChange`, `ManySelection(ctx)`, `ListSelection(ctx)`, and `ListProps(ctx).selection`; `platform/ListWords.roc` encodes `selection` and decodes `SelectChange` safely.
- [ ] `host/elements/{Rows,Lists}.swift` support `allowsMultipleSelection`, compute minimal `replaced`/`added`/`removed` diffs via `Host.send`, clamp Shift ranges to `<= 10_000` rows nearest the click, drop stale anchors cleanly, and route `selectAll(_:)` to `select-all` without self-selecting.
- [ ] `models/list_selection.qnt` passes `quint test` and `quint run --mbt` (all multi-select invariants and 5 witnesses), and `host/tests/ListSelectionModelTests.swift` passes plain, ASan, and TSan runs.
- [ ] `tests/star/collections/correctness.roc`, `examples/contacts/tests/star/{correctness,perf}.roc`, `cli/Spec*.roc` + `scripts/src/Spec*.roc`, Contacts specs, `tests/apps/builders` specs, and `bench/rows` 3,000/50,000-row Shift-select specs pass.
- [ ] `docs/ui.adoc`, `docs/lists.adoc`, `docs/architecture-views.adoc`, `docs/specs.adoc`, `docs/search-config.tsv`, release notes, `blueprint run docs`, and `blueprint run check` pass.

## References

- `roc-native-windows/platform/Ui.roc:1926-1952`, `roc-native-windows/platform/FluentDataGrid.roc:747-761` (Windows precedent).
- `platform/Engine.roc` (`keyed_table`), `host/app/Host.swift` (`Host.send`), `host/elements/Lists.swift`.
- `https://developer.apple.com/documentation/appkit/nstableview/allowsmultipleselection`, `https://developer.apple.com/documentation/appkit/nstableviewdelegate`.
