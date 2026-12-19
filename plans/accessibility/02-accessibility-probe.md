---
title: Read the accessibility tree in a spec with expect-accessible
area: accessibility
kind: tooling
size: M
depends_on: [Check pure Roc with roc-star correctness and performance suites, "Move about, gallery, player and visualizer to tests/apps as fixtures"]
needs_roc_signals_release: no
touches: [host/driver/Accessibility.swift (new), host/driver/Spec.swift, host/driver/Dump.swift, host/window/WindowHost.swift, host/interfaces.json, host/tests/AccessibilityProbeTests.swift (new), cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, bench/rows/tests/specs, docs/specs.adoc, docs/conventions.adoc, docs/accessibility.adoc, docs/architecture.adoc, examples/todos, tests/apps/builders, tests/star/spec]
---

A spec can assert what VoiceOver is given for a control: its role, its name and its value. Today no spec can. `expect-dump` prints the host's own view of each node (`host/driver/Dump.swift`), which says a button's title and a slider's value but nothing AppKit reports to an assistive app, so a control with no accessible name passes every spec. The one accessibility fact a dump shows is an asset image's `label` attribute (`Picture` in `host/driver/Dump.swift`).

## Proposed API

Two expectations in the spec grammar (`docs/specs.adoc`, "Expectations"):

```scheme
; One element: any of :role, :label, :value, :help, :enabled, :selected.
(expect-accessible (button "Remove") :role button :label "Remove" :enabled true)
(expect-accessible (slider 2) :role slider :value 50)

; The window's whole accessibility tree, a node a line, as expect-dump is.
(expect-accessibility
  (window "Todos"
    (text-field :value "")
    (button "Add" :enabled #f)
    (table :rows 3
      (row (checkbox "Buy milk" :value 0) (button "Remove")))))
```

`macos.roc test --update` fills in `(expect-accessibility _)` as it fills in `(expect-dump _)`. `expect-accessible` is never rewritten.

```roc
## Expected state for a single accessibility element.
AccessibleCheck := {
	role : [AnyRole, Role(Str)] ?? AnyRole,
	label : [AnyLabel, Label(Str)] ?? AnyLabel,
	value : [AnyValue, Value(Str)] ?? AnyValue,
	help : [AnyHelp, Help(Str)] ?? AnyHelp,
	enabled : [AnyEnabled, Enabled, Disabled] ?? AnyEnabled,
	selected : [AnySelected, Selected, Unselected] ?? AnySelected,
}

## One node in the recorded accessibility tree.
AccessibilityNode := {
	role : Str,
	name : [Unnamed, Named(Str)],
	value : [NoValue, Value(Str)],
	help : [NoHelp, Help(Str)],
	enabled : [Enabled, Disabled],
	selected : [Selected, Unselected],
	focused : [Focused, Unfocused],
	rows : [NotTable, Rows(U64)],
	children : List(AccessibilityNode),
	truncated : [Complete, MoreRows],
}.{
	is_eq : _
	to_hash : _
}

judge_accessible : AccessibleCheck, AccessibilityNode -> Try({}, Spec.Problem)
judge_accessibility : AccessibilityNode, AccessibilityNode -> Try({}, Spec.Problem)
```

A node is its role, then its name in quotes when it has one, then keywords for a value, help text and what differs from the usual (`:enabled #f`, `:selected #t`, `:focused #t`). The role is AppKit's role string with `AX` removed and words hyphenated: `AXButton` is `button`, `AXStaticText` is `static-text`. If `accessibilityRole()` returns `nil` or lacks an `AX` prefix, it lowers to `"unknown"` or the lowercased raw string without stripping nonexistent characters. The name is `accessibilityTitle()`, then `accessibilityLabel()`, then a single non-recursive read of `accessibilityTitleUIElement()`'s value or title, in that order. `accessibilityValue()` formats numbers without trailing `.0` for exact integers and quotes strings; `nil` omits `:value`. The text field in the tree above has no name, which is the defect the required-labels issue fixes.

Windows checks UI Automation from a separate process (`roc-native-windows/tests/accessibility/Probe.cs`). The macOS probe runs inside the host, as a spec step. An outside client would use the `AXUIElement` API, which macOS allows only for a program the user has trusted under Privacy & Security, Accessibility, and a contributor's `blueprint run check` cannot grant that. Reading AppKit's own `NSAccessibilityProtocol` answers in the app needs no permission.

