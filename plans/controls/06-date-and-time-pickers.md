---
title: Add Ui.date_picker and Ui.time_picker with roc-time's dates and times
area: controls
kind: feature
size: L
depends_on: ["Name packages in the platform and document how an app uses one", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate", "Polish todos into a to-do list a person would keep"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Views.swift, host/Pickers.swift (new), host/Dump.swift, host/Spec.swift, host/interfaces.json, models/date_picker.qnt (new), host/tests/DatePickerModelTests.swift (new), cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/controls.adoc, docs/architecture-views.adoc, docs/conventions.adoc, docs/specs.adoc, examples/todos, tests/apps/builders]
---

An author can ask for a calendar date or a time of day with the system's date picker, and holds the answer as roc-time's `GregorianDate` or `ClockTime`, a value with no time zone attached. Today the platform has no date or time control: `platform/Ui.roc` has no builder for one (`platform/Ui.roc:29-53`), `makeView` has no case (`host/Views.swift:195-293`), and `NSDatePicker` is not in `host/interfaces.json`.

The platform defines no date or time type. Dates, their checks and their arithmetic are roc-time's, and the platform takes its types: "Name packages in the platform and document how an app uses one" names roc-time in `platform/main.roc`, and an app that shows a picker names the same release in its own header.

## Proposed API

```roc
import time.GregorianDate
import time.ClockTime

## An inclusive bound on the dates a picker accepts.
DateLimit : [NoLimit, Limit(GregorianDate)]

## How a picker is drawn (NSDatePicker.Style): a field with a stepper, a
## bare field, or a month calendar.
DatePickerStyle : [FieldAndStepper, Field, Calendar]

DatePickerProps(ctx) := {
	label : Signal(ctx, Str),
	on_change : HandlerOf(ctx, GregorianDate),
	min : Signal(ctx, DateLimit) ?? Engine.const(NoLimit),
	max : Signal(ctx, DateLimit) ?? Engine.const(NoLimit),
	style : DatePickerStyle ?? FieldAndStepper,
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	size : ControlSize ?? Regular,
}

## A date picker showing `value`, in the user's calendar and locale. It
## shows years 1583 to 9999, and a date outside them as the nearest it has.
date_picker : Signal(ctx, GregorianDate), DatePickerProps(ctx) -> Elem(ctx)

TimePickerProps(ctx) := {
	label : Signal(ctx, Str),
	## Receives whole seconds, or whole minutes with `Minutes`.
	on_change : HandlerOf(ctx, ClockTime),
	precision : [Minutes, Seconds] ?? Minutes,
	style : [FieldAndStepper, Field, Clock] ?? FieldAndStepper,
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	size : ControlSize ?? Regular,
}

time_picker : Signal(ctx, ClockTime), TimePickerProps(ctx) -> Elem(ctx)
```

```roc
Ui.date_picker(todo.map(|t| t.due), { label: "Due date", min: today.map(Limit), on_change: todo.set_value(|was, due| { ..was, due }) })
```

A `GregorianDate` is already a real date and a `ClockTime` a real time (`roc-time/package/GregorianDate.roc:250`, `roc-time/package/ClockTime.roc:99`), so the builders check nothing. The two types are wider than the control in two places.

- A `GregorianDate` holds any year (`roc-time/package/GregorianDate.roc:43`). The picker shows 1583 to 9999, because Apple documents that its Gregorian calendar switches to the Julian one before 15 October 1582, and from 1583 the two agree. A value outside that span shows as the nearest date in it and sends no event, as a value outside `min` and `max` does. The app's value stays what it was until the user picks.
- A `ClockTime` holds microseconds (`roc-time/package/ClockTime.roc:20`). The picker shows the value's hours, minutes and seconds and drops the fraction. A change answers whole seconds, and whole minutes when `precision` is `Minutes`.

Windows defines `CivilDate` and `CivilTime` in its platform (`roc-native-windows/platform/Ui.roc:1544-1574`, `1640-1673`), and here they are roc-time's types. `DateLimit` keeps its Windows name (`roc-native-windows/platform/Ui.roc:1577-1580`). Three more things differ.

- The builders are `date_picker` and `time_picker`, after `NSDatePicker`. Windows calls them `date_field` and `time_field`.
- The value is always a date. `NSDatePicker` has no empty state, so there is no `NoDate` or `NoTime` (`roc-native-windows/platform/Ui.roc:1577`, `1676`). An app with an optional date puts a checkbox beside the picker and disables the picker while it is unchecked.
- The picker follows the user's settings for the first day of the week and the 12 or 24-hour clock. Windows' `first_day_of_week`, `use_24_hour`, `is_date_disabled`, `show_today` and `show_clear` have no prop here.

## Host work

`ui-date-picker` and `ui-time-picker` are both an `NSDatePicker`, in a new `host/Pickers.swift`. The date one shows `.yearMonthDay`; the time one shows `.hourMinute` or `.hourMinuteSecond` by its `precision` attribute. `style` maps to `textFieldAndStepper`, `textField` and `clockAndCalendar`.

The wire carries ISO text. `value` is `2028-02-29` or `09:15:00`; `min` and `max` are a date or `none`; the `change` event's text is the new value in the same form. `Ui.roc` writes the attributes with `GregorianDate.to_text` and `ClockTime.to_text` and decodes the event with `parse` (`roc-time/package/GregorianDate.roc:111`, `235`; `roc-time/package/ClockTime.roc:48`, `55`). A `parse` that refuses the host's text is a crash that names the builder and the text, as a malformed window is for `Ui.table_list` (`platform/Ui.roc:357`). `to_text` writes a year above 9999 with a sign and a time's microseconds as a fraction; the host reads both, shows the first clamped and drops the second. A `value` that is not a date or a time at all is a fatal error that names the picker, as a list's `window-start` is when it is not a number (`host/Views.swift:355`).

The host pins each picker's `timeZone` to UTC and converts with whole-number arithmetic of its own: a date is the instant `days * 86400` seconds after 1970, and a time is the instant that many seconds after 1970. It calls no Foundation calendar, so the user's calendar, locale and zone change how the picker draws and never which date crosses. The conversion is two short Swift functions, days from a date and a date from days, which the picker needs to make the `Date` AppKit takes. Windows has the same two in Roc (`roc-native-windows/platform/FluentPickers.roc:1166-1178`).

The action, a new `dateChanged(_:)`, reads the picker's value, puts the engine's value back, and dispatches `change`. AppKit keeps the value inside `minDate` and `maxDate`, and attributes arrive in any order, so `min` and `max` apply `value` again, as a slider's range does (`host/Views.swift:481-492`). An engine value outside its limits shows clamped and sends no event. Everything runs on the main thread.

The catalog gains `_OBJC_CLASS_$_NSDatePicker` in AppKit, and the Foundation symbols for a UTC time zone and for passing a `Date` to `dateValue`. `Date(timeIntervalSince1970:)` and its getter are already there. The build's audit names the rest, and each joins with its evidence. No library is new.

`host/Dump.swift` prints `(date-picker "Due date" :date 2028-02-29)` and `(time-picker "Remind at" :time 09:15)`. The pull request records what VoiceOver says for each style, and checks the picker with the system calendar set to Japanese and to Buddhist.

The line references here are to today's layout. Once "Give each element kind one file for its view, attributes and events" and "Move each element kind's dump and spec steps beside its view" have landed, each element in this issue is one file under `host/elements/`.

## Modelling

Quint: `models/date_picker.qnt` models one picker between the engine and AppKit. It is replay only: every transition is on the main thread.

- State: the three attributes the engine last sent (`value`, `min`, `max`), the picker's own date and limits, the set of attributes of the current batch not yet applied, and the events dispatched.
- Actions, named as the host's: `applyValue`, `applyMin`, `applyMax` in any order within a batch; `dateChanged(picked)`, where AppKit has clamped `picked` and the host puts the engine's value back and dispatches; `engineAccepts` and `engineIgnores`. `step` calls each inside `any { … }`, with a `nondet` value named as the action's parameter.
- Invariants: `invShowsClampedValue`, with no attribute pending the picker shows the engine's value clamped to the engine's limits, whatever order they were applied in. `invDispatchedWithinLimits`, a dispatched date is within the limits the picker had. `invApplyNeverDispatches`, applying an attribute sends no event.
- Witness runs to keep: `raiseMinAboveValueTest`, `maxBeforeValueTest`, `ignoredPickTest`.

`host/tests/DatePickerModelTests.swift` builds a real `NSDatePicker`, replays the traces the model generates, restates the three witness runs as cases of the same names, and runs a seeded walk. A second case covers the two conversion functions: every day from 1583-01-01 to 9999-12-31 converts to a date and back, each day's date follows the one before, and six fixed dates have their known day numbers, among them 1970-01-01 at 0, 2028-02-29 at 21243 and 9999-12-31 at 2932896.

roc-star: none in the platform. The Roc this issue adds calls roc-time's `to_text` and `parse` and has no date logic of its own; roc-time tests its own types. To-Do's suite, under Examples, covers the app's rules.

## Tests

Spec grammar, in `cli/Spec.roc` and its copy, with the Windows step names (`roc-native-windows/docs/spec-runner.adoc`, "Write a behaviour spec"):

```scheme
(set-date (date-picker "Due date") (date 2028 2 29))
(expect-date (date-picker "Due date") (date 2028 2 29))
(set-time (time-picker "Remind at") (time 9 15))
(expect-time (time-picker "Remind at") (time 9 15))
```

`set-date` sets the picker's value, as choosing the day would, and calls the action; a date outside the limits is clamped as AppKit clamps it. The tool writes `(date Y M D)` as ISO text with no calendar check, and the host fails the step for a text that is not a date. No spec opens a calendar or reads the system clock: the To-Do spec fixes "today" with the spec's clock (`host/Host.swift:138`).

The To-Do spec sets a due date, expects the row to show it, sets a date before today and expects the picker to stay at today. The fixture `tests/apps/builders` has a picker of each style, a time picker with seconds, a picker whose value is in year 1200, which shows 1 January 1583, and a time picker whose value has a fraction.

## Documentation

- `docs/ui.adoc`, "Builders", "Props" and "Events" (reference): the two builders and `DateLimit`, with roc-time's `GregorianDate` and `ClockTime` named as the values. It says the value has no zone; that the picker draws in the user's calendar while the value is always Gregorian; the span of years and what a date outside it shows; that a change answers whole seconds; that there is no empty state; and that a value outside `min` and `max` shows clamped.
- `docs/controls.adoc` gains "Ask for a date or a time" (how-to): name roc-time in the app's header at the release the platform names, hold a `GregorianDate`, give the picker a `min` of today, and make a date optional with a checkbox. Its code is To-Do's, and it links to the reference.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): the two elements and the ISO forms. A paragraph there (explanation) says why the host pins the picker to UTC and calls no Foundation calendar. `docs/conventions.adoc`, "The models" (reference): a row for `models/date_picker.qnt`.
- `docs/specs.adoc`, "Locators", "Steps" and "Expectations" (reference): the two locators and four steps.
- Release notes: "New: `Ui.date_picker` and `Ui.time_picker`, whose values are roc-time's `GregorianDate` and `ClockTime`."

