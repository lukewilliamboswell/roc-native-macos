---
title: Add Ui.toggle_switch, Ui.radio_group and a mixed state for checkboxes
area: controls
kind: feature
size: M
depends_on: ["Identify a choice by key, and hand slider and choice handlers typed values", "Locate every kind of control in a spec, and aim `choose` and `files` at one", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, host/window/Views.swift, host/driver/Dump.swift, host/driver/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, tests/star/controls/, docs/ui.adoc, docs/lists.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/search-config.tsv, examples/todos, tests/apps/builders]
---

An author can show a setting as a switch, offer a few exclusive choices as radio buttons, and show a "select all" checkbox with a dash when only some of its items are checked. Today the only two-state control is `Ui.checkbox`, whose `checked` is a `Signal(ctx, Bool)` (`platform/Ui.roc:526-534`), and the host reads its attribute as on or off (`host/window/Views.swift:448-449`). The only choice controls are `dropdown` and `segmented` (`platform/Ui.roc:589-595`). `makeView` has no case for a switch or a radio group (`host/window/Views.swift:195-293`).

## Proposed API

```roc
## A switch; `on_change` receives its new state.
ToggleSwitchProps(ctx) := {
	checked : Signal(ctx, Bool),
	on_change : HandlerOf(ctx, Bool),
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	size : ControlSize ?? Regular,
}

## A switch named `label` to VoiceOver and to specs. It draws no text of
## its own: put a `Ui.text` beside it.
toggle_switch : Signal(ctx, Str), ToggleSwitchProps(ctx) -> Elem(ctx)

## What an aggregate checkbox shows.
CheckState : [Unchecked, Checked, Mixed]

## The state for `items`: `Checked` when every one is `Bool.True`,
## `Unchecked` when none is or the list is empty, otherwise `Mixed`.
check_state : List(Bool) -> CheckState

## A checkbox that stands for several items. Derive `state` from them;
## `on_change` receives `Bool.True` from `Unchecked` or `Mixed` and
## `Bool.False` from `Checked`, to apply to all of them.
AggregateCheckboxProps(ctx) := {
	state : Signal(ctx, CheckState),
	on_change : HandlerOf(ctx, Bool),
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	size : ControlSize ?? Regular,
}

## A checkbox titled `title` that can show a dash.
aggregate_checkbox : Signal(ctx, Str), AggregateCheckboxProps(ctx) -> Elem(ctx)

## Radio buttons, one per choice; `on_change` receives the chosen key.
RadioGroupProps(ctx) := {
	label : Signal(ctx, Str),
	choices : List(Choice),
	on_change : Handler(ctx),
	direction : [Vertical, Horizontal] ?? Vertical,
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	size : ControlSize ?? Regular,
}

## Radio buttons showing the choice whose key is `selected`.
radio_group : Signal(ctx, Str), RadioGroupProps(ctx) -> Elem(ctx)
```

Pure wire helpers live in `platform/UiWords.roc`:

```roc
check_state_word : CheckState -> Str
parse_check_state : Str -> Try(CheckState, [InvalidCheckState(Str)])
```

```roc
Ui.aggregate_checkbox("Mark all as done", { state: todos.map(|items| Ui.check_state(items.map(|t| t.done))), on_change: Engine.handle(|done| [cells.todos.update(|table| mark_all(table, done))]) })

Ui.radio_group(cells.method.signal(), { label: "Method", choices: Ui.choices(["GET", "HEAD"]), on_change: Engine.handle(|key| [cells.method.set(key)]) })
```

`toggle_switch`, `aggregate_checkbox`, and `CheckState` keep their Windows names and props (`roc-native-windows/platform/Ui.roc:1269-1305`), with `check_state` added to derive `CheckState`. Because `NSSwitch` draws no text label, `toggle_switch`'s first argument is its accessible name only. `radio_group` follows `ChoiceProps` (`dropdown`/`segmented`) rather than per-radio `enabled` signals. `radio_group` uses `choice_labels_word` and `choice_value_word` from `UiWords` and crashes naming `Ui.radio_group` if the host returns an out-of-range index.

## Host work

All three element kinds run `@MainActor` on the main thread (`host/window/Views.swift`, `host/driver/Dump.swift`, `host/driver/Spec.swift`, or per-kind files under `host/elements/` once the `ElementKind` split lands).

