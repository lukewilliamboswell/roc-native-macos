---
title: Reach a surface's pickable marks from the keyboard and VoiceOver
area: pure-roc
kind: feature
size: M
depends_on: ["Report which mark of a surface the pointer is over", "Describe a drawing surface and its regions to VoiceOver", "Read the accessibility tree in a spec with expect-accessible", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/drawing/Drawing.swift, host/drawing/SurfacePick.swift, host/elements/SurfaceKind.swift, host/window/SurfaceAccessibility.swift, host/driver/Script.swift, host/driver/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, models/surface_pick.qnt, docs/ui.adoc, docs/architecture-media.adoc, docs/specs.adoc, docs/accessibility.adoc, docs/search-config.tsv, tests/star/ui, host/tests/SurfacePickModelTests.swift, tests/apps/surface]
---

A person who uses the keyboard or VoiceOver can move through a chart's bars, hear each one's name and value, and activate one, as a person with a mouse can. Previously a surface was a single accessibility element with the image role and its description (`host/drawing/Drawing.swift`), and it never took keyboard focus. Once marks are pickable, a chart that selects a row on click would work only with a pointer, and the explicit regions added in `accessibility/13` are read-only. `roc-native-windows` exposes each mark to UI Automation and moves between marks with the arrow keys (`roc-native-windows/docs/spec-runner.adoc:180-186`, `roc-native-windows/docs/accessibility.adoc`).

## Proposed API

```roc
PickProps := {
	id : U32,
	key : Str ?? "",
	hit : PickHit ?? Painted,
	## What VoiceOver reads for the group, and what makes it reachable by
	## keyboard: "March, 1,240 units". An unnamed group (or `Named("")`)
	## answers the pointer alone.
	name : [Unnamed, Named(Str)] ?? Unnamed,
}

MarkChange : [Entered, Left, Pressed, Clicked, SecondaryClicked, Focused, Unfocused]
```

```roc
Pick({ id: i.to_u32(), name: Named("${b.month}, ${Format.integer(b.units, {})} units") })
```

`MarkEvent` gains `name : Str`, the group's name, so a readout needs no table on the page.

`Clicked` from Return, Space or VoiceOver's press is the same event as a click, so an app handles one case. `Focused` and `Unfocused` let it show the readout it shows on hover.

Windows names marks through a layer's `a11y: Labelled({ name, role_description, labels })` with a column of labels (`roc-native-windows/platform/Viz.roc:845-901`). A macOS scene has no columns, so the name sits on the group.

## Host work

`Ui.roc` serializes `Named(text)` onto the `pick` wire line (`pick ID HIT KEY NAME`) after normalizing `\r\n`, `\r`, `\n`, `\t`, and C0 control bytes to spaces (`Named("")` normalizes to `Unnamed` so empty labels never enter focus or VoiceOver).

Keyboard. A surface with a handled `on_mark` and at least one named group (and `appRegions.count + namedGroups.count <= 1_024`) accepts first responder (`acceptsFirstResponder`), and joins the key view loop as other controls do under the user's keyboard navigation setting (`accessibility/06`).

- Right and Down move focus to the next named group in scene order, Left and Up to the previous; Home and End go to the first and last. Focus does not wrap. Tab and Shift-Tab advance to the next or previous view in the window's key view loop.
- Return and Space send `Clicked` for the focused group. Escape clears the focus (`Unfocused`) and updates the focus ring.
- Resigning first responder (`resignFirstResponder`) emits `Unfocused(focusedId)` and clears the focus ring.
- The focus ring is drawn around the focused group's box (clamped to the active `Clip` rectangle if clipped) by overriding `drawFocusRingMask()` and `focusRingMaskBounds`, with `noteFocusRingMaskChanged()` when focus moves.
- When a new scene arrives, focus stays on the same group if a named one still holds its `key`, or its `id` where it has no key (updating focus ring bounds and child element frames), and otherwise clears with `Unfocused(oldId)`.