## Host work

A new `host/driver/Accessibility.swift` walks the tree AppKit reports for the target `WindowHost` (`window(of:)` on `Host`). It starts at `window.contentView`, so the title bar's buttons are left out, takes `NSAccessibility.unignoredChildren(from:)` of it, and recurses through each element's `accessibilityChildren()`. For each element it reads `accessibilityRole()`, `accessibilityTitle()`, `accessibilityLabel()`, `accessibilityTitleUIElement()` (single-hop only, guarded against self-cycles), `accessibilityValue()`, `accessibilityHelp()`, `isAccessibilityEnabled()`, `isAccessibilitySelected()`, and `isAccessibilityFocused()`. It asks the element AppKit reports, which for a control may be its cell, and never assumes the view is the element. For `expect-accessible`:
- if `NSAccessibility.unignoredDescendant(of:)` returns `nil` (for instance a decorative graphic), the step fails with a clear message (`"element is ignored by accessibility"`) rather than returning an empty node or crashing;
- tree walks enforce a max depth of 256 and a max node cap of 4,096 per window so cyclic or pathological AppKit hierarchies stop with a `fatal` error rather than overflowing the stack.

The host prints facts and `cli/Spec.roc` judges, as for every expectation (`host/driver/Spec.swift`). The step runs synchronously on `@MainActor` between turns.

A list is bounded the way a dump is (`host/driver/Dump.swift`). The probe reads the table's row count from `numberOfRows` and descends only into the rows in `table.rows(in: visibleRect)`, through `rowView(atRow:makeIfNecessary: false)`, printing `(placeholder)` for an unrealized row and `(more)` when rows exceed the visible window. It never asks the table for all its accessibility rows: `Ui.table_list` holds up to a million rows whose views do not exist until scrolled to (`host/elements/Lists.swift`), and the probe must leave them that way.

Catalog: `NSAccessibilityUnignoredChildren` and `NSAccessibilityUnignoredDescendant` are AppKit C functions (`_NSAccessibilityUnignoredChildren`, `_NSAccessibilityUnignoredDescendant`), added to AppKit's entry in `host/interfaces.json` with their Apple developer documentation pages as evidence per `host/PROVENANCE.md` (along with any Swift overlay helper symbols reported by `nm -u` during `blueprint run build -- host`). The role is printed from the string `accessibilityRole()` returns, so no role constant is linked beyond `_NSAccessibilityImageRole` already in `host/interfaces.json`.

The probe reads what AppKit answers in process. An assistive app may be given more or less: AppKit builds some elements only when VoiceOver or Accessibility Inspector is attached. The manual VoiceOver audit compares the probe's output with Accessibility Inspector once and records any difference in `docs/accessibility.adoc`.

## Modelling

Quint: none. The probe reads AppKit's tree between turns and keeps no state, so nothing interleaves with it.

roc-star, for the spec grammar in `cli/Spec.roc`, under "Check pure Roc with roc-star correctness and performance suites":

- `tests/star/spec/correctness.roc` gains a target `accessibility-forms`. Its generator builds an accessibility tree of up to 64 nodes with names drawn from every byte, and the target checks three properties. Printing a tree and parsing it gives the tree back. Judging a tree against itself passes, and against a copy with one attribute changed it fails with a message naming that node. A malformed form gives an error whose position lies inside the form.
- `tests/star/spec/perf.roc` gains two workloads, parsing and judging a tree of `n` nodes for `n` from 64 to 4,096, each with `max_growth: Linear`.

## Tests

A spec simulates nothing here: the tree is the real one AppKit builds for the driven window, with no assistive app attached.

