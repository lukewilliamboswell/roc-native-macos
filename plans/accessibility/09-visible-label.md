---
title: Show a control's label beside it and make it the VoiceOver title
area: accessibility
kind: feature
size: M
depends_on: [Require a label on every control that has no title of its own, Read the accessibility tree in a spec with expect-accessible]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Views.swift, host/Dump.swift, host/Spec.swift, tests/apps/builders, docs/ui.adoc, docs/architecture-views.adoc, docs/accessibility.adoc, examples/starter, cli/Bundle.roc]
---

An author writes a field's label once and gets both the visible text and the VoiceOver name from it. After "Require a label on every control that has no title of its own", a control has a name but it is invisible, so an author who wants "Volume" shown beside a slider writes a `Ui.text` as well. VoiceOver then finds two unrelated things: a text, and a slider that happens to have the same name. Music (`examples/starter`) already has that shape in its `labelled_slider` widget, a text beside a slider (`examples/starter/src/Widgets.roc:90-99`), and so do the EQ rows of `examples/player`, which Music absorbs (`examples/player/src/main.roc:213-219`). AppKit's way to say that a text is a control's title is the title UI element, which nothing in `host/` sets.

## Proposed API

```roc
## Where a control's label is drawn. `Hidden` only names the control to
## VoiceOver; `Above` and `Leading` also show it, as the control's title.
LabelPlacement : [Hidden, Above, Leading]

TextFieldProps(ctx) := {
	label : Signal(ctx, Str),
	label_placement : LabelPlacement ?? Hidden,
	# … as today
}

Ui.text_field(cells.name.signal(), { label: "Name", label_placement: Leading, on_input: named })

Ui.slider(cells.volume.signal(), { label: "Volume", label_placement: Above, range: { min: 0, max: 100 }, on_input: slid })
```

`label_placement` is on the props that have `label`, except `ListProps` and `TabsProps`. `Above` puts the label over the control, leading-aligned. `Leading` puts it before the control on the same baseline.

Windows has `label_visibility : [Visible, AccessibleOnly] ?? Visible` (`roc-native-windows/platform/FluentControls.roc:101`), and its host places the label. I changed two things. The tags say where the label goes, because AppKit has two usual places and no single default. And the default is `Hidden`, so no existing layout moves.

## Host work

The builder, in Roc, wraps the control when the placement is `Above` or `Leading`: a `ui-labeled` element holding a `ui-text` and the control. `Hidden` emits the control alone with its `label` attribute, as today. So the host keeps one view for each node.

- `ui-labeled` is a `Stack` (`host/Frames.swift:38`), vertical with 4 points of spacing for `above`, horizontal on the first baseline for `leading`.
- When it arranges its two children (`host/Views.swift:961-985`, `refresh`), it calls `setAccessibilityTitleUIElement(_:)` on the control's element with the label view, and clears the control's own accessibility label, so the name is given once. It links the view that is the element: the text view of a text area, as in the required-labels issue.
- The control's frame props (`width`, `height`, `squeeze`) go to the wrapper, and the control fills it across.
- A dump prints the node as `(labeled "Name" (text-field "…"))`, and a locator by label finds the control inside it.

Main thread, in the layout pass. No new catalog symbols.

## Modelling

Quint: none. The wrapper links its two children when it arranges them, in the layout pass of the turn that mounted them. The link is a function of the node's children and keeps no state of its own, so nothing interleaves.

roc-star: no suite. The builder chooses between two element shapes by a three-valued tag and adds no pure function for generated inputs to test. The shapes are checked where they can be seen, in a spec's dump and its accessibility tree.

## Tests

A spec reads the real tree AppKit builds; nothing is simulated.

- `tests/apps/builders` shows a field with each placement. Its spec expects the dump's shape, `(expect-accessible (text-field "Name") :label "Name")`, and a recorded `expect-accessibility` tree in which the name appears once for the field.
- Music (`examples/starter`): each EQ slider is found by its label, such as `(slider "Preamp")`, and its recorded tree has no loose text beside it.
- A spec in `tests/apps/builders` changes a label signal and expects both the visible text and the accessible name changed.

## Documentation

- `docs/ui.adoc`, reference: `label_placement` in the props table and `LabelPlacement` under "Looks", with a picture of each placement.
- `docs/architecture-views.adoc`, explanation: under "Looks", the `ui-labeled` wrapper, where the frame props go, and the title link.
- `docs/accessibility.adoc`, how-to: "Name every control" gains a step: show the label where a sighted user needs it too, and never pair a hidden label with a separate `Ui.text` that says the same.
- An author is told that the default is `Hidden`, that `Leading` labels in a column do not line up with each other, and that the wrapper takes the control's width.
- Release notes: "Controls with a `label` take `label_placement: Above` or `Leading` to show it, linked as the control's VoiceOver title."

## Examples

Music (`examples/starter`) shows this, and no new example is needed. Its `labelled_slider` widget is the pattern built by hand: a text 64 points wide, a slider and a readout (`examples/starter/src/Widgets.roc:90-99`), used for the EQ's bands and the preset editor's properties. The text becomes the slider's `Leading` label and the readout stays, so a band's name is shown and read from one place. The widget's comment says what `label_placement` replaced and when to keep `Hidden`. The widget's fixed label column is the case the first open question is about. Music is what `macos.roc init` writes, so `cli/Bundle.roc` is regenerated.

## Open questions

- Should a column of `Leading` labels share one width, as a macOS settings form does? This issue does not align them: each wrapper sizes its own label. Aligned columns need a grid (`NSGridView`), which is a form layout and belongs with the controls work. I recommend landing `Above` and `Leading` as they are and letting a grid form supersede `Leading` inside it.
- Does VoiceOver still stop on a text that is another element's title? The audit answers it. If it does, the label view is taken out of the tree with `setAccessibilityElement(false)`.
- Is this worth its cost before the audit shows that a text beside a named control reads badly? I recommend waiting for that result; the issue stands or falls on it.

## References

- `roc-native-windows/platform/Ui.roc` (`label_visibility`), `roc-native-windows/platform/FluentControls.roc` (`LabelVisibility`), `roc-native-windows/docs/accessibility.adoc` (`UIA_LabeledByPropertyId` from a field to its visible label).
- https://developer.apple.com/documentation/appkit/nsaccessibilityprotocol/setaccessibilitytitleuielement(_:)
- https://developer.apple.com/documentation/appkit/nsaccessibilityprotocol/accessibilityservesastitleforuielements()
- https://developer.apple.com/documentation/appkit/nsgridview