- `ui-switch` (`NSSwitch`): attributes `checked` (`"true"`/`"false"`, own `applyAttr` case because `NSSwitch` is an `NSControl` rather than an `NSButton`), `label` (`paintOnly` -> `setAccessibilityLabel`), `size`, and `enabled`. Action `switched(_:)` reads `sender.state == .on`, restores the engine's `checked` state, and dispatches `change` with the boolean flag.
- `ui-checkbox` (mixed state): `checked` accepts `"mixed"` beside `"true"` and `"false"` (anything else is `fatal`). Because AppKit coerces `.mixed` to `.on` unless `allowsMixedState` is already true, set `button.allowsMixedState = (value == "mixed")` *before* assigning `button.state = .mixed` (or `.on` / `.off`). `toggled(_:)` ignores AppKit's state transition and computes `let next = (n.attrs["checked"] != "true")`, restoring the engine's state (`.on`/`.off`/`.mixed`) before dispatching `change` (`Engine.on_checked`).
- `ui-radio-group` (`RadioGroup` `NSStackView` subclass): builds one `NSButton(radioButtonWithTitle:target:action:)` per line of `choices` (empty `choices` yields zero radio buttons cleanly), sets `orientation` from `direction` (`"vertical"`/`"horizontal"`, `fatal` otherwise), propagates `enabled` and `size` to every child radio button, sets `accessibilityRole = .radioGroup` and `accessibilityLabel` from `label`, and selects index `value` (`"none"` or out-of-range leaves all buttons `.off`). Clicking a button restores all buttons to the engine's index and dispatches `change` with the clicked 0-based index string.

Catalog (`host/interfaces.json`): add `_OBJC_CLASS_$_NSSwitch` and `_NSAccessibilityRadioGroupRole` in AppKit (`/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit`) with Apple developer documentation as evidence (`_OBJC_CLASS_$_NSStackView`, `_OBJC_METACLASS_$_NSStackView`, and `_OBJC_CLASS_$_NSButton` are already present).

`host/driver/Dump.swift` prints `(switch "Wi-Fi" :checked #t)`, `(checkbox "Mark all as done" :checked mixed)`, and `(radio-group "Method" :items ("GET" "HEAD") :selected "GET")` (with `:enabled #f` when disabled).

## Modelling

Quint: none. Each control renders the last attribute received, restores engine state, and dispatches synchronously inside one `@MainActor` action.

roc-star: `tests/star/controls/correctness.roc` adds target `check-states`: generates `List(Bool)` up to 64 items and arbitrary strings, verifying `check_state` returns `Checked` iff non-empty and all true, `Unchecked` iff empty or none true, and `Mixed` otherwise; `parse_check_state(check_state_word(s)) == Ok(s)` and invalid strings return `Err(InvalidCheckState(...))`; and applying the host request (`next = state != Checked`) uniformly to a non-empty list yields `Checked` after `True` and `Unchecked` after `False`, never `Mixed`. `tests/star/controls/perf.roc` adds workload `check states` over 16 to 4096 items with `max_growth: Linear`.

## Tests

Spec grammar, in `cli/Spec.roc` (copied byte-identically to `scripts/src/Spec.roc`):

