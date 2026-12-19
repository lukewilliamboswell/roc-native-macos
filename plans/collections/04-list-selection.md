---
title: Let the app own which list row is selected
area: collections
kind: feature
size: M
depends_on: ["Separate a list's row model from its table view", "Take roc-signals engine 0.10.0 and own the platform's services", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/ListWords.roc, host/elements/Rows.swift, host/elements/Lists.swift, host/window/Views.swift, host/driver/Spec.swift, host/driver/Dump.swift, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, examples/contacts, examples/contacts/logic, examples/contacts/tests/star, bench/rows, tests/apps/builders, docs/ui.adoc, docs/lists.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/search-config.tsv, models/list_selection.qnt, tests/star/collections, host/tests/ListSelectionModelTests.swift]
---

An app author can say which row of a list is selected, clear the selection, and hear a double-click or Return on a row. Today AppKit owns the highlight: the host sends `select` (`host/elements/Lists.swift`), but no attribute carries selection back, so an app cannot select a row at launch, update selection after deletion, or clear it. Emptying the selection sends nothing, and `NSTableView` keeps selection by raw row index across filter/sort reloads, which silently shifts the highlight onto a different item.

## Proposed API

```roc
## Whether a row is currently selected.
RowSelection : [Selected, Unselected]

RowProps(ctx) := {
	selected : Signal(ctx, RowSelection),
	on_select : Handler(ctx),
	on_activate : [Ignored, Handled(Handler(ctx))] ?? Ignored,
	spacing : U32 ?? 8,
	padding : Insets ?? Zero,
	align : VerticalAlign ?? Center,
}

ListProps(ctx) := {
	on_deselect : [Ignored, Handled(Handler(ctx))] ?? Ignored,
	# and existing ListProps fields
}
```

`ListProps` takes a `ctx` parameter here (or in `03-list-sort.md`). Both `selected` and `on_select` are required on `RowProps(ctx)`, matching `checkbox`'s `checked` and `on_change` (`platform/Ui.roc:526-528`): the row displays the app's state and writes back through its handler.

```roc
picked = Engine.keyed_maybe(cells.selected.signal(), Selected, Unselected)

row = |key, contact|
	Ui.row(
		{
			selected: picked.select(),
			on_select: Engine.handle_by(key, |id, _| [cells.selected.set(Picked(id))]),
			on_activate: Handled(Engine.handle_by(key, |id, _| [cells.opened.set(Opened(id))])),
		},
		[Ui.text(contact.signal().map(|c| c.name), {})],
	)
```

Because `Engine.keyed_maybe` is in the platform from `foundation/05-engine-0-10-0.md`, changing selection re-evaluates only the previously selected row and the newly selected row instead of every drawn row.

Unlike `roc-native-windows/platform/Ui.roc:1932-1936`, where `list_view` holds all row data and puts a text key on `selected`, a macOS list holds windowed row templates whose handlers already close over the typed key, so selection lives per row and no key crosses the wire as text.

## Wire encoding (`platform/ListWords.roc`)

- `selected_word : RowSelection -> Str`: `Selected` -> `"true"`, `Unselected` -> `"false"`.
- `parse_selected_word : Str -> Try(RowSelection, [BadSelectionWord(Str)])`.

## Host work

- `selected` attribute on `ui-row`: `"true"` or `"false"`; any other non-nil value calls `fatal`. At the end of each batch (`RowModel.finish`), the host collects all held rows whose `selected` attribute is `"true"`:
  - In single-selection mode (default until `05-list-multiple-selection.md`), two or more held rows with `selected == "true"` is a `fatal` error naming the list.
  - Otherwise, set `table.selectRowIndexes(...)` (or `deselectAll(nil)`) under `quiet = true` so `tableViewSelectionDidChange` does not re-emit `select` or `deselect`.
