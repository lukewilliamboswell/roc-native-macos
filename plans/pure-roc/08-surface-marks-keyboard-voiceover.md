---
title: Reach a surface's pickable marks from the keyboard and VoiceOver
area: pure-roc
kind: feature
size: M
depends_on: ["Report which mark of a surface the pointer is over", "Describe a drawing surface and its regions to VoiceOver", "Read the accessibility tree in a spec with expect-accessible", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Drawing.swift, host/SurfacePick.swift, host/Accessibility.swift, host/Script.swift, host/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, models/surface_pick.qnt, docs/ui.adoc, docs/architecture.adoc, docs/specs.adoc, tests/star/ui, host/tests/SurfacePickModelTests.swift, tests/apps/surface, docs/accessibility.adoc]
---

A person who uses the keyboard or VoiceOver can move through a chart's bars, hear each one's name and value, and activate one, as a person with a mouse can. Today a surface is a single accessibility element with the image role and its `label` (`host/Drawing.swift:532-533`, `docs/architecture.adoc:305-307`), and it never takes keyboard focus. Once marks are pickable, a chart that selects a row on click would work only with a pointer, and the regions the accessibility area adds are read-only. Windows exposes each mark to UI Automation and moves between marks with the arrow keys (`docs/spec-runner.adoc:180-186`, `docs/accessibility.adoc` there).

## Proposed API

```roc
PickProps := {
	id : U32,
	hit : PickHit ?? Painted,
	## What VoiceOver reads for the group, and what makes it reachable by
	## keyboard: "March, 1,240 units". An unnamed group answers the pointer
	## alone.
	name : [Unnamed, Named(Str)] ?? Unnamed,
}

MarkChange : [Entered, Left, Pressed, Clicked, SecondaryClicked, Focused, Unfocused]
```

```roc
Pick({ id: i.to_u32(), name: Named("${b.month}, ${Format.integer(b.units, {})} units") })
```

`Clicked` from Return, Space or VoiceOver's press is the same event as a click, so an app handles one case. `Focused` and `Unfocused` let it show the readout it shows on hover.

Windows names marks through a layer's `a11y: Labelled({ name, role_description, labels })` with a column of labels (`platform/Viz.roc:845-901` there). A macOS scene has no columns, so the name sits on the group.

## Host work

Keyboard. A surface with a handled `on_mark` and at least one named group accepts first responder, and joins the key view loop as other controls do under the user's keyboard navigation setting.

- Right and Down move focus to the next named group in scene order, Left and Up to the previous; Home and End go to the first and last. Focus does not wrap.
- Return and Space send `Clicked` for the focused group. Escape clears the focus.
- The focus ring is drawn around the focused group's box by overriding `drawFocusRingMask()` and `focusRingMaskBounds`, with `noteFocusRingMaskChanged()` when focus moves.
- When a new scene arrives, focus stays on the same id if a named group still has it, and otherwise clears with `Unfocused`.

VoiceOver. "Describe a drawing surface and its regions to VoiceOver" gives a surface read-only regions: a list the app sends beside the scene, each an `NSAccessibilityElement` child with a label, a value and an area, and it says a part that acts needs a keyboard route. This issue is that route, and it makes a named pick group a region without a second list:

- The host adds one region per named group, after the app's own regions, with the group's name as its label and the group's box as its area. The app doesn't repeat its marks' geometry.
- A group's region has the button role when `on_mark` is handled, and its press action (`accessibilityPerformPress()`) sends `Clicked`. An app's own regions stay read-only images.
- Regions and groups share that issue's limit of 1,024 a surface. A scene with more named groups than that exposes none of them and the surface stays one image, since half a chart is worse than a pointer to its table ("Pair a canvas with a data table, and copy or export it"). Windows' default threshold is 500 (`docs/guide-graphics-charts-maps.adoc:299-300` there).

Everything runs on the main thread. No class is new beyond the ones that issue adds to `host/interfaces.json`.

## Modelling

Quint: `models/surface_pick.qnt` gains focus.

- State added: the focused id or none, the ordered list of named ids, whether the surface is first responder.
- Actions added: `focusNext`, `focusPrevious`, `focusFirst`, `focusLast`, `activated`, `escaped`, `becameFirstResponder`, `resignedFirstResponder`; `sceneReplaced` now also carries the named ids.
- Invariants: the focused id is a named id of the current scene, or none; `Focused` and `Unfocused` alternate per id; `Clicked` from `activated` names the focused id; a surface that is not first responder has no focused id; with more than 1,024 named ids no group is a region.
- Witness: `focusedIdDroppedTest`, focus on id 3, then a scene that drops 3, which sends `Unfocused(3)` and leaves no focus.
- Replay only, as before: key events, first-responder changes and VoiceOver's press all arrive on the main thread.
- `host/tests/SurfacePickModelTests.swift` gains the witness as a case of the same name, `focusedIdDroppedTest`, and its walk takes the new actions. A spec performs them with the key step below and `expect-accessible`.

roc-star: `tests/star/ui/correctness.roc` gains one property: a name with a line feed or the payload's separator survives the wire, checked by the suite's reader. No performance workload is added.

## Tests

- A step `(key (surface "Bars") "right")` delivers a key to the surface as if it had focus. Three of them then `"return"` gives `Focused 0`, `Focused 1`, `Focused 2`, `Clicked 2`, with the matching `Unfocused` between.
- `(expect-accessible (surface "Bars") :role group :children 12)`, and one child's `:label`.
- A scene of 1,025 named groups expects `:role image :children 0`.
- A probe on the focus ring's edge after a focus move.

## Documentation

- `docs/ui.adoc`, "Drawing" > "Picking" (reference): names, the keys and the limit of 1,024.
- `docs/accessibility.adoc`, "Lists and drawing surfaces" (how-to): name each group with its value, and pair a dense chart with a table. This is the chapter "Write the accessibility chapter and the contract every builder must meet" adds.
- `docs/specs.adoc` (reference): the key step.
- Release note: "Named pick groups are reachable by keyboard and read by VoiceOver."

## Examples

This ships with a fixture and no example of its own. `tests/apps/surface` carries the specs.

Every app with a selectable drawing gains from it without a line of its own code. In Harbourline (`examples/business-dashboard`) a VoiceOver user hears "Central Market, 337 of 405 pallets" for a bar and selects it with Return. The reader learns from the planner's code how a name is built from a row.

## Open questions

- Should arrow keys move by position, to the nearest group in that direction? Recommendation: scene order first. It is predictable, it matches the order VoiceOver reads, and a planner controls it by the order it emits groups.
- Should an interactive surface with no named group fail a check? Recommendation: decide with "Require a label on every control that has no title of its own"; this issue only makes naming possible.

## References

- Windows: `docs/accessibility.adoc`, `docs/spec-runner.adoc` (keys between marks), `platform/Viz.roc` (`a11y` on layers).
- https://developer.apple.com/documentation/appkit/nsaccessibilityelement-swift.class
- https://developer.apple.com/documentation/appkit/nsaccessibilityprotocol/accessibilityperformpress()
- https://developer.apple.com/documentation/appkit/nsview/drawfocusringmask()
