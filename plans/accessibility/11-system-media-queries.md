---
title: Answer the system-setting media queries and report their changes
area: accessibility
kind: feature
size: M
depends_on: [Check host state machines with Quint models in the gate, Unit-test the Swift host in the check gate, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [host/Media.swift (new), host/Boot.swift, host/Effects.swift, host/Hover.swift, host/Spec.swift, host/Simulated.swift, host/interfaces.json, models/media_queries.qnt (new), cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, tests/star/spec, tests/apps/builders, docs/ui.adoc, docs/specs.adoc, docs/tool.adoc, docs/architecture.adoc, docs/accessibility.adoc, docs/contributing.adoc, host/tests/MediaQueriesModelTests.swift (new), examples/starter, cli/Bundle.roc]
---

An app can read whether the user has dark mode, Increase contrast, Reduce motion or Reduce transparency on, at launch and each time one changes, so a music player can hold its visual still and a chart can pick a second set of colours. The engine's media-query channel already carries this: a program declares queries in `ProgramProps.media`, reads them with `Engine.boot_media`, and follows them with `Engine.media_changes` (`platform/Engine.roc:459-460`, `981-983`). The host answers two queries and reports no changes. `mediaMatches` knows `(prefers-color-scheme: dark)` and `light` and calls every other query false (`host/Boot.swift:152-162`), and a `media_changes` subscription is read and dropped (`host/Effects.swift:45-46`).

Three more defects sit in the same lines:

- The colour scheme is read from the user default `AppleInterfaceStyle`, so `ROC_APPEARANCE=dark` draws the app dark (`host/App.swift:30-36`) while the app is told the scheme is light.
- A spec reads the real setting of the Mac it runs on. An app that branches on the scheme records a different dump on a dark Mac.
- `Engine.environment`, the request for these facts after launch, is one of the effects the host reads and never answers (`host/Effects.swift:35-36`), so an app that asks waits for ever.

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

A driven run never reads the Mac's settings. The engine's own spec grammar already has the forms (roc-signals 0.8.0-rc2 `design.md`, "Layout and media steps"), and this platform takes them unchanged:

```scheme
(test "the visual holds still under Reduce motion"
  (setup (initial-media "(prefers-reduced-motion: reduce)" true))
  (steps
    (expect-visible (button "Show motion"))
    (expect-media-subscriptions "(prefers-reduced-motion: reduce)" 1)
    (set-media "(prefers-reduced-motion: reduce)" false)
    (expect-absent (button "Show motion"))))
```

`(initial-media "QUERY" true|false)` in setup gives a declared query's value at boot; one not named is false. `(set-media "QUERY" true|false)` answers its subscriptions. Both refuse a query the app did not declare. `set-media` changes what the app is told and leaves the appearance the host draws in alone; `ROC_APPEARANCE` still sets that. Setup reaches the host as `initial-time` and `local-storage` do (`cli/Spec.roc:716-719`, `host/Spec.swift:104`).

## Host work

- One type, `MediaQueries` in a new `host/Media.swift`, answers a query at boot and holds the subscriptions. Its methods carry the model's action names, and it reads the system through a struct of facts a test can set. The scheme is `NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])`, which follows the system and `ROC_APPEARANCE` alike. The other four read `NSWorkspace.shared`: `accessibilityDisplayShouldIncreaseContrast`, `accessibilityDisplayShouldReduceMotion`, `accessibilityDisplayShouldReduceTransparency` and `accessibilityDisplayShouldInvertColors`.
- A `media_changes` subscription (effect kind 16, `query:str`) is kept until the engine cancels it. When a query's answer changes, the host sends result tag 22 with the new `matches:u8`, once for a change, on the main thread through `send`, as every effect answer goes.
- Two sources of change. The window's content view (`ContentView`, `host/Hover.swift`) overrides `viewDidChangeEffectiveAppearance()`, as `Surface` already does to redraw (`host/Views.swift:156-159`). And the host observes `NSWorkspace.accessibilityDisplayOptionsDidChangeNotification` on `NSWorkspace.shared.notificationCenter`, delivered to the main queue. Each re-reads the subscribed queries and sends those whose answer differs from the last one sent.
- `Engine.environment` (effect kind 22) is answered one task later with result tag 31: boot sections 1 to 4 and 6 to 11, written by the code `host/Boot.swift:112-127` already has, without the mount root. Kind 22 leaves the list of effects the host never answers.

Catalog: the class `NSWorkspace` and the constant `NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification` join AppKit's entry in `host/interfaces.json`, each with its documentation page as evidence. `NSAppearance` and its two names are there already (`host/interfaces.json:1812-1817`, `1900`). The build's audit names the exact set.

This is written against the pinned engine, protocol 23. "Take roc-signals engine 0.10.0 and own the platform's services" moves media changes and the environment snapshot into the platform's own `Environment` module, which keeps the same numbers on Windows: service kinds 16 and 22 and answer 22 (`roc-native-windows/platform/Environment.roc:12-22`), with `media_changes : Str -> Engine.Ask(Bool, [Refused])` unchanged (`:48`). So the two issues can land in either order. What this issue adds, the answers from AppKit, the two sources of change and the spec forms, is the same under both; only the envelope around an answer differs.

## Modelling

Quint: `models/media_queries.qnt`, under "Check host state machines with Quint models in the gate". It is replay only: every transition is on the main thread. The observer is registered on the main queue and the view's appearance callback runs there, so no host code runs on the thread the system posts from. The system changing a setting is the model's environment, the action `settingChanged`, and the host records nothing for it.

- Bounds are constants of `module media_queries_rules`: three queries and four subscription ids in simulation; the host's real bound is the engine's 32 declared queries.
- State: `settings`, the system's current answer for each query; `subs`, the live subscriptions, each with its query and `lastSent`; `inFlight`, the change notifications posted and not yet run on the main queue; `sent`, the answers given to the engine in order; `booted`, the answers the last boot carried.
- Actions, with `MediaQueries`' method names: `boot` (reads `settings` into section 6), `subscribe(id, query)` for effect kind 16, `cancelEffect(id)`, `settingChanged(query)` (flips a setting and adds to `inFlight`), `deliverChange` (re-reads every subscribed query and sends what differs), `environment(id)` for kind 22, `reload`, and `cancelAll` at teardown. `step` calls each one directly inside `any { … }`, with every `nondet` named as the parameter it fills.
- Invariants, joined in `allInvariants`. `invNoAnswerAfterCancel`: nothing is sent for a cancelled or torn-down subscription. `invNoRepeat`: two answers in a row for one subscription differ. `invFirstChangeDiffersFromBoot`: a subscription's first answer differs from the value boot gave for its query. `invCurrentAtRest`: with `inFlight` empty, every subscription's `lastSent`, or its boot value when nothing was sent, equals `settings`. `invUndeclaredRefused`: a query outside the declared set is never subscribed.
- Witness runs to keep: `toggleTwiceBeforeDeliveryTest` (on then off before delivery sends nothing), `changeRacesCancelTest`, `changeDuringReloadTest` (the new boot carries the new value and no stale answer follows), `twoSubsOneQueryTest`, `environmentAfterChangeTest`.
- Host test: `host/tests/MediaQueriesModelTests.swift`. It replays the model's generated traces against `MediaQueries`, setting the facts struct where a step is `settingChanged` and comparing `sent` with the trace; it restates the five witnesses as cases of the same names; and it runs a seeded walk at 32 queries.

roc-star: `tests/star/spec/correctness.roc` gains a target `media-forms`. `initial-media`, `set-media` and `expect-media-subscriptions` with a generated query string print and parse back to themselves; a query over 256 bytes or an empty one is refused, as the engine's own limit is; a setup with the same query twice is refused. No performance workload: a program declares at most 32 queries, so the cost has a small fixed bound. No platform Roc changes.

## Tests

A driven run never reads the Mac's settings and never observes the system's notifications. Its answers come from the spec's setup and its `set-media` steps, so the gate gives the same result on a dark Mac and a light one.

- Music (`examples/starter`): the spec above, which checks the app is told at boot and again on a change.
- `tests/apps/builders` declares all ten queries and shows each as a line of text. Specs cover every query's boot value, a `set-media` change for each, a subscription cancelled when its site goes, and `Engine.environment` answered with the setup's media values.
- A second program in `tests/apps/builders` that declares `(min-width: 600px)` is expected to stop at launch with the one sentence.
- `cli/Spec.roc` parses the three forms, with `expect`s for their mistakes, and is copied to `scripts/src/Spec.roc`; `cli/SpecRun.roc` likewise if the setup record crosses it.

## Documentation

- `docs/ui.adoc`, reference: "The environment at launch" (lines 827-834) gains the table of queries, what each follows in System Settings, that changes are reported, and that an unknown query stops the app.
- `docs/specs.adoc`, reference: "Setup" gains `initial-media`, "Steps" gains `set-media` and "Expectations" gains `expect-media-subscriptions`. `docs/tool.adoc`, reference: "Environment variables" says that `ROC_APPEARANCE` (`docs/apps.adoc:1052` today) also sets the scheme the app is told. No variable is added.
- `docs/architecture.adoc`, explanation: the boot table's media row, effect kinds 16 and 22 among those the host answers, and the two sources of change, with a Mermaid sequence diagram from System Settings through the main queue to the engine's subscription.
- `docs/accessibility.adoc`, how-to: "Follow the user's settings" gains the steps to declare a query, read it at boot and follow its changes, with Music's Reduce motion as the worked case.
- `docs/contributing.adoc`, how-to: "Accessibility by hand" gains a step: switch each of the four settings in System Settings while Music plays and watch it follow.
- An author is told that a query must be declared, that at most 32 can be, and that a spec's value is false unless the setup says otherwise.
- Release notes: "The host answers the colour-scheme, contrast, reduced-motion, reduced-transparency and inverted-colours media queries and reports their changes. `Engine.environment` is answered. A declared query the host does not know now stops the app at launch."

## Examples

Music (`examples/starter`) shows this, and no new example is needed. Its visual is drawn at the display's pace whatever the user's Reduce motion setting (`examples/starter/src/Visual.roc:47`, `pacing: Engine.const(Display)`). It declares `(prefers-reduced-motion: reduce)`, and while the query is true its surface is paced `OnDemand`, so the picture holds still, and a "Show motion" button lets the user ask for the animation anyway. A user who has asked the system for less motion gets it without finding a setting in the app.

The new code is three short pieces, each with a comment a reader can follow: the declaration in `main`, the boot read that decides the first frame, and the effect site that follows changes. Music is what `macos.roc init` writes, so every new project starts with the pattern, and `cli/Bundle.roc` is regenerated. "Add SystemFacts, typed system settings read from the media queries" then replaces the query string with the typed record.

## Open questions

- Differentiate without colour has no CSS media query. Should the host answer an invented one? I recommend leaving it out. The builder contract already says no control tells anything by colour alone, and an app that draws a chart can follow `(prefers-contrast: more)`.
- Should the host answer a display-scale query such as `(min-resolution: 2dppx)`? I recommend not until an app needs it. A surface is drawn in points and the host picks the backing scale; nothing an author writes today depends on it.
- Should an unknown declared query be fatal, as proposed, or stay false? Fatal breaks an app that shares its program with a web host and declares a width query. If that case is real, the alternative is false plus one line on standard error.

## References

- roc-signals 0.8.0-rc2 `design.md`: "Connectivity, visibility and media"; Appendix B, effect kinds 16 and 22 and result tags 22 and 31; "Layout and media steps".
- `roc-native-windows/platform/SystemFacts.roc`, `roc-native-windows/platform/Environment.roc`, `roc-native-windows/docs/ui.adoc` (system facts on `Ui.window`).
- https://developer.apple.com/documentation/appkit/nsworkspace/accessibilitydisplayoptionsdidchangenotification
- https://developer.apple.com/documentation/appkit/nsworkspace/accessibilitydisplayshouldincreasecontrast
- https://developer.apple.com/documentation/appkit/nsworkspace/accessibilitydisplayshouldreducemotion
- https://developer.apple.com/documentation/appkit/nsworkspace/accessibilitydisplayshouldreducetransparency
- https://developer.apple.com/documentation/appkit/nsworkspace/accessibilitydisplayshouldinvertcolors
- https://developer.apple.com/documentation/appkit/nsapplication/effectiveappearance
- https://developer.apple.com/documentation/appkit/nsview/viewdidchangeeffectiveappearance()
