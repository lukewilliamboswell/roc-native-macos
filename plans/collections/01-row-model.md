---
title: Separate a list's row model from its table view
area: collections
kind: refactor
size: M
depends_on: ["Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/Lists.swift, host/Host.swift, host/Views.swift, host/Spec.swift, host/Script.swift, host/Dump.swift, docs/architecture-views.adoc, docs/conventions.adoc, platform/Ui.roc, platform/ListWords.roc, models/row_window.qnt, tests/star/collections, platform/test.roc, host/tests/RowWindowModelTests.swift]
---

An outline view and a grid of items need the same row bookkeeping the list has: rows that are only hole values until shown, a window of the engine's rows inside a longer table, and one request for a new window per pass of the run loop. Today all of it lives in `ListBox`, mixed with the `NSTableView` data source (`host/Lists.swift:25-325`), and the rest of the host names `ListBox` directly: when it decides whether a row can wait to be built (`host/Host.swift:250`, `host/Host.swift:288`), on every move, clear, insert and removal (`host/Host.swift:319`, `host/Host.swift:327`, `host/Host.swift:472`, `host/Host.swift:478`), for the `window-start` and `view-rows` attributes (`host/Views.swift:352-363`), and in the spec runner and the dump (`host/Spec.swift:225`, `host/Spec.swift:443`, `host/Spec.swift:472-480`, `host/Script.swift:64`, `host/Dump.swift:59`). A second collection view would copy about 200 lines and add a second class to each of those sites. This issue splits the two so that the collection work that follows changes one of them at a time.

## Host work

Move what does not mention AppKit's table into a `RowModel` class:

- the rows held and their order (`rows`, `node(at:)`, `index(of:)`);
- the window: `windowed`, `start`, `total`, the window last asked for, and the rule that asks for a new one when the visible rows come within half the overscan of its edge (`host/Lists.swift:131-145`);
- the batch counting that turns more than 64 changes into one reload (`host/Lists.swift:155-165`);
- the selection that waits for a placeholder row to be drawn (`host/Lists.swift:66-68`).

`RowModel` reports each batch as one change: reload everything, apply these inserts, removals and moves, or redraw these stale rows. It asks its view two questions: which positions are visible, and which positions it holds views for.

Give the view side a protocol, `RowPresenter`, with those two questions and one method that applies a change. `ListBox` keeps the `NSTableView`, the cell cache and the delegate methods, and conforms to it.

Give the node side a protocol, `RowContainer`, that `ListBox` adopts and that exposes its `RowModel`. Every site listed above asks for a `RowContainer` and stops naming `ListBox`. `Host.realize` and `Host.materialize` (`host/Lists.swift:330-337`, `host/Host.swift:486-504`) already work on any row and stay where they are.

Everything here runs on the main thread, as it does now. No element, attribute or event changes on the wire, and the catalog in `host/interfaces.json` does not change.

The behaviour must not change at all. The risk is in the batch path of a windowed list (`host/Lists.swift:202-251`), where the order of taking the rows from the node tree, reloading and reporting decides whether a row flashes as a placeholder.

## Modelling

Quint. This issue adds `models/row_window.qnt`, the model of `RowModel`, and writes it before the code moves, so the refactor has something to be checked against.

- State: `total`, the rows the engine's view counts; `held`, the start and count of the window the host holds; `asked`, the window last asked for, or none; `visible`, the first and last positions in sight; `batch`, open or closed, with its count of changes.
- Actions, named as the host's: `begin`, `inserted`, `removed`, `moved`, `cleared`, `finish` and `report`. For the other side: `scroll`, `resize`, `engineWindow` (the engine's answer to a `window` event) and `engineCount` (a write of `view-rows`).
- Invariants: `invWindowInBounds`, the window asked for lies inside the table; `invVisibleInTable`, every position in sight is below `total`, so a view is a held row or a placeholder and never an index past the end; `invOneRowOneNode`, no node is at two positions; `invOneRequestPerPass`, at most one `window` event per pass of the run loop; `invReloadOrPatch`, a batch of more than 64 changes reloads and a smaller one patches, never both.
- Witness runs: `scrollPastWindowTest`; `filterShrinksUnderScrollTest`, where `total` drops below the first visible position; `staleWindowAnswerTest`, where the user scrolls again before the engine answers; `bulkReloadTest`.

Its host test is `host/tests/RowWindowModelTests.swift`. `RowModel` has no AppKit in it, so the test constructs the real class with a fake `RowPresenter`, replays the traces the model generates, restates the four witness runs as cases of the same names, and runs a seeded walk at 200,000 rows. Replay only: every transition is on the main thread.

roc-star. The refactor changes no Roc, but it is the first of the collection issues, so it starts the family the later ones add to. The one pure function a list has today, `window_of`, moves with `first_window` (`platform/Ui.roc:1063-1076`) into a pure module, `platform/ListWords.roc`, which holds the words a list's attributes and events cross the wire as. It joins the modules `platform/test.roc` lists, so a suite can import it. `tests/star/collections/correctness.roc` gets its first target, `window-words`: `window_of` accepts exactly two decimal `U64`s separated by one space, returns them unchanged, and refuses everything else. There is no performance suite yet, because nothing in this Roc grows with the rows. The cost that grows with rows is the host's and the engine's, and `bench/rows`' specs hold it at 2,000 and at 200,000 rows.

## Tests

No spec changes, and no dump may change. `examples/contacts/tests/specs/search-select.scm` and the two specs in `bench/rows/tests/specs/` already hold the list's behaviour and its work bounds: a mount creates at most 150 rows, and a selection is one turn and one command. `bench/rows/run.sh --smoke` must pass with the same window as before.

## Documentation

- `docs/architecture-views.adoc`, "Lists" (explanation): the section names the two parts, says which one a new collection view implements, and gains a Mermaid sequence diagram of one window request, from a scroll through the `window` event and the engine's answer to the rows redrawn.
- `docs/conventions.adoc`, "The check gate" (reference): `row_window` joins the models and `collections` the roc-star families.

There is nothing for an app author to be told and no line in the release notes.

## Examples

None. A refactor has nothing to show an author. Contacts (`examples/contacts`), its 10,000-card import and `bench/rows` are how it is checked, and none of them changes.

## Open questions

Whether `RowModel` goes in a new `host/Rows.swift` or stays in `host/Lists.swift` depends on how the host's files are reorganised. I recommend a new file: the outline and the grid will each have a file of their own that imports nothing from the table.

## References

- `host/Lists.swift`, `host/Model.swift:186-210` (templates and lazy rows), `docs/architecture.adoc` "Lists".
- `bench/rows/README.adoc` for the costs this refactor must keep.