VoiceOver. "Describe a drawing surface and its regions to VoiceOver" (`accessibility/13`) gives a surface read-only regions: a list the app sends beside the scene, each an `NSAccessibilityElement` child with a label, a value and an area. This change makes each named pick group a child region without duplicating geometry:

- The elements are made when an accessibility client first asks for the surface's children, and kept. A scene change updates the frame and name of the groups that changed, makes elements for new groups and drops those of groups that went. Nothing is made for a surface that nobody asks about. The count of named groups is kept with the scene, so a scene over the limit makes none.
- The named groups are in an array in scene order with a map from each group to its place, so an arrow key is one step and not a search.
- The host adds one region per named group, after the app's own regions, with the group's name as its label and the group's screen box as its area (mapped through `Space` and layer `view` transforms).
- A group's region has the button role when `on_mark` is `Handled`, and its press action (`accessibilityPerformPress()`) sends `Clicked`. An app's own regions stay read-only images.
- App regions and named pick groups share `accessibility/13`'s limit of 1,024 per surface. A scene whose combined count passes 1,024 exposes zero child regions, keeps the surface as one `image` element, and disables mark keyboard traversal (emitting `Unfocused` if a mark was focused), since half a chart is worse than a pointer to its companion table ("Pair a canvas with a data table, and copy or export it"). Windows' default threshold is 500 (`roc-native-windows/docs/guide-graphics-charts-maps.adoc:299-300`).

Everything runs on the main thread. No class or symbol is new beyond the ones `accessibility/13` adds to `host/interfaces.json`.

## Modelling

Quint: `models/surface_pick.qnt` gains focus.

- State added: the focused id or none, the ordered list of named ids, whether the surface is first responder.
- Actions added: `focusNext`, `focusPrevious`, `focusFirst`, `focusLast`, `activated`, `escaped`, `becameFirstResponder`, `resignedFirstResponder`; `sceneReplaced` now also carries the named ids.
- Invariants: the focused id is a named id of the current scene, or none; `Focused` and `Unfocused` alternate per id; `Clicked` from `activated` names the focused id; a surface that is not first responder has no focused id; with more than 1,024 combined named ids + app regions, zero child regions are exposed and no group holds focus.
- Witness: `focusedIdDroppedTest`, focus on id 3, then a scene that drops 3, which sends `Unfocused(3)` and leaves no focus; and `capOver1024CollapsesToImageTest`, replacing a scene with 1,025 named ids clears focus and exposes 0 child regions.
- Replay only, as before: key events, first-responder changes and VoiceOver's press all arrive on the main thread.
- `host/tests/SurfacePickModelTests.swift` gains the witnesses as cases of the same names, and its walk takes the new actions. A spec performs them with `(key (surface ...) ...)` and `expect-accessible`.

roc-star: `tests/star/ui/correctness.roc` gains two properties: a `Named` string with line feeds, tabs, control bytes, or the wire separator survives `scene_text` without breaking line framing, and `Named("")` encodes cleanly as `Unnamed`. No performance workload is added (`scene_text` stays `Linear`).

## Tests

- `(key (surface "Bars") "right")` delivers a key to the surface as if it had focus. Three of them then `"return"` gives `Focused 0`, `Focused 1`, `Focused 2`, `Clicked 2`, with the matching `Unfocused` between; `"escape"` emits `Unfocused 2`.
- `(expect-accessible (surface "Bars") :role group :children 12)`, and one child's `:label` and `:role button`.
- A scene of 1,025 named groups expects `:role image :children 0`.
- A probe on the focus ring's edge after a focus move.
- `host/tests/SurfacePickTests.swift` tests scene replacement preserving focus across index reordering, `resignFirstResponder` emitting `Unfocused`, `Named("")` ignored as `Unnamed`, and `> 1,024` collapse.

## Documentation

