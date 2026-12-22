---
title: Add date range and date and time fields to Forms
area: pure-roc
kind: feature
size: S
depends_on: ["Port the pure half of Forms: checks, masks, numbers, date ranges and undo", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Forms.roc, platform/FormsDateRange.roc, platform/test.roc, tests/star/forms, tests/apps/builders, docs/data.adoc, docs/controls.adoc, docs/search-config.tsv]
---

A person can choose "Last quarter" or two dates of their own, and an app gets one range whose start is never after its end. A second field pairs a date with a time.

## Proposed API

```roc
Forms := [].{
	...
	DateRangeFieldProps(ctx) := {
		label : Str,
		range : Signal(ctx, DateRange),
		presets : List(DateRangePreset) ?? [Today, Last7Days, Last30Days, ThisMonth, QuarterToDate],
		on_change : HandlerOf(ctx, DateRange),
	}

	DateTimeFieldProps(ctx) := {
		label : Str,
		date : Signal(ctx, GregorianDate),
		time : Signal(ctx, ClockTime),
		on_date : HandlerOf(ctx, GregorianDate),
		on_time : HandlerOf(ctx, ClockTime),
	}

	date_range_field : DateRangeFieldProps(ctx) -> Elem(ctx)
	date_time_field : DateTimeFieldProps(ctx) -> Elem(ctx)
}
```

```roc
Forms.date_range_field({ label: "Period", range: period, on_change: set_period })
```

A date is `roc-time`'s `GregorianDate` and a time its `ClockTime`, the types the pickers take. The fields are `Ui.date_picker` and `Ui.time_picker`, with the presets in a pull-down beside them. `roc-native-windows` draws a calendar of 860 lines that AppKit replaces. When one end passes the other, both become the date just chosen.

## Host work

None.

## Modelling

Quint: this issue adds no host state, so it adds no model.

roc-star: `tests/star/forms/correctness.roc` checks that for any order of choices the range's start is on or before its end, and that a preset gives what `resolve_preset` gives for the same day.

## Tests

In `tests/apps/builders`, with a fixed clock: choosing the "Last month" preset sets both dates. A start after the end moves the end. A chosen time leaves the date alone.

## Documentation

- `docs/data.adoc`, "Forms" (reference), and `docs/controls.adoc`, "Build a form" (how-to).
- `docs/search-config.tsv`: `term` rows.
- Release note: "`Forms.date_range_field` and `date_time_field`."

## Examples

None of the examples asks for a range yet. `tests/apps/builders` carries both fields. The date in Harbourline's investment form is a plain `Ui.date_picker`.

## Performance

- **What can grow:** nothing with the user's data. Presets are a list that the app writes.
- **Record:** the specs above.
- **Expected cost:** a choice is one turn and at most two attributes.
- **Look for:** the presets' menu built again for each change of the range.
- **Queries:** `turns` and `syncs`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] Both fields are exposed, and a range never has its start after its end.
- [ ] The roc-star property and the specs pass.
- [ ] The documentation above is in place, and `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows`: `platform/FormsDateRange.roc` (`:264-1124`).
- https://developer.apple.com/documentation/appkit/nsdatepicker
