---
title: Show a control's label beside it and make it the VoiceOver title
area: accessibility
kind: feature
size: M
depends_on: [Require a label on every control that has no title of its own, Read the accessibility tree in a spec with expect-accessible]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/window/Views.swift, host/window/Frames.swift, host/driver/Dump.swift, host/driver/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, tests/apps/builders, docs/ui.adoc, docs/architecture-views.adoc, docs/accessibility.adoc, docs/search-config.tsv, examples/starter, cli/Bundle.roc]
---

An author writes a field's label once and gets both the visible text and the VoiceOver name from it. After `accessibility/05`, a control has a name, but it is invisible, so an author who wants `"Volume"` shown beside a slider writes a separate `Ui.text`. VoiceOver then finds two unrelated elements: a static text and a slider that happens to carry the same name. Music (`examples/starter`) already has that shape in its `labelled_slider` widget (`examples/starter/src/Widgets.roc`). AppKit's way to say that a text is a control's title is `accessibilityTitleUIElement`, which nothing in `host/` sets yet.

## Proposed API

```roc
## Where a control's label is drawn. `Hidden` only names the control to
## VoiceOver; `Above` and `Leading` also show it, as the control's title.
LabelPlacement : [Hidden, Above, Leading]

## Wrap `control` with a visible `ui-text` label when `placement` is `Above`
## or `Leading`, moving `frame` onto the wrapper; emit `control` alone with
## `label` when `Hidden`.
wrap_labeled : {
	label : Signal(ctx, Str),
	placement : LabelPlacement,
	width : Length,
	height : Length,
	squeeze : Squeeze,
}, Elem(ctx) -> Elem(ctx)

TextFieldProps(ctx) := {
	label : Signal(ctx, Str),
	label_placement : LabelPlacement ?? Hidden,
	# … as today
}

Ui.text_field(cells.name.signal(), { label: "Name", label_placement: Leading, on_input: named })

Ui.slider(cells.volume.signal(), { label: "Volume", label_placement: Above, range: { min: 0, max: 100 }, on_input: slid })
```

`label_placement` is on every `label`-bearing control props record (`TextFieldProps`, `TextAreaProps`, `SliderProps`, `ChoiceProps`, `ProgressProps`, `BusyProps`, and the Milestone 4 controls such as `SecureFieldProps`, `SearchFieldProps`, `ComboBoxProps`, `StepperProps`, `LevelIndicatorProps`, `DatePickerProps`, `TimePickerProps`, `ToggleSwitchProps`, `RadioGroupProps`, `ColorWellProps`, `TokenFieldProps`, and `CaretFieldProps`) except `ListProps` and `TabsProps`. `Above` puts the label over the control, leading-aligned. `Leading` puts it before the control on the same baseline.

Windows has `label_visibility : [Visible, AccessibleOnly] ?? Visible` (`roc-native-windows/platform/FluentControls.roc:101`), and its host places the label. Here the tags name where the label goes because AppKit has two common positions (`Above` and `Leading`), and the default stays `Hidden` so existing layouts do not shift.

## Host work

In Roc, `wrap_labeled` wraps the control when `label_placement` is `Above` or `Leading` in a `ui-labeled` element (`placement` attribute `"above"` or `"leading"`) holding a `ui-text` child and the control. `Hidden` emits the control alone with its `label` attribute, as today. Each node still maps to one view.

- `ui-labeled` is a `Stack` (`host/window/Frames.swift`), vertical (`alignment = .leading`, `spacing = 4`) for `above`, horizontal (`alignment = .firstBaseline`, `spacing = 8`) for `leading`.
- In `refresh` (`host/window/Views.swift`), after arranging its two children, `ui-labeled` calls `setAccessibilityTitleUIElement(_:)` on the control's accessibility element (the `NSTextView` inside `ui-text-area`, or the control itself/its cell) pointing to the label view, clears `setAccessibilityLabel(nil)` on the control so the name is given once, and calls `labelView.setAccessibilityElement(false)` if AppKit would otherwise expose the static text as an extra standalone stop in `expect-accessibility`. When the `label` signal becomes empty/whitespace, `ui-text` shows `""` and the control remains unnamed (`accessibilityTitleUIElement` points to an empty label or is cleared) so `expect-accessible` catches it.
- Frame props (`width`, `height`, `squeeze`) move onto `ui-labeled`, while the wrapped control gets `width: Fill` (and `height: Fill` when `ui-labeled` wraps a height-constrained `text_area`) so it fills the wrapper. `focus_name` stays on the inner control, never the wrapper.
- `host/driver/Dump.swift` prints `(labeled "Name" :placement leading (text-field "…"))` (omitting `:placement` or printing it consistently for `above`/`leading`), and `cli/Spec.roc` / `host/driver/Spec.swift` resolve `(text-field "Name")` / `(slider "Volume")` inside `ui-labeled` by matching the wrapper's label text or the control's title element.

