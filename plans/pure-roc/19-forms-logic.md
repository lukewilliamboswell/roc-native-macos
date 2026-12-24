---
title: "Port the pure half of Forms: checks, masks, numbers, date ranges and undo"
area: pure-roc
kind: feature
size: L
depends_on: ["Name packages in the platform and document how an app uses one", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Forms.roc, platform/FormsValidation.roc, platform/FormsMask.roc, platform/FormsNumber.roc, platform/FormsDateRange.roc, platform/FormsChoice.roc, platform/FormsHistory.roc, platform/main.roc, platform/test.roc, tests/star/forms, docs/data.adoc, examples/contacts, docs/controls.adoc, docs/search-config.tsv]
---

An app can validate a whole form and get every error at once, format a phone number as it is typed, parse `1.234,50` or `2*(40+2.5)` into an exact decimal, resolve "last quarter" to two dates, rank options against what the user typed, and keep a bounded undo history. All of that is decision logic that needs no control. Today an author writes each by hand: `examples/contacts` matches its search with a lowercase substring test (`examples/contacts/src/main.roc`, `plan`). In `roc-native-windows`, the seven `Forms` modules total 8,109 lines mixing this logic with Fluent controls. This issue copies the pure logic from `roc-native-windows`; sharing it between the two platforms is later work. The plans from "Add a number field to Forms" on add the controls, one kind of field each. Labels, messages and unsaved work need no builder: see [Say what is wrong in a form](../../docs/controls.adoc#say-what-is-wrong-in-a-form). A date here is `roc-time`'s `GregorianDate`: the platform defines no date type.

## Proposed API

```roc
Forms := [].{
	FieldRef := { field : Str, focus : Str ?? "", message : Str ?? "" }
	ValidationCode : [Required, MinLen, MaxLen, InvalidEmail, InvalidFormat, OutOfRange, MissingSelection, Custom(Str)]
	FieldError := { field : Str, focus : Str, code : ValidationCode, message : Str }
	ValidationMode : [OnSubmit, OnBlur, OnChange]
	FormMeta := { touched : Set(Str), blurred : Set(Str), submitted : [NotSubmitted, Submitted] }
	Feedback : [Clear, Info(Str), Warning(Str), Invalid(Str), Success(Str)]

	## Applicative check collecting all `FieldError`s in field order via `map2`.
	Check(a) := [Valid(a), Invalid(List(FieldError))].{
		map2 : Check(a), Check(b), (a, b -> c) -> Check(c)
		and_then : Check(a), (a -> Check(b)) -> Check(b)
		errors : Check(a) -> List(FieldError)
		to_try : Check(a) -> Try(a, List(FieldError))
		required : FieldRef, Str -> Check(Str)
		min_len : FieldRef, { min : U64, value : Str } -> Check(Str)
		email : FieldRef, Str -> Check(Str)
		date_on_or_after : FieldRef, { minimum : GregorianDate, value : GregorianDate } -> Check(GregorianDate)
	}

	required_selection : FieldRef, [NoSelection, Selected(k)] -> Check(k)
	optional : (a -> Check(b)), [Absent, Present(a)] -> Check([Absent, Present(b)])
	visible_feedback : FormMeta, { mode : ValidationMode, check : Check(a), field : Str } -> Feedback

	MaskPattern : FormsMask.MaskPattern
	MaskError : [EmptyPattern, UnmatchedEscape, TooLong]
	MaskResult := { text : Str, caret : U64, complete : [Incomplete, Complete] }
	MaskEdit := { pattern : MaskPattern, previous : Str, next : Str, caret : U64, action : [Typing, Deleting] }
	compile_mask : Str -> Try(MaskPattern, MaskError)
	apply_mask : MaskPattern, { text : Str, action : [Typing, Deleting] } -> MaskResult
	reconcile_mask_edit : MaskPattern, MaskEdit -> MaskResult

	NumberFormat : [Plain, Grouping, Currency, Percent]
	NumberValue := { raw : Str, parsed : [NoValue, Parsed(Dec)] }
	NumberParseError : [Empty, InvalidSyntax, UnbalancedParens, DivisionByZero, Overflow, NonFinite, OutOfBounds({ min : Dec, max : Dec })]
	NumberParseProps := { locale : Format.Region ?? Format.en_us, scale : U8 ?? 2, min : [NoMin, Min(Dec)] ?? NoMin, max : [NoMax, Max(Dec)] ?? NoMax, clamp : [RejectOutOfBounds, ClampToBounds] ?? RejectOutOfBounds }
	StepProps := { locale : Format.Region ?? Format.en_us, step : Dec, min : [NoMin, Min(Dec)] ?? NoMin, max : [NoMax, Max(Dec)] ?? NoMax }
	LocaleNumberSpec := { locale : Format.Region }
	parse_number : Str, NumberParseProps -> Try(NumberValue, NumberParseError)
	format_number : NumberValue, { format : NumberFormat, spec : LocaleNumberSpec } -> Str
	step_number : NumberValue, StepProps -> Try(NumberValue, NumberParseError)

	## Two dates with `start` on or before `end`, both included.
	DateRange := { start : GregorianDate, end : GregorianDate }
	DateRangePreset : [Today, Yesterday, Last7Days, Last30Days, ThisMonth, LastMonth, MonthToDate, PreviousMonth, QuarterToDate, YearToDate, CustomDays({ key : Str, label : Str, days : U32 }), CustomRange({ key : Str, label : Str, range : DateRange })]
	resolve_preset : DateRangePreset, GregorianDate -> DateRange
	parse_date_range : Str -> Try(DateRange, [Empty, BadFormat, InvalidDate])

	LookupOption(k) := { key : k, label : Str, keywords : List(Str) ?? [] }
	fuzzy_score : Str, Str -> [NoMatch, Score(U64)]
	## Options folded once for matching, for a job to keep as its state.
	Ranked(k) :: { .. }
	prepare_options : List(LookupOption(k)) -> Ranked(k)

	## The best matches. In a job, for options that come from data. On the
	## page, only for a list the app wrote itself, such as days of the week.
	filter_options : Ranked(k), { query : Str, limit : U64 ?? 50 } -> List(LookupOption(k))

	UndoStack(s) : FormsHistory.UndoStack(s)   # capped at `max_depth : U64 ?? 100` (>= 1); `[NothingToUndo, Label(Str)]`

	WizardStep(a) := { index : U64, total : U64, check : Check(a) }
	WizardDecision(a) : [Advance({ next_step : U64, value : a }), Finish(a), Blocked({ step : U64, errors : List(FieldError) })]
	wizard_next_step : WizardStep(a) -> WizardDecision(a)
}
```

```roc
checked = {
	name: Forms.Check.required({ field: "name", message: "Enter a name" }, draft.name),
	email: Forms.Check.email({ field: "email", message: "Enter an email address" }, draft.email),
}.Forms.Check
match checked.to_try() {
	Ok(contact) => save(contact)
	Err(errors) => show(errors)
}
```

The types and decision rules follow `roc-native-windows` (`roc-native-windows/platform/FormsValidation.roc:46-442`, `roc-native-windows/platform/FormsMask.roc:67-210`, `roc-native-windows/platform/FormsNumber.roc:99-402`, `roc-native-windows/platform/FormsDateRange.roc:18-253`, `roc-native-windows/platform/FormsChoice.roc:162-329`, `roc-native-windows/platform/FormsHistory.roc:41-336`). The signatures change where they break this repository's style:

- `roc-native-windows` checks take four or five positional strings (`required : Str, Str, Str, Str -> Check(Str)` at `roc-native-windows/platform/FormsValidation.roc:124`), and `min_len`, `date_on_or_after`, `visible_feedback`, `apply_mask`, and `format_number` take 3–4 positional or adjacent same-type arguments. Here each uses a subject plus a named record (e.g., `date_on_or_after : FieldRef, { minimum : GregorianDate, value : GregorianDate } -> Check(GregorianDate)`), and the record builder still aggregates every field's errors through `Check.map2` (`>= 2` fields). The same record grouping applies to `reconcile_mask_edit` (`MaskEdit`) and `step_number` (`StepProps`).
- `optional` uses `[Absent, Present(a)]` instead of `[None, Some(a)]`. `undo_label` uses `[NothingToUndo, Label(Str)]` instead of `[None, Label(Str)]`.
- `apply_mask`'s `Bool` becomes `[Typing, Deleting]`, and `MaskResult.complete` becomes `[Incomplete, Complete]`.
- `LocaleNumberSpec` holds the user's `Format.Region`. `Format` has whole numbers and decimals. This change adds percent, currency, and reading a number in the signs and digits of a region.
- Numeric fields, expressions, and stepping use Roc's builtin `Dec` directly, rounding to `scale` with a function of its own (`{ value : Dec, scale : U8, mode : [HalfEven, HalfUp, Down, Up, Truncate] } -> Try(Dec, [ScaleOutOfRange, Overflow])`, with `scale` at most 18), and checking divisors and bounds so overflow and division by zero return `NumberParseError` rather than trapping.
- `classify_undo_key` and keyboard-chord helpers are not ported: on macOS, Undo and Redo are Edit menu commands with Command-Z and Shift-Command-Z in `Ui.menu_bar`.

Dates drop `roc-native-windows`'s `FluentPickers` (`roc-native-windows/platform/FluentPickers.roc:15-131`, `:280-311`):

- `CivilDate`, `CivilTime`, `Weekday`, `compare_dates`, `date_to_days`, `date_from_days`, `days_in_month`, and `day_of_week` are `roc-time`'s `GregorianDate`, `ClockTime`, `GregorianDate.Weekday`, comparisons, `add_days`, `days_in_month`, and `weekday`.
- `CivilDateTime` and `parse_date_time` (`roc-native-windows/platform/FormsDateRange.roc:66-81`, `:229-249`) are `roc-time`'s `LocalDateTime` and `LocalDateTime.parse_gregorian`.
- `Check.date_on_or_after` and the other date checks take `GregorianDate`.

What is written here is what `roc-time` has no word for: `DateRange`, the ten named presets resolved against `today` via `GregorianDate.add_days` / `to_fields` / `from_fields`, and `parse_date_range`. The first day of a week, a `GregorianDate.Weekday`, joins what the host reports in `Format.Conventions` with this change.

### Bounds, caps, and error edge cases

`UndoStack` defaults to `max_depth: 100` entries (clamped to `>= 1`), evicting the oldest entry in `O(1)` amortized time when full; pushing clears the redo tail, and `is_dirty` is `False` iff the active revision equals `saved_revision`.

`wizard_next_step` aggregates every `FieldError` on the active step via `Check.map2`, returns `Blocked({ step, errors })` if `Invalid`, `Advance` if `Valid` and `index + 1 < total`, and `Finish` only on the final step when `Valid`.

`parse_number` rejects empty input (`Empty`), unbalanced parentheses (`UnbalancedParens`), division by zero in arithmetic expressions (`DivisionByZero`), `Dec`/scale overflow (`Overflow`), non-finite literals (`NonFinite`), and out-of-bounds values (`OutOfBounds`, or clamps when `clamp: ClampToBounds`).

`apply_mask` and `reconcile_mask_edit` operate on Unicode scalars, clamp caret offsets to `[0, scalar_len]`, never delete or overwrite mask literals, and reject empty or unmatched-escape patterns (`MaskError`).

## Host work

None.

## Modelling

Quint: this issue adds no host state, so it adds no model.

roc-star: a new family `tests/star/forms/`. `roc-native-windows` has no suite for these modules, so the properties are new. Two of the modules are state machines and are checked with `Model`. `platform/test.roc` exposes `Forms`.

`correctness.roc`:

- `Check`: combining checks via record builder reports the concatenation of their `FieldError`s in field order; `to_try` is `Ok` iff there are none; `map` over a valid check applies the function and over an invalid one preserves errors.
- Masks: `apply_mask` is idempotent on its own output; literals remain at their pattern indices; a `Complete` output satisfies `matches_mask`; `reconcile_mask_edit` keeps `caret` in `[0, scalar_len]` and never deletes a literal.
- Numbers: `parse_number(format_number(v))` round-trips for every preset locale and scale; `ClampToBounds` keeps values inside `[min, max]`; `step_number` up then down returns to the start away from bounds; `a op b` expressions evaluate cleanly without dividing by zero; no arbitrary UTF-8 input crashes `parse_number`.
- Date ranges: `from_bounds` orders `start <= end`; `parse_date_range(to_text(r))` round-trips; `ThisMonth` starts on day 1 and ends on `days_in_month`; `QuarterToDate` starts on Jan 1, Apr 1, Jul 1, or Oct 1; `DateRange.days` equals `1 +` the count of `add_days(1)` steps from `start` to `end`, checked across years 1..9999.
- Choice: `fuzzy_score` is `NoMatch` iff query characters are not a case-insensitive subsequence; `filter_options` returns descending scores up to `limit`; `resolve_pasted_tags` deduplicates and stays within `max`.
- `UndoStack` as a `Model` machine (`pushed`, `pushedCoalesced`, `undone`, `redone`, `markedSaved`, `cleared`): `undone` then `redone` restores `current`; push clears redo; stack length never exceeds `max_depth` (default `100`); `is_dirty` is false iff at `saved_revision`.
- The wizard as a `Model` machine: step index stays in `[0, total - 1]`, `Blocked` keeps every `FieldError` from the current step's `Check`, and `Finish` occurs only on the final valid step.

`perf.roc`: `filter_options` `Linear` in options for 64 to 16,384 at a fixed `limit`; `apply_mask` `Linear` in input length; `parse_number` `Linear` in digits; combining `n` checks `Linear` in `n`; `UndoStack.push` `Constant` in history length once at `max_depth`.

## Tests

The pure halves' `expect`s come with them (with `##` doc comments) and run in the gate's `test` stage, including negative tests for `parse_number` (`Empty`, `DivisionByZero`, `UnbalancedParens`, `Overflow`), `compile_mask`, `parse_date_range`, and `DateRange.days` across leap years and years 1..9999. No spec is needed.

## Documentation

- `docs/data.adoc`, a new section "Forms" (reference): `Check` and its record builder, `ValidationMode` and `FormMeta`, masks and preset patterns, exact decimals and locale-aware parsing, date ranges and presets over `roc-time`, option ranking, bounded undo history (`max_depth: 100`), and wizard step validation.
- `docs/controls.adoc`: two how-tos, ported from `roc-native-windows/docs/guide-forms-and-formatting.adoc`: `[#validate-record-errors]` "Validate a record and report every error", and `[#rank-options]` "Rank options against what the user typed" (`[specs=…]` and `include::` from `examples/contacts`).
- `docs/search-config.tsv`: `term` rows for `Forms` pure types and functions.
- Release note: "New module `Forms` (logic): checks, masks, decimal parsing, date ranges, option ranking and undo history."

## Examples

Contacts (`examples/contacts`) ranks its search with `Forms.fuzzy_score` in the job that reads its book, over the names alone, so typing "jsm" finds "Jane Smith" and the best matches come first. The job fills `shown` in the order of the scores, and the page asks for rows as before. The matching moves to `examples/contacts/logic/` with a `tests/star/correctness.roc`. The reader learns how a score orders matches and where the cut-off sits. This fits "Polish contacts into an address book".

Contacts' phone mask arrives with "Add a masked text field to Forms", and Harbourline's investment form with the number field and the suggestions.

## Decisions

- **Keep logic and controls in the same seven `Forms*` modules**: Follow `roc-native-windows`'s module split so `Forms.number_field` sits beside `Forms.parse_number` rather than splitting into `FormsLogic`.
- **Keep `DateRange` and presets in `FormsDateRange` for now**: Define ranges and relative presets here because `roc-time` `0.6.1` has none, and move them upstream only if `roc-time` adopts them later.
- **Compute `DateRange.days` via `GregorianDate.to_civil_day` (with fallback verified by `expect`)**: Call the day-count method on the returned `CivilDay` value (or `PosixBoundary` day count if `CivilDay` is opaque/unexported), verified by compile-time `expect`s across years 1..9999 in `FormsDateRange.roc`.

## Performance

- **What can grow:** Fields in a check, characters typed, options searched (to 16,384) and undo entries. A keystroke must not depend on the undo history, and scoring one option must not depend on the others.
- **Record:** `tests/star/forms/perf.roc` as the plan says, and a capture of Contacts typing in its search with 100, 1,000 and 10,000 contacts, as a scenario in `bench/app`.
- **Expected cost:** "Offer matches as a person types with Forms.suggestions" declares the job for a field in one line, and Contacts ranks in the job it has. A search keystroke is one question to a job that holds the options, and one answer of at most `limit` rows, so the page's part is `constant` in options. The job scores each option once and keeps the best `limit` in a heap. The options are folded to lower case once, when the state is prepared. While a job runs, only the newest query waits, and an answer to an older one is dropped. `UndoStack.push` at `max_depth` allocates a fixed amount.
- **Look for:** Every match sorted to keep a few. The options sent with each keystroke. Eviction that copies the whole history on each push. A check of the whole record run again for a field that did not change.
- **Queries:** `turns` and `allocations` per keystroke, `input_latency` for typing, `workers` for the ranking.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Forms`, `FormsValidation`, `FormsMask`, `FormsNumber`, `FormsDateRange`, `FormsChoice`, and `FormsHistory` are exposed/integrated in `platform/main.roc` and `platform/test.roc` using record builders (`Check.map2`), `GregorianDate`, `FieldRef`, closed tag unions (zero `[Some, None]` or `Bool` options), and typed errors.
- [ ] `UndoStack` enforces `max_depth` (`>= 1`, default `100`) in `O(1)` amortized push; `wizard_next_step` aggregates every field error on the active step; `parse_number` and `apply_mask` handle empty, non-finite, division-by-zero, overflow, and multi-byte scalar inputs without crashing.
- [ ] `tests/star/forms/{correctness,perf}.roc` pass under `macos.roc star`, covering `Check`, `Mask`, `Number`, `DateRange`, `Choice`, `UndoStack` `Model`, wizard `Model`, `Linear` `filter_options`, `Linear` mask/number/check, and `Constant` capped undo push.
- [ ] Module `expect`s (with `##` doc comments), `examples/contacts/logic/` + its `tests/star/correctness.roc`, `docs/data.adoc`, `docs/controls.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-time` 0.6.1: `package/GregorianDate.roc` (`from_fields`, `days_in_month`, `weekday`, `add_days`, comparisons), `package/LocalDateTime.roc` (`parse_gregorian`).
- `roc-native-windows`: `platform/Forms.roc`, `platform/Forms*.roc`, `platform/FluentPickers.roc` (date types replaced by `roc-time`), `docs/guide-forms-and-formatting.adoc` ("Report all field errors on submit", "Choose when to show an error", "Bounded undo/redo history"), `examples/device-configurator`.
- roc-star: `platform/Model.roc`.
