---
title: Add SystemFacts, typed system settings read from the media queries
area: accessibility
kind: feature
size: S
depends_on: [Answer the system-setting media queries and report their changes, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/SystemFacts.roc (new), platform/main.roc, platform/test.roc, tests/star/system-facts (new), tests/apps/builders, docs/services.adoc, docs/accessibility.adoc, docs/search-config.tsv, examples/starter, cli/Bundle.roc]
---

An author reads the user's display and accessibility settings as one typed record, `facts.motion` or `facts.scheme`, instead of managing five raw CSS query strings and `Bool` flags. Today `platform/` exposes no `SystemFacts` module (`platform/main.roc`). `SystemFacts` is a pure Roc module over `Engine.boot_media` and `Environment.media_changes` that owns the five query strings and decodes them at the door into closed tag unions.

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
	is_eq : _
	to_hash : _

	## The media queries a program declares to use this module:
	## `Engine.program_store({ media: SystemFacts.queries }, …)`.
	queries : List(Str)

	## The settings a Mac has out of the box, and a spec that sets none.
	usual : SystemFacts

	## The settings at launch. `Undeclared` names the first query the
	## program did not put in `ProgramProps.media`.
	at_boot : Engine.Boot -> Try(SystemFacts, [Undeclared(Str)])

	## Pure decoder over a query-matching lookup, separated for testing.
	from_matches : (Str -> Try([Matches, DoesNotMatch], [Undeclared])) -> Try(SystemFacts, [Undeclared(Str)])

	## One setting's new value.
	Change := [
		Scheme([Light, Dark]),
		Contrast([Standard, Increased]),
		Motion([Full, Reduced]),
		Transparency([Full, Reduced]),
		Colors([Normal, Inverted]),
	].{
		is_eq : _
		to_hash : _
	}

	## Subscriptions for all five settings, for an effect site's plan.
	changes : () -> List(Engine.Ask(Change, [Refused]))

	## The facts after applying one change.
	apply : SystemFacts, Change -> SystemFacts
}
```

```roc
main = Engine.program_store(
	{ media: SystemFacts.queries },
	|boot| {
		facts: Engine.cell(SystemFacts.at_boot(boot) ?? SystemFacts.usual),
		# … other store cells
	},
	|_boot| view(),
)

# In the view, a site that keeps `cells.facts` in step with live changes:
Engine.watch(
	Engine.const({}),
	|_| SystemFacts.changes(),
	Engine.react(
		|_, answer|
			match answer {
				Ok(change) => [cells.facts.update(|facts| facts.apply(change))]
				Err(Refused) => []
			},
	),
)
```

Initializing `cells.facts` inside `start` from `boot` (rather than only passing `boot` to `view` while starting `cells.facts` at `usual`) avoids overwriting boot-time settings when the first live `Change` updates only one field. Combined with `accessibility/11`'s boot-to-subscribe delta guarantee (where `subscribe` checks current `settings` against `booted` and emits an immediate non-final update if any setting flipped between boot and mount), `cells.facts` stays exact across launch races.

The module name follows Windows (`roc-native-windows/platform/SystemFacts.roc`), adapted for macOS:

- Every field is a closed tag union (`[Full, Reduced]`, `[Light, Dark]`, etc.) instead of `Bool`.
- Raw `Bool` values from `Engine.boot_media` / `Environment.media_changes` are converted at the door (`[Matches, DoesNotMatch]`) into each field's domain tag, and independent `from_matches` lookups compose cleanly with a record builder (`map2`).
- No `high_contrast` palette, `accent`, `dpi_scale`, or `ui_font`: `Ui.Color` semantic colours and `Accent` adapt automatically, surfaces draw in points, and text uses `TextStyle`.
- Delivery uses `Environment.media_changes` because macOS has no single-window `on_system_facts` callback.

## Host work

None. `SystemFacts` is pure Roc in `platform/SystemFacts.roc` over `Engine.boot_media` and `Environment.media_changes` (`Ask.map_ok`). `platform/main.roc` exposes `SystemFacts`, and `platform/test.roc` exposes it to `roc-star` suites.

`at_boot` runs on `@MainActor` during `start` / `view`; each subscription update arrives as a turn on `@MainActor`.

## Modelling

Quint: none. This issue adds no host code; the subscription state machine is `models/media_queries.qnt` (`accessibility/11`).

roc-star, under `tests/star/system-facts/`:

- `tests/star/system-facts/correctness.roc`, target `facts`: generates five `[Matches, DoesNotMatch]` values and up to 64 `Change` values; verifies `from_matches` maps every setting tag accurately, omitting any one query yields `Err(Undeclared(query))` with that exact query string, `queries` contains 5 distinct strings each queried once by `from_matches`, `apply` updates only the targeted field, and folding a sequence of changes leaves each field at its last `Change` (or starting value if untouched).
- `tests/star/system-facts/perf.roc`, workload `apply changes`: applies a list of `n` `Change`s (`n` from 64 to 4,096) with `max_growth: Linear` (O(1) allocation per `apply`).

## Tests

Specs seed settings with `initial-media` and mutate them with `set-media`, independent of the host Mac's settings.

- `##`-documented `expect`s in `platform/SystemFacts.roc`: `usual` equals `from_matches` with all `DoesNotMatch`; `from_matches` with each individual query missing returns `Err(Undeclared(query))`; `at_boot` on a boot without declared media returns `Err(Undeclared(...))`; `queries` has 5 distinct entries; `apply` updates each of the 5 `Change` variants accurately; `==` (`is_eq`) compares records structurally.
- Music (`examples/starter`): specs for `motion: Reduced` and `contrast: Increased` / `transparency: Reduced`, toggling each in setup and via `set-media`.
- `tests/apps/builders`: renders the full `SystemFacts` record and tests `set-media` updates for all five fields plus a boot-to-subscribe change race.

