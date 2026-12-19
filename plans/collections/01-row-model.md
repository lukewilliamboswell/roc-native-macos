---
title: Separate a list's row model from its table view
area: collections
kind: refactor
size: M
depends_on: ["Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/elements/Rows.swift, host/elements/Lists.swift, host/app/Host.swift, host/app/Model.swift, host/window/Views.swift, host/driver/Spec.swift, host/driver/Script.swift, host/driver/Dump.swift, docs/architecture-views.adoc, docs/conventions.adoc, platform/Ui.roc, platform/ListWords.roc, models/row_window.qnt, tests/star/collections/correctness.roc, platform/test.roc, host/tests/RowWindowModelTests.swift]
---

An outline view and a grid of items need the same row bookkeeping the list has: rows that are only hole values until shown, a window of the engine's rows inside a longer table, and one request for a new window per pass of the run loop. Today all of it lives in `ListBox` (`host/elements/Lists.swift`), mixed with the `NSTableView` data source, and the rest of the host names `ListBox` directly: when deciding whether a row can wait to be built (`Host.apply` `INST` and view creation in `host/app/Host.swift`), on every `MOVE`, `CLEAR`, `insert(_:parent:before:)`, and `remove(_:)`, for `window-start` and `view-rows` in `host/window/Views.swift` (`applyAttr`), and in the spec runner and dump (`select`, `locate` `"list-row"`/`"list-row#"`, and `lists(in:)` in `host/driver/Spec.swift`, `firstList()` in `host/driver/Script.swift`, and `form(_:)` in `host/driver/Dump.swift`). Splitting the two lets later collection views (`OutlineBox`, `TilesBox`) reuse `RowModel` without duplicating those 200 lines.

## Host work

Move everything that does not mention `NSTableView` into `RowModel` in `host/elements/Rows.swift` (isolated to `@MainActor`):

- the rows held and their order (`rows: [Node]`, `node(at:)`, `index(of:)`);
- the window state: `windowed`, `start`, `total`, `asked: (start: Int, count: Int)?`, and the overscan rule (`overscan = 20`) that dispatches at most one `window` event per run-loop pass when the visible range enters within `over / 2` of a held window edge (`report()` / `queueReport()`);
- the batch counter (`bulkLimit = 64`) that turns more than 64 changes or any windowed batch into a single reload (`begin()`, `inserted(_:in:)`, `removed(_:)`, `moved(_:in:)`, `cleared()`, `finish(_:)`);
- deferred placeholder selection (`pendingSelection: Int?`), which fires `select` only once the window delivers the node at that row and only if that row is still selected.

`RowModel` emits one `RowBatchChange` per `finish(_:)`:

```swift
enum RowBatchChange {
    case reloadAll
    case patch([RowPatchOp]) // insert, remove, move (<= 64 ops, non-windowed)
    case refreshRows(IndexSet) // windowed stale rows currently in or near sight
    case none
}
```

It asks its view side through `RowPresenter`:

- `visibleRowRange() -> Range<Int>` (positions currently in sight; empty `0..<0` when `total == 0` or not laid out);
- `preparedRowRange() -> Range<Int>` (visible plus AppKit-prepared neighbors for stale-cell checks);
- `isDisplayedRowStale(at index: Int, expected: Node?) -> Bool`;
- `applyRowChange(_ change: RowBatchChange)`.

`ListBox` (`host/elements/Lists.swift`) keeps the `NSTableView`, cell cache (`cells`), and delegate/data-source methods, and conforms to `RowPresenter`.

Give the node side a protocol `RowContainer` (`var rowModel: RowModel { get }`, plus `select(row:)`, `select(_:)`, `scroll(toRow:)`, and `rowCount: Int`). `ListBox` conforms to `RowContainer`, and `Host`, `Views.swift`, `Spec.swift`, `Script.swift`, and `Dump.swift` query `RowContainer` instead of `ListBox`. `Host.realize(_:)` and `Host.materialize(_:)` (`host/app/Host.swift`) already operate on any `Node` and stay in place. (When `host-refactor/13` introduces `ElementKind`, `ListKind` wraps `ListBox` as its presenter without changing `RowModel`.)

### Boundary and edge-case rules

- Empty row set (`total == 0` or `rows.isEmpty`): `node(at:)` returns `nil` for any index, `report()` returns immediately without sending `window`, and `pendingSelection` is cleared.
- Out-of-bounds or negative inputs: `windowStart(_:owner:)` and `viewRows(_:)` reject negative or non-`UInt32` values with `fatal`. `node(at:)` returns `nil` for `i < 0` or `i >= total`.
- Stale window / shrunk table: if `total` shrinks below `start + rows.count` or below `pendingSelection`, `finish(_:)` clears `pendingSelection` and reloads without reading past `total - 1`. If `asked` equals the newly computed `(start, count)` while `total` is unchanged, `report()` suppresses duplicate `window` dispatches.
- Batch ordering & cost: `finish(_:)` keeps `quiet = true` throughout AppKit updates so programmatic reloads never re-enter `tableViewSelectionDidChange`. Non-windowed batches above `bulkLimit` (64) switch to `reloadAll` in `O(N)` (`rows` rebuild), keeping small-batch patches within `64 * O(N)` and zero `O(N^2)` scans; stale-cell scans in `refreshRows` touch only `preparedRowRange()` (`O(screenful)`).

Everything runs on `@MainActor`, with `queueReport()` coalescing via `Task { @MainActor in ... }` (or `DispatchQueue.main.async` until `host-refactor/10` lands, cancelling/no-opping if retired or `owner == nil`). No element, attribute, or event changes on the wire, and `host/interfaces.json` does not change.

## Roc work

Extract the pure list wire helpers from `platform/Ui.roc` (`first_window`, `window_of`) into a pure module `platform/ListWords.roc` and add `ListWords` to `platform/test.roc` so `tests/star/collections` imports it directly. `Ui.roc` calls `ListWords` instead of duplicating the encoder/decoder.

```roc
ListWords :: [].{
	## Default initial window for `Ui.table_list` before the host reports viewport size.
	first_window : Engine.Window
	first_window = { start: 0, count: 100 }

	## Encode a window request/value as `"start count"`.
	window_word : Engine.Window -> Str
	window_word = |{ start, count }| "${start.to_str()} ${count.to_str()}"

	## Decode `"start count"` from the host's `window` event; refuses missing,
	## extra, negative, zero-count, or non-decimal tokens.
	window_of : Str -> Try(Engine.Window, [BadWindow])
}
```

Rejecting `count == 0` in `window_of` ensures a malformed zero-row window event never reaches `Engine.table_view_counted`.

## Modelling

Quint. Add `models/row_window.qnt` (`module row_window_rules`) and write it before splitting `ListBox`.

- State: `total` (rows counted by engine), `held` (`start`, `count` in host), `asked` (`None` or `{ start, count }`), `visible` (`first`, `last` in sight), `batch` (closed or open with change count), and `pending` (optional placeholder index).
- Actions: `begin`, `inserted`, `removed`, `moved`, `cleared`, `finish`, `report`, `scroll`, `resize`, `engineWindow`, `engineCount`, `selectPlaceholder`. `step` dispatches each directly in `any { ... }` (`nondet` names matching parameters, no `lastAction`).
- Invariants:
  - `invWindowInBounds`: `asked` and `held` satisfy `start >= 0`, `count >= 0`, and `start + count <= max(total, held.start + held.count)` after `finish` (`asked.count > 0` whenever `asked` is present).
  - `invVisibleInTable`: when `total == 0`, `visible` is empty; otherwise `0 <= visible.first <= visible.last < total`.
  - `invOneRowOneNode`: no node ID appears at two positions in `rows`.
  - `invOneRequestPerPass`: at most one `window` event is dispatched per `report` pass, and identical consecutive `asked` requests are suppressed.
  - `invReloadOrPatch`: a batch with `changes > 64` or `windowed` emits `reloadAll` and never incremental `patch` ops.
  - `invPendingInTable`: `pending` is `None` or `< total`, and clears on node arrival or table shrink.
- Witness runs: `scrollPastWindowTest`, `filterShrinksUnderScrollTest` (`total` drops below `visible.first`), `staleWindowAnswerTest` (user scrolls again before engine answers), `bulkReloadTest`.

Host replay test: `host/tests/RowWindowModelTests.swift` (`@MainActor`). Because `RowModel` imports only Foundation/Core (no AppKit), the test constructs `RowModel` with a fake `RowPresenter`, replays Quint-generated traces and the four witness runs, and runs a seeded walk at `200_000` rows. Replay only: every transition runs synchronously on `@MainActor`.

roc-star. Add `tests/star/collections/correctness.roc` with target `window-words`: `ListWords.window_of(ListWords.window_word(w)) == Ok(w)` for any `count >= 1`, and rejects `""`, `"40"`, `"40 0"`, `"-1 10"`, `"40 12 0"`, `" 40 12"`, and non-digit bytes. No performance suite is added here because `window_of` is `O(1)` (`<= 42` bytes); row-scaling growth is covered by `bench/rows`.

## Tests

No spec or dump changes. `examples/contacts/tests/specs/search-select.scm` and `bench/rows/tests/specs/{rows-2000,rows-200000}.scm` hold existing bounds (mount creates at most 150 rows; selection takes one turn and one command), and `bench/rows/run.sh --smoke` passes with identical window counts. `platform/ListWords.roc` keeps `expect`s covering valid and malformed window words.

## Documentation

- `docs/architecture-views.adoc`, "Lists" (explanation): name `RowModel`, `RowPresenter`, and `RowContainer`, state which protocols a new collection view implements, and add a Mermaid sequence diagram of one window request from scroll through `window` event and engine answer to redraw.
- `docs/conventions.adoc`, "The check gate" (reference): add `row_window` to the Quint models table and `collections` to the `roc-star` families table.
- Release notes: none (internal refactor).

## Examples

None. Contacts (`examples/contacts`), its 10,000-card import fixture, and `bench/rows` verify zero behavior change.

## Decisions

- Place `RowModel`, `RowPresenter`, and `RowContainer` in `host/elements/Rows.swift`: Extract them into a dedicated file beside `host/elements/Lists.swift` rather than keeping them in `Lists.swift`, so `OutlineBox` (`10-outline.md`) and `TilesBox` (`15-tiles.md`) share `RowModel` without importing `NSTableView` table code.

## Acceptance Criteria

- [ ] `RowModel`, `RowPresenter`, and `RowContainer` live in `host/elements/Rows.swift` (`@MainActor`), `ListBox` (`host/elements/Lists.swift`) conforms to both protocols, and `Host`, `Views.swift`, `Spec.swift`, `Script.swift`, and `Dump.swift` reference `RowContainer` with zero direct `ListBox` coupling outside `Lists.swift`.
- [ ] Empty tables (`total == 0`), shrunk tables (`total < visible.first`), stale `asked` windows, and batches `> 64` behave cleanly without out-of-bounds reads, duplicate `window` events, or selection feedback loops.
- [ ] `platform/ListWords.roc` owns `first_window`, `window_word`, and `window_of` (rejecting `count == 0` and malformed inputs), is listed in `platform/test.roc`, and passes its `expect`s and `tests/star/collections/correctness.roc` (`window-words`).
- [ ] `models/row_window.qnt` passes `quint test` and `quint run --mbt` (all 6 invariants and 4 witnesses), and `host/tests/RowWindowModelTests.swift` passes plain, ASan, and TSan runs including the 200,000-row seeded walk.
- [ ] `bench/rows/run.sh --smoke`, `examples/contacts` specs, `docs/architecture-views.adoc`, `docs/conventions.adoc`, `blueprint run docs`, and `blueprint run check` pass with zero dump diffs.

## References

- `host/elements/Lists.swift`, `host/app/Model.swift` (`Template`, `LazyRow`), `platform/Ui.roc:1063-1079` (`first_window`, `window_of`).
- `docs/architecture-views.adoc`, "Lists", and `bench/rows/README.adoc`.
