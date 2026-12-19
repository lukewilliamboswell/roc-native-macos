---
title: Give each element kind one file for its view, attributes and events
area: host-refactor
kind: refactor
size: L
depends_on: ["Split Host into the app's engine side and a WindowHost per window", "Separate a list's row model from its table view"]
needs_roc_signals_release: no
touches: [host/elements/ (one new file a kind), host/window/Views.swift, host/window/Frames.swift, host/window/Hover.swift, host/app/Host.swift, host/effects/Files.swift, host/tests/ElementKindTests.swift (new), docs/architecture.adoc, docs/architecture-views.adoc, docs/contributing.adoc, docs/conventions.adoc]
---

A contributor adds a control by writing one file and one line in a list, and cannot break another control by doing so. Today a control's code is spread through `host/Views.swift`. `makeView` picks the view in a switch on the element's name with 21 cases (`host/Views.swift:191-302`). `applyAttr` then finds the control again by its view's AppKit class, in one switch of 47 cases on `(view, attribute)` (`host/Views.swift:326-501`). `refresh` switches on the class a third time (`host/Views.swift:961-985`), and `Host` itself is the target of every control's action (`host/Views.swift:1045-1079`). The 26 `ui-*` names appear as string literals 59 times in 7 files.

The class switch is ordered by hand. `NSPopUpButton` is an `NSButton` and `NSSlider` is an `NSControl`, so their cases sit before the general ones, and a text area is told from any other scroll view by a `where n.name == "ui-text-area"`. A combo box, a search field and a secure field are all `NSTextField` subclasses: each would match the cases written for `ui-text-field` and `ui-text` unless its own cases were put above them.

## Host work

An element kind is one object that knows everything about one `ui-NAME`:

```swift
protocol ElementKind: AnyObject {
    /// The names this kind answers, for example ["ui-hstack", "ui-vstack"].
    static var names: [String] { get }
    /// The element's view, made once; nil for an element with none.
    func make(_ n: Node) -> NSView?
    /// Apply one attribute; false when the kind has no such attribute.
    func set(_ n: Node, _ name: String, _ value: String?) -> Bool
    /// The element's children or text changed.
    func refresh(_ n: Node)
    /// Attributes that repaint without a layout pass.
    var paintOnly: Set<String> { get }
}
```

There is one instance of each kind for a `Host`, made at start and held in a dictionary by name. `makeView` looks the name up once and stores the kind on the node; every later attribute and refresh goes to `n.kind` with no test of the view's class. A name with no kind is the fatal error it is today. A kind may have no view. `ui-hover` is the one such element today, and it is skipped by name in `makeView` and again in `shownNode` (`host/Views.swift:193`, `host/Hover.swift:93-96`); as a kind whose `make` answers nil it needs neither test, and the menu and toolbar issues, which add about twelve more viewless elements, get one place to list them.

Each kind is an `NSObject` and is the target of its own controls' actions, so `pressed`, `toggled`, `slid`, `chose` and `segmentChanged` move out of `Host` into their kinds, and each still finds its node through `byView`.

The attributes every element takes (`width`, `height`, `squeeze`, the first three cases of the switch) are applied by the host before the kind is asked. Attributes shared by a family (`size` and `enabled` for any `NSControl`) are one function the family's kinds call. An attribute no case matches is skipped without a word today (`default: break`, `host/Views.swift:494-495`). A kind that answers false is skipped the same way in this issue, so that no behaviour changes; the open question below is whether it should stop the app.

The files, one for each kind under `host/elements/`: the stacks and form, the scroll area, the list (`ListKind` over today's `ListBox`), box and surface, overlay, text, text field, text area, button, checkbox, dropdown, segmented control, slider, progress, symbol, picture, file button and drop zone, and the drawing surface (`applyDrawingAttr`, `host/Drawing.swift:1473`, becomes its kind's `set`). What is left of `host/Views.swift` is split by concern into `host/window/Look.swift` (the look grammar) and `host/window/Layout.swift` (`sync`, `layoutPass`, `arrange`), neither of which names a control.

