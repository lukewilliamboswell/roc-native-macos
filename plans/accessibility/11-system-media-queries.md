---
title: Answer the system-setting media queries and report their changes
area: accessibility
kind: feature
size: M
depends_on: [Check host state machines with Quint models in the gate, Unit-test the Swift host in the check gate, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/Environment.roc, host/core/MediaQueries.swift (new), host/effects/Media.swift (new), host/app/Boot.swift, host/effects/Effects.swift, host/window/Hover.swift, host/driver/Spec.swift, host/driver/Simulated.swift, host/interfaces.json, models/media_queries.qnt (new), cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, tests/star/spec, tests/apps/builders, docs/services.adoc, docs/wire-numbers.adoc, docs/specs.adoc, docs/tool.adoc, docs/architecture.adoc, docs/accessibility.adoc, docs/releasing.adoc, docs/conventions.adoc, host/tests/MediaQueriesModelTests.swift (new), examples/starter, cli/Bundle.roc]
---

An app can read whether the user has dark mode, Increase contrast, Reduce motion, Reduce transparency, or Invert colours enabled, at launch and whenever one changes, so a music player can hold its visual still and a chart can pick a high-contrast palette. Under Engine 0.10.0, `ProgramProps.media` declares queries, `Engine.boot_media` reads them at boot, and `Environment.media_changes` / `Environment.snapshot` (`platform/Environment.roc`) follow changes. Today the host answers only two queries and reports no changes (`host/app/Boot.swift`, `host/effects/Effects.swift`).

Three defects sit in the same paths:

- The colour scheme reads `UserDefaults.standard.string(forKey: "AppleInterfaceStyle")`, so `ROC_APPEARANCE=dark` draws the app dark (`host/app/App.swift`) while telling Roc the scheme is light.
- Specs read the host Mac's live settings, so an app branching on scheme produces different dumps on dark and light Macs.
- `Environment.snapshot` (`SERVICE_FX` kind `22`) is dropped without answering (`host/effects/Effects.swift`), so callers hang forever.

## Proposed API

No new Roc API. The host answers these queries, with spaces and letter case ignored as today:

| Query | True when |
| --- | --- |
| `(prefers-color-scheme: dark)`, `(prefers-color-scheme: light)` | the app's effective appearance is dark, or light |
| `(prefers-contrast: more)`, `(prefers-contrast: no-preference)` | Increase contrast is on, or off |
| `(prefers-reduced-motion: reduce)`, `(prefers-reduced-motion: no-preference)` | Reduce motion is on, or off |
| `(prefers-reduced-transparency: reduce)`, `(prefers-reduced-transparency: no-preference)` | Reduce transparency is on, or off |
| `(inverted-colors: inverted)`, `(inverted-colors: none)` | Invert colours is on, or off |

```roc
main = Engine.program_store(
	{ media: ["(prefers-reduced-motion: reduce)"] },
	start,
	|boot| view(Engine.boot_media(boot, "(prefers-reduced-motion: reduce)")),
)
```

These are the CSS names for the same settings, which the engine's API is written around and which an app shared with a web host already uses. Windows delivers its settings another way, through a `SystemFacts` record on `Ui.window`'s `on_system_facts` (`roc-native-windows/platform/SystemFacts.roc`). This platform has no window builder, and the engine channel exists, so the host answers it. "Add SystemFacts, typed system settings read from the media queries" puts the typed record over it.

A declared query the host does not know stops the app at launch with one sentence that names the query and lists the ones above. Today it is false without a word (`docs/ui.adoc:829-831`), which hides a misspelt query. `AGENTS.md` asks for that: an unknown command or effect in the host is a fatal error.

### In a spec

A driven run never reads the Mac's settings. The engine's own spec grammar already has the forms (roc-signals 0.10.0 `design.md`, "Layout and media steps"), and this platform takes them unchanged:

```scheme
(test "the visual holds still under Reduce motion"
  (setup (initial-media "(prefers-reduced-motion: reduce)" true))
  (steps
    (expect-visible (button "Show motion"))
    (expect-media-subscriptions "(prefers-reduced-motion: reduce)" 1)
    (set-media "(prefers-reduced-motion: reduce)" false)
    (expect-absent (button "Show motion"))))
```

`(initial-media "QUERY" true|false)` in setup gives a declared query's value at boot; one not named is false. `(set-media "QUERY" true|false)` answers its subscriptions. Both refuse a query the app did not declare. `set-media` changes what the app is told and leaves the appearance the host draws in alone; `ROC_APPEARANCE` still sets that. Setup reaches the host as `initial-time` and `local-storage` do (`cli/Spec.roc`, `host/driver/Spec.swift`).

## Host work

