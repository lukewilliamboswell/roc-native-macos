---
title: Add SystemFacts, typed system settings read from the media queries
area: accessibility
kind: feature
size: S
depends_on: [Answer the system-setting media queries and report their changes, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/SystemFacts.roc (new), platform/main.roc, tests/star/system-facts (new), tests/apps/builders, docs/ui.adoc, docs/accessibility.adoc, examples/starter, cli/Bundle.roc, platform/test.roc]
---

An author reads the user's settings as one typed record, `facts.motion` or `facts.scheme`, where the media-query channel gives query strings and a `Bool` for each. After "Answer the system-setting media queries and report their changes", an app that wants all of them declares five strings, reads five `Try(Bool, [Undeclared])` values and writes five subscriptions, and one misspelt query stops it at launch. `SystemFacts` is a pure Roc module that holds the strings and the decoding. It is ported from Windows by name, with a different shape. Today the platform exposes no such module (`platform/main.roc:25`).

## Proposed API

```roc
## The user's display and accessibility settings.
SystemFacts := {
	scheme : [Light, Dark],
	contrast : [Standard, Increased],
	motion : [Full, Reduced],
	transparency : [Full, Reduced],
	colors : [Normal, Inverted],
}.{
	## The media queries a program declares to use this module:
	## `Engine.program_store({ media: SystemFacts.queries }, …)`.
	queries : List(Str)

	## The settings a Mac has out of the box, and a spec that sets none.
	usual : SystemFacts

	## The settings at launch. `Undeclared` names the first query the
	## program did not put in `ProgramProps.media`.
	at_boot : Engine.Boot -> Try(SystemFacts, [Undeclared(Str)])

	## One setting's new value.
	Change : [
		Scheme([Light, Dark]),
		Contrast([Standard, Increased]),
		Motion([Full, Reduced]),
		Transparency([Full, Reduced]),
		Colors([Normal, Inverted]),
	]

	## One subscription for each setting, for an effect site's plan.
	changes : {} -> List(Engine.Ask(Change, [Refused]))

	## The facts after a change.
	apply : SystemFacts, Change -> SystemFacts
}
```

```roc
main = Engine.program_store(
	{ media: SystemFacts.queries },
	start,
	|boot| view(SystemFacts.at_boot(boot) ?? SystemFacts.usual),
)

# In the view, a site that keeps a cell in step with the system:
Engine.watch(
	Engine.const({}),
	|_| SystemFacts.changes({}),
	Engine.react(
		|_, answer|
			match answer {
				Ok(change) => [cells.facts.update(|facts| facts.apply(change))]
				Err(Refused) => []
			},
	),
)
```

The module name is Windows' (`roc-native-windows/platform/SystemFacts.roc`). The shape differs in four ways, each because macOS differs:

- Every field is a tag union. Windows has `reduced_motion : Bool`; the style guide here asks for a closed set to be a tag.
- No `high_contrast` palette. Windows High Contrast replaces the app's colours with eight system colours and hands them to the app. macOS Increase contrast changes how AppKit draws its semantic colours, which `Ui.Color` already follows (`docs/ui.adoc:461-464`), so there is no palette to give.
- No `accent`, `dpi_scale` or `ui_font`. `Ui.Color`'s `Accent` is the user's accent colour wherever a colour is taken, a surface's scene included (`host/Views.swift:671`). A surface is drawn in points. Text uses the system font through `TextStyle`.
- Delivery is by the engine's media queries. Windows passes the record to a handler on `Ui.window`; this platform has no window builder.

## Host work

None. The module is Roc over `Engine.boot_media`, `Engine.media_changes` and `Ask.map_ok`, and it is the one place the five query strings are written. `platform/main.roc` adds `SystemFacts` to `exposes` and imports it, and `platform/test.roc`, the package root the roc-star issue adds, lists it so the suite can import it. After "Take roc-signals engine 0.10.0 and own the platform's services" the same two functions come from the platform's `Environment` module, and nothing in `SystemFacts` changes.

`at_boot` runs wherever the app's `view` runs, on the main thread. Each subscription's answer arrives as a turn on the main thread.