## Examples

Home: To-Do (`examples/todos`). A task gains a due date. A new task's picker starts at today and accepts no earlier day; a "Remind me" checkbox enables a time picker; an overdue task's date is drawn in red. The app names roc-time in its header, at the release the platform names, and holds a `GregorianDate` and a `ClockTime`. It gets today's date from the engine's wall time and zone offset through roc-time.

What a reader learns from the new code: that a date is a value of a package's type from the store to the picker and back, with no text in between, and how an optional value is written when the control has no empty state. The comment beside the checkbox says why the time picker is disabled, not hidden.

`examples/todos/tests/star/correctness.roc` gains properties over `logic/`: a task is overdue exactly when its date is before today, "due today" holds on that day alone, and sorting by date is an ordered permutation. `perf.roc` gains the sort, with `max_growth: NLogN`.

To-Do's README gains no section: the walkthrough is the how-to in the manual.

## Open questions

- Should the builders name roc-time's types, or be generic in any type with a `to_text` and a `parse`? I recommend the named types, which is what the pure-roc area recommends for the whole platform. The generic form needs no package in `platform/main.roc`, and I checked it with Roc 0.1.0 in a scratch package: a function constrained to `date.to_text : date -> Str` and `date.parse : Str -> Try(date, err)` takes a `GregorianDate` and a `ClockTime` and reads each back. It also takes an `OffsetTimestamp`, which has both functions (`roc-time/package/OffsetTimestamp.roc:162`, `274`), so a timestamp handed to a date picker would compile and stop the app in the host. The named type refuses it at compile time, and the reference can link to it.
- ISO text or a day number on the wire? I recommend ISO. It is what `to_text` gives, and dumps, captures and spec steps read as dates. A day number would need roc-time's `CivilDay`, which its package does not expose.