- The pure state machine `MediaQueries` lives in `host/core/MediaQueries.swift` (Foundation-only, passing `Build.core_import_check`) behind a `MediaFacts` struct so `MediaQueriesModelTests` can drive it without AppKit. AppKit observation and service registration live in `host/effects/Media.swift`.
- `NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])` supplies colour scheme (following both System Settings and `ROC_APPEARANCE`, which `App.swift` applies before `Host.start()`). The other four read `NSWorkspace.shared`: `accessibilityDisplayShouldIncreaseContrast`, `accessibilityDisplayShouldReduceMotion`, `accessibilityDisplayShouldReduceTransparency`, and `accessibilityDisplayShouldInvertColors`.
- Under Engine 0.10.0 (`ServiceTable`, `Authority.free`), `media_changes` (`SERVICE_FX` kind `16`, `query:str`) activates kind `16` (and kind `22` below) in `docs/wire-numbers.adoc` and `platform/Environment.roc`. Subscriptions stay open until `cancelEffect` or `teardownEffects`. Non-final updates send `Host.answer` with `terminal = 0`, `tag = 22`, `matches:u8` on `@MainActor`.
- To handle a setting flip between boot and subscription mount, `MediaQueries` snapshots `booted[query]` when writing section 6 of `Boot`. When `subscribe(id, query)` arrives, if the current `settings[query]` already differs from `booted[query]`, `subscribe` sets `lastSent = booted[query]` and immediately posts the current value on the next turn/async hop so the app never misses a transition across boot.
- Two coalesced sources of change: `ContentView.viewDidChangeEffectiveAppearance()` (`host/window/Hover.swift`) and `NSWorkspace.shared.notificationCenter` observing `NSWorkspace.accessibilityDisplayOptionsDidChangeNotification` on `.main`. Multiple windows firing `viewDidChangeEffectiveAppearance()` in one run-loop pass coalesce so `deliverChange()` runs at most once per change.
- `Environment.snapshot` (`SERVICE_FX` kind `22`) answers on `@MainActor` with `terminal = 1`, `tag = 31` containing boot sections 1–4 and 6–11 (`host/app/Boot.swift`) without the mount root. On `reload()`, the retired `Host` clears its subscriptions (`cancelAll`), and in-flight hops re-check `Requests` / `Host` liveness so stale answers never reach a new instance.

Catalog (`host/interfaces.json`, per `host/PROVENANCE.md`): `_OBJC_CLASS_$_NSWorkspace` and `_NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification` join AppKit's entry with Apple developer documentation pages as evidence (plus any Swift overlay helper symbols reported by `nm -u` during `blueprint run build -- host`). `NSAppearance` and its names are already in `host/interfaces.json`.

## Modelling

Quint: `models/media_queries.qnt`, replay only: every transition runs on `@MainActor` (`NSWorkspace` notification is registered on `.main`, and `viewDidChangeEffectiveAppearance()` runs on `@MainActor`). System setting changes enter as environment action `settingChanged`.

- Bounds are constants of `module media_queries_rules`: three queries and four subscription ids in simulation (real host cap: 32 declared queries).
- State: `settings`, `subs` (`query`, `lastSent`), `inFlight`, `sent`, `booted`.
- Actions matching `MediaQueries` methods: `boot`, `subscribe(id, query)`, `cancelEffect(id)`, `settingChanged(query)`, `deliverChange`, `environment(id)`, `reload`, `cancelAll`. `step` calls each directly inside `any { … }` with matching `nondet` names.
- Invariants in `allInvariants`: `invNoAnswerAfterCancel`, `invNoRepeat`, `invFirstChangeDiffersFromBoot`, `invCurrentAtRest`, `invUndeclaredRefused`.
- Witnesses: `toggleTwiceBeforeDeliveryTest`, `changeRacesCancelTest`, `changeDuringReloadTest`, `changeBetweenBootAndSubscribeTest`, `twoSubsOneQueryTest`, `environmentAfterChangeTest`.
- Host test: `host/tests/MediaQueriesModelTests.swift` replays generated traces against `MediaQueries`, verifies all six witnesses, and runs a 32-query seeded walk.

roc-star: `tests/star/spec/correctness.roc` gains target `media-forms`. `initial-media`, `set-media`, and `expect-media-subscriptions` with generated query strings round-trip through print/parse; queries empty or over 256 bytes and duplicate queries in setup are refused with clear position errors. No performance workload is needed because declared queries are capped at 32.

## Tests

A driven run never reads the Mac's settings or observes `NSWorkspace`, reading strictly from spec setup and `set-media`.

- Music (`examples/starter`): the spec above verifying boot and live change behavior.
- `tests/apps/builders`: declares all ten queries, displays each, tests boot values, `set-media` updates, subscription cancellation, and `Environment.snapshot`.
- A second fixture in `tests/apps/builders` declaring `(min-width: 600px)` stops at launch with the fatal sentence naming the query and supported queries.
- `cli/Spec.roc` and `cli/SpecRun.roc` have `expect`s for valid and invalid forms and are copied byte-identically to `scripts/src/`.

## Documentation

