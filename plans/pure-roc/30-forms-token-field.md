---
title: Add a token field to Forms
area: pure-roc
kind: feature
size: S
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Forms.roc, platform/FormsChoice.roc, platform/test.roc, tests/star/forms, tests/apps/builders, examples/contacts, docs/data.adoc, docs/controls.adoc, docs/search-config.tsv]
---

A person can type or paste tags, each becomes a token, and none comes twice. `Ui.token_field` edits a list of tokens. This plan adds the rules that nearly every use of it needs.

## Proposed API

```roc
Forms := [].{
	...
	TokenFieldProps(ctx) := {
		label : Str,
		tokens : Signal(ctx, List(Str)),
		suggestions : Signal(ctx, List(Str)) ?? Engine.const([]),
		max_tokens : U64 ?? 20,
		on_change : HandlerOf(ctx, List(Str)),
		on_typing : [Ignored, Handled(HandlerOf(ctx, Str))] ?? Ignored,
	}
	token_field : TokenFieldProps(ctx) -> Elem(ctx)
}
```

```roc
Forms.token_field({ label: "Tags", tokens: tags, on_change: set_tags })
```

It is `tag_picker` in `roc-native-windows`. New tokens follow the old ones, one that is there already is dropped, and those over `max_tokens` are not taken. A token is trimmed first and an empty one dropped. `suggestions` are the matches for what is being typed. For a long list, a job finds them when `on_typing` reports the text.

## Host work

None.

## Modelling

Quint: this issue adds no host state, so it adds no model.

roc-star: `tests/star/forms/correctness.roc` checks that any paste keeps the old tokens in order, adds each new one once and stops at `max_tokens`. `perf.roc`: joining `n` pasted tokens is `Linear`, with a `Set`.

## Tests

In `tests/apps/builders`: pasting "a, b, a" adds two tokens. Pasting over the maximum keeps the first ones. Deleting a token reports the rest.

## Documentation

- `docs/data.adoc`, "Forms" (reference), and `docs/controls.adoc`, "Build a form" (how-to).
- `docs/search-config.tsv`: a `term` row.
- Release note: "`Forms.token_field` edits tags with no doubles."

## Examples

The tags in Contacts' editor.

## Performance

- **What can grow:** the tokens in a paste. Those in the field are at most `max_tokens`.
- **Record:** the specs above, and a paste of 100, 1,000 and 10,000 tokens in `tests/star/forms/perf.roc`.
- **Expected cost:** a keystroke is at most one turn, and writes no tokens. A paste stops reading once the field is full, so its result is `max_tokens` at most.
- **Look for:** the whole list written back when it did not change.
- **Queries:** `turns`, `syncs` and `allocations`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Forms.token_field` is exposed and keeps its rules for any paste.
- [ ] The roc-star property, the workload and the specs pass.
- [ ] The documentation above is in place, and `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows`: `platform/FormsChoice.roc`.
- https://developer.apple.com/documentation/appkit/nstokenfield
