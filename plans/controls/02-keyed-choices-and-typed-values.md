---
title: Identify a choice by key, and hand slider and choice handlers typed values
area: controls
kind: feature
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc (new), host/Views.swift, host/Spec.swift, tests/star/controls, docs/ui.adoc, docs/controls.adoc, docs/develop.adoc, docs/architecture-views.adoc, examples/todos, examples/starter, examples/*/src, tests/apps/builders, cli/Bundle.roc]
---

A dropdown, a segmented control and tabs take choices that each have a key and a label, so an app stores `"dark"` while the user reads "Dark", and two choices can show the same label. A slider's handler receives an `I64`. Today a choice is its title: `ChoiceProps.choices` is a `List(Str)` and `on_change` receives the chosen title (`platform/Ui.roc:579-587`), so renaming or translating a title changes what the app stores. The pop-up is filled with `addItems(withTitles:)` (`host/Views.swift:405`), which removes an existing item that has the same title. A slider's `on_input` is a `Handler(ctx)` that receives the number as text (`platform/Ui.roc:552-561`), and every app parses it.

The controls added by "Add Ui.toggle_switch, Ui.radio_group and a mixed state for checkboxes" and "Add Ui.stepper and Ui.level_indicator" use the same shapes, so this lands before them.

## Proposed API

```roc
## One choice of a dropdown, a segmented control, tabs or a radio group.
## `key` is what the app stores and is told; `label` is what the user reads.
Choice := { key : Str, label : Str }

## Choices whose keys are their labels: `Ui.choices(["Low", "Medium", "High"])`.
choices : List(Str) -> List(Choice)

## A choice among `choices`; `on_change` receives the chosen key.
ChoiceProps(ctx) := {
	choices : List(Choice),
	on_change : Handler(ctx),
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	size : ControlSize ?? Regular,
	width : Length ?? Auto,
	squeeze : Squeeze ?? Standard,
}

## A pop-up menu showing the choice whose key is `selected`. A key that no
## choice has shows nothing selected.
dropdown : Signal(ctx, Str), ChoiceProps(ctx) -> Elem(ctx)

## A slider over `range`; `on_input` receives the new value while it is dragged.
SliderProps(ctx) := {
	range : { min : I64, max : I64 },
	on_input : HandlerOf(ctx, I64),
	# enabled, size, width and squeeze as today
}
```

```roc
Ui.dropdown(
	cells.theme.signal(),
	{
		choices: [{ key: "system", label: "Match the system" }, { key: "dark", label: "Dark" }],
		on_change: Engine.handle(|key| [cells.theme.set(key)]),
	},
)
Ui.slider(cells.volume.signal(), { range: { min: 0, max: 100 }, on_input: Engine.handle(|n| [cells.volume.set(n)]) })
```

`segmented` keeps its signature and takes the new `ChoiceProps`. `TabsProps.choices` becomes a `List(Choice)`, and `page` receives the key (`platform/Ui.roc:596-617`).

`Choice` is the Windows type (`roc-native-windows/platform/Ui.roc:1444`). Windows passes choices as child elements (`Ui.options`, `roc-native-windows/platform/Ui.roc:1717-1739`) and reports a `Selection` of `NoSelection` or `Selected(key)`. Here the choices stay a prop, because the host already receives them as one attribute, and the selection stays a plain key, as it is today.

## Host work

The host never sees a key. `Ui.roc` sends the labels in the `choices` attribute, one a line as now (`host/Views.swift:537-540`), and sends `value` as the selected choice's position from 0, or `none`. The `change` event carries the chosen position as text, and `Ui.roc` turns it into the key with `from_payload_by`, the way `Ui.hover` decodes its word (`platform/Ui.roc:807`). A position outside the list is a crash that names it, as a malformed window is for `Ui.table_list` (`platform/Ui.roc:357`).

- The pop-up's `choices` case (`host/Views.swift:403-406`) adds an `NSMenuItem` for each label to the pop-up's `menu` itself. Apple's page for `addItems(withTitles:)` says each title should be unique and that the method removes an existing item with the same title. `value` selects by index (`host/Views.swift:407-408`).
- `selectSegment` (`host/Views.swift:542`) selects by index.
- `chose` and `segmentChanged` (`host/Views.swift:1067-1079`) send the index. They still put the engine's choice back before they dispatch.
- `slid` (`host/Views.swift:1062-1065`) is unchanged. It already sends a whole number as text, and `Ui.roc` now parses it.
- The `choose` step (`host/Spec.swift:236-255`) keeps finding a choice by its label and sends its index.

All of it runs on the main thread, in AppKit's action methods. `NSMenu` and `NSMenuItem` are already in `host/interfaces.json`, so the catalog doesn't change. Dumps keep printing labels (`host/Dump.swift:73-78`), so no recorded dump changes.

## Modelling

Quint: none. The host keeps no state for a choice beyond the `value` attribute it is sent. A user's choice is put back and dispatched in one action method, as today.

roc-star: the two new functions, position of a key and key at a position, move with the other value words into `platform/UiWords.roc`, a module with no effects that `Ui.roc` and the suites import. `UiWords` holds the words `Ui.roc` writes to the wire and reads from it, so it is bound to `Ui` and stays in `platform/`; it is no package's to hold. This issue starts `tests/star/controls/correctness.roc` with two targets.

- `choice-keys` generates a list of choices whose keys and labels come from a three-letter alphabet, so duplicates are common, and a key. It holds that the position of a key the list has is the first choice with that key, that the key at that position is the key asked for, that a key the list lacks gives `none`, and that every position below the length decodes.
- `whole-number-words` generates an `I64`, including both ends of its range, and holds that parsing the word the host would send gives the number back.

It starts `tests/star/controls/perf.roc` with one workload, `choice attributes`: encode the `choices` attribute and find the last key, for 16 to 4096 choices, with `max_growth: Linear`.

## Tests

The specs that use a slider, a dropdown or a segmented control pass unchanged, because steps and dumps name labels. The fixture `tests/apps/builders` gains a dropdown whose labels differ from its keys, beside a text that shows the selected key; its spec chooses a label and expects the key. The To-Do spec chooses "Active" and expects the open tasks alone. `Ui.roc` keeps `expect`s for the fixed cases: an empty list, a key that no choice has, two choices with one label.

## Documentation

- `docs/ui.adoc`, "Builders", "Props" and "Events" (reference): `Choice`, `Ui.choices` and the typed slider handler. The event rows at `docs/ui.adoc:507` and `docs/ui.adoc:509` say what each handler receives. It states that a key no choice has shows nothing selected, and that labels may repeat while keys should not, because the first matching key wins.
- `docs/controls.adoc` gains "Offer a choice and store its key" (how-to): give each choice a key, decode the key to a tag once in the handler, and keep the label free to change. Its code is To-Do's filter, and it links to the reference. In `docs/develop.adoc`, the item under "Recover from common mistakes" on a dropdown's fixed `choices` names `List(Choice)`.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): `value` is a position for a choice control.
- Release notes: "Breaking: `dropdown`, `segmented` and `tabs` take `List(Choice)` and report the chosen key; wrap a list of titles in `Ui.choices`. `slider`'s `on_input` receives an `I64`."

## Examples

Home: To-Do (`examples/todos`). Its segmented filter hands the handler a title, which the app looks up by name (`examples/todos/src/main.roc:115`). The choices get the keys `all`, `active` and `done`, and the handler decodes the key to the filter's tag once.

Music (`examples/starter`) is the second home. Its preset editor finds a layer's kind by its display name (`examples/starter/src/Editor.roc:79`, `122`). Each kind gets a key, so renaming a kind for display no longer changes which kind a choice picks.

What a reader learns from the new code: that a choice has an identity apart from its words. The comment beside To-Do's choices says the key is what the app stores and the label is what the user reads.

25 call sites in 9 files under `examples/` change in all. Most wrap their titles in `Ui.choices` and drop a number parse from a slider handler; those in screens that become fixtures change wherever the screens are when this lands. Music is among them, so `cli/Bundle.roc` is regenerated. No README changes.

## Open questions

- Should `selected` be a `Selection` of `NoSelection` or `Selected(key)`, as on Windows? I recommend the plain key. A pop-up, a segmented control and a radio group show a choice in normal use, and a key that matches nothing already means nothing is selected.
- Should `choices` follow a signal? I recommend keeping it constant here. The host already selects again when the attribute changes (`host/Views.swift:403-406`), and `from_payload_by` can read the current list, so `dropdown_s` can follow later with no host work.

## References

- `roc-native-windows/platform/Ui.roc:1444-1447` (`Choice`, `Selection`), `1454-1482` (`combo_box`, the Windows selection-only drop-down), `1308-1322` (typed slider handler)
- https://developer.apple.com/documentation/appkit/nspopupbutton/additems(withtitles:)
- https://developer.apple.com/documentation/appkit/nspopupbutton
- https://developer.apple.com/documentation/appkit/nssegmentedcontrol