The issue merges kind by kind. The registry is asked first and the old switch handles what has not moved, so each pull request converts a few kinds and leaves the gate green; the last one deletes the switch.

Dispatch cost changes shape: one dictionary lookup when an element is made, then a protocol call and a switch of a handful of cases for each attribute, where today each attribute walks up to 47 pattern matches with a dynamic cast in each. The bench harnesses decide whether that is a gain; the bound is that neither gets slower.

Protocol values held in a dictionary are already in the host (`PortHost.services`, `host/Ports.swift:70`), so no new runtime symbol is expected, and the audit says so or names it. Everything runs on the main thread.

## Modelling

Quint: an element kind applies each command as it arrives on the main thread and holds no state that can interleave, so this issue adds no model. The one kind with a state machine is the list, whose row window is `models/row_window.qnt` in "Separate a list's row model from its table view", replay only: every transition is on the main thread. That issue splits `ListBox` into a `RowModel` and a `RowPresenter`, and makes the rest of the host ask for a `RowContainer`. `ListKind` is the kind whose view is the presenter; it holds the `RowModel` and adds no transition to it, and an outline or a grid is another kind over the same model.

roc-star: no Roc changes, so no suite.

## Tests

No spec or dump changes; the specs are the proof that each converted kind behaves as before. `bench/rows/run.sh --smoke` and the specs of `bench/rows` and `bench/grid` must hold their bounds, and the pull request that deletes the switch reports `ROC_BENCH=1` timings for a mount and an update of each harness before and after.

One unit case for each kind in `host/tests/`, once a `Host` can be made without a program: make the kind's view, set each of its attributes to each value the look grammar allows, and check the view's property. A second case asserts that every name `platform/Ui.roc` emits has a kind, by reading the names from a list the build extracts from `Ui.roc`'s `Engine.element("ui-…")` calls.

## Documentation

- `docs/architecture.adoc`, "Host structure" (explanation): rule 8 loses its mark for views, attributes and events, and "The directories" lists `host/elements/`.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (explanation): an element's name selects a kind, and the kind owns its attributes and events, in place of the description of the three switches.
- `docs/contributing.adoc`, new section "Add a control" (how-to), the steps in order: the builder in `platform/Ui.roc`, the kind's file, its line in the list, its section in `docs/ui.adoc`, a spec in the app that is the control's home or in a fixture under `tests/apps/`.
- `docs/conventions.adoc`, "Where things go" (reference): one file a kind under `host/elements/`.
- No line in the release notes.

## Examples

No home among the nine apps and no fixture: no app's code changes, and every app's specs are the check that each kind behaves as before.

## Open questions

- Whether an attribute its element does not take should be a fatal error. `AGENTS.md` says an unknown command or effect is never skipped, and attributes are the exception today. I recommend a follow-up issue that makes it fatal, after a run of every spec with a log of the skipped pairs shows which ones `platform/Ui.roc` sends on purpose.

- One instance for each kind, or one for each element. I recommend one for each kind. It allocates nothing for each element, which matters for a list that makes 150 rows at a mount, and per-element state already has a home in the node and the view.
- Whether the list of kinds is written by hand or generated from the directory. I recommend by hand, in one file: Swift has no registration at load time without a constructor attribute, and a generated file would be a fourth thing the gate regenerates for a list of about 45 lines.

## References

- `roc-native-windows/host/src/view/` (`sync.rs`, `focus.rs`, `spec.rs`) keeps the tree's sync apart from any control. That host draws most controls in Roc, so it has no per-control files to copy; `roc-native-windows/host/src/controls/progress.rs` is its one native control module.
- "Separate a list's row model from its table view" (collections) changes `host/Lists.swift` and should land first, so the list moves once.
- The control drafts that this unblocks: every new AppKit control lands as one kind file.
