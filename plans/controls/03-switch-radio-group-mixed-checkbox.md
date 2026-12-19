---
title: Add Ui.toggle_switch, Ui.radio_group and a mixed state for checkboxes
area: controls
kind: feature
size: M
depends_on: ["Identify a choice by key, and hand slider and choice handlers typed values", "Locate every kind of control in a spec, and aim `choose` and `files` at one", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, host/Views.swift, host/Dump.swift, host/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, tests/star/controls, docs/ui.adoc, docs/lists.adoc, docs/architecture-views.adoc, docs/specs.adoc, examples/todos, tests/apps/builders]
---

An author can show a setting as a switch, offer a few exclusive choices as radio buttons, and show a "select all" checkbox with a dash when only some of its items are checked. Today the only two-state control is `Ui.checkbox`, whose `checked` is a `Signal(ctx, Bool)` (`platform/Ui.roc:526-534`), and the host reads its attribute as on or off (`host/Views.swift:448-449`). The only choice controls are `dropdown` and `segmented` (`platform/Ui.roc:589-595`). `makeView` has no case for a switch or a radio group (`host/Views.swift:195-293`).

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

## The state for `items`: `Checked` when every one is, `Unchecked` when
## none is or the list is empty, otherwise `Mixed`.
check_state : List(Bool) -> CheckState

## A checkbox that stands for several items. Derive `state` from them;
## `on_change` receives `True` from `Unchecked` or `Mixed` and `False` from
## `Checked`, to apply to all of them.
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

```roc
Ui.aggregate_checkbox("Mark all as done", { state: todos.map(|items| Ui.check_state(items.map(|t| t.done))), on_change: Engine.handle(|done| [cells.todos.update(|table| mark_all(table, done))]) })

Ui.radio_group(cells.method.signal(), { label: "Method", choices: Ui.choices(["GET", "HEAD"]), on_change: Engine.handle(|key| [cells.method.set(key)]) })
```

`toggle_switch`, `aggregate_checkbox` and `CheckState` keep their Windows names and props (`roc-native-windows/platform/Ui.roc:1269-1305`). `check_state` is new: Windows leaves the derivation to each app. The switch differs in one way: the Windows control draws its title, and `NSSwitch` has none, so the first argument here is the accessible name only. `checked` stays a `Bool`, as `checkbox` has it on both platforms.

`radio_group` differs from Windows, where the group takes a list of `Radio` values that each have a label signal and an `enabled` signal (`roc-native-windows/platform/Ui.roc:1510-1541`). Here it has the shape of `dropdown` and `segmented`, the selected key first and `choices` in the props, so an author can swap one for another. A radio that is disabled on its own is left out.

## Host work

Three element names, all handled on the main thread.

`ui-switch` is an `NSSwitch` whose action is a new `switched(_:)`. It reads the new state, puts the engine's state back as `toggled` does (`host/Views.swift:1054-1060`), and dispatches `change` with the flag. Its `checked` attribute needs its own `applyAttr` case, because the existing one matches `NSButton` (`host/Views.swift:448`) and `NSSwitch` is an `NSControl`. The shared `size` and `enabled` cases apply to it (`host/Views.swift:471-480`). The `label` attribute sets `setAccessibilityLabel`. Apple documents that the switch sends its action on a click, a drag or the keyboard.

`ui-checkbox` gains a third word for `checked`, `mixed`. The host sets `allowsMixedState` and the `.mixed` state for it. `toggled` stops reading the state AppKit moved the button to, which for a three-state button can be the dash, and computes the request from the engine's attribute: `true` unless the attribute is `true`. A plain checkbox gets the answer it gets today. The event stays a Bool, so `Engine.on_checked` serves both builders.

`ui-radio-group` is a host subclass of `NSStackView` that holds one `NSButton(radioButtonWithTitle:target:action:)` per label of its `choices` attribute. `value` is the selected position or `none`, as in "Identify a choice by key, and hand slider and choice handlers typed values". The action puts every button back to the engine's choice and dispatches `change` with the clicked position. Apple states on the `NSMatrix` page that radio buttons sharing a superview and an action form a group. The group's view sets the radio group role and the `label`, so VoiceOver is given the group's name before each button's title and state.

The catalog gains `_OBJC_CLASS_$_NSSwitch` and `_NSAccessibilityRadioGroupRole`, both in AppKit. `NSStackView`'s class and metaclass are already there.

`host/Dump.swift` prints `(switch "Wi-Fi" :checked #t)`, `:checked mixed` for a dash (`host/Dump.swift:80`), and `(radio-group "Method" :items ("GET" "HEAD") :selected "GET")` in the form a segmented control has (`host/Dump.swift:75-78`).

The line references here are to today's layout. Once "Give each element kind one file for its view, attributes and events" and "Move each element kind's dump and spec steps beside its view" have landed, each element in this issue is one file under `host/elements/`.