- `(switch "Wi-Fi")` and `(radio-group "Method")` locate by `label` (plus `(kind)` and `(kind K)` forms).
- `(toggle LOC)` and `(expect-checked LOC true|false|mixed)` support `ui-switch` and `ui-checkbox` (including `mixed` on `ui-checkbox`; `expect-checked ... mixed` on `ui-switch` or `ui-disclosure` is valid syntax checking `find`'s `|checked` value).
- `(choose (radio-group "Method") "HEAD")` uses the aimed `choose` form, and `(expect-text (radio-group "Method") "HEAD")` reads the selected label via `Host.shown`.
- `ui-switch` joins `Host.controls`; `ui-radio-group` (`NSStackView`, not `NSControl`) checks `n.attrs["enabled"] == "false"` (or child radio buttons' `isEnabled`) in `find` so `expect-disabled` works on radio groups as well.
- Specs: To-Do checks one task, expects `mixed`, toggles "Mark all as done", and expects all tasks checked. `tests/apps/builders` covers an enabled and disabled switch, vertical and horizontal radio groups (including unmatched key / empty selection), and an aggregate checkbox across all three states.

## Documentation

- `docs/ui.adoc`, "Builders", "Props", and "Events" (reference): `toggle_switch`, `aggregate_checkbox`, `CheckState`, `check_state`, `radio_group`, `RadioGroupProps`. State that `toggle_switch` renders no visible label, `aggregate_checkbox` sends `Bool.True`/`Bool.False` (never `Mixed`), unmatched keys leave all radio buttons unselected, and what VoiceOver reads for each.
- `docs/lists.adoc`: add "Act on every row at once" (how-to, against To-Do with `// spec:` and `include::`): compute `CheckState` via `Ui.check_state` and update all rows in `on_change`.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): add `ui-switch`, `ui-radio-group`, and `mixed` for `checked`.
- `docs/specs.adoc`, "Locators", "Steps", and "Expectations" (reference): `(switch ...)`, `(radio-group ...)`, and `mixed`.
- `docs/search-config.tsv`: add `term` rows for `Ui.toggle_switch`, `Ui.aggregate_checkbox`, `Ui.check_state`, `Ui.CheckState`, and `Ui.radio_group`.
- Release notes: "New: `Ui.toggle_switch`, `Ui.radio_group`, `Ui.aggregate_checkbox`."

## Examples

Home for `aggregate_checkbox`: To-Do (`examples/todos`), adding "Mark all as done" derived via `Ui.check_state` above the list. Home for `toggle_switch`: Stopwatch (`examples/stopwatch`, "Chime at zero" on Timer tab). Home for `radio_group`: Harbourline (`examples/business-dashboard`, incident response). Each example use is written by whichever plan lands second; `tests/apps/builders` covers all three immediately. No README changes.

## Decisions

- **Keep `toggle_switch` label-free visually**: Follow `NSSwitch` directly and compose an adjacent `Ui.text` in an `Ui.hstack` (leading text, trailing switch) rather than baking a label into the control.
- **Keep `RadioGroupProps.choices` uniform (`List(Choice)`)**: Omit per-radio `enabled` signals so `radio_group` shares `ChoiceProps`'s exact choice shape and swaps cleanly with `dropdown` or `segmented`.

## Acceptance Criteria

- [ ] `platform/Ui.roc` exports `ToggleSwitchProps`, `toggle_switch`, `CheckState`, `check_state`, `AggregateCheckboxProps`, `aggregate_checkbox`, `RadioGroupProps`, and `radio_group`, and `platform/UiWords.roc` implements `check_state_word` and `parse_check_state` with `##`-documented `expect`s.
- [ ] Host implements `ui-switch`, `ui-checkbox` (`allowsMixedState` set before `.mixed`, `next = checked != "true"`), and `ui-radio-group` (`NSStackView` + `.radioGroup` accessibility role + child `enabled`/`size`) under `@MainActor`.
- [ ] `host/interfaces.json` adds `_OBJC_CLASS_$_NSSwitch` and `_NSAccessibilityRadioGroupRole` with AppKit Apple documentation evidence.
- [ ] `tests/star/controls/{correctness,perf}.roc` verify `check-states` and `Linear` `check states` growth; `cli/Spec.roc` (`scripts/src/Spec.roc`), `host/driver/Dump.swift`, and `host/driver/Spec.swift` support `(switch ...)`, `(radio-group ...)`, `mixed`, and `expect-disabled` on radio groups.
- [ ] To-Do and `tests/apps/builders` specs pass, `docs/{ui,lists,architecture-views,specs}.adoc` and `docs/search-config.tsv` are updated, and `blueprint run check` passes.

## References

- `roc-native-windows/platform/Ui.roc:1269-1305`, `1510-1541`; `roc-native-windows/docs/ui.adoc`, "Default actions and mixed check boxes"
- https://developer.apple.com/documentation/appkit/nsswitch
- https://developer.apple.com/documentation/appkit/nsbutton/allowsmixedstate
- https://developer.apple.com/documentation/appkit/nsbutton/init(radiobuttonwithtitle:target:action:)
- https://developer.apple.com/documentation/appkit/nsmatrix
- https://developer.apple.com/documentation/appkit/nsaccessibility-swift.struct/role/radiogroup
