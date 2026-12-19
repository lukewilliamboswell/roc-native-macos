---
title: Give each element kind one file for its view, attributes and events
area: host-refactor
kind: refactor
size: L
depends_on: ["Split Host into the app's engine side and a WindowHost per window", "Separate a list's row model from its table view"]
needs_roc_signals_release: no
touches: [host/elements/ (one new file per kind), host/window/WindowHost.swift, host/window/Look.swift (new), host/window/Layout.swift (new), host/window/Views.swift (removed), host/window/Frames.swift, host/window/Hover.swift, host/app/Host.swift, host/effects/Files.swift, host/drawing/Drawing.swift, host/tests/ElementKindTests.swift (new), docs/architecture.adoc, docs/architecture-views.adoc, docs/extending.adoc, docs/conventions.adoc]
---

A contributor adds a control by writing one file under `host/elements/` and one registration entry, with zero risk of breaking another control's attribute or action dispatch. Today view creation, attribute switches, refresh, and control actions are spread across `host/window/Views.swift`: `makeView` switches across 21 element names (`host/window/Views.swift:191-302`), `applyAttr` switches across 47 `(view, attribute)` pairs (`host/window/Views.swift:326-501`), `refresh` switches on AppKit classes (`host/window/Views.swift:961-985`), and `Host` owns every control's `@objc` action selector (`host/window/Views.swift:1045-1079`). Subclassing (`NSPopUpButton : NSButton`, `NSSlider : NSControl`, `NSSearchField : NSTextField`) forces fragile ordering inside those switches.

## Host work

All element kinds run `@MainActor`. Define `ElementKind` and a static registry (`host/elements/ElementRegistry.swift`):

```swift
@MainActor
protocol ElementKind: AnyObject {
    /// Wire element names handled by this kind, e.g. ["ui-hstack", "ui-vstack"].
    static var names: [String] { get }
    /// Build the AppKit view once; nil for viewless wrappers such as `ui-hover` or `ui-tooltip`.
    func make(_ n: Node) -> NSView?
    /// Apply one attribute; return false if this kind does not handle `name`.
    func set(_ n: Node, _ name: String, _ value: String?) -> Bool
    /// Refresh children or text after a batch mutation.
    func refresh(_ n: Node)
    /// Clean up per-node observers, panels, or delegates on node removal/reload.
    func detach(_ n: Node)
    /// Whether applying `attr` only repaints and needs no window layout pass.
    func isPaintOnly(_ attr: String) -> Bool
}
```

Default protocol extensions provide `func isPaintOnly(_ attr: String) -> Bool { false }`, no-op `refresh`, and no-op `detach` so simple kinds stay minimal. Kinds that have paint-only attributes override `isPaintOnly(_:)` with a `switch` over string literals, avoiding any per-mutation `Set<String>` heap allocation on hot attribute-update paths.

- Per-`Host` kind instances: at `Host.init`, instantiate each registered kind with `weak var host: Host?` (never `unowned let host: Host` on `NSObject` AppKit targets or delegates, preventing `swift_abortRetainUnowned` SIGTRAPs if an AppKit autorelease pool retains a target/delegate past `Host` teardown on `reload()`), and index `[String: any ElementKind]` by `names`. `makeView` looks up `n.name` once, stores `n.kind`, and calls `kind.make(n)`. Unknown element names remain `fatal` errors.
- Viewless wrappers: `ui-hover`, `ui-tooltip`, `ui-popover`, and viewless menu/toolbar nodes implement `make(_:)` returning `nil`, eliminating hardcoded `name != "ui-hover"` checks in `makeView` and `shownNode` (`host/window/Hover.swift:93-96`).
- Control actions and delegates: each kind subclasses `NSObject` when needed and owns its own `@objc` actions and delegates (`pressed`, `toggled`, `slid`, `chose`, `segmentChanged`, text/token delegates), guarding `guard let host else { return }` before routing events via `host.byView` and `host.dispatch(...)`.
- Shared attributes: `Host` applies universal frame attributes (`width`, `height`, `squeeze`) before calling `n.kind?.set(n, name, value)`. Shared control helpers (`applyControlSize`, `applyControlEnabled`, `applyControlLabel`) live in `host/elements/ControlLook.swift` so control kinds reuse them without inheritance traps. `setAttr` checks `n.kind?.isPaintOnly(name) == true` before setting `windowHost.relayout = true` (`host/window/WindowHost.swift`).
- Per-kind files under `host/elements/` (every `.swift` file keeping a globally unique basename per standing rule 3): stacks/form/row (`StackKind.swift`), scroll (`ScrollKind.swift`), list (`ListKind.swift` over `RowModel` + `ListBox` + `RowContainer`), box (`BoxKind.swift`), overlay (`OverlayKind.swift`), text (`TextKind.swift`), text field/editing (`TextFieldKind.swift`, `TextAreaKind.swift`), button (`ButtonKind.swift`), checkbox (`CheckboxKind.swift`), dropdown (`DropdownKind.swift`), segmented (`SegmentedKind.swift`), slider (`SliderKind.swift`), progress/spinner (`ProgressKind.swift`), image (`SymbolKind.swift`), asset image (`AssetImageKind.swift`), shortcut (`ShortcutKind.swift`), divider/spacer (`LayoutSpacerKind.swift`), file controls (`FileElementsKind.swift`), drawing surface (`DrawingSurfaceKind.swift`, moving `applyDrawingAttr` out of `Drawing.swift` and re-evaluating/removing `@inline(never)` from `host-refactor/01`), plus any control kinds already landed (`Tooltip`, `Link`, `Disclosure`, `GroupBox`, `Popover`, `ColorWell`, `Pickers`, `TokenField`, etc.).
- Split `host/window/Views.swift`: once all kinds move out, split what remains into `host/window/Look.swift` (shared look grammar parsers: `points`, `insets`, `font`, `color`, `stroke`, `textStyle`) and `host/window/Layout.swift` (`WindowHost.sync`, `layoutPass`, `arrange`), deleting `host/window/Views.swift`.
- Incremental merge: convert kinds in small batches while falling back from registry lookup to the legacy switch until the final PR deletes `Views.swift`.
- Catalog check: protocol existentials in a dictionary are already used by `ServiceTable` (`host/effects/ServiceTable.swift`). Audit any new Swift runtime symbol with `host/interfaces.json` if flagged.