The decoding is one pure function, `from_matches : (Str -> Try(Bool, [Undeclared])) -> Try(SystemFacts, [Undeclared(Str)])`, which `at_boot` calls with `Engine.boot_media(boot, _)`. It is kept apart so a test can call it without building a `Boot`.

## Modelling

Quint: none. This issue adds no host code. The state machine under it, subscriptions against changing settings, is `models/media_queries.qnt` in "Answer the system-setting media queries and report their changes".

roc-star, under "Check pure Roc with roc-star correctness and performance suites":

- `tests/star/system-facts/correctness.roc`, one target, `facts`. Its generator gives five booleans and a list of up to 64 changes. It checks that `from_matches` over the five answers gives the record with each field's tag matching its answer; that leaving any one query out gives `Undeclared` with that query's text; that `queries` has five distinct entries, each of which `from_matches` asks for exactly once; that `apply` changes its one field and no other; and that applying the whole list gives, for each field, the value of the last change to it, or the starting value when none touched it.
- `tests/star/system-facts/perf.roc`, one workload: applying a list of `n` changes, `n` from 64 to 4,096, with `max_growth: Linear`. A single `apply` allocates nothing beyond the record.

## Tests

A spec gives the settings with `initial-media` and changes them with `set-media`, so no system setting is read.

- `expect`s in the module: `usual` equals `from_matches` with every query false, and `at_boot` of the engine's default boot is `Undeclared`.
- Music (`examples/starter`): a spec for each of the two behaviours under Examples, each setting the query in setup and then turning it off.
- `tests/apps/builders` shows the whole record as text and has a spec that changes each field in turn.

## Documentation

- `docs/ui.adoc`, reference: a new "System settings" section after "The environment at launch", with the record, `queries`, `at_boot`, `changes`, `apply` and what each field follows in System Settings.
- `docs/accessibility.adoc`, how-to: "Follow the user's settings" is rewritten around `SystemFacts`, with a step for each field. Stop or slow animation for `motion`. Put a solid backing behind text over a picture for `contrast` and `transparency`. Leave `scheme` alone for colours `Ui.Color` already adapts. Music is the worked case, and what it does under each setting is written here.
- An author is told that `media: SystemFacts.queries` must be declared, that a spec sees `usual` unless its setup says otherwise, and that the accent colour and the display scale are not in the record and why.
- Release notes: "`SystemFacts` gives the user's colour scheme, contrast, motion, transparency and colour-inversion settings as one record, at launch and as they change."

## Examples

Music (`examples/starter`) shows this, and no new example is needed. It is a music player with lyrics drawn over an animated visual (`examples/starter/src/Visual.roc:33`), which is the case these settings exist for.

- With `motion: Reduced` its visual is paced `OnDemand` and holds still. The media-queries issue did this with one query string; here the string gives way to `facts.motion`.
- With `contrast: Increased` or `transparency: Reduced` the lyrics get a solid `WindowBackground` box behind them, so the words are read against a flat colour and no longer against a moving picture.

A reader learns the whole pattern from three places, each commented: `media: SystemFacts.queries` in `main`, the cell that holds the record, and the one effect site that keeps it current. What Music does under each setting is described in the manual (`docs/accessibility.adoc`), and its README gains nothing. Music is what `macos.roc init` writes, so `cli/Bundle.roc` is regenerated.

## Open questions

- Should `at_boot` crash on an undeclared query, where the sketch answers a `Try`? A missing declaration is the author's mistake and is found on the first run either way. I recommend the `Try`: the type then tells the author a declaration is needed, and `?? SystemFacts.usual` is a short answer to it.
- Should the record carry Differentiate without colour? It has no media query, so the host would need a second channel for one fact. I recommend leaving it out until an app asks.

## References

- `roc-native-windows/platform/SystemFacts.roc`, `roc-native-windows/docs/ui.adoc` (display scale, contrast and motion).
- roc-signals 0.8.0-rc2 `design.md`: `boot_media`, `media_changes`, `Ask.map_ok`.
- roc-star `docs/getting-started.adoc`, `docs/performance.adoc`.
- https://developer.apple.com/design/human-interface-guidelines/accessibility
- https://developer.apple.com/design/human-interface-guidelines/dark-mode