Runs synchronously on `@MainActor` during `sync` / `refresh`. No new catalog symbols.

## Modelling

Quint: none. The wrapper links its two children when it arranges them in the layout pass of the turn that mounts them, keeping no state between turns.

roc-star: no suite. `wrap_labeled` is covered by `##`-documented `expect`s in `platform/Ui.roc` verifying `Hidden` emits no `ui-labeled` wrapper, `Above` and `Leading` emit `ui-labeled` with `placement` `"above"` / `"leading"`, frame attributes move to `ui-labeled`, and `ui-text` receives the label signal.

## Tests

A spec reads the real tree AppKit builds; nothing is simulated.

- `tests/apps/builders` shows a field with each placement. Its spec expects the dump's shape, `(expect-accessible (text-field "Name") :label "Name")`, and a recorded `expect-accessibility` tree in which the name appears once for the field.
- Music (`examples/starter`): each EQ slider is found by its label, such as `(slider "Preamp")`, and its recorded tree has no loose text beside it.
- A spec in `tests/apps/builders` changes a label signal and expects both the visible text and the accessible name changed.

## Documentation

- `docs/ui.adoc` (reference): `label_placement` in the props table, `LabelPlacement` under "Looks" with layout pictures, and `LabelPlacement` in `docs/search-config.tsv`.
- `docs/architecture-views.adoc` (explanation, "Looks"): document the `ui-labeled` wrapper, frame prop forwarding, and `accessibilityTitleUIElement` linking.
- `docs/accessibility.adoc` (how-to): `[#name-every-control]` gains a step explaining `label_placement` (`Above`/`Leading` vs `Hidden`) and never pairing a `Hidden` label with an unrelated `Ui.text`.
- Release notes: "Controls with a `label` take `label_placement: Above` or `Leading` to show it, linked as the control's VoiceOver title."

## Examples

Music (`examples/starter`) shows this, and no new example is needed. Its `labelled_slider` widget (`examples/starter/src/Widgets.roc`) uses a text beside a slider for EQ bands and preset controls; those become `Leading` labels while the numeric readout stays, so each band's name is shown and spoken from one place. For aligned multi-row label columns, `Ui.form_grid` (`collections/13`) supersedes `Leading` inside forms. Regenerate `cli/Bundle.roc` via `blueprint run check -- tool --update`.

## Decisions

- **Keep `Leading` per-control without cross-row column alignment**: Each `ui-labeled` sizes its own label; aligned two-column label/control grids belong to `Ui.form_grid` (`NSGridView` in `collections/13`).
- **Expose the name once via `accessibilityTitleUIElement`**: Clear the control's `accessibilityLabel` and mark the standalone label `setAccessibilityElement(false)` if AppKit would otherwise visit the label as an extra child in `expect-accessibility`, so VoiceOver and specs see one named control.
- **Ship `Hidden`, `Above`, and `Leading` with `Hidden` default**: Preserves every existing layout while letting Music and form controls opt into linked visible labels.

## Acceptance Criteria

- [ ] `platform/Ui.roc` defines `LabelPlacement : [Hidden, Above, Leading]` and `wrap_labeled` (with `expect`s), adds `label_placement : LabelPlacement ?? Hidden` to all `label`-bearing controls except `ListProps` and `TabsProps`, and keeps `focus_name` on the wrapped control.
- [ ] `host/window/Views.swift` and `host/window/Frames.swift` lay out `ui-labeled` (`above` vertical 4 pt, `leading` horizontal first-baseline 8 pt), link `accessibilityTitleUIElement`, clear duplicate `accessibilityLabel` / standalone label stop, and print `(labeled ...)` in `host/driver/Dump.swift`.
- [ ] `tests/apps/builders` checks `Hidden`, `Above`, `Leading`, dynamic `label` updates, and `(expect-accessible ... :label ...)` with zero duplicate name nodes; `examples/starter` and `cli/Bundle.roc` are updated and re-recorded.
- [ ] `docs/{ui,architecture-views,accessibility}.adoc`, `docs/search-config.tsv`, and `blueprint run check` pass.

## References

- `roc-native-windows/platform/Ui.roc` (`label_visibility`), `roc-native-windows/platform/FluentControls.roc` (`LabelVisibility`), `roc-native-windows/docs/accessibility.adoc` (`UIA_LabeledByPropertyId` from a field to its visible label).
- https://developer.apple.com/documentation/appkit/nsaccessibilityprotocol/setaccessibilitytitleuielement(_:)
- https://developer.apple.com/documentation/appkit/nsaccessibilityprotocol/accessibilityservesastitleforuielements()
- https://developer.apple.com/documentation/appkit/nsgridview
