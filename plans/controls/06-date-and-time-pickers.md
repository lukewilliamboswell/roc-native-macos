---
title: Add Ui.date_picker and Ui.time_picker with roc-time's dates and times
area: controls
kind: feature
size: L
depends_on: ["Name packages in the platform and document how an app uses one", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate", "Polish todos into a to-do list a person would keep"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/test.roc, host/elements/Pickers.swift (new), host/window/Views.swift, host/driver/Dump.swift, host/driver/Spec.swift, host/interfaces.json, models/date_picker.qnt (new), host/tests/DatePickerModelTests.swift (new), cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/controls.adoc, docs/architecture-views.adoc, docs/conventions.adoc, docs/specs.adoc, docs/search-config.tsv, examples/todos, tests/apps/builders]
---

An author can ask for a calendar date or a time of day with the system's `NSDatePicker` and hold the value as `roc-time`'s `GregorianDate` or `ClockTime`, with no time zone attached. Today `platform/Ui.roc` has no date or time builder (`platform/Ui.roc:29-53`), `makeView` has no picker case (`host/window/Views.swift:195-293`), and `NSDatePicker` is not in `host/interfaces.json`.

`platform/main.roc` and `platform/test.roc` already pin `roc-time` `0.6.1` (`https://github.com/lukewilliamboswell/roc-time/releases/download/0.6.1/roc-time-BXJSgpnY5WHHL3ww6LnqE4M8K3uYU8p9G5bvvn2pdQAb.tar.zst`, added by "Name packages in the platform and document how an app uses one"). Every app that passes `GregorianDate` or `ClockTime` to a picker pins the exact same `roc-time` URL in its header, enforced by `pins`.

## Proposed API

```roc
import time.GregorianDate
import time.ClockTime

## An inclusive bound on the dates a picker accepts.
DateLimit : [NoLimit, Limit(GregorianDate)]

## How a date picker is drawn (NSDatePicker.Style): a field with a stepper,
## a bare field, or a month calendar.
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

## A date picker showing `value` in the user's calendar and locale. Displays
## proleptic Gregorian years 1583 to 9999; dates outside that span display
## clamped without dispatching `on_change`.
date_picker : Signal(ctx, GregorianDate), DatePickerProps(ctx) -> Elem(ctx)

TimePickerProps(ctx) := {
	label : Signal(ctx, Str),
	## Receives whole seconds, or whole minutes when `precision` is `Minutes`.
	on_change : HandlerOf(ctx, ClockTime),
	precision : [Minutes, Seconds] ?? Minutes,
	style : [FieldAndStepper, Field, Clock] ?? FieldAndStepper,
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	size : ControlSize ?? Regular,
}

## A time-of-day picker showing `value` formatted with the user's 12/24-hour setting.
time_picker : Signal(ctx, ClockTime), TimePickerProps(ctx) -> Elem(ctx)
```

```roc
Ui.date_picker(todo.map(|t| t.due), { label: "Due date", min: today.map(Limit), on_change: todo.set_value(|was, due| { ..was, due }) })
```

`GregorianDate` and `ClockTime` are validated types from `roc-time` (`roc-time/package/GregorianDate.roc:250`, `roc-time/package/ClockTime.roc:99`). Differences from Windows (`roc-native-windows/platform/Ui.roc:1544-1713`):
- Uses `roc-time` types directly (`DateLimit` keeps its Windows name; builders are `date_picker` and `time_picker` after `NSDatePicker`).
- `NSDatePicker` has no empty state (`NoDate`/`NoTime`); an optional date pairs a disabled picker with a checkbox.
- Follows user system settings for first day of week and 12/24-hour display.

## Host work

All host work runs `@MainActor` on the main thread (`host/elements/Pickers.swift`, `host/window/Views.swift`, `host/driver/`).

`ui-date-picker` (`.yearMonthDay`, styles `.textFieldAndStepper` / `.textField` / `.clockAndCalendar`) and `ui-time-picker` (`.hourMinute` / `.hourMinuteSecond`, styles `.textFieldAndStepper` / `.textField` / `.clockAndCalendar`) both wrap `NSDatePicker` in `host/elements/Pickers.swift`.

**Wire format, validation, and clamping**:
- Date (`ui-date-picker`): `Ui.roc` formats `GregorianDate.to_text` (`YYYY-MM-DD`, or signed `+/-YYYYY-MM-DD` outside `0000..9999`) for `value`, `min` (`DateLimit`), and `max` (`"none"` for `NoLimit`). The host parses the date strictly (validating month `1...12` and day `1...daysInMonth(year, month)` including Gregorian leap-year rules); malformed text is a `fatal` error naming the picker. Valid dates outside `1583-01-01...9999-12-31` (before Apple's Gregorian-Julian cutover or after 4-digit year range) clamp silently to `[1583-01-01, 9999-12-31]`. When `min > max`, clamp `effectiveMax = max(effectiveMin, effectiveMax)` (`min` wins) so AppKit never receives `minDate > maxDate`. Re-apply `value` whenever `min` or `max` changes (since attributes arrive in any order), clamping `dateValue` to `[effectiveMin, effectiveMax]` without dispatching `change`.
- Time (`ui-time-picker`): `Ui.roc` formats `ClockTime.to_text` (`HH:MM:SS` with optional `.ffffff` fractional microseconds). The host parses `HH:MM:SS` (validating `0 <= HH <= 23`, `0 <= MM <= 59`, `0 <= SS <= 59` and all-digit fractional suffix, ignoring sub-second fraction; invalid strings are `fatal`). When `precision == "minutes"`, seconds round/truncate to `00` on `change`.
- Decode in `Ui.roc`: `from_payload_by` calls `GregorianDate.parse` / `ClockTime.parse`; an invalid host payload crashes naming the builder (`"Ui.date_picker: ..."`).

**Timezone and whole-number day arithmetic**:
- Pin every picker's `timeZone = TimeZone(secondsFromGMT: 0)` (fixed zero-offset UTC, immune to local timezone or DST transitions). Do not call Foundation `Calendar` for wire conversion so user Buddhist/Japanese/Islamic display calendars change only rendering, never the Gregorian date crossing the wire.
- Convert `date` <-> `Date(timeIntervalSince1970: Double(days) * 86400)` using Howard Hinnant's whole-number civil-date functions (`daysFromCivil` and `civilFromDays`). When reading back `datePicker.dateValue` in `dateChanged(_:)`, use `Int64(floor(dateValue.timeIntervalSince1970 / 86400.0))` (never truncating `/` toward zero, which is off by 1 day for pre-1970 dates like `1583..1969` if AppKit leaves non-zero time-of-day seconds!) and normalize `dateValue` to midnight UTC (`days * 86400`).
- Anchor `ui-time-picker` on `1970-01-01` (`0...86399` seconds after epoch) so DST gaps never hide `02:00`. `dateChanged(_:)` restores the engine's `value` onto `picker.dateValue` before dispatching `change`.

Catalog (`host/interfaces.json`): add `_OBJC_CLASS_$_NSDatePicker`, `_OBJC_CLASS_$_NSTimeZone` (and any `TimeZone(secondsFromGMT:)` / `Date` overlay symbols named by the build audit) in AppKit/Foundation with Apple developer documentation as evidence.

`host/driver/Dump.swift` prints `(date-picker "Due date" :date 2028-02-29)` and `(time-picker "Remind at" :time 09:15)` (with `:enabled #f` when disabled).

## Modelling

Quint: `models/date_picker.qnt` (`module date_picker_rules` with `const` bounds imported by `module date_picker`, `step = any { nondet ... }` without `lastAction`, and `allInvariants`) models one date picker between the engine and AppKit (replay only: `@MainActor`).

- State: `valueAttr`, `minAttr`, `maxAttr`, `pickerDate`, `pickerMin`, `pickerMax`, `pendingAttrs`, `dispatched`.
- Actions: `applyValue`, `applyMin`, `applyMax`, `dateChanged(picked)`, `engineAccepts`, `engineIgnores`.
- Invariants: `invShowsClampedValue` (between batches, `pickerDate` equals `valueAttr` clamped to `[1583-01-01, 9999-12-31]` and `[pickerMin, pickerMax]`), `invMinNeverExceedsMax` (`pickerMin <= pickerMax`), `invDispatchedWithinLimits`, `invApplyNeverDispatches`.
- Witness runs: `raiseMinAboveValueTest`, `maxBeforeValueTest`, `minExceedsMaxClampsTest`, `ignoredPickTest`.

`host/tests/DatePickerModelTests.swift` builds a real `NSDatePicker`, replays generated Quint traces and all 4 witnesses, runs a seeded walk, tests invalid/out-of-range dates (`1200-01-01`, `-0005-03-01`, `10000-01-01`), `min > max`, pre-1970 `floor` day math, and verifies `daysFromCivil`/`civilFromDays` round-trips for every single day from `1583-01-01` to `9999-12-31` plus six fixed reference days (`1970-01-01` -> `0`, `2028-02-29` -> `21243`, `9999-12-31` -> `2932896`).

roc-star: none in `platform/` (`roc-time` tests its own types; To-Do's suite tests app date rules).

## Tests

Spec grammar, in `cli/Spec.roc` (copied byte-identically to `scripts/src/Spec.roc`):

```scheme
(set-date (date-picker "Due date") (date 2028 2 29))
(expect-date (date-picker "Due date") (date 2028 2 29))
(set-time (time-picker "Remind at") (time 9 15))
(expect-time (time-picker "Remind at") (time 9 15))
```

- `Spec.roc` validates `(date Y M D)` (`M` in `1..12`, `D` in `1..31`) and `(time H M [S])` (`H` in `0..23`, `M`/`S` in `0..59`) at parse time; the host validates exact calendar dates (rejecting e.g. `2027-02-29` with a step failure) and clamps within limits just as AppKit does.
- `ui-date-picker` and `ui-time-picker` join `Host.controls` (`host/driver/Spec.swift`) for `expect-disabled`.
- Specs: To-Do uses the spec virtual clock (`SpecSteps.clock`), sets a due date, asserts the row displays it, sets an earlier date, and expects the picker clamped to today. `tests/apps/builders` covers all styles, `Seconds` precision, year `1200` clamping to `1583-01-01`, `min > max` normalization, and fractional `ClockTime` truncation.
- Release walkthrough (`docs/releasing.adoc`, "Checks by hand"): verify Japanese and Buddhist system calendars and VoiceOver readout for each picker style.

## Documentation

- `docs/ui.adoc`, "Builders", "Props", and "Events" (reference): `date_picker`, `time_picker`, `DateLimit`, `DatePickerStyle`, `DatePickerProps`, `TimePickerProps`. State zone-less `roc-time` types, Gregorian display/wire split, `1583..9999` span, `min > max` normalization, no empty state, and VoiceOver behavior.
- `docs/controls.adoc`: add "Ask for a date or a time" (how-to, against To-Do with `// spec:` and `include::`): pin `roc-time` matching `platform/main.roc`, bind `GregorianDate`, set `min` to today, and disable an optional time picker with a checkbox.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): `ui-date-picker`, `ui-time-picker`, ISO strings, and why the host pins UTC and avoids Foundation `Calendar`.
- `docs/conventions.adoc`, "The models" (reference): add `models/date_picker.qnt` (replay only).
- `docs/specs.adoc`, "Locators", "Steps", and "Expectations" (reference): `(date-picker ...)`, `(time-picker ...)`, `set-date`, `expect-date`, `set-time`, `expect-time`.
- `docs/search-config.tsv`: add `term` rows for `Ui.date_picker`, `Ui.time_picker`, `Ui.DateLimit`, and `Ui.DatePickerStyle`.
- Release notes: "New: `Ui.date_picker` and `Ui.time_picker`, whose values are roc-time's `GregorianDate` and `ClockTime`."

## Examples

Home: To-Do (`examples/todos`). Tasks gain a due date (`min` = today), an optional "Remind me" checkbox enabling `time_picker`, and overdue red styling; `examples/todos/src/main.roc` pins `roc-time` `0.6.1` matching `platform/main.roc`. `examples/todos/tests/star/correctness.roc` adds overdue/due-today/sort properties, and `perf.roc` adds `NLogN` date sorting. No README changes.

## Decisions

- **Require `roc-time` `GregorianDate` and `ClockTime`**: Name `roc-time`'s concrete types in `Ui.roc` rather than generic `to_text`/`parse` abilities, preventing compile-time confusion with `OffsetTimestamp` and sharing exact types with `examples/` via the `pins`-enforced `0.6.1` package URL.
- **ISO text on the wire**: Carry ISO date/time strings rather than day numbers so dumps, captures, and spec steps stay human-readable and avoid exposing internal day-count types.

## Acceptance Criteria

- [ ] `platform/Ui.roc` imports `time.GregorianDate` and `time.ClockTime` (via `roc-time` `0.6.1` pinned in `platform/main.roc` and `platform/test.roc`) and exports `DateLimit`, `DatePickerStyle`, `DatePickerProps`, `date_picker`, `TimePickerProps`, and `time_picker`.
- [ ] `host/elements/Pickers.swift` implements `ui-date-picker` and `ui-time-picker` under `@MainActor` with UTC pinning (`TimeZone(secondsFromGMT: 0)`), `1583..9999` and `min <= max` clamping, `floor` pre-1970 day conversion, fractional-second dropping, and `fatal` rejection of invalid ISO inputs.
- [ ] `host/interfaces.json` adds `_OBJC_CLASS_$_NSDatePicker` and required UTC/Date Foundation symbols with Apple documentation evidence.
- [ ] `models/date_picker.qnt` passes `quint parse`, `quint typecheck`, `quint test` (all 4 witnesses), and `quint run --invariant=allInvariants --mbt`; `host/tests/DatePickerModelTests.swift` passes under plain, ASan, and TSan `host-tests`, including the full `1583-01-01...9999-12-31` conversion round-trip.
- [ ] `cli/Spec.roc` (byte-identical copy in `scripts/src/Spec.roc`), `host/driver/Dump.swift`, and `host/driver/Spec.swift` support `(date-picker ...)`, `(time-picker ...)`, `set-date`, `expect-date`, `set-time`, `expect-time`, and `Host.controls`; To-Do (`examples/todos`, `pins` matching `0.6.1`, `star` suites) and `tests/apps/builders` specs pass.
- [ ] `docs/{ui,controls,architecture-views,conventions,specs,releasing}.adoc` and `docs/search-config.tsv` are updated; `blueprint run check` passes.

## References

- `roc-time/package/GregorianDate.roc:43-47`, `111`, `235`, `250`; `roc-time/package/ClockTime.roc:20-24`, `48-55`, `99`; `roc-time/package/main.roc`
- `roc-time/package/OffsetTimestamp.roc:162`, `274`; `platform/main.roc:26` (the one package the platform names today)
- `roc-native-windows/platform/Ui.roc:1544-1713`; `roc-native-windows/platform/FluentPickers.roc:1166-1178`
- `roc-native-windows/docs/ui.adoc`, the date and time section; `roc-native-windows/docs/spec-runner.adoc`
- https://developer.apple.com/documentation/appkit/nsdatepicker
- https://developer.apple.com/documentation/appkit/nsdatepicker/style
- https://developer.apple.com/documentation/appkit/nsdatepicker/timezone
- https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/DatesAndTimes/Articles/dtHist.html