roc-time works with the Roc the gate pins: all 32 examples of its 0.6.1 release pass `roc check` under Roc 0.1.0, and one was run. Its release notes name a November nightly, so its own gate has not said so. At roc-time's commit `0902c89`, `GregorianDate`, `ClockTime` and the modules they import check and pass their `expect`s under Roc 0.1.0 when a scratch package names the working copy by path. Two scratch packages that each name it share one `GregorianDate`: a date made in one is accepted and compared in the other.

## References

- `roc-time/package/GregorianDate.roc:43-47`, `111`, `235`, `250`; `roc-time/package/ClockTime.roc:20-24`, `48-55`, `99`; `roc-time/package/main.roc`
- `roc-time/package/OffsetTimestamp.roc:162`, `274`; `platform/main.roc:26` (the one package the platform names today)
- `roc-native-windows/platform/Ui.roc:1544-1713`; `roc-native-windows/platform/FluentPickers.roc:1166-1178`
- `roc-native-windows/docs/ui.adoc`, the date and time section; `roc-native-windows/docs/spec-runner.adoc`
- https://developer.apple.com/documentation/appkit/nsdatepicker
- https://developer.apple.com/documentation/appkit/nsdatepicker/style
- https://developer.apple.com/documentation/appkit/nsdatepicker/timezone
- https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/DatesAndTimes/Articles/dtHist.html
