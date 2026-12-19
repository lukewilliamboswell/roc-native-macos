---
title: Identify a choice by key, and hand slider and choice handlers typed values
area: controls
kind: feature
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc (new), platform/test.roc, scripts/star.roc, host/window/Views.swift, host/driver/Spec.swift, tests/star/controls/ (new), docs/ui.adoc, docs/controls.adoc, docs/develop.adoc, docs/architecture-views.adoc, docs/conventions.adoc, docs/search-config.tsv, examples/todos, examples/starter, examples/*/src, tests/apps/builders, cli/Bundle.roc]
---

A dropdown, a segmented control, and tabs take choices that each have a key and a label, so an app stores `"dark"` while the user reads "Dark", and two choices can show the same label. A slider's handler receives an `I64`. Today a choice is its title: `ChoiceProps.choices` is a `List(Str)` and `on_change` receives the chosen title (`platform/Ui.roc:579-587`), so renaming or translating a title changes what the app stores. The pop-up is filled with `addItems(withTitles:)` (`host/window/Views.swift:405`), which removes an existing item with the same title. A slider's `on_input` is a `Handler(ctx)` that receives the number as text (`platform/Ui.roc:552-561`), so every app parses it.

The controls added by "Add Ui.toggle_switch, Ui.radio_group and a mixed state for checkboxes" and "Add Ui.stepper and Ui.level_indicator" use the same shapes, so this lands before them.

## Proposed API

```roc
## One choice of a dropdown, a segmented control, tabs, or a radio group.
## `key` is what the app stores and receives; `label` is what the user reads.
Choice := { key : Str, label : Str }

## Choices whose keys equal their labels: `Ui.choices(["Low", "Medium", "High"])`.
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
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	size : ControlSize ?? Regular,
	width : Length ?? AtLeast(220),
	squeeze : Squeeze ?? Standard,
}
```

Pure wire helpers live in `platform/UiWords.roc` (exposed in `platform/test.roc` for `tests/star/controls/`):

```roc
## Position of the first choice with `key`, or `NotFound` when absent.
choice_index : List(Choice), Str -> [Index(U64), NotFound]

## Key at 0-based `index`, or `IndexOutOfBounds` when out of range.
choice_key_at : List(Choice), U64 -> Try(Str, [IndexOutOfBounds({ index : U64, count : U64 })])

## Encode a selected key as a 0-based index word or `"none"`.
choice_value_word : List(Choice), Str -> Str

## Join choice labels on newlines, replacing `\n` and `\r` inside a label with spaces.
choice_labels_word : List(Choice) -> Str

## Decode a whole-number text payload from a slider, stepper, or level indicator.
parse_whole_number : Str -> Try(I64, [InvalidWholeNumber(Str)])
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

`segmented` keeps its signature and takes the new `ChoiceProps`. `TabsProps.choices` becomes `List(Choice)`, and `page` receives the key (`platform/Ui.roc:596-617`), passing `props.choices.map(|c| c.key)` to `Engine.switch`. When `range.min > range.max` on `slider`, `Ui.roc` normalizes `effective_max = if (range.max < range.min) range.min else range.max` before writing `"max"` so AppKit never receives `minValue > maxValue`.

`Choice` matches the Windows type (`roc-native-windows/platform/Ui.roc:1444`). Windows passes choices as child elements (`Ui.options`, `roc-native-windows/platform/Ui.roc:1717-1739`) and reports `NoSelection`/`Selected(key)`. Here choices stay a prop because the host already receives them as one attribute, and selection stays a plain `Str` key.

## Host work

All host work runs `@MainActor` on the main thread (`host/window/Views.swift` and `host/driver/Spec.swift`, or under `host/elements/` once the `ElementKind` split lands).

The host never sees a key. `Ui.roc` sends normalized labels (`choice_labels_word`) in `choices`, one per line, and sends `value` as the 0-based index of the first matching key (`choice_value_word`) or `"none"`. The `change` event carries the chosen 0-based index as decimal text, and `Ui.roc` decodes it via `from_payload_by` + `choice_key_at`. If the host ever sends an unparseable or out-of-range index, `Ui.roc` crashes naming the builder (`"Ui.dropdown: host sent invalid choice index ..."`), matching `Ui.table_list` (`platform/Ui.roc:357`). Similarly, if `slid(_:)` sends a non-integer string, `Ui.roc` crashes naming `Ui.slider`.

- Pop-up (`ui-dropdown`): `choices` clears `popup.menu` (`removeAllItems()`) and adds one `NSMenuItem(title: label, action: nil, keyEquivalent: "")` per label directly to `popup.menu` (avoiding `addItems(withTitles:)`, which deduplicates identical titles). `value` parses a non-negative `Int` index (or `"none"` -> `-1`; anything else is `fatal`) and calls `popup.selectItem(at:)` (clamping out-of-bounds to `-1`). `chose(_:)` reads `sender.indexOfSelectedItem`, restores the engine's index, and dispatches `String(index)` if `index >= 0`.
- Segmented (`ui-segmented`): `value` parses `"none"` or index `i`; `selectSegment` sets `selectedSegment` to `i` when `0 <= i < segmentCount`, else `-1`. `segmentChanged(_:)` reads `sender.selectedSegment`, restores the engine's index, and dispatches `String(index)` if `>= 0`.
- Slider (`ui-slider`): `min` and `max` clamp `maxValue >= minValue`. `slid(_:)` guards `sender.doubleValue.isFinite`, clamps to `[minValue, maxValue]`, rounds, and converts to `Int64` safely (avoiding Swift `Int(Double)` overflow when `min`/`max` exceeds `2^53` or approaches `Int64.max`).
- Spec (`host/driver/Spec.swift`): `choose` finds the matching label index in `Host.choices(n.attrs["choices"])` (picking the first occurrence if labels repeat) and selects by index before calling `chose` / `segmentChanged`.

No new symbol joins `host/interfaces.json` (`NSMenu` and `NSMenuItem` are already present). Dumps (`host/driver/Dump.swift`) continue printing labels, so no recorded dump changes.

## Modelling

Quint: none. The host holds no state beyond the `value` attribute it was sent; a selection is restored and dispatched inside one `@MainActor` action method.

roc-star: pure encoding/decoding moves to `platform/UiWords.roc` (exported in `platform/test.roc`). Register `"controls"` in `scripts/star.roc`'s `star_families` and `docs/conventions.adoc`. Start `tests/star/controls/correctness.roc` with two targets:

- `choice-keys`: generates a list of `Choice` values (including empty lists, duplicate keys, duplicate labels, and labels containing `\n` and `\r`) and a key. Asserts `choice_index` returns the index of the first matching key or `NotFound`; `choice_key_at` round-trips every valid index and rejects `>= len`; `choice_labels_word` produces as many lines as choices without embedded newlines.
- `whole-number-words`: generates `I64` across its full range (keeping `0`, `I64.min`, `I64.max`) and non-numeric strings (`""`, `"abc"`, `"nan"`, `"1.5"`, `"99999999999999999999"`). Asserts `parse_whole_number(n.to_str()) == Ok(n)` and invalid strings return `Err(InvalidWholeNumber(...))`.

Start `tests/star/controls/perf.roc` with `Bench.workload` `choice attributes` (encoding `choices` and looking up the last key across 16 to 4096 choices, `max_growth: Linear`).

## Tests

- Top-level `expect`s (with `##` doc comments) in `platform/UiWords.roc` covering empty `choices`, duplicate keys, duplicate labels, newline sanitization, `choice_key_at` bounds, and valid/invalid `parse_whole_number`.
- Existing slider, dropdown, and segmented specs pass unchanged.
- `tests/apps/builders` adds a dropdown whose labels differ from its keys (including two choices with the same label) beside a `Ui.text` showing the selected key; its spec chooses a label and asserts the key.
- To-Do's spec chooses `"Active"` and asserts only open tasks remain.

## Documentation

- `docs/ui.adoc`, "Builders", "Props", and "Events" (reference): `Choice`, `Ui.choices`, `ChoiceProps`, `TabsProps`, and `SliderProps` (`HandlerOf(ctx, I64)`). State that an unmatched key shows nothing selected, duplicate labels are allowed, duplicate keys resolve to the first match, and `range.min > range.max` clamps `max` up to `min`.
- `docs/controls.adoc`: add "Offer a choice and store its key" (how-to, against To-Do with `// spec:` and `include::`): give each choice a stable key, decode the key to a tag once in `on_change`, and keep display labels free to change. Update `docs/develop.adoc` ("Recover from common mistakes") to name `List(Choice)`.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): document index-based `value` and `change` payloads for `ui-dropdown` and `ui-segmented`.
- `docs/conventions.adoc`, "The check gate": add `"controls"` to the roc-star families list.
- `docs/search-config.tsv`: add `term` rows for `Ui.Choice` and `Ui.choices`.
- Release notes: "Breaking: `dropdown`, `segmented` and `tabs` take `List(Choice)` and report the chosen key; wrap a list of titles in `Ui.choices`. `slider`'s `on_input` receives an `I64`."

## Examples

Home: To-Do (`examples/todos`). Its segmented filter (`examples/todos/src/main.roc:115`) uses keys `"all"`, `"active"`, and `"done"`, decoding directly to its filter tag.

Second home: Music (`examples/starter`), in `Editor.roc:79, 122`, where layer kinds get stable keys independent of display names. Because Music changes, regenerate `cli/Bundle.roc` with `blueprint run check -- tool --update`.

Twenty-five call sites across 9 example/fixture files update to `Ui.choices` or `I64` slider handlers (updating screens in `examples/` or `tests/apps/` depending on fixture move order). No README changes.

## Decisions

- **Keep `selected` as a plain `Str` key**: Keep `Signal(ctx, Str)` rather than wrapping in a `Selection` tag; an unmatched key already renders unselected, matching normal macOS pop-ups and segmented controls.
- **Keep `choices` static on `ChoiceProps`**: Keep `choices : List(Choice)` static here rather than introducing a `Signal(ctx, List(Choice))`; dynamic choice lists (`dropdown_s`) can be added later with no wire change since the host already re-selects `value` whenever `choices` changes.

## Acceptance Criteria

- [ ] `platform/Ui.roc` updates `Choice`, `choices`, `ChoiceProps`, `TabsProps`, and `SliderProps` (`HandlerOf(ctx, I64)`), and `platform/UiWords.roc` (exposed in `platform/test.roc`) implements `choice_index`, `choice_key_at`, `choice_value_word`, `choice_labels_word`, and `parse_whole_number` with `##`-documented `expect`s.
- [ ] Host (`host/window/Views.swift`, `host/driver/Spec.swift`) populates `NSPopUpButton` menus with `NSMenuItem` (preserving duplicate labels), selects and dispatches by 0-based index, guards `NSSlider` `min <= max` and safe `Int64` rounding, and passes `choose` specs.
- [ ] `tests/star/controls/{correctness,perf}.roc` are wired into `scripts/star.roc` (`star_families`) and verify `choice-keys`, `whole-number-words`, and `Linear` `choice attributes` growth.
- [ ] All 25 call sites across `examples/` and `tests/apps/` are updated, `cli/Bundle.roc` is regenerated, To-Do and `tests/apps/builders` specs pass with zero unrequested dump changes, and `docs/{ui,controls,develop,architecture-views,conventions}.adoc` and `docs/search-config.tsv` are updated.
- [ ] `blueprint run check` passes.

## References

- `roc-native-windows/platform/Ui.roc:1444-1447` (`Choice`, `Selection`), `1454-1482` (`combo_box`, the Windows selection-only drop-down), `1308-1322` (typed slider handler)
- https://developer.apple.com/documentation/appkit/nspopupbutton/additems(withtitles:)
- https://developer.apple.com/documentation/appkit/nspopupbutton
- https://developer.apple.com/documentation/appkit/nssegmentedcontrol
