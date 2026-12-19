---
title: Require a label on every control that has no title of its own
area: accessibility
kind: feature
size: M
depends_on: [Read the accessibility tree in a spec with expect-accessible, "Locate every kind of control in a spec, and aim `choose` and `files` at one"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/window/Views.swift, host/elements/Lists.swift, host/driver/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/specs.adoc, docs/architecture-views.adoc, docs/conventions.adoc, docs/accessibility.adoc, examples, bench, tests/apps/builders, tests/star/spec, tests/star/ui, cli/Bundle.roc, tests/apps]
---

This fixes a defect in today's builders. Every text field, text area, slider, dropdown, segmented control, tab strip, progress bar, busy indicator and list has a name VoiceOver can read, because its props will not compile without one. Today none of them can be named at all. Their props have no field for it (`platform/Ui.roc`: `ListProps`, `TextFieldProps`, `TextAreaProps`, `SliderProps`, `ChoiceProps`, `TabsProps`, `ProgressProps`, `BusyProps`), and the host never sets an accessibility label on them (`host/window/Views.swift`, `host/elements/Lists.swift`). Music (`examples/starter`) has thirteen sliders: one to seek, one for volume, and eleven for the EQ, each beside text it is not linked to (`examples/starter/src/Player.roc`, `Widgets.roc`). A text field's placeholder is the nearest thing to a name (`examples/todos/src/main.roc`), and it disappears once the field holds text.

## Proposed API

Each of these props records gains one required field:

```roc
TextFieldProps(ctx) := {
	label : Signal(ctx, Str),
	on_input : Handler(ctx),
	placeholder : Str ?? "",
	# … as today
}

# TextAreaProps, SliderProps, ChoiceProps (dropdown, segmented), TabsProps,
# ProgressProps, BusyProps and ListProps gain the same field.

Ui.text_field(cells.draft.signal(), { label: "New to-do", placeholder: "What needs doing?", on_input: typed })

Ui.slider(gain.map(whole), { label: band.map(|b| "${b.hz} Hz gain"), range, on_input: slid })

Ui.table_list({ label: "Contacts", width: Fixed(300) }, cells.contacts, { query, plan }, row)
```

The label is a signal, as a button's title is (`platform/Ui.roc`), so a control in a list row can be named from its row. A text literal already is one. `ProgressProps`, `BusyProps` and `ListProps` take no context today, so they become `ProgressProps(ctx)`, `BusyProps(ctx)` and `ListProps(ctx)` (alongside any newer title-less controls added in Milestone 4 such as `SecureFieldProps`, `SearchFieldProps`, `ComboBoxProps`, `StepperProps`, `LevelIndicatorProps`, `DatePickerProps`, `TimePickerProps`, `ToggleSwitchProps`, `RadioGroupProps`, `ColorWellProps`, `TokenFieldProps`, and `CaretFieldProps`).

Exemption rule: only controls whose own visible (or `Hidden`) `title` names them are exempt (`Ui.button`, `Ui.submit_button`, `Ui.checkbox`, `Ui.file_button`). Every control without a title of its own requires `label : Signal(ctx, Str)`.

```roc
## Normalize an accessibility label for the wire: blank or whitespace-only
## strings resolve to `Unnamed` (`""` on the wire) so AppKit drops the empty label.
AccessibleLabel : [Unnamed, Named(Str)]

accessible_label : Str -> AccessibleLabel
accessible_label = |raw|
	if (raw.trim().is_empty()) Unnamed else Named(raw)

label_attr_word : Str -> Str
label_attr_word = |raw|
	match accessible_label(raw) {
		Unnamed => ""
		Named(text) => text
	}
```

This matches Windows' rule of a required `label : Signal(ctx, Str)` on a field (`roc-native-windows/platform/Ui.roc:445`, `roc-native-windows/wip/28-accessible-controls.md`). Windows also draws the label beside the control by default. Here `label` only names the control, and drawing it beside the control is handled by `label_placement` (`accessibility/09`), because the layout of a labelled field is a separate decision in AppKit.