- User selection & echo guard: When AppKit changes selection (`!quiet && !host.applying`), the host dispatches `select` at the clicked/arrow-moved row (or queues `pendingSelection` if the row is a placeholder outside the window), then immediately restores `table.selectedRowIndexes` to what the held rows' `selected` attributes say (with `quiet = true`). The engine's turn runs synchronously in the same `TurnQueue` pass and applies the new `selected` attribute; if the handler declines to update state, the highlight remains at the engine's old row.
- Deselection: When the user clears selection (clicking below the last row or Command-clicking the selected row), the host dispatches `deselect` on `ui-list` and restores the engine's highlight until the turn answers. With `on_deselect: Ignored`, the highlight snaps back.
- Activation: Double-clicking a held row (`table.doubleAction`) or pressing Return while a single held row is selected dispatches `activate` at that row (unless `07-edit-cell-text.md` is active and Return opens an in-place editable cell). Double-clicking empty space below the last row does nothing.
- Windowing & deletions: A selected row outside the window has no node in the host, so AppKit shows no selection until the window scrolls to hold it, at which point `finish` applies its `selected` attribute and highlights it. Arrow keys move relative to the selected row while held. If a row is removed by filter, sort, or delete, `finish` sets the highlight strictly from surviving held rows, so another row at the same index never inherits the highlight. If the table shrinks below `pendingSelection`, `pendingSelection` is dropped without dispatching `select`.

One selection costs one turn and updates only the two changed rows. Everything runs on `@MainActor`. No `host/interfaces.json` changes.

## Modelling

Quint. Add `models/list_selection.qnt` (`module list_selection_rules`).

- State: `rows` (held keys in order with `wants: Bool`), `highlight` (table indexes selected in AppKit), `pending` (`None` or index of clicked placeholder), `held` (`start`, `count`), `total`.
- Actions: `userSelect`, `userSelectPlaceholder`, `userDeselect`, `userActivate`, `engineSetSelected`, `engineInsertRow`, `engineRemoveRow`, `engineWindow`, `reload`, `finish`.
- Invariants:
  - `invHighlightIsEngine`: after `finish`, `highlight` equals the indexes of held rows with `wants == true`.
  - `invNoEcho`: programmatic highlight updates during `finish` or restore emit zero `select` or `deselect` events.
  - `invSelectAtHeldRow`: `select` is sent only for a row present in `rows`.
  - `invPendingInTable`: `pending` is `None` or `< total`, and is cleared on arrival or table shrink.
  - `invAtMostOne`: two held rows wanting `Selected` stops the machine (matching `fatal`).
- Witness runs: `selectThenFilterTest` (selected row filtered out; neighbor at same index stays unselected), `selectPlaceholderThenWindowTest`, `appRefusesSelectTest`, `deleteSelectedRowTest`.

Host replay test: `host/tests/ListSelectionModelTests.swift` replays generated traces and all four witnesses against `ListBox` via `ListBox.select(row:)`, `deselectAll`, and command batches, asserting `selectedRowIndexes` and dispatched events, plus a seeded walk on `@MainActor`.

roc-star.

- `tests/star/collections/correctness.roc`: `selected-words` checks `selected_word` / `parse_selected_word` round-trip and rejection of invalid words.
- `examples/contacts/tests/star/correctness.roc`: `Book.selection_after(book, selected)` returns either `Nobody` or a `ContactId` present in `book`, and keeps `selected` unchanged when that contact still exists.
- `examples/contacts/tests/star/perf.roc`: `selection after delete` with `max_growth: Constant` (or `Logarithmic` over `Dict` lookup), never linear in contact count.

## Tests

