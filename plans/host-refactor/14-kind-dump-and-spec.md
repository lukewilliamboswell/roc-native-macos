---
title: Move each element kind's dump and spec steps beside its view
area: host-refactor
kind: refactor
size: M
depends_on: ["Give each element kind one file for its view, attributes and events"]
needs_roc_signals_release: no
touches: [host/elements/, host/window/WindowHost.swift, host/driver/Dump.swift, host/driver/Spec.swift, host/tests/ElementKindTests.swift, docs/architecture.adoc, docs/extending.adoc, docs/specs.adoc]
---

A control's `host/elements/<Name>Kind.swift` file owns how a spec finds it, drives it, and prints it in a dump, so a new control cannot ship without test and dump support in the same file. Today those responsibilities sit in three separate switches across two driver files: `WindowHost.form` / `Dump.swift` (`host/driver/Dump.swift:47-110`) switches across 16 view classes, while `Host.locate`, `Host.shown`, `Host.controls`, and `perform` (`host/driver/Spec.swift:174-493`) switch across element names and AppKit view classes separately.

## Host work

Extend `ElementKind` (`host/elements/ElementRegistry.swift`) with driver requirements implemented via default extensions (so layout containers with no spec verb implement nothing extra):

```swift
@MainActor
protocol ElementKind: AnyObject {   // driver additions
    /// The element's dump head and child items, or nil to skip printing a wrapper head.
    func dump(_ n: Node) -> (String, [DumpItem])?
    /// What `expect-text` / `find` sees as the control's displayed value, or nil if not text-bearing.
    func shown(_ n: Node) -> String?
    /// Locator kinds answered by this element (for example `["button"]`).
    var locators: [String] { get }
    /// Whether `n` matches `(kind text)` (recording candidate strings via `note` on mismatch).
    func matches(locator kind: String, _ text: String, _ n: Node, note: (String) -> Void) -> Bool
    /// Whether the control supports disabling (`true`/`false`), or nil for non-controls.
    func enabled(_ n: Node) -> Bool?
    /// Perform a control-targeted spec verb (`click`, `fill`, `toggle`, etc.); nil if unsupported.
    func perform(_ verb: String, _ n: Node, _ fields: [String]) -> Host.Performed?
}
```

Why `(String, [DumpItem])?` and `matches(locator:...)`:
- Returning `(String, [DumpItem])?` lets `ListKind` (emitting visible rows, `(placeholder)`, and `(more)`), `DrawingSurfaceKind` (emitting `sceneForms()`), and viewless wrappers (`HoverKind`, `TooltipKind`, `PopoverKind`) control their dumped child items without leaving any `ListBox` or `DrawingSurface` switch in `Dump.swift`.
- `matches(locator:text:n:note:)` encapsulates how each kind matches a locator string (`button` by `n.textContent`, `checkbox` by `attrs["title"]`, `surface` by `label`, `text-field` by `attrs["label"]`, positional kinds like `slider` when `text.isEmpty`, etc.) so `Host.locate` (`host/driver/Spec.swift`) contains zero `switch kind` or view-class checks.
- `enabled(_ n: Node) -> Bool?` returns `nil` for non-controls and the enabled state for controls (including composite controls such as `ui-radio-group`), replacing the hardcoded `Host.controls` array (`host/driver/Spec.swift:351`).

Driver routing:
- `Dump.swift` / `WindowHost.dumpWindow()` calls `n.kind?.dump(n)` (falling back to `(defaultName, namedChildren)` when `dump` returns the default tuple, and handling bare `.text` nodes).
- `Spec.swift` keeps run-level verbs (`hover`, `move`, `leave`, `sweep`, `press`, `phase`, `stats`, `window`, `wait`, `reload`, `dump`, `tree`, `find`, `workers`, `within`, `nth#`) and delegates control-targeted verbs (`click`, `fill`, `submit`, `toggle`, `select`, `choose`, `scroll`, `files`, `drop`, plus any added verbs such as `clear`, `pick`, `increment`, `decrement`, `set-date`, `set-time`, `type`, `select-text`, `compose`, `commit`, `dismiss`, `add-token`, `remove-token`, `move-token`) through `n.kind?.perform(verb, n, fields)` alongside drawing/audio/effect step chains.
- Each kind performs a verb by invoking its own action/delegate path (so specs exercise the same code a real user triggers) and returns `.failed(message, nil)` with the exact error sentence when a verb does not apply to that element.
- Everything runs on `@MainActor`, adds zero runtime cost when `ROC_SPEC` is unset, and changes zero wire commands, spec grammar, or dump bytes.

