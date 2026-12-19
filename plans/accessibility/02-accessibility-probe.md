---
title: Read the accessibility tree in a spec with expect-accessible
area: accessibility
kind: tooling
size: M
depends_on: [Check pure Roc with roc-star correctness and performance suites, "Move about, gallery, player and visualizer to tests/apps as fixtures"]
needs_roc_signals_release: no
touches: [host/Accessibility.swift (new), host/Spec.swift, host/Dump.swift, host/interfaces.json, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, bench/rows/tests/specs, docs/specs.adoc, docs/conventions.adoc, docs/accessibility.adoc, docs/architecture.adoc, examples/todos, tests/apps/builders, tests/star/spec]
---

A spec can assert what VoiceOver is given for a control: its role, its name and its value. Today no spec can. `expect-dump` prints the host's own view of each node (`host/Dump.swift:47-110`), which says a button's title and a slider's value but nothing AppKit reports to an assistive app, so a control with no accessible name passes every spec. The one accessibility fact a dump shows is an asset image's `label` attribute (`host/Dump.swift:95`).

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

`roc macos.roc test --update` fills in `(expect-accessibility _)` as it fills in `(expect-dump _)`. `expect-accessible` is never rewritten.

A node is its role, then its name in quotes when it has one, then keywords for a value, help text and what differs from the usual (`:enabled #f`, `:selected #t`, `:focused #t`). The role is AppKit's role string with `AX` removed and words hyphenated: `AXButton` is `button`, `AXStaticText` is `static-text`. The name is the element's title, or its label, or the value of its title element, in that order. The text field in the tree above has no name, which is the defect "Require a label on every control that has no title of its own" fixes.

Windows checks UI Automation from a separate process (`roc-native-windows/tests/accessibility/Probe.cs`). The macOS probe runs inside the host, as a spec step. An outside client would use the `AXUIElement` API, which macOS allows only for a program the user has trusted under Privacy & Security, Accessibility, and a contributor's `blueprint run check` cannot grant that. Reading AppKit's own `NSAccessibilityProtocol` answers in the app needs no permission.

## Host work

A new `host/Accessibility.swift` walks the tree AppKit reports. It starts at the window's content view, so the title bar's buttons are left out, takes `NSAccessibility.unignoredChildren(from:)` of it, and recurses through each element's `accessibilityChildren()`. For each element it reads `accessibilityRole()`, `accessibilityTitle()`, `accessibilityLabel()`, `accessibilityTitleUIElement()`, `accessibilityValue()`, `accessibilityHelp()`, `isAccessibilityEnabled()`, `isAccessibilitySelected()` and `isAccessibilityFocused()`. It asks the element AppKit reports, which for a control may be its cell, and never assumes the view is the element. For `expect-accessible` it maps the located node's view to `NSAccessibility.unignoredDescendant(of:)`.

The host prints facts and the tool judges, as for every expectation (`host/Spec.swift:20-27`). The step runs on the main thread between turns.

A list is bounded the way a dump is (`host/Dump.swift:59-72`). The probe reads the table's row count from `numberOfRows` and descends only into the rows in `table.rows(in: visibleRect)`, through `rowView(atRow:makeIfNecessary: false)`, then prints `(more)`. It never asks the table for all its accessibility rows: `Ui.table_list` holds a million rows whose views do not exist until scrolled to (`host/Lists.swift:10-13`), and the probe must leave them that way.

Catalog: `NSAccessibilityUnignoredChildren` and `NSAccessibilityUnignoredDescendant` are new symbols in AppKit, which the catalog already has. The role is printed from the string `accessibilityRole()` returns, so no role constant is linked beyond the `NSAccessibilityImageRole` already there (`host/interfaces.json:1804`).

The probe reads what AppKit answers in process. An assistive app may be given more or less: AppKit builds some elements only when one is attached. "Audit every builder with VoiceOver and the keyboard, and record a baseline" compares the probe's output with Accessibility Inspector once and records any difference in `docs/accessibility.adoc`.

## Modelling

Quint: none. The probe reads AppKit's tree between turns and keeps no state, so nothing interleaves with it.

roc-star, for the spec grammar in `cli/Spec.roc`, under "Check pure Roc with roc-star correctness and performance suites":

- `tests/star/spec/correctness.roc` gains a target `accessibility-forms`. Its generator builds an accessibility tree of up to 64 nodes with names drawn from every byte, and the target checks three properties. Printing a tree and parsing it gives the tree back. Judging a tree against itself passes, and against a copy with one attribute changed it fails with a message naming that node. A malformed form gives an error whose position lies inside the form.
- `tests/star/spec/perf.roc` gains two workloads, parsing and judging a tree of `n` nodes for `n` from 64 to 4,096, each with `max_growth: Linear`.

## Tests

A spec simulates nothing here: the tree is the real one AppKit builds for the driven window, with no assistive app attached.

- `tests/apps/builders` is the fixture "Move about, gallery, player and visualizer to tests/apps as fixtures" makes of the gallery: one of each builder on contrived screens. Its specs record an `expect-accessibility` tree for each screen, so every control's role and name is on record and a change to either shows as a diff.
- `bench/rows` gains a spec that opens the million-row list, runs `expect-accessibility`, and then expects the dump's `:with-views` count unchanged, which proves the probe made no row views.
- `cli/Spec.roc` has `expect`s for parsing both forms and for their mistakes, and is copied to `scripts/src/Spec.roc` (`AGENTS.md`, "Generated files").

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

## Open questions

- Should `expect-dump` carry the role and label instead? I recommend not. Every example's recorded dump would change, the two trees have different shapes (a table has cells, and stacks and boxes are not elements), and a dump that mixes them is harder to review.

## References

- `roc-native-windows/docs/accessibility.adoc` ("Verify UI Automation on Windows"), `roc-native-windows/tests/accessibility/Probe.cs` and `run.ps1`, `roc-native-windows/wip/30-accessibility-verification.md`.
- roc-star `docs/getting-started.adoc` (`Fuzz.target_with`), `docs/performance.adoc` (`Bench.workload`, `max_growth`).
- https://developer.apple.com/documentation/appkit/nsaccessibilityprotocol
- https://developer.apple.com/documentation/appkit/nsaccessibility-swift.struct/unignoredchildren(from:)
- https://developer.apple.com/documentation/appkit/nsaccessibility-swift.struct/unignoreddescendant(of:)
