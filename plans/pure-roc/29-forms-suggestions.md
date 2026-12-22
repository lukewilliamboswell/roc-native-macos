---
title: Offer matches as a person types with Forms.suggestions
area: pure-roc
kind: feature
size: M
depends_on: ["Port the pure half of Forms: checks, masks, numbers, date ranges and undo", "Ask a prepared state by handle, without encoding its input again", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Declared.roc, platform/Forms.roc, platform/FormsChoice.roc, platform/test.roc, tests/star/forms, tests/apps/builders, bench/app, examples/business-dashboard, docs/data.adoc, docs/controls.adoc, docs/background.adoc, docs/search-config.tsv]
---

A person types "jsm" and "Jane Smith" is the first match, among a dozen options or a hundred thousand, and typing never waits for the ranking. An author who has the options on the page declares them once and writes no task.

## Proposed API

A form with a suggest field is a complete app:

```roc
app [grants, main] { pf: platform "https://…" }

import pf.Engine
import pf.Forms
import pf.Grants

grants = Grants.use([Grants.workers])

depots = Forms.suggestions({
	name: "example.org/depots",
	options: |names| names.map(|name| { key: name, label: name }),
})

main : Engine.Program
main =
	Engine.program(|| Engine.state("", |query| depots.suggest_field(
		Engine.const(["Central Market", "Harbour", "North Yard"]),
		{ label: "Depot", query: query.signal(), on_query: query.set_value(|_, text| text), on_choose: query.set_value(|_, key| key) },
	)))
		.with_workers(depots.registrations())
```

```roc
Forms := [].{
	...
	## Options declared once: how to list them from the app's own data. The
	## worker keeps them folded for matching and ranks them for each key.
	Suggestions(data, k) :: { .. }.{
		registrations : Suggestions(data, k) -> List(Worker.Registration)
		suggest_field : Suggestions(data, k), Signal(ctx, data), { label : Str, query : Signal(ctx, Str), limit : U64 ?? 12, on_query : HandlerOf(ctx, Str), on_choose : HandlerOf(ctx, k) } -> Elem(ctx)
		combo_box : Suggestions(data, k), Signal(ctx, data), { label : Str, text : Signal(ctx, Str), on_change : HandlerOf(ctx, Str) } -> Elem(ctx)
	}
	suggestions : { name : Str, options : data -> List(LookupOption(k)) } -> Suggestions(data, k)

	## The fields for matches that the app's own task found.
	Matches(k) : { query : Str, options : List(LookupOption(k)) }
	SuggestFieldProps(ctx, k) := {
		label : Str,
		query : Signal(ctx, Str),
		matches : Signal(ctx, Matches(k)),
		limit : U64 ?? 12,
		on_query : HandlerOf(ctx, Str),
		on_choose : HandlerOf(ctx, k),
	}
	ComboBoxProps(ctx, k) := {
		label : Str,
		text : Signal(ctx, Str),
		matches : Signal(ctx, Matches(k)),
		limit : U64 ?? 12,
		on_change : HandlerOf(ctx, Str),
	}
	suggest_field : SuggestFieldProps(ctx, k) -> Elem(ctx)
	combo_box : ComboBoxProps(ctx, k) -> Elem(ctx)
}
```

```roc
# Options that a job loads. The app's own task holds them with
# `Forms.prepare_options` and answers `Forms.filter_options`.
Forms.suggest_field({ label: "Customer", query, matches: found.signal(), on_query: ask, on_choose: choose })
```

- **Ranking is always in a job.** The options are a kept input of the worker ("Ask a prepared state by handle, without encoding its input again"). They cross once for each change of the data and never for a key, up to 64 KiB. A question has the handle and the text.
- **For more options**, or options that are not on the page, a task of the app's own holds them and the field takes its matches. A keystroke costs the page the rows of the menu in both cases.
- The field shows the matches of an older query until newer ones arrive, and drops matches whose `query` is older than those shown. Choosing from the old ones is safe, since a choice names its key.
- One question runs at a time for a field and only the newest waits, so fast typing asks for no answer that nobody sees.
- Names follow AppKit's: `auto_suggest_box` is `suggest_field` and `searchable_combo_box` is `combo_box`.

## First step: compile the forms

The complete app above, and one with a task of its own that holds the options, compile and run against stubs with the pinned Roc before the rest is written. They answer whether a declaration can keep a function of the app beside its registrations, whether one with two types, `data` and the key `k`, can register a preparation and a task, and whether a key of the app's own type crosses to the job and back. "Show a Viz.Plan on a surface with Viz.view" asks the first of these too, so the plan that lands first settles it for both. If one does not work with Roc 0.1.0, the form changes here. A likely change is a key that is always a `Str`.

## Host work

None. The part that asks when the data changes, lets only the newest question wait and drops stale answers is one internal module, `platform/Declared.roc`. `Viz.plot` uses it too, and the plan that lands first writes it. The fields compose `Ui.search_field`, `Ui.combo_box` and a menu of matches that exist.

## Modelling

Quint: this issue adds no host state, so it adds no model.

roc-star: `tests/star/forms/correctness.roc` gains a `Model` machine of one field (`typed(text)`, `answered(query)`, `optionsChanged`, `chosen(key)`). Matches never go back to those of an older query, at most one question runs, and when none runs the newest text was asked for. `perf.roc` gains the ranking, `Linear` in options, and the page's part of a keystroke, `Constant` in them.

## Tests

In `tests/apps/builders`, where the complete app is a fixture of its own:

- Typing "jsm" lists "Jane Smith" first.
- With the replies held, three keys ask two questions, and the last text's matches are shown at the end.
- A changed list of options is sent once, and ten keys after it send none.
- Data over 64 KiB shows a message that says to hold the options in a task.

## Documentation

- `docs/data.adoc`, "Forms" (reference), and `docs/controls.adoc`, "Offer matches as a person types" (how-to), with both forms and where one ends.
- `docs/background.adoc`: a link beside "Keep the data in the worker".
- `docs/search-config.tsv`: `term` rows.
- Release note: "`Forms.suggestions` offers matches in a suggest field or a combo box and ranks them in a job."

## Examples

The category in Harbourline's "Propose an investment" form is a combo box over declared options. If its shell has not landed, `tests/apps/builders` covers it.

## Performance

- **What can grow:** options, keywords for each, and keys a second.
- **Record:** a scenario in `bench/app` with 100, 1,000 and 10,000 options that a task of the app's own holds, and one with 30, 100 and 300 declared options, both of which type, choose and change the options.
- **Expected cost:** a keystroke is one question with the text and one answer of at most `limit` matches: the same command bytes, page allocations and menu rows at every size. The job scores each option once. A change of declared options encodes them once.
- **The cost that stays:** options have text, so with Roc 0.1.0 a list of them is quadratic to encode (roc-lang/roc#13667). A declared list is therefore for a few hundred options, which the 300 of the scenario stand for. A `TODO` with the issue marks the advice.
- **Look for:** a combo box given its whole list again while its text changes, options folded again for each key, and options encoded when equal data arrives.
- **Queries:** `growth`, `turns`, `syncs`, `allocations`, `workers` and `input_latency`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] Both complete apps compiled against stubs before the rest was written.
- [ ] `Forms.suggestions` gives both fields from the page's own data with no task of the author's, and a key sends no option.
- [ ] A key costs the page the same with 100 and with 10,000 options.
- [ ] The `Model`, `perf.roc` and the specs pass.
- [ ] The documentation above is in place, and `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows`: `platform/FormsChoice.roc`.
- https://developer.apple.com/documentation/appkit/nscombobox