## Modelling

Quint: none. Spec steps execute synchronously on `@MainActor` between turns with no interleaving state.

roc-star: none. `cli/Spec.roc` and `scripts/src/Spec.roc` are untouched.

## Tests

- Zero dump changes: `blueprint run check -- examples` and `fixtures` compare every recorded dump byte for byte, proving `Dump.swift` behavior moved intact.
- `host/tests/ElementKindTests.swift`: walk all registered `ElementKind` instances, construct a `Node` + `make(n)`, and assert:
  - Every control kind (`enabled(n) != nil` or interactive widget) declares a non-empty `locators` list, returns a non-nil `shown(n)`, and matches `matches(locator:...)`.
  - Every kind returns a valid non-empty dump head from `dump(n)` without crashing.
  - Calling an unsupported verb on `perform` returns `nil` or `.failed(...)` cleanly without crashing.

## Documentation

- `docs/architecture.adoc`, "Host structure" > "Standing rules" (explanation): Standing Rule 8 ("One element kind, one file") now applies in full to view, attributes, events, dumps, and spec steps.
- `docs/extending.adoc`, "Add a control" (how-to): update the checklist so every new control file implements `dump`, `shown`, `locators`, `matches`, `enabled`, and `perform` beside its view, following the rule that dumps show user-visible state rather than internal IDs.
- `docs/specs.adoc`, "The spec protocol" (reference): note that control-targeted steps and locators are implemented in each element's `host/elements/<Name>Kind.swift` file.
- Release notes: none.

## Examples

None. Zero app, fixture, or dump changes.

## Decisions

- **Return `(String, [DumpItem])?` from `ElementKind.dump`**: Let kinds supply custom `DumpItem` lists (`ListKind`, `DrawingSurfaceKind`) rather than returning only a header string, removing the final view-class switch from `host/driver/Dump.swift`.
- **Keep run-level and coordinate verbs in `host/driver/Spec.swift`**: Leave pointer/window/clock/worker/tree verbs in `Spec.swift` while delegating control-targeted verbs, locators, `shown`, and `enabled` to `ElementKind`.

## Performance

- **What can grow:** Nodes on a page, which a locator and a dump walk, and element kinds. Nothing here runs in an app outside a spec.
- **Record:** The existing example and fixture specs, captured before and after. No new bench: `bench/app` scenarios already show a spec's steps at three sizes.
- **Expected cost:** Turns, commands, views, sync work and allocations are identical before and after. A locator visits each node at most once. `ElementKindTests` is the only addition to a smoke run, and the pull request states its time.
- **Look for:** A locator that walks the tree once for each kind, a `locators` list built for every node visited, and a dump that materializes list rows to print them.
- **Queries:** `compare`, `spec_steps` and `syncs`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `ElementKind` implements `dump`, `shown`, `locators`, `matches`, `enabled`, and `perform` across `host/elements/*.swift`, and `host/driver/Dump.swift` and `host/driver/Spec.swift` contain zero AppKit view-class or element-name switches for controls (deleting `Host.controls`).
- [ ] `host/tests/ElementKindTests.swift` asserts that every control kind declares at least one locator, answers `shown`, dumps cleanly, and rejects unsupported verbs cleanly (passing in plain, ASan, and TSan `host-tests`).
- [ ] All existing examples and fixture specs pass with zero byte diffs in recorded dumps.
- [ ] `docs/{architecture,extending,specs}.adoc` are updated (`blueprint run check -- manual` and `blueprint run docs` pass), and `blueprint run check` passes.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- "Locate every kind of control in a spec, and aim `choose` and `files` at one" (`tooling/13-spec-locators-for-every-control.md`) and "Give each element kind one file for its view, attributes and events" (`host-refactor/13-element-kinds.md`).
- Accessibility verification plans (`accessibility/02-accessibility-probe.md`, `accessibility/05-required-labels.md`): `shown` and `locators` expose control state cleanly.
- `roc-native-windows/host/src/spec/` (`plan.rs`, `effects.rs`, `io.rs`) and `roc-native-windows/host/src/view/spec.rs`.
