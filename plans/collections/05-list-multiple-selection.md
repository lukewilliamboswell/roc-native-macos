---
title: Select several rows of a list
area: collections
kind: feature
size: M
depends_on: ["Let the app own which list row is selected", "Take roc-signals engine 0.10.0 and own the platform's services", "Give every app the standard App, File, Edit, View, Window and Help menus", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Lists.swift, host/Views.swift, host/Spec.swift, host/Dump.swift, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, examples/contacts, bench/rows, docs/ui.adoc, docs/lists.adoc, docs/architecture-views.adoc, docs/specs.adoc, platform/ListWords.roc, models/list_selection.qnt, tests/star/collections, examples/contacts/logic, examples/contacts/tests/star, host/tests/ListSelectionModelTests.swift]
---

A user can Command-click and Shift-click rows of a list to select several, and choose Select All. The app holds the set of selected keys and each row says whether it is in it. Today the host never turns on `allowsMultipleSelection`, and a row's `select` event carries no payload (`host/Lists.swift:283-294`).

## Proposed API

```roc
## How a row's selection changed: it replaced the whole selection, it
## joined the selection, or it left it.
SelectChange : [Replaced, Added, Removed]

RowProps(ctx) := {
	selected : Signal(ctx, [Selected, Unselected]),
	on_select : HandlerOf(ctx, SelectChange),
	# and the fields it has
}

## How many rows a list lets the user select.
ListSelection(ctx) : [
	One,
	Many({ on_select_all : [Ignored, Handled(Handler(ctx))] }),
]

ListProps(ctx) := {
	selection : ListSelection(ctx) ?? One,
	# and the fields it has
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

In a list of `One`, every event is `Replaced`, so a single-selection app ignores the payload.

Windows' `list_view` hands the app the whole set of selected keys on each change (roc-native-windows `platform/Ui.roc:1926-1929`), which it can do because the app gave it every row. Its `data_grid`, which holds a window as this list does, reports one key at a time with a separate `on_toggle_all` (roc-native-windows `platform/FluentDataGrid.roc:747-753`). This follows the data grid: the list reports each row that changed, to that row's own handler, and Select All is its own event.

## Host work

`selection` crosses as an attribute, `one` or `many`, which sets `allowsMultipleSelection`. `on_select`'s payload is the word `replaced`, `added` or `removed`.

When AppKit's selection changes, the host compares it with the rows that say `Selected`:

- exactly one row selected: `replaced` at that row;
- none: `deselect` on the list, as before;
- otherwise `added` at each row that joined and `removed` at each that left, sent together as one turn each with one layout pass after the last (`Host.send`, `host/Host.swift:165-173`).

Then the table's selection goes back to what the rows say, and the engine's answers move it.

The engine draws only the window's rows, and the host can name only those. Three rules follow.

- A Shift-click whose range reaches past the window first asks the engine for a window that covers the range, with the `window` event the list already sends (`host/Lists.swift:131-145`), and sends `added` once the rows are held. Rows that wait to be built are hole values, so a range of 5,000 rows costs 5,000 small nodes and no views. The range is cut at 10,000 rows, nearest the clicked row.
- Rows that leave the window drop out of AppKit's selection. The app's set still holds their keys, and they are highlighted again when they return. A Shift-click extends from the last row clicked only while the window still holds that row; otherwise it is a plain click and sends `replaced`.
- Select All selects nothing in the host. The list answers `selectAll(_:)` by sending `select-all`, and the app decides: usually it puts every key its query keeps into its set. With `Ignored` the menu item does nothing.

The cost is the rows that changed: one turn each. With `Engine.keyed_table` each turn evaluates one drawn row. On the engine pinned today a row's `selected` is a mapped signal, so each of those turns would evaluate every drawn row; that is why this waits for the engine upgrade. Select All reaches the table through the Edit menu, which the app does not have yet: its menu bar holds Reload and Quit (`host/App.swift:130-139`).

Everything runs on the main thread. No catalog change.

## Modelling

Quint. This issue extends `models/list_selection.qnt` to many rows.

- State added: `mode`, one or many; `anchor`, the row a Shift-click extends from, or none; `range`, a Shift-click's range that waits for its rows.
- Actions added: `userCommandClick`, `userShiftClick`, `rangeAsksWindow`, `engineWindow` answering it, `sendRange`, `userSelectAll`, and `windowDropsRows`, where held rows leave and take their highlight with them.
- Invariants added: `invEventsAreTheDifference`, the events of one change are exactly the rows whose highlight differs from what they want, each once, and no row gets both `added` and `removed`; `invAddedAtHeldRow`, `added` is sent only at a held row, so a range is sent after its window arrives; `invRangeBounded`, a range is at most 10,000 rows; `invAnchorHeld`, the anchor is a held row or none; `invSelectAllSelectsNothing`, Select All changes no highlight by itself.
- Witness runs: `shiftPastWindowTest`, `commandClickRemovesTest`, `selectAllIgnoredTest`, and `anchorScrolledAwayTest`, where a Shift-click after the anchor left the window is a plain click.

`host/tests/ListSelectionModelTests.swift` gains these actions and runs. Replay only: every transition is on the main thread.

roc-star. `tests/star/collections/correctness.roc` gains `select-change-words`: the decoder accepts exactly `replaced`, `added` and `removed`. `examples/contacts/tests/star/correctness.roc` gains a state-machine target over `Book.apply_change`: any sequence of `Replaced`, `Added` and `Removed` leaves the set a plain list-based reference leaves, a key is never held twice, and `Removed` of an absent key changes nothing. `examples/contacts/tests/star/perf.roc` gains `apply 1 change`, which must not grow with the size of the set, and `select all shown`, the keys a search keeps, linear in contacts.

## Tests

`(select LOC :command)` and `(select LOC :shift)` click a row with that modifier, and `(select-all)` chooses Select All in the one list. `(expect-selected LOC true)` reads each row. A spec in Contacts selects a range, removes one row from it and expects the count shown. A `bench/rows` spec Shift-clicks from row 1 to row 3,000 at 200,000 rows and bounds the rows created at the range plus one window, and a second spec asks for a range of 50,000 and expects 10,000 selected.

## Documentation

- `docs/ui.adoc`, "Lists" (reference): `ListSelection`, `SelectChange` and `on_select_all`. The limits go here: `on_select` carries a payload, a range is one turn per row and is cut at 10,000 rows, rows outside the window stay in the app's set though AppKit no longer highlights them, and Select All does nothing until the app handles it. "Events" gains `select-all`.
- `docs/lists.adoc`, "Show rows in a table" (how-to) gains the step "Select several rows": the set of keys in a table cell, `Engine.keyed_table`, and the three changes.
- `docs/architecture-views.adoc`, "Lists" (explanation): how a range that reaches past the window asks for its rows first.
- `docs/specs.adoc` (reference): the steps.
- Release note: "Lists select several rows with `selection: Many(..)`; a row's `on_select` now receives a `SelectChange`."

## Examples

Home: Contacts (`examples/contacts`). The user selects several contacts, sees "3 contacts selected" in place of the card, and deletes them together; Command-A selects every contact the search shows. A reader learns from the new code how a set of keys is held, how one row's change is applied to it, and why Select All is the app's decision. `README.md` gains nothing.

The range past the window is checked in `bench/rows`, which has the rows for it.

## Open questions

- One event per changed row, or one event on the list that carries every changed key as text? I recommend one per row. Keys keep their types and never cross as text, the single-selection handler is the same handler, and the cost follows the rows changed. The price is that a range of 300 rows is 300 turns, and a watcher of the selection cell sees each step.
- Is 10,000 the right cut for a range? It bounds a drag of the scroller followed by a Shift-click at about the cost of mounting a `Ui.list` of that size. I recommend it, with the number written in the manual.

## References

- roc-native-windows `platform/Ui.roc:1926-1952`, `platform/FluentDataGrid.roc:747-761`.
- roc-signals `engine/Engine.roc` at 0.10.0: `keyed_table`, `Selection.select`.
- https://developer.apple.com/documentation/appkit/nstableview/allowsmultipleselection
- https://developer.apple.com/documentation/appkit/nstableviewdelegate