## Modelling

Quint: none. An `ElementKind` runs synchronously on `@MainActor` with no interleaving state; list windowing continues to use `models/row_window.qnt` (`RowModel` / `RowPresenter` / `RowContainer`).

roc-star: none. No Roc code changes.

## Tests

- No spec or dump changes (`blueprint run check -- examples`, `fixtures` pass with identical dumps).
- Performance check: run `bench/rows/run.sh --smoke` and `bench/rows` + `bench/grid` specs; verify `ROC_BENCH=1` mount and update timings do not regress against baseline before deleting the switch.
- `host/tests/ElementKindTests.swift`:
  - Instantiate every registered `ElementKind`, call `make(n)`, apply every valid attribute in its grammar (and verify `isPaintOnly(_:)` attributes leave `relayout == false` while layout attributes set `relayout == true`), verify `detach(n)` cleanup, verify late action/delegate callbacks after `Host` deallocation are safe no-ops under `weak var host: Host?`, and assert `makeView` triggers `fatal` on an unknown element name.
  - Extract all `"ui-..."` names emitted by `Engine.element(...)` in `platform/Ui.roc` (via a build-time or test-data list) and assert every single one has a registered `ElementKind`.

## Documentation

- `docs/architecture.adoc`, "Host structure" (explanation): remove the pending-issue marker on Standing Rule 8 ("One element kind, one file"), and update "The directories" for `host/elements/`, `host/window/Look.swift`, and `host/window/Layout.swift`.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (explanation): describe `ElementKind` dispatch and `isPaintOnly(_:)` in place of the legacy three-switch description.
- `docs/extending.adoc`: add "Add a control" (how-to, against an existing element kind in `host/elements/`): `Ui.roc` builder, `host/elements/<Name>Kind.swift`, `ElementRegistry` entry, `docs/ui.adoc` + `docs/search-config.tsv`, and spec/test coverage.
- `docs/conventions.adoc`, "Where things go" (reference): document one file per element kind under `host/elements/`.
- Release notes: none (internal host refactor).

## Examples

None. Zero app or fixture changes.

## Decisions

- **Keep unhandled attributes (`set` returning `false`) non-fatal in this refactor**: Preserve today's `default: break` behavior so the refactor changes zero existing behavior; audit all `(element, attr)` pairs emitted by `platform/Ui.roc` in a dedicated follow-up before making unknown attributes `fatal`.
- **One `ElementKind` instance per `Host` with `weak var host: Host?` (per-kind, not per-node)**: Instantiate one object per kind per `Host` rather than allocating a controller per `Node`, avoiding 150+ extra allocations when mounting lists. Using `weak var host: Host?` instead of `unowned` on `NSObject` AppKit targets and delegates prevents `swift_abortRetainUnowned` SIGTRAPs if an AppKit autorelease pool retains a control target past `Host` teardown during `reload()`.
- **Method `isPaintOnly(_ attr: String) -> Bool` instead of `var paintOnly: Set<String>`**: A `switch` over string literals with a `false` protocol default avoids allocating a `Set<String>` on every hot attribute mutation.
- **Hand-written `ElementRegistry` list**: Register kinds in one explicit array (`host/elements/ElementRegistry.swift`) rather than generating code from directory scans for ~25–45 entries.

## Acceptance Criteria

- [ ] `ElementKind` protocol (`make`, `set`, `refresh`, `detach`, `isPaintOnly(_:)` defaulting to `false` with literal `switch` overrides and zero `Set` allocation on hot paths) and `ElementRegistry` replace `makeView`, `applyAttr`, `refresh`, and action handlers across `host/elements/*.swift` under `@MainActor`, using `weak var host: Host?` on `NSObject` targets/delegates and unique basenames across `host/`.
- [ ] `host/window/Views.swift` is deleted and replaced by `host/window/Look.swift` and `host/window/Layout.swift` (extending `WindowHost` in `host/window/WindowHost.swift`), with zero class/name switches left outside `host/elements/`.
- [ ] `host/tests/ElementKindTests.swift` exercises every registered kind's attributes, `isPaintOnly(_:)` behavior, `detach`, safe post-reload `weak` target handling, and asserts 100% coverage of all `"ui-*"` names in `platform/Ui.roc` (passing in plain, ASan, and TSan `host-tests`).
- [ ] `bench/rows` and `bench/grid` smoke checks hold their performance bounds with zero `ROC_BENCH=1` regression; all specs pass with unchanged dumps.
- [ ] `docs/{architecture,architecture-views,extending,conventions}.adoc` are updated (`blueprint run check -- manual` and `blueprint run docs` pass), and `blueprint run check` passes.

## References

- `roc-native-windows/host/src/view/` (`sync.rs`, `focus.rs`, `spec.rs`) and `roc-native-windows/host/src/controls/progress.rs`.
- "Separate a list's row model from its table view" (`collections/01-row-model.md`) and "Split Host into the app's engine side and a WindowHost per window" (`host-refactor/09-split-host-per-window.md`).
