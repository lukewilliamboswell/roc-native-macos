---
title: Add a masked text field to Forms
area: pure-roc
kind: feature
size: S
depends_on: ["Port the pure half of Forms: checks, masks, numbers, date ranges and undo", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Forms.roc, platform/FormsMask.roc, platform/test.roc, models/text_field.qnt, host/tests/TextFieldModelTests.swift, tests/star/forms, tests/apps/builders, examples/contacts, docs/data.adoc, docs/controls.adoc, docs/search-config.tsv]
---

A phone number, a card number or a postcode gets its spaces as it is typed, and the caret stays where the person expects it. The rule is in `Forms.reconcile_mask_edit` already. This plan puts it on a control.

## Proposed API

```roc
Forms := [].{
	...
	MaskedTextFieldProps(ctx) := {
		label : Str,
		pattern : MaskPattern,
		on_change : HandlerOf(ctx, Str),
		placeholder : Str ?? "",
	}
	masked_text_field : Signal(ctx, Str), MaskedTextFieldProps(ctx) -> Elem(ctx)
}
```

```roc
Forms.masked_text_field(phone, { label: "Phone", pattern: phone_mask, on_change: set_phone })
```

## Host work

None. The field is a `Ui.caret_field`. The host reports text and selection only while no text is being composed, and holds writes until composition ends, so Japanese, Korean and dead keys work. `reconcile_mask_edit` gives the formatted text and the caret. The host clears the editor's own undo only when Roc rewrote the text.

## Modelling

Quint: `models/text_field.qnt` gains one witness. An edit, the mask's text and caret, and a second keystroke leave the caret just after the typed digit. `host/tests/TextFieldModelTests.swift` replays it.

roc-star: the mask has its properties from the logic's plan. `perf.roc` gains a keystroke, `Linear` in the field's text.

## Tests

In `tests/apps/builders`: `(fill (text-field "Phone") "0412345678")` shows `0412 345 678`. Typing in the middle keeps the caret after the digit. `(compose …)` and an update keep the marked text until `(commit …)`.

## Documentation

- `docs/data.adoc`, "Forms" (reference), and `docs/controls.adoc`, "Build a form" (how-to): the field, patterns and the caret.
- `docs/search-config.tsv`: a `term` row.
- Release note: "`Forms.masked_text_field` formats text as it is typed."

## Examples

The phone number in Contacts' editor.

## Performance

- **What can grow:** the text in the field, which its pattern bounds.
- **Record:** the specs above.
- **Expected cost:** a keystroke is one turn, and one text write only when the mask changed what was typed. It does not depend on the form.
- **Look for:** a write for a keystroke that the mask left alone, and a pattern compiled again for each key.
- **Queries:** `turns`, `syncs` and `input_latency`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Forms.masked_text_field` is exposed, keeps the caret and leaves composition alone.
- [ ] The witness, its replay and the specs pass.
- [ ] The documentation above is in place, and `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows`: `platform/FormsMask.roc`, `examples/device-configurator`.