The placeholder stays a hint. Buttons, checkboxes, and file buttons are unchanged because their `title` names them.

## Host work

One attribute, `label`, on these elements. It is already in `paintOnly` (`host/window/Views.swift`), so updating a label skips layout. `applyAttr` applies `setAccessibilityLabel(_:)` on the AppKit element that VoiceOver reads (clearing it to `nil` when the attribute is empty or whitespace-only, never crashing at runtime on a dynamic signal that temporarily evaluates to `""`):

- the control itself for a text field, slider, pop-up button, segmented control (`Ui.tabs` sets the `label` on its inner `ui-segmented` control), and progress/busy indicator (for `NSImageView`/cells and `NSControl`s, never leaving a placeholder string as `accessibilityLabel`);
- the `NSTextView` inside a text area's scroll view (`host/window/Views.swift`);
- the `NSTableView` inside a list (`host/elements/Lists.swift`).

A list row from a template gets its label when its views are materialized (`host/elements/Lists.swift`), with every other attribute. An empty or whitespace-only label leaves the control unnamed (`accessibilityLabel == nil`); the type cannot rule that out for a signal, so `expect-accessible` and `expect-accessibility` catch unnamed controls in specs and fail with a diagnostic naming the control kind, role, and location (`"expected :label \"...\", found unnamed <role>"`). All runs on `@MainActor`. No new catalog symbols.

Spec locators find these controls by label, extending `LocatorTarget : [Only, Nth(U64), Named(Str)]` in `cli/Spec.roc`: `(text-field "New to-do")`, `(text-area "Notes")`, `(slider "Volume")`, `(dropdown "Theme")`, `(segmented "Mode")`, `(progress "Upload")`, `(list "Contacts")`. Empty string forms such as `(text-field "")` or `(slider "")` remain parse errors in `cli/Spec.roc` (telling the author to omit the text and write `(text-field)` or `(slider)`). Matching a text field or text area by its placeholder (`host/driver/Spec.swift`) is removed so no spec depends on a hint.

## Modelling

Quint: none. A label is an attribute applied to one view in the turn it changes. The host keeps no state for it and nothing interleaves.

roc-star:
- `tests/star/ui/correctness.roc` checks `accessible_label` and `label_attr_word` over generated UTF-8 strings (empty, whitespace-only, leading/trailing spaces, non-ASCII): whitespace-only strings map to `Unnamed` / `""`, and non-blank strings round-trip verbatim.
- `tests/star/spec/correctness.roc` extends `locator-forms` (`tooling/13` and `accessibility/02`) for the newly text-capable locator kinds (`text-area`, `slider`, `dropdown`, `segmented`, `progress`, `list`): a locator with a generated non-empty label containing quotes, backslashes, and line breaks prints and parses back to itself, while `(kind "")` is rejected with a parse error pointing at the empty string. `tests/star/spec/perf.roc` keeps parsing `Linear`.
- `platform/Ui.roc` includes `##`-documented `expect`s for `accessible_label`, `label_attr_word`, and that each of the nine builders emits the `label` attribute.

## Tests

A spec reads the real tree AppKit builds; nothing is simulated.

- Each of the nine apps records an `expect-accessibility` tree with no unnamed control. Until this lands a tree shows them bare, so this is the issue that records the trees.
- `tests/apps/builders` expects each of the nine kinds by its label with `expect-accessible`, and a list row's control named from its row.
- The nine spec files that find a field by its placeholder are rewritten to its label. Recorded dumps do not change, since a dump does not print the label.
- A spec in `tests/apps/builders` sets a label signal to the empty string and expects the control unnamed, which puts on record that the host does not stop the app.

## Documentation

