---
title: Lead a person through steps with Forms.wizard
area: pure-roc
kind: feature
size: S
depends_on: ["Label a form's fields, show their messages and guard unsaved work"]
needs_roc_signals_release: no
touches: [platform/Forms.roc, platform/FormsValidation.roc, platform/test.roc, tests/star/forms, tests/apps/builders, docs/data.adoc, docs/controls.adoc, docs/search-config.tsv]
---

An app can ask for a lot in steps. Continue goes on only when the step is right, and otherwise shows every error of the step and focuses the first.

## Proposed API

```roc
Forms := [].{
	...
	WizardPage(ctx) := {
		title : Str,
		can_advance : Signal(ctx, [ValidStep, InvalidStep(List(FieldError))]),
		body : Elem(ctx),
	}

	WizardProps(ctx) := {
		step : Signal(ctx, U64),
		pages : List(WizardPage(ctx)),
		on_step : HandlerOf(ctx, U64),
		on_finish : Handler(ctx),
		on_cancel : [NoCancel, Cancel(Handler(ctx))] ?? NoCancel,
	}

	wizard : WizardProps(ctx) -> Elem(ctx)
}
```

```roc
Forms.wizard({
	step,
	pages: [
		{ title: "Account", can_advance: account_check, body: account_page },
		{ title: "Address", can_advance: address_check, body: address_page },
	],
	on_step: set_step,
	on_finish: save,
})
```

It shows the page of the current step with its title and "Step 1 of 2", and Go Back and Continue or Finish. Continue asks `Forms.wizard_next_step`. When the step is wrong it marks the `FormMeta` submitted, which shows all messages of the step, and focuses the first wrong field with `focus_first_invalid`. The bar of numbered badges that `roc-native-windows` draws above a wizard is dropped, since a Mac's setup assistants have none.

## Host work

None. The current page is an `Engine.switch`, so the others have no views.

## Modelling

Quint: this issue adds no host state, so it adds no model.

roc-star: `tests/star/forms/correctness.roc` checks that Continue on an `InvalidStep` keeps every `FieldError` and the step, that no order of Go Back and Continue leaves the pages, and that Finish comes only from a valid last step.

## Tests

In `tests/apps/builders`: Continue on a wrong step shows its messages and stays. When it is right it goes on. Go Back keeps what was typed.

## Documentation

- `docs/data.adoc`, "Forms" (reference), and `docs/controls.adoc`, "Ask in steps" (how-to), which says when one page is better.
- `docs/search-config.tsv`: a `term` row.
- Release note: "`Forms.wizard` asks in steps."

## Examples

No example needs a wizard, so `tests/apps/builders` carries it.

## Performance

- **What can grow:** pages, and fields on a page.
- **Record:** the specs above, with a wizard of 2 pages and one of 20.
- **Expected cost:** a keystroke costs the same with 2 and with 20 pages. A step makes the views of one page and removes those of one.
- **Look for:** the checks of hidden pages computed for each key.
- **Queries:** `turns` and `syncs` (`view-create`).

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Forms.wizard` is exposed, and a hidden page has no views.
- [ ] The roc-star property and the specs pass.
- [ ] The documentation above is in place, and `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows`: `platform/FormsValidation.roc`, `docs/guide-forms-and-formatting.adoc` ("Choose specialized inputs, wizards, and undo history").
