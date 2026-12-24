---
title: Reach a surface's pickable marks from the keyboard and VoiceOver
area: pure-roc
kind: feature
size: M
depends_on: ["Compose a surface from layers that each have a view transform", "Describe a drawing surface and its regions to VoiceOver", "Read the accessibility tree in a spec with expect-accessible", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate", "Draw bar and line charts with Charts"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/drawing/Drawing.swift, host/drawing/SurfacePick.swift, host/elements/SurfaceKind.swift, host/drawing/SurfaceAccessibility.swift, host/driver/Script.swift, host/driver/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, models/surface_pick.qnt, docs/ui.adoc, docs/architecture-media.adoc, docs/specs.adoc, docs/accessibility.adoc, docs/releasing.adoc, docs/search-config.tsv, bench/app, tests/star/ui, host/tests/SurfacePickModelTests.swift, tests/apps/surface]
---

A person who uses the keyboard or VoiceOver can move through a chart's bars, hear each one's name and value, and activate one, as a person with a mouse can. Previously a surface was a single accessibility element with the image role and its description (`host/drawing/Drawing.swift`), and it never took keyboard focus. Once marks are pickable, a chart that selects a row on click would work only with a pointer, and a surface's explicit regions are read-only. `roc-native-windows` exposes each mark to UI Automation and moves between marks with the arrow keys (`roc-native-windows/docs/spec-runner.adoc:180-186`, `roc-native-windows/docs/accessibility.adoc`).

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
Pick({ id: i.to_u32(), name: Named("${b.month}, ${Format.integer(b.units, region)} units") })
```

`MarkEvent` gains `name : Str`, the group's name, so a readout needs no table on the page.

`Clicked` from Return, Space or VoiceOver's press is the same event as a click, so an app handles one case. `Focused` and `Unfocused` let it show the readout it shows on hover.

Windows names marks through a layer's `a11y: Labelled({ name, role_description, labels })` with a column of labels (`roc-native-windows/platform/Viz.roc:845-901`). A macOS scene has no columns, so the name sits on the group.

## Marks that answer the pointer

This plan brings the marks themselves, which had a plan of their own. `Pick(PickProps)` begins a group of marks and `EndPick` ends it. Groups don't nest, an id is unique in the surface, and where groups overlap the one drawn last answers. `hit : [Painted, Bounds]` tests what the group paints, a stroke at least 8 points wide, or its box. A clip limits both.

Try the simpler events first. `Press` and `Release` name the mark that they are on, and `on_mark` speaks only when the mark under the pointer changes, or when the keyboard chooses one. A click on a mark is then a `Release` with `Click`, which leaves out `Pressed` and `Clicked` and most of what a model has to show. The events that the text below names are the older form. The button on the second side opens the context menu, as everywhere.

One index of the groups' boxes finds the few near a point. "Find, highlight and hide the marks of a large drawing" needs the same for a drawing from a job, so write it once. In a surface of layers, the marks of a later layer answer first, and a place goes through the inverse of the layer's `view`; a view that has no inverse answers nothing. A new scene under a still pointer is tested again, so a mark that has gone is left.

The bench has 100, 1,000 and 10,000 groups. A move within one group is no turn, and `pick-test` stays the same at all sizes. The history of `plans/pure-roc/06-surface-mark-picking.md` has the tests of outlines, texts and shapes with a native source.

## First step: a large surface under VoiceOver

A test spec can't run VoiceOver, so one thing is tried by hand before the rest is built. A stub surface has 10,000 named groups and exposes the elements near VoiceOver's place, as "VoiceOver" below describes. A person moves through three blocks in both directions, jumps to the end and back, and moves the pointer over the marks. It passes when VoiceOver never loses its place and reads each group once, with "Synchronize keyboard focus and VoiceOver cursor" on and off.

If VoiceOver loses its place when the children change, the children become groups of a hundred, named by their range ("Marks 101 to 200 of 10,000"). VoiceOver enters one to read its marks, and its elements are made then. The keyboard, the events and the API stay as they are. The pull request says which form was built and why.

## Host work

`Ui.roc` serializes `Named(text)` onto the `pick` wire line (`pick ID HIT KEY NAME`) after normalizing `\r\n`, `\r`, `\n`, `\t`, and C0 control bytes to spaces (`Named("")` normalizes to `Unnamed` so empty labels never enter focus or VoiceOver).

Keyboard. A surface with a handled `on_mark` and at least one named group accepts first responder (`acceptsFirstResponder`), and joins the key view loop as other controls do under the user's keyboard navigation setting. It has no limit on the groups.

- Right and Down move focus to the next named group in scene order, Left and Up to the previous; Home and End go to the first and last. Focus does not wrap. Tab and Shift-Tab advance to the next or previous view in the window's key view loop.
- Return and Space send `Clicked` for the focused group. Escape clears the focus (`Unfocused`) and updates the focus ring.
- Resigning first responder (`resignFirstResponder`) emits `Unfocused(focusedId)` and clears the focus ring.
- The focus ring is drawn around the focused group's box (clamped to the active `Clip` rectangle if clipped) by overriding `drawFocusRingMask()` and `focusRingMaskBounds`, with `noteFocusRingMaskChanged()` when focus moves.
- When a new scene arrives, focus stays on the same group if a named one still holds its `key`, or its `id` where it has no key (updating focus ring bounds and child element frames), and otherwise clears with `Unfocused(oldId)`.

VoiceOver. A surface has read-only regions already (`host/drawing/SurfaceAccessibility.swift`): a list the app sends beside the scene, each an `NSAccessibilityElement` child with a label, a value and an area. This change makes named pick groups children too, without duplicating geometry. A surface can have any number of them, so the host makes elements only near the place where VoiceOver is:

- The named groups are cut into blocks of 100 in scene order. The surface's children are the app's own regions, then the groups of one block and of the blocks before and after it. That is 300 groups at most.
- The block is the one with the focused group, or else the one VoiceOver was in last, or else the first.
- **Moving on.** VoiceOver's cursor sets the focus of the element that it reaches, which is the same focus the arrow keys move. When the focus enters another block, the host makes the elements of the block after it, drops those of the block now two away, and posts `layoutChanged`. The elements in between stay the same objects, so VoiceOver keeps its place and always has 100 groups ahead of it in each direction.
- **Without that link.** A person can stop the cursor from moving the focus. So where groups lie beyond the children, the first or last child is a button, "Previous marks" or "Next marks, 201 to 300 of 10,000". Pressing it moves the block and sends VoiceOver to the first group that is new, as the element that `layoutChanged` names.
- **By position.** `accessibilityHitTest(_:)` finds the group under the pointer as picking does, and moves the block there. So VoiceOver finds any mark that the pointer or a finger on the trackpad reaches.

How each element is made and kept:

- Elements are made when an accessibility client first asks for the surface's children. A scene change updates the frame and name of the groups in the three blocks that changed. Nothing is made for a surface that nobody asks about.
- The named groups are in an array in scene order with a map from each group to its place, so an arrow key is one step and not a search.
- An element has the group's name as its label and the group's screen box as its area (mapped through `Space` and layer `view` transforms).
- A group's region has the button role when `on_mark` is `Handled`, and its press action (`accessibilityPerformPress()`) sends `Clicked`. An app's own regions stay read-only images.
- An app's own regions keep their bound of 1,024. The page writes them one by one, and marks that come from data are pick groups.
- A chart of thousands of marks can be read to its end this way, but a table is quicker to search. "Pair a canvas with a data table, and copy or export it" gives it one.

Everything runs on the main thread. No class or symbol is new in `host/interfaces.json`.

## Modelling

Quint: `models/surface_pick.qnt` gains focus.

- State added: the focused id or none, the ordered list of named ids, the block whose neighbourhood is exposed, whether the surface is first responder.
- Actions added: `focusNext`, `focusPrevious`, `focusFirst`, `focusLast`, `activated`, `escaped`, `becameFirstResponder`, `resignedFirstResponder`, `nextMarks`, `previousMarks`, `hitTested`; `sceneReplaced` now also carries the named ids.
- Invariants: the focused id is a named id of the current scene, or none; `Focused` and `Unfocused` alternate per id; `Clicked` from `activated` names the focused id; a surface that is not first responder has no focused id; the exposed groups are consecutive, at most 300 and hold the focused one; a button stands at an end exactly when groups lie beyond it; from any group, moving on reaches every other.
- Witnesses: `focusedIdDroppedTest`, focus on id 3, then a scene that drops 3, which sends `Unfocused(3)` and leaves no focus; `blockFollowsFocusTest`, 101 steps to the right in a scene of 1,025 ids, which moves the block once and keeps the elements of the groups that both have; and `nextMarksTest`, which reaches the last id with the button alone.
- Replay only, as before: key events, first-responder changes and VoiceOver's press all arrive on the main thread.
- `host/tests/SurfacePickModelTests.swift` gains the witnesses as cases of the same names, and its walk takes the new actions. A spec performs them with `(key (surface ...) ...)` and `expect-accessible`.

roc-star: `tests/star/ui/correctness.roc` gains two properties: a `Named` string with line feeds, tabs, control bytes, or the wire separator survives `scene_text` without breaking line framing, and `Named("")` encodes cleanly as `Unnamed`. No performance workload is added (`scene_text` stays `Linear`).

## Tests

- `(key (surface "Bars") "right")` delivers a key to the surface as if it had focus. Three of them then `"return"` gives `Focused 0`, `Focused 1`, `Focused 2`, `Clicked 2`, with the matching `Unfocused` between; `"escape"` emits `Unfocused 2`.
- `(expect-accessible (surface "Bars") :role group :children 12)`, and one child's `:label` and `:role button`.
- A scene of 1,025 named groups expects `:role group :children 201`: two blocks and the button. `End`, then `Return`, sends `Clicked 1024`, and the children are then the last blocks with a button before them.
- A probe on the focus ring's edge after a focus move.
- `host/tests/SurfacePickTests.swift` tests scene replacement preserving focus across index reordering, `resignFirstResponder` emitting `Unfocused`, and `Named("")` ignored as `Unnamed`. It walks 10,000 groups as VoiceOver does, by asking for the children and setting an element's focus, and finds each once in both directions and no element made twice.

## Documentation

- `docs/ui.adoc`, "Drawing" > "Picking" (reference): `PickProps.name`, `MarkChange.Focused`/`Unfocused`, keyboard navigation keys, focus ring behavior, and how VoiceOver moves through any number of groups.
- `docs/accessibility.adoc`, "Lists and drawing surfaces" (how-to): name each group with its value, and pair a dense chart with a table for a quick search (`[specs=…]`).
- `docs/specs.adoc` (reference): the `(key (surface ...) ...)` step.
- `docs/architecture-media.adoc`, "Drawing surfaces" > "Picking" (explanation): `pick` wire name field, `drawFocusRingMask`, and the blocks of `NSAccessibilityElement` children.
- `docs/releasing.adoc`, "Checks by hand": the walk of "First step", for each release.
- `docs/search-config.tsv`: add `term` row for `PickProps.name`.
- Release note: "Named pick groups are reachable by keyboard and read by VoiceOver."

## Examples

This ships with a fixture and no example of its own. `tests/apps/surface` carries the specs.

Every app with a selectable drawing gains from it without a line of its own code. In Harbourline (`examples/business-dashboard`) a VoiceOver user hears "Central Market, 337 of 405 pallets" for a bar and selects it with Return. The reader learns from the planner's code how a name is built from a row.

## Decisions

- Move arrow-key focus in scene emission order (matching VoiceOver's reading order) rather than computing spatial nearest-neighbor jumps, so chart planners control traversal order deterministically.
- Move the exposed elements with the focus, and not expose all groups or none. All of them would cost an element for each mark, and none would leave a blind user without the chart. A rotor of marks was the other way to go on without a limit, but a person has to know that it is there.
- Keep `Named(...)` opt-in (`Unnamed` default) on `PickProps` here and enforce accessibility coverage through the separate label-audit gate ("Require a label on every control that has no title of its own").

## Performance

- **What can grow:** Named pick groups, scene changes per second and arrow-key repeats. Neither a focus move nor the elements that exist may depend on the marks in the scene, and an unnamed scene must create no accessibility elements.
- **Record:** The keyboard and `expect-accessible` specs of `tests/apps/surface`, and a scenario in `bench/app` with 100, 1,000 and 10,000 named groups that asks for the children, moves the focus over a block's edge, jumps to the end and changes one value.
- **Expected cost:** A focus move is at most one turn for `Unfocused` and one for `Focused`, and one focus ring change, with no scene bytes unless the app changes its scene in reply. A scene change that keeps the same ids reuses the child elements and updates frames and names that changed. This change adds `a11y-element`, the elements created. It is 0 for a focus move inside a block, a changed value and a scene nobody asked about, at most 101 for a move into the next block and 303 for a jump, at all three sizes.
- **Look for:** Every `NSAccessibilityElement` rebuilt on each scene change. A linear search for the focused id on each key. The elements of a block made again when VoiceOver turns back at its edge.
- **Queries:** `turns` for the focus events, `syncs` for the scene that follows and `a11y-element`, `allocations` for the pick line with its names.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Ui.roc` adds `PickProps.name : [Unnamed, Named(Str)] ?? Unnamed` (normalizing `\r`, `\n`, `\t`, C0 controls and collapsing `Named("")` to `Unnamed`) and `MarkChange.Focused` / `Unfocused`.
- [ ] `host/drawing/SurfacePick.swift`, `host/elements/SurfaceKind.swift`, and `host/drawing/SurfaceAccessibility.swift` support arrow/Home/End/Return/Space/Escape focus traversal, `drawFocusRingMask()`, `Focused`/`Unfocused` on scene replacement and `resignFirstResponder`, and button-role `NSAccessibilityElement` children with `accessibilityPerformPress()`.
- [ ] A surface with 10,000 named groups can be read to its end with VoiceOver, at most 300 groups have an element, and "First step" was done by hand with its result in the pull request.
- [ ] `models/surface_pick.qnt` passes `quint test` and `quint run --mbt` (all invariants and witnesses including `focusedIdDroppedTest`, `blockFollowsFocusTest` and `nextMarksTest`); `host/tests/SurfacePickModelTests.swift` and `host/tests/SurfacePickTests.swift` pass under plain/ASan/TSan.
- [ ] `tests/star/ui/correctness.roc`, `tests/apps/surface` specs, and `examples/business-dashboard` pass; `docs/` (`ui`, `accessibility`, `specs`, `architecture-media`, `docs/search-config.tsv`) and release notes are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows: `docs/accessibility.adoc`, `docs/spec-runner.adoc` (keys between marks), `platform/Viz.roc` (`a11y` on layers).
- https://developer.apple.com/documentation/appkit/nsaccessibilityelement-swift.class
- https://developer.apple.com/documentation/appkit/nsaccessibilityprotocol/accessibilityperformpress()
- https://developer.apple.com/documentation/appkit/nsaccessibility-swift.struct/notification/layoutchanged
- https://developer.apple.com/documentation/appkit/nsview/drawfocusringmask()
