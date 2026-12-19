---
title: Let the app own which list row is selected
area: collections
kind: feature
size: M
depends_on: ["Separate a list's row model from its table view", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Lists.swift, host/Views.swift, host/Spec.swift, host/Dump.swift, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, examples/contacts, bench/rows, docs/ui.adoc, docs/lists.adoc, docs/architecture-views.adoc, docs/specs.adoc, platform/ListWords.roc, models/list_selection.qnt, tests/star/collections, examples/contacts/logic, examples/contacts/tests/star, tests/apps/builders, host/tests/ListSelectionModelTests.swift]
---

An app author can say which row of a list is selected, clear the selection, and hear a double-click or Return on a row. Today the highlight is AppKit's alone. The host sends a row's `select` event when the user selects it (`host/Lists.swift:283-294`), but no attribute carries a selection back, so an app cannot select a row at launch, cannot move the selection after it deletes a row, and cannot clear it. When the user empties the selection the host sends nothing (`host/Lists.swift:286`), so the app goes on showing the detail of a row that is no longer highlighted. The table keeps its selection by row index, and the host silences selection changes while it reloads (`host/Lists.swift:208-231`), so nothing ties the highlighted index to the row the app believes is selected once a filter changes the rows.

## Proposed API

```roc
RowProps(ctx) := {
	selected : Signal(ctx, [Selected, Unselected]),
	on_select : Handler(ctx),
	on_activate : [Ignored, Handled(Handler(ctx))] ?? Ignored,
	# and spacing, padding and align, as today
}

ListProps(ctx) := {
	on_deselect : [Ignored, Handled(Handler(ctx))] ?? Ignored,
	# and the fields it has
}
```

`ListProps` gains its `ctx` parameter in whichever lands first of this issue and "Sort a list from its column headers". `selected` and `on_select` are both required, as a checkbox's `checked` and `on_change` are (`platform/Ui.roc:526-528`): the row shows the app's state, and the handler writes it.

```roc
row = |key, contact|
	Ui.row(
		{
			selected: chosen.map2(key, |picked, id| if (picked == Picked(id)) Selected else Unselected),
			on_select: Engine.handle_by(key, |id, _| [cells.selected.set(Picked(id))]),
			on_activate: Handled(Engine.handle_by(key, |id, _| [cells.opened.set(Opened(id))])),
		},
		[Ui.text(contact.signal().map(|c| c.name), {})],
	)
```

Here `chosen` is the selection cell's signal, lifted into the row. Written this way every drawn row is evaluated again when the selection changes, about 100 rows in a `table_list`. roc-signals 0.10 has `Engine.keyed_maybe`, which evaluates only the row the selection leaves and the row it reaches, in a `table_view` as well as an `each` (roc-signals `engine/Engine.roc` at 0.10.0, `keyed_maybe`). The engine this platform pins has `Engine.keyed` for `each` rows only (`platform/Engine.roc:527-536`). The feature works on either; the examples should move to `keyed_maybe` when the engine does.

Windows keeps the selection on the list, as `selected : Signal(ctx, Selection)` holding a text key (roc-native-windows `platform/Ui.roc:1932-1936`), because its list is given every row as data. Here the list holds a window of rows built by a template, and a row's handler already knows its own key with its own type, so the state sits on the row and no key crosses as text.

## Host work

- `selected` crosses as an attribute on `ui-row`, `true` or `false`. At the end of each batch the list sets the table's selection to the rows it holds whose attribute is `true`, without reporting the change as the user's.
- A click or an arrow key changes AppKit's selection. The host sends the row's `select` event, then puts the table's selection back to what the attributes say. The engine's answer arrives in the same turn and moves it. A row whose handler does not change the state stays unselected.
- An emptied selection (a click below the last row, or Command-click on the selected row) sends `deselect` on the list. With `Ignored` nothing changes and the highlight returns.
- `on_activate`: the table's `doubleAction`, and Return while a row is selected, send `activate` at that row.
- Two rows that say `Selected` at once are a fatal error naming the list, until "Select several rows of a list" allows it.
- A windowed list holds only the window's rows. A selected row outside the window has no node, so AppKit's selection does not include it; when the window reaches it, it arrives with its attribute and is highlighted. The arrow keys move from the selected row while the window holds it. A selection made on a placeholder still waits for the window, as it does now (`host/Lists.swift:290-293`).

The cost model holds: a selection is one turn, and the engine writes the attribute of the rows whose value changed. Everything runs on the main thread. No catalog change.

## Modelling