- `docs/services.adoc` (reference, "The environment at launch"): add the supported queries table, what System Settings toggle each follows, live change reporting, and fatal behavior for unknown queries.
- `docs/wire-numbers.adoc`: move service kinds `16` and `22` (answer tags `22` and `31`) from retired to active under `Environment`.
- `docs/specs.adoc` (reference): "Setup" gains `initial-media`, "Steps" gains `set-media`, "Expectations" gains `expect-media-subscriptions`. `docs/tool.adoc` ("Environment variables") notes `ROC_APPEARANCE` also sets the reported colour scheme.
- `docs/architecture.adoc` (explanation): update Boot table media row, `ServiceTable` kinds `16` and `22`, and Mermaid sequence diagram from System Settings through `.main` to `Environment.media_changes`.
- `docs/accessibility.adoc` (how-to): `[#follow-system-settings]` walks through declaring, reading at boot, and subscribing to changes, using Music's Reduce motion as the example.
- `docs/releasing.adoc` ("Checks by hand" > `[#accessibility-by-hand]`): add a step toggling all four settings in System Settings while Music plays. `docs/conventions.adoc` ("The models"): add `models/media_queries.qnt`.
- Release notes: "The host answers the colour-scheme, contrast, reduced-motion, reduced-transparency and inverted-colours media queries and reports their changes (`Environment.media_changes`, `Environment.snapshot`). An unknown declared query now stops the app at launch."

## Examples

Music (`examples/starter`) declares `(prefers-reduced-motion: reduce)`, paces its visual `OnDemand` while true, and offers a `"Show motion"` toggle. Comments explain the declaration in `main`, the boot read, and the watch site. `cli/Bundle.roc` is regenerated via `blueprint run check -- tool --update`. (`accessibility/12` replaces the raw query string with `SystemFacts`.)

## Decisions

- **Omit Differentiate without Colour from CSS media queries**: It has no standard CSS query, the builder contract forbids colour-only state, and charts use `(prefers-contrast: more)`.
- **Omit display-scale queries such as `(min-resolution: 2dppx)`**: Surfaces draw in points and the host selects backing scale automatically.
- **Keep unknown declared queries fatal at launch**: Matches `AGENTS.md` (no silent skips) and catches misspelt queries immediately instead of silently returning false.

## Acceptance Criteria

- [ ] `host/core/MediaQueries.swift` (Foundation-only, passing `Build.core_import_check`), `host/effects/Media.swift`, `host/app/Boot.swift`, `host/effects/Effects.swift`, and `host/window/Hover.swift` implement all 10 queries (using `NSApp.effectiveAppearance` + `NSWorkspace.shared`), coalesced live updates, boot-to-subscribe delta delivery, `SERVICE_FX` kinds `16`/`22` (`Authority.free`, tags `22`/`31`), and fatal unknown-query errors.
- [ ] `host/interfaces.json` records `_OBJC_CLASS_$_NSWorkspace` and `_NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification` with Apple docs evidence per `host/PROVENANCE.md`, and `blueprint run build -- host` passes symbol audit.
- [ ] `models/media_queries.qnt` passes `quint test` and `quint run --mbt` (all 5 invariants and 6 witnesses including `changeBetweenBootAndSubscribeTest`), and `host/tests/MediaQueriesModelTests.swift` replays them cleanly in plain, ASan, and TSan builds.
- [ ] `cli/Spec.roc` and `cli/SpecRun.roc` (copied byte-identically to `scripts/src/`) + `tests/star/spec/correctness.roc` (`media-forms`) support `initial-media`, `set-media`, and `expect-media-subscriptions`.
- [ ] `examples/starter` (`cli/Bundle.roc` regenerated), `tests/apps/builders`, `docs/{services,wire-numbers,specs,tool,architecture,accessibility,releasing,conventions}.adoc`, and `blueprint run check` pass.

## References

- roc-signals 0.10.0 `design.md`: "Connectivity, visibility and media"; Appendix B, effect kinds 16 and 22 and result tags 22 and 31; "Layout and media steps".
- `roc-native-windows/platform/SystemFacts.roc`, `roc-native-windows/platform/Environment.roc`, `roc-native-windows/docs/ui.adoc` (system facts on `Ui.window`).
- https://developer.apple.com/documentation/appkit/nsworkspace/accessibilitydisplayoptionsdidchangenotification
- https://developer.apple.com/documentation/appkit/nsworkspace/accessibilitydisplayshouldincreasecontrast
- https://developer.apple.com/documentation/appkit/nsworkspace/accessibilitydisplayshouldreducemotion
- https://developer.apple.com/documentation/appkit/nsworkspace/accessibilitydisplayshouldreducetransparency
- https://developer.apple.com/documentation/appkit/nsworkspace/accessibilitydisplayshouldinvertcolors
- https://developer.apple.com/documentation/appkit/nsapplication/effectiveappearance
- https://developer.apple.com/documentation/appkit/nsview/viewdidchangeeffectiveappearance()