- `docs/ui.adoc`, "Drawing" > "Picking" (reference): `PickProps.name`, `MarkChange.Focused`/`Unfocused`, keyboard navigation keys, focus ring behavior, and the shared 1,024-region cap.
- `docs/accessibility.adoc`, "Lists and drawing surfaces" (how-to): name each group with its value, and pair a dense chart with a table (`// spec:`).
- `docs/specs.adoc` (reference): the `(key (surface ...) ...)` step.
- `docs/architecture-media.adoc`, "Drawing surfaces" > "Picking" (explanation): `pick` wire name field, `drawFocusRingMask`, and `NSAccessibilityElement` child mapping.
- `docs/search-config.tsv`: add `term` row for `PickProps.name`.
- Release note: "Named pick groups are reachable by keyboard and read by VoiceOver."

## Examples

This ships with a fixture and no example of its own. `tests/apps/surface` carries the specs.

Every app with a selectable drawing gains from it without a line of its own code. In Harbourline (`examples/business-dashboard`) a VoiceOver user hears "Central Market, 337 of 405 pallets" for a bar and selects it with Return. The reader learns from the planner's code how a name is built from a row.

## Decisions

- Move arrow-key focus in scene emission order (matching VoiceOver's reading order) rather than computing spatial nearest-neighbor jumps, so chart planners control traversal order deterministically.
- Keep `Named(...)` opt-in (`Unnamed` default) on `PickProps` here and enforce accessibility coverage through the separate label-audit gate ("Require a label on every control that has no title of its own").

## Performance

- **What can grow:** Named pick groups (child regions up to 1,024), scene changes per second and arrow-key repeats. A focus move must not depend on the marks in the scene, and an unnamed scene must create no accessibility elements.
- **Record:** The keyboard and `expect-accessible` specs of `tests/apps/surface`, and a scenario in `bench/app` with 100, 500 and 1,000 named groups that moves focus and then changes one value.
- **Expected cost:** A focus move is at most one turn for `Unfocused` and one for `Focused`, and one focus ring change, with no scene bytes unless the app changes its scene in reply. A scene change that keeps the same ids reuses the child elements and updates frames and names that changed. This change adds `a11y-element`, the elements created. It is 0 for a focus move, a changed value and a scene nobody asked about.
- **Look for:** Every `NSAccessibilityElement` rebuilt on each scene change. A linear search for the focused id on each key. Child regions built while the combined count is over 1,024, then thrown away.
- **Queries:** `turns` for the focus events, `syncs` for the scene that follows and `a11y-element`, `allocations` for the pick line with its names.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Ui.roc` adds `PickProps.name : [Unnamed, Named(Str)] ?? Unnamed` (normalizing `\r`, `\n`, `\t`, C0 controls and collapsing `Named("")` to `Unnamed`) and `MarkChange.Focused` / `Unfocused`.
- [ ] `host/drawing/SurfacePick.swift`, `host/elements/SurfaceKind.swift`, and `host/window/SurfaceAccessibility.swift` support arrow/Home/End/Return/Space/Escape focus traversal, `drawFocusRingMask()`, `Focused`/`Unfocused` on scene replacement and `resignFirstResponder`, button-role `NSAccessibilityElement` children with `accessibilityPerformPress()`, and collapse to a single `image` element above 1,024 combined regions/marks.
- [ ] `models/surface_pick.qnt` passes `quint test` and `quint run --mbt` (all invariants and witnesses including `focusedIdDroppedTest` and `capOver1024CollapsesToImageTest`); `host/tests/SurfacePickModelTests.swift` and `host/tests/SurfacePickTests.swift` pass under plain/ASan/TSan.
- [ ] `tests/star/ui/correctness.roc`, `tests/apps/surface` specs, and `examples/business-dashboard` pass; `docs/` (`ui`, `accessibility`, `specs`, `architecture-media`, `docs/search-config.tsv`) and release notes are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows: `docs/accessibility.adoc`, `docs/spec-runner.adoc` (keys between marks), `platform/Viz.roc` (`a11y` on layers).
- https://developer.apple.com/documentation/appkit/nsaccessibilityelement-swift.class
- https://developer.apple.com/documentation/appkit/nsaccessibilityprotocol/accessibilityperformpress()
- https://developer.apple.com/documentation/appkit/nsview/drawfocusringmask()