- `docs/ui.adoc`, reference: the props table rows for the nine records, and a sentence in each builder's entry saying the label is its VoiceOver name.
- `docs/specs.adoc`, reference: "Locators" gains the text forms, and loses the match of a text field by its placeholder.
- `docs/architecture-views.adoc`, explanation: under "Looks", the `label` attribute, the elements that take it, and the view inside each that carries it.
- `docs/accessibility.adoc`, how-to: "Name every control" gains the step for controls without a title, with Music's sliders as its worked case.
- `docs/conventions.adoc`, reference: the controls half of rule 1 in "What a builder must meet".
- An author is told that the label is required, that it is never drawn, that a placeholder does not replace it, and that an empty label leaves the control unnamed.
- Release notes: "`Ui.text_field`, `text_area`, `slider`, `dropdown`, `segmented`, `tabs`, `progress`, `busy`, `list` and `table_list` now require a `label`. Specs find a text field by its label, no longer by its placeholder."

## Examples

Every app and fixture that calls one of these builders gains a label at each call, 42 call sites in today's examples and benches, each named for what a user would call the control. Three apps show the point, and no new one is needed.

- Contacts (`examples/contacts`): the search field is "Search contacts" and the list "Contacts".
- To-Do (`examples/todos`): the draft field is "New to-do" and the list "To-dos".
- Music (`examples/starter`), for sliders: the seek slider is "Position", the volume slider "Volume" (`examples/starter/src/Player.roc:217`, `223`), and each EQ slider is named for its band through the `labelled_slider` widget (`examples/starter/src/Widgets.roc:90-99`, used at `Panels.roc:135`, `143`). A VoiceOver user can then set the equalizer, which today is a column of sliders with no names. The widget's comment says that the label names the slider for VoiceOver and that the text beside it is only what a sighted user sees, so a reader copying the widget keeps both.

Music is what `macos.roc init` writes, so `cli/Bundle.roc` is regenerated.

## Decisions

- **Require `label` on `TabsProps` and `ChoiceProps` (`segmented`)**: Even though segments read their own titles, the segmented/tab group still needs a group name (`"Mode"`, `"Panel"`) for a screen-reader user navigating between controls.
- **Keep empty runtime labels non-fatal**: A signal derived from state may evaluate to `""` or whitespace for a turn; clearing `accessibilityLabel` to `nil` instead of crashing the app lets `expect-accessible` and `expect-accessibility` catch missing labels in specs.

## Acceptance Criteria

- [ ] `platform/Ui.roc` requires `label : Signal(ctx, Str)` on `TextFieldProps(ctx)`, `TextAreaProps(ctx)`, `SliderProps(ctx)`, `ChoiceProps(ctx)`, `TabsProps(ctx)`, `ProgressProps(ctx)`, `BusyProps(ctx)`, and `ListProps(ctx)`, defines `AccessibleLabel` / `accessible_label` / `label_attr_word` with `expect`s, and keeps title-bearing controls (`button`, `submit_button`, `checkbox`, `file_button`) exempt.
- [ ] `host/window/Views.swift` and `host/elements/Lists.swift` apply `label` as paint-only on the AppKit element VoiceOver inspects (`NSTextView` for text area, `NSTableView` for list, control otherwise), clearing `accessibilityLabel` on empty/whitespace-only text.
- [ ] `cli/Spec.roc` (copied byte-identically to `scripts/src/Spec.roc`) and `host/driver/Spec.swift` locate all nine control kinds by `label`, reject `(kind "")` at parse time, and drop placeholder matching.
- [ ] `tests/star/ui/correctness.roc` and `tests/star/spec/correctness.roc` pass via `macos.roc star`.
- [ ] All nine examples and `tests/apps/` fixtures pass updated specs and recorded `expect-accessibility` trees with zero unnamed controls; `cli/Bundle.roc` is regenerated; `docs/{ui,specs,architecture-views,conventions,accessibility}.adoc` and `blueprint run check` pass.

## References

- `roc-native-windows/platform/Ui.roc` (`TextFieldProps`, `label`, `label_visibility`), `roc-native-windows/wip/28-accessible-controls.md`, `roc-native-windows/docs/accessibility.adoc` ("Labels, graphics, and announcements"), `roc-native-windows/docs/spec-runner.adoc` (locators by label).
- https://developer.apple.com/documentation/appkit/nsaccessibilityprotocol/setaccessibilitylabel(_:)
- https://developer.apple.com/design/human-interface-guidelines/accessibility
