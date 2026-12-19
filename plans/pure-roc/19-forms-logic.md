---
title: Port the pure half of Forms: checks, masks, numbers, date ranges and undo
area: pure-roc
kind: feature
size: L
depends_on: ["Port Radix, FixedPoint, Evidence, Reports, MarkIds and Geometry", "Port Format with its locale presets", "Name packages in the platform and document how an app uses one", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Forms.roc, platform/FormsValidation.roc, platform/FormsMask.roc, platform/FormsNumber.roc, platform/FormsDateRange.roc, platform/FormsChoice.roc, platform/FormsHistory.roc, platform/main.roc, platform/test.roc, tests/star/forms, docs/data.adoc, examples/contacts, docs/controls.adoc]
---

An app can validate a whole form and get every error at once, format a phone number as it is typed, parse `1.234,50` or `2*(40+2.5)` into an exact decimal, resolve "last quarter" to two dates, rank options against what the user typed, and keep a bounded undo history. All of that is decision logic that needs no control. Today an author writes each by hand: `examples/contacts` matches its search with a lowercase substring test (`examples/contacts/src/main.roc:130-136`). On Windows the seven `Forms` modules are 8,109 lines that mix this logic with Fluent controls. This issue copies the logic from the Windows platform's modules, and sharing it between the two platforms is later work. "Build Forms fields, masked input and wizards on AppKit controls" adds the controls. A date here is roc-time's `GregorianDate`: the platform defines no date type.

## Proposed API

```roc
Forms := [].{
	## The result of checking one value: the value, or every error found.
	## Combining checks keeps all their errors, in field order.
	Check(a) : FormsValidation.Check(a)
	FieldError := { field : Str, code : ValidationCode, message : Str }
	Feedback : [Clear, Info(Str), Warning(Str), Invalid(Str), Success(Str)]

	## Methods of `Check`, called as `Forms.Check.required(…)`:
	##   required : FieldRef, Str -> Check(Str)
	##   min_len : FieldRef, { min : U64 }, Str -> Check(Str)
	##   email : FieldRef, Str -> Check(Str)
	##   map2, and_then, errors, to_try
	required_selection : FieldRef, [NoSelection, Selected(k)] -> Check(k)
	optional : (a -> Check(b)), [Absent, Present(a)] -> Check([Absent, Present(b)])

	## What the user has touched and what the last submit found, so a
	## field shows its error only when `ValidationMode` says to.
	FormMeta : FormsValidation.FormMeta
	visible_feedback : FormMeta, ValidationMode, Check(a), Str -> Feedback

	MaskPattern : FormsMask.MaskPattern
	compile_mask : Str -> Try(MaskPattern, MaskError)
	apply_mask : MaskPattern, Str, [Typing, Deleting] -> MaskResult
	reconcile_mask_edit : MaskPattern, MaskEdit -> MaskResult

	Decimal : FixedPoint.Decimal
	parse_number : Str, NumberParseProps -> Try(NumberValue, NumberParseError)
	format_number : NumberValue, NumberFormat, LocaleNumberSpec -> Str
	step_number : NumberValue, StepProps -> Try(NumberValue, NumberParseError)

	## Two dates with `start` on or before `end`, both included.
	DateRange := { start : GregorianDate, end : GregorianDate }
	DateRangePreset : [Today, Yesterday, Last7Days, Last30Days, ThisMonth, LastMonth, MonthToDate, PreviousMonth, QuarterToDate, YearToDate, CustomDays({ key : Str, label : Str, days : U32 }), CustomRange({ key : Str, label : Str, range : DateRange })]
	## The range a preset names on the day `today`.
	resolve_preset : DateRangePreset, GregorianDate -> DateRange
	parse_date_range : Str -> Try(DateRange, [Empty, BadFormat, InvalidDate])

	fuzzy_score : Str, Str -> [NoMatch, Score(U64)]
	filter_options : Str, FilterProps(k) -> List(LookupOption(k))

	UndoStack(s) : FormsHistory.UndoStack(s)
	wizard_next_step : WizardStep -> [Advance(U64), Finish, Blocked(U64)]
}
```