## Documentation

- `docs/services.adoc` (reference, new `[#system-facts]` section after "The environment at launch"): document `SystemFacts`, `queries`, `usual`, `at_boot`, `from_matches`, `Change`, `changes`, `apply`, and what each field follows in System Settings; add `SystemFacts` to `docs/search-config.tsv`.
- `docs/accessibility.adoc` (how-to): rewrite `[#follow-system-settings]` around `SystemFacts`, explaining `motion` (pause/slow animation), `contrast`/`transparency` (solid backing under text over artwork), and `scheme` (already handled by semantic `Ui.Color`), with Music as the worked example.
- Release notes: "`SystemFacts` gives the user's colour scheme, contrast, motion, transparency and colour-inversion settings as one typed record, at launch and as they change."

## Examples

Music (`examples/starter`) sets `media: SystemFacts.queries` in `main`, stores `facts` in its store initialized from `boot`, and keeps it updated via `SystemFacts.changes()`:

- With `motion: Reduced`, its visual paces `OnDemand` and holds still.
- With `contrast: Increased` or `transparency: Reduced`, lyrics over the artwork gain a solid `WindowBackground` box behind them.

Regenerate `cli/Bundle.roc` via `blueprint run check -- tool --update`.

## Decisions

- **Return `Try(SystemFacts, [Undeclared(Str)])` from `at_boot` rather than crashing**: Failing to declare `SystemFacts.queries` is caught on the first run either way, and returning `Try` lets the type enforce handling (`?? SystemFacts.usual`) while naming the missing query.
- **Omit Differentiate without Colour**: It has no CSS media query and no dedicated channel yet; semantic controls avoid colour-only state and charts follow `contrast: Increased`.

## Acceptance Criteria

- [ ] `platform/SystemFacts.roc` defines `SystemFacts` and `Change` with derived `is_eq`/`to_hash`, `changes : () -> ...` (zero-arg `()`), closed tag unions (zero `Bool` in public API), and pure `from_matches` / `apply` with `##`-documented `expect`s covering all tags and `Undeclared` errors.
- [ ] `platform/main.roc` and `platform/test.roc` expose `SystemFacts`, and `tests/star/system-facts/{correctness,perf}.roc` pass via `macos.roc star` (`max_growth: Linear` up to 4,096 changes).
- [ ] `examples/starter` initializes `cells.facts` from `boot` in `start`, updates via `SystemFacts.changes()`, passes its motion/contrast/transparency specs, and regenerates `cli/Bundle.roc`.
- [ ] `tests/apps/builders`, `docs/{services,accessibility}.adoc`, `docs/search-config.tsv`, and `blueprint run check` pass.

## References

- `roc-native-windows/platform/SystemFacts.roc`, `roc-native-windows/docs/ui.adoc` (display scale, contrast and motion).
- roc-signals 0.10.0 `design.md`: `boot_media`, `media_changes`, `Ask.map_ok`.
- roc-star `docs/getting-started.adoc`, `docs/performance.adoc`.
- https://developer.apple.com/design/human-interface-guidelines/accessibility
- https://developer.apple.com/design/human-interface-guidelines/dark-mode
