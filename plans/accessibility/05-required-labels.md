---
title: Require a label on every control that has no title of its own
area: accessibility
kind: feature
size: M
depends_on: [Read the accessibility tree in a spec with expect-accessible, "Locate every kind of control in a spec, and aim `choose` and `files` at one"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Views.swift, host/Lists.swift, host/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/specs.adoc, docs/architecture-views.adoc, docs/conventions.adoc, docs/accessibility.adoc, examples, bench, tests/apps/builders, cli/Bundle.roc, tests/apps]
---

This fixes a defect in today's builders. Every text field, text area, slider, dropdown, segmented control, tab strip, progress bar, busy indicator and list has a name VoiceOver can read, because its props will not compile without one. Today none of them can be named at all. Their props have no field for it (`platform/Ui.roc:308-312`, `475-484`, `509-514`, `554-561`, `580-587`, `600-606`, `687-691`), and the host never sets an accessibility label on them (`host/Views.swift:217-249`, `256-261`, `host/Lists.swift:72-88`). `examples/player`, which Music (`examples/starter`) absorbs, has thirteen sliders: one to seek, one for volume and eleven for the EQ, each of those beside a text it is not linked to (`examples/player/src/main.roc:74`, `84`, `213-219`). A text field's placeholder is the nearest thing to a name (`examples/todos/src/main.roc:104`), and it is gone once the field holds text.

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

The label is a signal, as a button's title is (`platform/Ui.roc:437`), so a control in a list row can be named from its row. A text literal already is one. `ProgressProps`, `BusyProps` and `ListProps` take no context today, so they become `ProgressProps(ctx)`, `BusyProps(ctx)` and `ListProps(ctx)`.

This is Windows' rule: a required `label : Signal(ctx, Str)` on a field (`roc-native-windows/platform/Ui.roc:445`; `roc-native-windows/wip/28-accessible-controls.md`, "App-author contract"). Windows also draws the label beside the control by default. Here the label only names the control, and drawing it is "Show a control's label beside it and make it the VoiceOver title", because the layout of a labelled field is a separate decision in AppKit.

The placeholder stays a hint. Buttons, checkboxes and file buttons are unchanged: their title is their name.

## Host work

One attribute, `label`, on these elements. It is already in the paint-only set (`host/Views.swift:316`), so a new label lays nothing out. `applyAttr` gains a case that sets the accessibility label with `setAccessibilityLabel(_:)` on the view AppKit reports as the element:

- the control itself for a text field, slider, pop-up button, segmented control and progress indicator;
- the `NSTextView` inside a text area's scroll view (`host/Views.swift:221-232`);
- the `NSTableView` inside a list (`host/Lists.swift:84`).

A list row from a template gets its label when its views are made (`host/Lists.swift:330-337`), with every other attribute. An empty label leaves the control unnamed; the type cannot rule that out for a signal, so `expect-accessible` is how a spec catches it. All on the main thread. No new catalog symbols.

Spec locators find these controls by label. "Locate every kind of control in a spec, and aim `choose` and `files` at one" adds a locator for each kind by position and leaves the text form for this issue: `(text-field "New to-do")`, `(text-area "Notes")`, `(slider "Volume")`, `(dropdown "Theme")`, `(list "Contacts")`. A text field is found by its placeholder today (`host/Spec.swift:433-439`); that match goes, so no spec depends on a hint.

## Modelling

Quint: none. A label is an attribute applied to one view in the turn it changes. The host keeps no state for it and nothing interleaves.

roc-star: no new suite for the builders. Each passes the signal to one attribute, and an `expect` for each props record checks the attribute is emitted. The locator's text form joins the spec grammar's suite from "Read the accessibility tree in a spec with expect-accessible": `tests/star/spec/correctness.roc` gains a target `locator-forms`: a locator with a generated label of any bytes, a quote, a backslash and a line break among them, prints and parses back to itself, and lowers to a field that unescapes to the same label. `tests/star/spec/perf.roc` is unchanged, since a locator's cost does not depend on which kind it names.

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

## Open questions

- Should `tabs` and `segmented` be required to have a label? A segmented control's segments read their own titles, so some authors will find a label redundant. I recommend requiring it: the group still needs a name ("Mode", "Filter") for a user who cannot see what it sits beside.
- Should a mounted control with an empty label be a host error? I recommend not. A label that follows state may be empty for a turn, and stopping the app for it is worse than an unnamed control.

## References

- `roc-native-windows/platform/Ui.roc` (`TextFieldProps`, `label`, `label_visibility`), `roc-native-windows/wip/28-accessible-controls.md`, `roc-native-windows/docs/accessibility.adoc` ("Labels, graphics, and announcements"), `roc-native-windows/docs/spec-runner.adoc` (locators by label).
- https://developer.apple.com/documentation/appkit/nsaccessibilityprotocol/setaccessibilitylabel(_:)
- https://developer.apple.com/design/human-interface-guidelines/accessibility