Existing `(select LOC)` stays (now triggering `select` and restoring until the engine answers). Add `(activate LOC)` (double-click on a row), `(deselect)` (empties selection of the one list), and `(expect-selected LOC true|false)` across `cli/{Spec,SpecRun}.roc` and byte-identical `scripts/src/{Spec,SpecRun}.roc`. Dumps read `:selected` from the rows' `selected` attributes (`ui-row ... :selected #t`). Contacts' specs select the first contact at launch and search the selected contact out of view. `tests/apps/builders` covers a refusing handler (`on_select` leaves state unchanged) and two rows simultaneously `Selected` (expecting the `fatal` failure). `bench/rows` keeps its one-turn selection bound and updates its command bound from 1 to 3 (`selected` cleared on old row, `selected` set on new row, summary text updated; `bench/rows/README.adoc`).

## Documentation

- `docs/ui.adoc`, "Lists" and "Events" (reference): `RowSelection`, `selected`, `on_select`, `on_activate`, `on_deselect`, and rules (required props, two-selected fatal error, arrow-key scope in windowed lists). Add `RowSelection` to `docs/search-config.tsv`.
- `docs/lists.adoc`, "Show rows in a table" (how-to): add "Own the selection" covering `Engine.keyed_maybe`, `selected`, and `Book.selection_after`.
- `docs/architecture-views.adoc`, "Lists" and "The vocabulary on the wire" (explanation & reference): highlight ownership, echo prevention, Mermaid sequence diagram of click -> `select` -> `selected` -> highlight, and `selected` attribute.
- `docs/specs.adoc` (reference): `(activate ...)`, `(deselect)`, `(expect-selected ...)`.
- Release note: "A list row takes `selected`, and it is required: the app owns the selection. Lists gain `on_deselect` and rows gain `on_activate`."

## Examples

Home: Contacts (`examples/contacts`). Opens with the first contact selected, keeps selection across a matching search, shows "No contact selected" when searched away, moves selection cleanly on deletion via `Book.selection_after`, and opens editing on double-click or Return. `tests/apps/builders` hosts the refusing-selection and two-selected-rows fixtures.

## Decisions

- Do not add an unselectable `Ui.list` mode: A non-selectable scrolling column of elements is already `Ui.scroll` of stacks, so every `Ui.row` keeps required `selected` and `on_select` props without a parallel unselectable row type.

## Acceptance Criteria

- [ ] `platform/Ui.roc` defines `RowSelection`, requires `selected` and `on_select` on `RowProps(ctx)`, adds `on_activate` and `ListProps(ctx).on_deselect`; `platform/ListWords.roc` encodes/decodes `selected`.
- [ ] `host/elements/{Rows,Lists}.swift` sync table selection to `selected` attributes under `quiet = true`, restore selection after `select`/`deselect` without echo, dispatch `activate` on double-click/Return, clear `pendingSelection` on shrink, and call `fatal` if two rows hold `Selected`.
- [ ] `models/list_selection.qnt` passes `quint test` and `quint run --mbt` (all 5 invariants and 4 witnesses), and `host/tests/ListSelectionModelTests.swift` passes plain, ASan, and TSan runs.
- [ ] `tests/star/collections/correctness.roc` (`selected-words`), `examples/contacts/tests/star/{correctness,perf}.roc` (`selection after delete`), `cli/Spec*.roc` + `scripts/src/Spec*.roc`, Contacts specs, `tests/apps/builders` specs, and `bench/rows` specs pass.
- [ ] `docs/ui.adoc`, `docs/lists.adoc`, `docs/architecture-views.adoc`, `docs/specs.adoc`, `docs/search-config.tsv`, `bench/rows/README.adoc`, release notes, `blueprint run docs`, and `blueprint run check` pass.

## References

- `roc-native-windows/platform/Ui.roc:1932-1952`, `roc-native-windows/docs/ui.adoc` "Report lists" (Windows precedent).
- `platform/Ui.roc:526-528` (checkbox contract), `platform/Engine.roc` (`keyed_maybe`), `host/elements/Lists.swift`.
- `https://developer.apple.com/documentation/appkit/nstableviewdelegate`, `https://developer.apple.com/documentation/appkit/nstableview/doubleaction`.