- `tests/apps/builders` (the fixture made from `gallery`) holds one of each builder on contrived screens and records an `expect-accessibility` tree for each screen, so every control's role and name is on record and any change shows as a diff.
- `bench/rows` gains a spec that opens the million-row list, runs `expect-accessibility`, and expects the dump's `:with-views` count unchanged, proving the probe materialized zero row views.
- `host/tests/AccessibilityProbeTests.swift` unit-tests role normalization (`AXStaticText` -> `static-text`, missing `AX` prefix), title/label/`titleUIElement` fallback precedence, cyclic `titleUIElement` safety, ignored-element failure reporting, and depth/node caps.
- `cli/Spec.roc` has `expect`s (with `##` doc comments) for parsing, printing, and judging both forms and their invalid syntax, and is copied byte-identically to `scripts/src/Spec.roc` (`cli/SpecRun.roc` to `scripts/src/SpecRun.roc`).

## Documentation

- `docs/specs.adoc`, reference. "Expectations" gains both forms. "Dumps" gains the node form, the role names, and the bound on a list.
- `docs/accessibility.adoc`, how-to: a new section "Assert what VoiceOver is given", which records a tree, reads an unnamed node in it, and fixes the control. It links to the reference and repeats none of it.
- `docs/architecture.adoc`, explanation: one paragraph under the spec runner on why the probe reads AppKit in process and is not an outside client.
- `docs/conventions.adoc`, reference: rule 7 of "What a builder must meet" is written here, now that a spec can check it.
- An author is told that the tree is AppKit's answer in process, that a list shows only the rows in sight, and that `--update` rewrites `expect-accessibility` alone.
- Release notes: "Specs can assert a control's accessible role, label and value with `expect-accessible` and `expect-accessibility`."

## Examples

To-Do (`examples/todos`) is the first app to assert its accessible tree, since it has a field, a button and rows with controls in them. This issue adds one `expect-accessible` on its Add button, in a spec whose comment says what the line checks and how to write the same for another control. The whole tree is recorded in "Require a label on every control that has no title of its own", because until then it would put the unnamed draft field on record.

Coverage of every builder is the fixture `tests/apps/builders`, which is a test and appears in no list of examples.

## Decisions

- **Keep `expect-accessible` and `expect-accessibility` separate from `expect-dump`**: Combining AppKit's accessibility hierarchy with `expect-dump` would rewrite every existing example dump and mix two trees with different shapes (a table exposes cells; stacks and boxes are not accessibility elements).

## Acceptance Criteria

- [ ] `cli/Spec.roc` and `cli/SpecRun.roc` (copied byte-identically to `scripts/src/`) parse, judge, and `--update` `(expect-accessible ...)` and `(expect-accessibility ...)` using closed tags (no `Bool`/`[Some, None]` in Roc types), with negative `expect`s for malformed forms.
- [ ] `host/driver/Accessibility.swift` walks `WindowHost`'s AppKit accessibility tree on `@MainActor`, respects visible-row bounds on `ListBox` without realizing row views, enforces the 256-depth and 4,096-node caps, and fails clearly when `unignoredDescendant(of:)` is `nil`.
- [ ] `host/interfaces.json` records `_NSAccessibilityUnignoredChildren` and `_NSAccessibilityUnignoredDescendant` (plus any audited Swift overlay symbols) with Apple documentation evidence per `host/PROVENANCE.md`, and `blueprint run build -- host` passes symbol audit.
- [ ] `tests/star/spec/correctness.roc` (`accessibility-forms`) and `tests/star/spec/perf.roc` (`max_growth: Linear` up to 4,096 nodes) pass via `macos.roc star`.
- [ ] `host/tests/AccessibilityProbeTests.swift`, `tests/apps/builders`, `bench/rows` `:with-views` check, `examples/todos` Add-button check, `docs/{specs,accessibility,architecture,conventions}.adoc`, and `blueprint run check` pass.

## References

- `roc-native-windows/docs/accessibility.adoc` ("Verify UI Automation on Windows"), `roc-native-windows/tests/accessibility/Probe.cs` and `run.ps1`, `roc-native-windows/wip/30-accessibility-verification.md`.
- roc-star `docs/getting-started.adoc` (`Fuzz.target_with`), `docs/performance.adoc` (`Bench.workload`, `max_growth`).
- https://developer.apple.com/documentation/appkit/nsaccessibilityprotocol
- https://developer.apple.com/documentation/appkit/nsaccessibility-swift.struct/unignoredchildren(from:)
- https://developer.apple.com/documentation/appkit/nsaccessibility-swift.struct/unignoreddescendant(of:)
