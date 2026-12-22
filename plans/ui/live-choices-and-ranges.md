---
title: Let the choices, ranges and hints of a control change while it is shown
area: ui
kind: fix
size: M
depends_on: []
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, host/elements/DropdownKind.swift, host/elements/SegmentedKind.swift, host/elements/RadioGroupKind.swift, host/elements/SliderKind.swift, host/elements/StepperKind.swift, host/elements/LevelKind.swift, host/tests/ChoiceControlsTests.swift, tests/apps/builders/, tests/star/ui/, bench/app/, examples/, cli/Bundle.roc, docs/ui.adoc, docs/controls.adoc, docs/develop.adoc]
---

Once this lands, a dropdown can list what the app loaded, and a slider can follow the length of the track. Today both are fixed when the control is built. An author must remount the control to change them, which loses its focus.

## The cause

These props are plain values in `platform/Ui.roc`, and the builder sends each once with `Engine.attr`. The host already handles a change to all of them.

| Builder | Fixed today |
|---|---|
| `dropdown`, `segmented`, `radio_group`, `tabs` | `choices` |
| `slider` | `range` |
| `stepper` | `range`, `step` |
| `level_indicator` | `range`, `warning`, `critical` |
| `text_field`, `token_field`, `caret_field`, `secure_field`, `search_field`, `combo_box` | `placeholder` |

`combo_box`'s suggestions and `date_picker`'s limits are signals already, and show the pattern.

Props that say how a control looks or behaves stay plain: sizes, styles, spacing, `ends` and `focus_name`. So do a list's `columns`, because the template of each row must have the same number of cells. `Ui.text_s` and its siblings cover looks that change.

## Proposed API

```roc
Ui.dropdown(cells.album.signal(), {
	label: "Album",
	choices: cells.albums.signal().map(|albums| albums.map(|album| { key: album.id, label: album.title })),
	on_change: Engine.handle(|id| [cells.album.set(id)]),
})

Ui.slider(position, { label: "Position", range: length.map(|ms| { min: 0, max: ms }), on_input: seek })
```

`choices : Signal(ctx, List(Choice))`, `range : Signal(ctx, { min : I64, max : I64 })`, `step : Signal(ctx, I64)`, `warning` and `critical : Signal(ctx, LevelThreshold)`, `placeholder : Signal(ctx, Str)`. A fixed value is wrapped in `Engine.const`, and a literal string needs nothing. There is no second set of builders for fixed values.

## Behaviour

- **A key that has left the choices** shows no selection, as an unknown key does today. The app's cell keeps the key. If the choice returns, it is selected again.
- **The value is worked out from both signals.** The control receives an index, so `value` depends on the choices and the key, and one turn sends both. The choices go first.
- **A press names the choice that was shown.** `on_change` reads the current choices with the index. The turn that changed them has already changed the control, so they agree. An open menu keeps its items until it closes, so the host closes a tracking menu when its choices change, and sends no choice.
- **`tabs`** keeps the page of a tab that stays, and disposes of the page of one that leaves. `Engine.switch` takes its keys when it is built, so the page moves to an `Engine.each` of the one selected key.
- **A range that no longer holds the value** shows the nearest end and sends nothing. The app's value changes only when the user acts. `min` and `max` go as one attribute, so that the control never has a range the app did not give.
- **A drag in progress** goes on, within the new range.

Compare the choices before sending them. A write that leaves them equal sends nothing.

## Tests

- `tests/apps/builders`: change the choices, a range and a placeholder of each builder in the table. Check the selection, the focus and what VoiceOver reads.
- roc-star: for any lists of choices and any key, the index sent names that key in the new list or nothing.
- Host: a tracking menu whose choices change sends no choice. A slider whose range shrinks sends no input.
- Bench: a dropdown of 10, 100 and 1,000 choices, where one choice changes. The bytes sent may follow the number of choices. Changing only the selected key must send the same bytes at each size.

## Documentation

- `docs/ui.adoc`: the props of each builder, and what happens to a selection or a value that is no longer possible.
- `docs/controls.adoc`: a dropdown over loaded data.
- `docs/develop.adoc`, "Recover from common mistakes": remove the advice to use an `Engine.each` of buttons.
- Release notes: the props that became signals.

## Performance

- **What can grow:** The number of choices, and how often a range or a value changes, such as a position that follows playback.
- **Record:** The builders' specs for ordinary use, and a scenario in `bench/app` with 10, 100 and 1,000 choices that changes the key, one label and the whole list.
- **Expected cost:** A change of the key sends one index, at every size. A change of the choices sends the labels once. A write that leaves them equal sends nothing. A range that changes sends one attribute.
- **Look for:** The labels encoded or compared on each change of the key. The menu built again for equal choices. Two layout passes because the choices and the value arrive apart.
- **Queries:** `turns` (command bytes), `syncs`, `allocations`, and `compare` for the sizes.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Done when

- [ ] Each prop in the table can change while its control has the focus, and the control keeps it.
- [ ] No choice or value is sent that the user did not make.
- [ ] A control whose props do not change sends the same bytes as today, apart from the joined range.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