```roc
checked = { name: Forms.Check.required({ field: "name", message: "Enter a name" }, draft.name), email: Forms.Check.email({ field: "email", message: "Enter an email address" }, draft.email) }.Forms.Check
match checked.to_try() {
	Ok(contact) => save(contact)
	Err(errors) => show(errors)
}
```

The types and what each function decides are Windows' (`platform/FormsValidation.roc:46-442`, `platform/FormsMask.roc:67-210`, `platform/FormsNumber.roc:99-402`, `platform/FormsDateRange.roc:18-253`, `platform/FormsChoice.roc:162-329`, `platform/FormsHistory.roc:41-336` there). The signatures change where they break this repository's style:

- Windows checks take four or five positional strings: `required : Str, Str, Str, Str -> Check(Str)` is field key, focus reference, message, value (`platform/FormsValidation.roc:124` there). Here the first three are a `FieldRef` record, and the record builder still collects every field's errors through `Check.map2`. The same goes for `reconcile_mask_edit`'s five arguments and `step_number`'s seven.
- `optional` uses `[None, Some(a)]` on Windows; here `[Absent, Present(a)]`. `undo_label : [None, Label(Str)]` becomes `[NothingToUndo, Label(Str)]`.
- `apply_mask`'s `Bool` becomes `[Typing, Deleting]`.
- `LocaleNumberSpec.from_locale_info` takes `Format.LocaleInfo` in its macOS shape, so it reads `grouping : List(U8)` and has no currency pattern codes to decode.
- `classify_undo_key` and the undo chords are not ported: on a Mac, Undo and Redo are Edit menu commands with Command-Z and Shift-Command-Z, which belong to the menu bar.

Dates are where the port leaves the most behind. Windows keeps its date types and arithmetic in `FluentPickers`, and `FormsValidation` and `FormsDateRange` import them from there (`platform/FluentPickers.roc:15-131`, `:280-311` there). None of that is copied:

- `CivilDate`, `CivilTime`, `Weekday`, `compare_dates`, `date_to_days`, `date_from_days`, `days_in_month` and `day_of_week` are roc-time's `GregorianDate`, `ClockTime`, `GregorianDate.Weekday`, the comparisons, `add_days`, `days_in_month` and `weekday`.
- `CivilDateTime` and `parse_date_time` (`platform/FormsDateRange.roc:66-81`, `:229-249` there) are roc-time's `LocalDateTime` and `LocalDateTime.parse_gregorian`.
- The date checks keep their names and take the package's type: `Check.date_on_or_after : FieldRef, GregorianDate, GregorianDate -> Check(GregorianDate)`.

What is written here is what roc-time has no word for: a range of two dates, the ten named presets resolved against a given day, and the range's text. `resolve_preset` builds each end with `GregorianDate.add_days`, `to_fields` and `from_fields`, and `parse_date_range` reads each end with `GregorianDate.parse`. The first day of a week comes from `System.LocaleInfo`, as a `GregorianDate.Weekday`.

## Host work

None.

## Modelling

Quint: this issue adds no host state, so it adds no model.

roc-star: a new family `tests/star/forms/`. Windows has no suite for these modules, so the properties are new. Two of the modules are state machines and are checked with `Model`.

`correctness.roc`:

- `Check`: combining checks reports the concatenation of their errors in field order; `to_try` is `Ok` exactly when there are none; `map` over a valid check applies the function and over an invalid one keeps the errors.
- Masks: `apply_mask` is idempotent on its own output; its output has the pattern's literals in their places; a complete output satisfies `matches_mask`; `reconcile_mask_edit` returns a caret between 0 and the output's length and never deletes a literal.
- Numbers: `parse_number(format_number(v))` is `v` for every preset locale and every scale; `apply_bounds` with clamping returns a value inside the bounds; `step_number` up then down returns to the start away from a bound; an expression `a op b` evaluates to what `FixedPoint` gives directly; no input string crashes the parser.
- Date ranges: `from_bounds` puts the earlier date first; `parse_date_range(to_text(r))` is `r`; a preset's range contains or precedes the day it was resolved on, as its name says; `ThisMonth` starts on a day 1 and ends on `days_in_month`; `QuarterToDate` starts on the first day of January, April, July or October; `days` of a range equals the number of `add_days(1)` steps from its start to its end, plus one. Every property is checked for days from year 1 to 9999, and none restates roc-time's own arithmetic.
- Choice: `fuzzy_score` is `NoMatch` exactly when the query's characters are not a subsequence of the option, ignoring case; `filter_options` returns options in descending score and never more than its limit; `resolve_pasted_tags` never exceeds `Max`.
- `UndoStack` as a `Model` machine with events `pushed`, `pushedCoalesced`, `undone`, `redone`, `markedSaved` and `cleared`. Rules: `undone` then `redone` restores `current`; a push empties the redo side; the history never exceeds its configured length; `is_dirty` is false exactly at the saved position.
- The wizard as a `Model` machine: the step index stays inside the steps, `Blocked` is the only answer from an invalid step, and `Finish` comes only from the last step.

`perf.roc`: `filter_options` at most `NLogN` in options for 64 to 16,384; `apply_mask` `Linear` in input length; `parse_number` `Linear` in digits; combining n checks `Linear` in n; `UndoStack.push` `Constant` in history length once the history is at its bound.

## Tests

The pure halves' `expect`s come with them and run in the gate's `test` stage. No spec is needed.

## Documentation

- `docs/data.adoc`, a new section "Forms" (reference): `Check` and its builder, `ValidationMode` and `FormMeta`, masks and their preset patterns, exact decimals and locale-aware parsing, date ranges and presets over roc-time's dates, option ranking, and undo history.
- `docs/controls.adoc`: two how-tos, after Windows' `docs/guide-forms-and-formatting.adoc`: "Validate a record and report every error", and "Rank options against what the user typed", the second written against Contacts' search.
- Release note: "New module `Forms` (logic): checks, masks, decimal parsing, date ranges, option ranking and undo history."

## Examples

Contacts (`examples/contacts`) ranks its search with `Forms.filter_options`, so typing "jsm" finds "Jane Smith" and the best matches come first, which is how an address book searches. The matching moves to the app's `logic/` package with a `tests/star/correctness.roc`. The reader learns how a score orders the matches and where the cut-off is set. This fits "Polish contacts into an address book", which gives the app real people and an editor.

The editor's checks, its phone mask and its undo arrive with "Build Forms fields, masked input and wizards on AppKit controls", and so does Harbourline's investment form.

## Open questions

- Should the logic live in separate modules from the controls, say `FormsLogic`? Recommendation: no. Keep Windows' seven module names so the controls land in the same files and an author finds `Forms.number_box` beside `Forms.parse_number`.
- Should the range and its presets move to roc-time? Recommendation: yes, once the designs settle. They are written here because no released package has them (`roc-time/package/` has no named range relative to a day).
- `DateRange.days` needs the number of days between two dates. roc-time computes it through `CivilDay`, which `GregorianDate.to_civil_day` answers and the package does not export (`roc-time/package/main.roc`). Recommendation: call the method on the answered value, and ask roc-time to export `CivilDay` or add a day difference to `GregorianDate`. Whether a method resolves on a value whose module is not exported is not confirmed.

## References

- roc-time 0.6.0: `package/GregorianDate.roc:250-453` (`from_fields`, `days_in_month`, `weekday`, `add_days`, the comparisons), `package/LocalDateTime.roc:73` (`parse_gregorian`).
- Windows: `platform/Forms.roc`, `platform/Forms*.roc`, `platform/FluentPickers.roc` (the date types and arithmetic left behind), `docs/guide-forms-and-formatting.adoc` ("Report all field errors on submit", "Choose when to show an error", "Bounded undo/redo history"), `examples/device-configurator`.
- roc-star: `platform/Model.roc`.