Quint. This issue adds `models/list_selection.qnt`. Selection is where a list's two owners meet: AppKit holds indexes, the engine holds a `selected` attribute per row, and the window means some rows are not drawn.

- State: `rows`, the held keys in order, each with `wants`, its `selected` attribute; `highlight`, the positions AppKit has selected; `pending`, a position the user selected on a placeholder, or none; `held`, the window; `total`.
- Actions: `userSelect`, `userSelectPlaceholder`, `userDeselect`, `userActivate`, `engineSetSelected`, `engineInsertRow`, `engineRemoveRow`, `engineWindow`, `reload`, and `finish`, where the host puts the highlight back to what the rows say.
- Invariants: `invHighlightIsEngine`, after `finish` the highlight is exactly the held rows that want it; `invNoEcho`, the host changing the highlight sends no `select` and no `deselect`; `invSelectAtHeldRow`, a `select` is sent only at a row the host holds; `invPendingInTable`, `pending` is below `total` and is dropped when its row arrives or the table shrinks under it; `invAtMostOne`, two rows that want the highlight stop the model, as they stop the host.
- Witness runs: `selectThenFilterTest`, where the selected row is filtered out and no other row inherits its index's highlight; `selectPlaceholderThenWindowTest`; `appRefusesSelectTest`; `deleteSelectedRowTest`.

Its host test is `host/tests/ListSelectionModelTests.swift`. It replays the model's traces against a `ListBox`, through `ListBox.select(row:)` and batches of commands, compares the table's `selectedRowIndexes` and the events sent, restates the four witness runs, and runs a seeded walk. Replay only: every transition is on the main thread.

roc-star. `tests/star/collections/correctness.roc` gains `selected-words`, the two words of the attribute. Contacts' logic gains the decision an app has to make here, `Book.selection_after(book, selected)`: `examples/contacts/tests/star/correctness.roc` checks that it names a contact the table holds or nobody, and that it is unchanged when the selected contact survives. `examples/contacts/tests/star/perf.roc` gains `selection after delete`, which must not grow with the number of contacts.

## Tests

`(select LOC)` stays. New: `(activate LOC)` double-clicks a row, `(deselect)` empties the selection of the one list, and `(expect-selected LOC true)` reads a row's highlight. The dump's `:selected` comes from the rows' attributes. Contacts' specs select the first contact at launch and search the selected contact away. `tests/apps/builders` holds a list whose handler refuses every selection and one with two rows that both say `Selected`, whose spec expects the failure. `bench/rows` keeps its bound that selecting a row is one turn. Its command bound rises from one to three: the text below the list and the `selected` attribute of two rows (`bench/rows/README.adoc`).

## Documentation

- `docs/ui.adoc`, "Lists" (reference): `selected`, `on_select`, `on_activate` and `on_deselect`. The contract goes here: `selected` is required, a row whose handler writes nothing stays unselected, two selected rows stop the app, and the arrow keys move from the selected row only while the window holds it. "Events" gains `activate` and `deselect`.
- `docs/lists.adoc`, "Show rows in a table" (how-to) gains the step "Own the selection": the selection cell, the row's `selected`, and what to do when the selected row is deleted.
- `docs/architecture-views.adoc`, "Lists" (explanation): who owns the highlight and why the host puts it back after each turn, with a Mermaid sequence diagram of one click, from AppKit through the `select` event and the engine's attribute write to the highlight. "The vocabulary on the wire" (reference) gains `selected`.
- `docs/specs.adoc` (reference): the steps.
- Release note: "A list row takes `selected`, and it is required: the app owns the selection. Lists gain `on_deselect` and rows `on_activate`."

## Examples

Home: Contacts (`examples/contacts`). The address book opens with its first contact selected, keeps the selection through a search that still shows the contact, shows "No contact selected" when the search hides it, and starts editing a card on a double-click or Return. A reader learns from the new code where the selection lives, how a row reads it, and how `Book.selection_after` chooses the next contact after a deletion. `README.md` gains nothing.

`tests/apps/builders` gets the refusing list and the two-selected failure.

## Open questions

Should a list without selection exist, with rows that are never highlighted? I recommend leaving it out: a list of rows the user cannot select is a `Ui.scroll` of stacks, which exists.

## References

- roc-native-windows `platform/Ui.roc:1932-1952`, `docs/ui.adoc` "Report lists".
- https://developer.apple.com/documentation/appkit/nstableviewdelegate
- https://developer.apple.com/documentation/appkit/nstableview/doubleaction
