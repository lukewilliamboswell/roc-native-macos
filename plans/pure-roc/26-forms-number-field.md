---
title: Add a number field to Forms
area: pure-roc
kind: feature
size: S
depends_on: ["Port the pure half of Forms: checks, masks, numbers, date ranges and undo", "Report the user's number and currency conventions to Format", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Forms.roc, platform/FormsNumber.roc, platform/test.roc, tests/star/forms, tests/apps/builders, examples/business-dashboard, docs/data.adoc, docs/controls.adoc, docs/search-config.tsv]
---

A person can type `1.234,50` or `2*(40+2.5)` into a field, in the number conventions of their Mac, and step the value with the arrow keys or a stepper. Today a number is a text field whose text the app parses.

## Proposed API

```roc
Forms := [].{
	...
	NumberSelection := { value : NumberValue, text : Str, selection : Ui.TextRange }
	NumberFieldProps(ctx) := {
		label : Str,
		format : NumberFormat ?? Plain,
		locale : Format.LocaleInfo ?? Format.en_us,
		step : Dec ?? 1.0,
		min : [NoMin, Min(Dec)] ?? NoMin,
		max : [NoMax, Max(Dec)] ?? NoMax,
		on_change : HandlerOf(ctx, NumberSelection),
	}
	number_field : Signal(ctx, NumberSelection), NumberFieldProps(ctx) -> Elem(ctx)
}
```

```roc
Forms.number_field(amount, { label: "Amount", format: Currency, locale, on_change: set_amount })
```

It is `number_box` in `roc-native-windows`, with the same bounds and steps. It pairs `Ui.caret_field` with `Ui.stepper`. Roc parses and formats, through `Forms.parse_number` and the user's `Format.LocaleInfo`, and not the host's `NumberFormatter`. So an expression works, an error is a typed `NumberParseError`, and a spec gives the same result on every machine.

## Host work

None.

## Modelling

Quint: this issue adds no host state, so it adds no model.

roc-star: `tests/star/forms/correctness.roc` gains a `Model` machine of the draft (`typed(text)`, `stepped(n)`, `blurred`, `valueSet(v)`). On blur the field shows the formatted value, or keeps the draft with its error, and never a mix. A stepped value stays inside its bounds. A value from outside replaces a clean draft and never a dirty one.

## Tests

In `tests/apps/builders`: `(fill (text-field "Amount") "1.234,50")` under `(locale "de-DE")` commits `1234.50`. Up steps it to `1235.50`. A value over `max` shows a message and commits nothing.

## Documentation

- `docs/data.adoc`, "Forms" (reference), and `docs/controls.adoc`, "Build a form" (how-to): the field, its errors and the locale.
- `docs/search-config.tsv`: a `term` row.
- Release note: "`Forms.number_field` takes a number in the user's own conventions."

## Examples

The amount in Harbourline's "Propose an investment" form. If its shell has not landed, `tests/apps/builders` covers it.

## Performance

- **What can grow:** the text in the field, which is a number's length.
- **Record:** the specs above, and the form of 5, 50 and 200 fields in `bench/app` with a number field in it.
- **Expected cost:** a keystroke is one turn, and one text write only when the text is formatted again. A step is one turn. Neither depends on the form.
- **Look for:** the text written back while the person types, and a parse in the check and another in the field.
- **Queries:** `turns`, `syncs` and `input_latency`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Forms.number_field` is exposed and steps, bounds and formats as above in two locales.
- [ ] The `Model` and the specs pass.
- [ ] The documentation above is in place, and `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows`: `platform/FormsNumber.roc`.
- https://developer.apple.com/documentation/appkit/nsstepper