## Modelling

Quint: none. Each of the three controls shows the attribute it was last sent and keeps no state of its own; a click is put back and dispatched inside one action method, on the main thread, with nothing to interleave. The aggregate checkbox's request is a function of the attribute alone.

roc-star: `tests/star/controls/correctness.roc` gains the target `check-states`. It generates a list of `Bool`s of up to 64 items. It holds that `check_state` is `Checked` exactly when the list is non-empty and all true, and `Unchecked` exactly when none is true; that the `CheckState` word decodes back to the same tag; and that the request the host is specified to send (`True` unless `Checked`), applied to every item of a non-empty list, gives a list whose state is `Checked` after `True` and `Unchecked` after `False`, never `Mixed`. The radio group adds no target: its position and key functions are the ones `choice-keys` covers. `tests/star/controls/perf.roc` gains the workload `check states`, over 16 to 4096 items, with `max_growth: Linear`.

## Tests

Spec grammar, in `cli/Spec.roc` and its copy:

- `(switch "Wi-Fi")` and `(radio-group "Method")` locate by label. `(checkbox "Mark all as done")` already locates by title.
- `(toggle LOC)` and `(expect-checked LOC true)` accept a switch. `expect-checked` accepts `mixed` (`cli/Spec.roc:790`), and the host's `find` step reports it (`host/Spec.swift:330`).
- `(choose (radio-group "Method") "HEAD")` uses the aimed form of `choose`, and `(expect-text (radio-group "Method") "HEAD")` reads the selected label through `Host.shown` (`host/Spec.swift:483-493`).
- `ui-switch` and `ui-radio-group` join `Host.controls` (`host/Spec.swift:351`) for `expect-disabled`.

A step calls the same action method a click does, so no spec needs a pointer. The To-Do spec checks one task, expects `mixed`, toggles the aggregate checkbox and expects every task done. The fixture `tests/apps/builders` has a switch, a disabled switch, and a vertical and a horizontal radio group; its spec toggles and chooses each.

## Documentation

- `docs/ui.adoc`, "Builders", "Props" and "Events" (reference): rows for the three. It says a switch draws no title, that an aggregate checkbox never reports `Mixed`, that a key no choice has leaves every radio off, and what VoiceOver is given for each, as "Write the accessibility chapter and the contract every builder must meet" asks.
- `docs/lists.adoc` gains "Act on every row at once" (how-to): compute a `CheckState` from the rows with `Ui.check_state`, and set every row in the handler. Its code is To-Do's, and it links to the reference.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): three rows, and the `mixed` word for `checked`.
- `docs/specs.adoc`, "Locators", "Steps" and "Expectations" (reference): the two locators and `mixed`.
- Release notes: "New: `Ui.toggle_switch`, `Ui.radio_group`, `Ui.aggregate_checkbox`."

## Examples

Home for the aggregate checkbox: To-Do (`examples/todos`). It gains "Mark all as done" above the list, which shows a dash while some tasks are open. The app already has a checkbox on each row (`examples/todos/src/main.roc:167`).

What a reader learns from the new code: that state which follows from a list is computed and never stored. The checkbox's state is `Ui.check_state` over the rows, and the comment beside it says why the store has no cell for it.

The switch's home is Stopwatch (`examples/stopwatch`): the Timer tab's "Chime at zero" setting, with the text at the leading edge of its row and the switch at the trailing edge. The radio group's home is Harbourline (`examples/business-dashboard`), where it chooses the response to a week's incident. Those parts of the two apps are built by "Play short sounds over the playback session" and "Add Harbourline, the one example that reads data from plots, maps and tables", so the second of each pair to land writes the use. This issue covers both controls in the fixture `tests/apps/builders`. No README changes.

## Open questions

- Should `toggle_switch` draw a title, to match Windows? I recommend no. AppKit's switch has no title, and macOS settings put the text at the leading edge of the row and the switch at the trailing edge, which a stack already does.
- Should a single radio be able to be disabled? I recommend no. No app here needs it, and it would add a per-choice attribute to a control that otherwise shares `ChoiceProps`' shape.

## References

- `roc-native-windows/platform/Ui.roc:1269-1305`, `1510-1541`; `roc-native-windows/docs/ui.adoc`, "Default actions and mixed check boxes"
- https://developer.apple.com/documentation/appkit/nsswitch
- https://developer.apple.com/documentation/appkit/nsbutton/allowsmixedstate
- https://developer.apple.com/documentation/appkit/nsbutton/init(radiobuttonwithtitle:target:action:)
- https://developer.apple.com/documentation/appkit/nsmatrix
- https://developer.apple.com/documentation/appkit/nsaccessibility-swift.struct/role/radiogroup
