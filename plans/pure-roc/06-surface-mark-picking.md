---
title: Report which mark of a surface the pointer is over
area: pure-roc
kind: feature
size: M
depends_on: ["Deliver pointer events on a drawing surface", "Draw text on a drawing surface", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/drawing/Drawing.swift, host/drawing/SurfacePick.swift, host/elements/SurfaceKind.swift, host/window/Hover.swift, host/driver/Script.swift, host/driver/Spec.swift, host/driver/Dump.swift, cli/Spec.roc, scripts/src/Spec.roc, models/surface_pick.qnt, docs/ui.adoc, docs/architecture-media.adoc, docs/specs.adoc, docs/conventions.adoc, docs/search-config.tsv, tests/star/ui, host/tests/SurfacePickModelTests.swift, tests/apps/surface, models/README.md]
---

An app can tell which bar, point or region the user is pointing at or has clicked, by an id it chose. Once pointer events land, a surface reports where the pointer is as a fraction of its scene box, and the app would otherwise redo the host's geometry to learn what is drawn there: stroke widths, curves and the extent of a text, which Roc can't measure. Previously the host hit-tested nothing inside a surface; its only pointer code was the hover tracker, which finds views (`host/window/Hover.swift`). `roc-native-windows` does the hit test in its host and reports the mark (`roc-native-windows/platform/Primitive.roc:1560-1578`).

## Proposed API

```roc
## What part of a pickable group answers the pointer: what it paints,
## with a stroke at least 8 points wide for the test, or its bounding box.
PickHit : [Painted, Bounds]

## The marks from here to the matching `EndPick` are one pickable group.
## `id` is the app's own number for it. `key` is its name for what the
## group shows, such as a row's key. Events report both, so the page needs
## no table from ids to rows. Groups don't nest. Where groups overlap, the one drawn last wins.
PickProps := {
	id : U32,
	key : Str ?? "",
	hit : PickHit ?? Painted,
}

Mark : [
	...
	Pick(PickProps),
	EndPick,
]

## What happened to a group. `Clicked` is a press and a release on the same
## group with the primary button; `SecondaryClicked` the same with the
## secondary button or a Control-click.
MarkChange : [Entered, Left, Pressed, Clicked, SecondaryClicked]

## `at` is the pointer in the scene's units. `box` is the group's box in
## points of the surface, for a readout beside it.
MarkEvent : { id : U32, key : Str, change : MarkChange, at : Point, box : Area }

SurfaceProps(ctx) := {
	...
	on_mark : [Ignored, Handled(HandlerOf(ctx, MarkEvent))] ?? Ignored,
}
```

```roc
scene = bars.map(|bs| bs.map_with_index(|b, i| [Pick({ id: i.to_u32() }), Fill(Rect(b.area), b.color), EndPick]).join())
Ui.surface(scene, {
	description: Described({ label: "Bars" }),
	on_mark: Handled(Engine.handle(|ev| select(ev))),
})
```

Two more things join the input that a surface has:

```roc
## The keys that were down at a press, named as in `Engine.Click`. A press with Control
## is the secondary button's, so it has no `ctrl`.
Modifiers : { alt : Bool, shift : Bool, meta : Bool }

SurfacePointer : [
	Press({ at : Point, modifiers : Modifiers }),
	...
]

## Where the pointer is while no button is down, in the units of the scene. `Outside` comes
## once when it leaves.
SurfaceHover : [Outside, Over(Point)]

SurfaceProps(ctx) := {
	...
	on_hover : [Ignored, Handled(HandlerOf(ctx, SurfaceHover))] ?? Ignored,
}
```

A canvas chooses a brush or a lasso by the modifiers at the press, and a chart's crosshair follows `on_hover`. `on_pointer` stays the main button alone, so an app that wants clicks has no turn for each move.

`on_mark` stands beside `on_pointer`, `on_scroll` and `on_zoom`, which [a surface has already](../../docs/ui.adoc#surface-input). Those hear the main button and scrolling. This change adds what they leave out: the pointer that moves with no button down, and the secondary button.

Windows reports `layer` and `id` with world and DIP coordinates, the button, the modifiers and the pointer kind, and has `Context` and `Focus` kinds (`roc-native-windows/platform/Primitive.roc:1560-1578`). Here an id is unique across the surface, so there is no layer name; the button is folded into the change; and focus arrives with "Reach a surface's pickable marks from the keyboard and VoiceOver". Windows' `PickMode` has five values (`roc-native-windows/platform/Primitive.roc:310`); `Painted` and `Bounds` are the two that `Viz`, `Charts` and `GeoMap` need once a stroke's hit width has a floor.

## Host work

Two marks join the wire grammar: `pick ID HIT KEY` and `end-pick`. A key is at most 256 bytes of UTF-8 with no control byte. `Scene.parse` (`host/drawing/Drawing.swift`) records each group's marks, its active `Clip` bounds (if any), and its bounding box under the transform in force. A second `pick` before an `end-pick`, an unmatched `end-pick`, an unclosed `pick` at the end of a scene, and two groups with one id are scene errors naming the line. All marks remain subject to the `Scene.maxPoints` (65,536) frame bound. Empty groups (`Pick` immediately followed by `EndPick`) are valid and hold an empty hit region.

A new `host/drawing/SurfacePick.swift` answers "which group is at this point":

- A grid over the groups' boxes, built once for a scene and changed only for the marks that changed, gives the few whose box is near the point. It tests those from last drawn to first, rejecting any whose bounding box misses the point, and rejecting any mark whose point lies outside the group's active `Clip` rectangle (with `Bounds` testing against the clipped bounding box).
- A fill is tested with `NSBezierPath.contains(_:)` under the fill's winding rule (`nonZero` or `evenOdd`). A stroke is tested against its stroked outline, from `CGPath.copy(strokingWithWidth:lineCap:lineJoin:miterLimit:transform:)`, at the pen's width or 8 points in surface coordinates if that is wider (`Constant` pens test at the constant screen width floored at 8 points). The outline is made at a group's first test and kept until the group or the scale changes.
- A text is tested against its shaped bounding box (including `Constant` scaling and `turn` rotation).
- A shape driven by a native source (`Wave`, `Ring`, `Bars`, `Lissajous`) is tested by its `area` (or circle bounds `x, y, radius + depth` for `Ring`).

The host keeps two facts per surface: the group the pointer is over and the group a press began on. On each pointer move, press and release the surface gets (`host/drawing/SurfaceGestures.swift` / `host/window/Hover.swift`), it runs the test and sends what changed as a custom event with a text payload, `surface-mark` (`ID CHANGE X Y BOX KEY`), the way a surface's shader status travels (`host/elements/SurfaceKind.swift`). `Ui.roc` parses the text once at the door and crashes (`crash "Ui.surface_mark: malformed payload ..."`) on any malformed host payload.

`Press` carries the event's modifier flags in its payload. `on_hover` is one more kind of `SurfaceMovement`: the newest place, sent at a refresh of the display and before any other input, and `Outside` as an event of its own. `WindowHost` already hears every move of the pointer (`host/window/Hover.swift`). A surface without `on_hover` and `on_mark` costs a move nothing.

When a new scene arrives, the host runs the test again at the last pointer position and sends `Left` and `Entered` for what changed, so a group that disappears under the pointer (or while pressed) never stays entered and never emits `Clicked` on release. Leaving the window (`mouseExited`) emits `Left` if a group was hovered, and removes the surface from hover tracking.

Every part runs on the main thread. Moves are tested at most once per display refresh, coalescing intermediate positions to the newest point. A surface with no handled `on_mark` builds no grid. No class or symbol is new: `NSBezierPath` and Core Graphics paths are in `host/interfaces.json`; the build's audit names any new CG function if `CGPath.copy(strokingWithWidth:...)` adds one.

## Modelling

Quint: `models/surface_pick.qnt`.

- State: the set of group ids in the current scene, the id under the pointer or none, the id a press began on or none, whether the surface is in a window, and the list of events sent.
- Actions, named as the host's transitions: `pointerMoved(id)`, `pointerLeft`, `pressed`, `released`, `sceneReplaced(ids)`, `surfaceRemoved`.
- Invariants: for each id, `Entered` and `Left` alternate, starting with `Entered`; `Clicked(id)` or `SecondaryClicked(id)` is sent only after `Pressed(id)` with no `Left(id)` between; no event names an id that was absent from the scene when it was sent; nothing is sent after `surfaceRemoved`.
- Witnesses: `pressThenSceneDropsIdTest`, a press, then a scene without that id, then a release, which sends `Left` and no `Clicked`; and `sameIdsStillPointerTest`, a scene replaced with the same ids under a still pointer, which sends nothing.
- The model's `step` calls each action directly inside `any { … }`, with `nondet` names equal to the action's parameter names. It keeps no `lastAction`.
- Replay only: every transition is on the main thread.
- The host test is `host/tests/SurfacePickModelTests.swift`. It replays the traces the model generates against `SurfacePick`, restates the two witnesses as cases of the same names, `pressThenSceneDropsIdTest` and `sameIdsStillPointerTest`, and runs a seeded walk. A spec performs the same actions end to end with the steps below.

roc-star: `tests/star/ui/correctness.roc` gains the pairing rule (every `Pick` has its `EndPick`, no nesting, no duplicate ids) for generated scenes built through a helper, and the `surface-mark` payload parser: every well-formed payload decodes, and the decoder rejects malformed text without crashing the suite. `perf.roc` keeps `scene_text` `Linear` in marks with groups over 64 to 65,536 points.

## Tests

- `(pointer-move (surface "Bars") X Y)` over a bar, then off it: the app's log shows `Entered 2` then `Left 2`.
- `on_hover`: two moves before a refresh are one turn with the last place, a move out of the surface gives `Outside` once, a hidden surface gives it too, and a move after a key comes after it.
- `(drag … :shift)` presses with Shift held, and the app hears `shift`. So for `:opt` and `:cmd`.
- A press and release on one bar gives `Pressed`, `Clicked` (and secondary click gives `SecondaryClicked`); a press on one and a release on another gives no `Clicked`.
- `host/tests/SurfacePickTests.swift` compares the grid's answer with a walk over all groups, for random scenes, points and changes.
- Two overlapping groups: the later one answers; a group clipped by `Clip` does not hit outside its clip rectangle.
- A thin diagonal line 1 point wide is picked 3 points to its side, and missed 6 points away.
- A text group (including `Constant` scaling) is picked anywhere in its box.
- A scene replaced under a still pointer sends `Left` for the group that went, and a press on a removed group never fires `Clicked` on release.
- `host/tests/SurfacePickTests.swift` exercises `Scene.parse` errors (nested `pick`, unmatched `end-pick`, unclosed `pick`, duplicate `id`), empty `Pick`/`EndPick` groups, clipped hit-testing, and `Constant` stroke 8-point hit floor.

A press uses the step `drag`, which is there. This change gives it the modifiers, and adds a step that moves the pointer over a surface with no button down, `(pointer-move LOC X Y)`.

## Documentation

- `docs/ui.adoc`, "Drawing", a new section "Picking" (reference): `Pick`, `EndPick`, `PickProps`, `PickHit`, `MarkEvent`, `MarkChange`, the 8-point stroke floor, clip interaction, the order events arrive in, and unique ids across layers.
- `docs/architecture-media.adoc`, "Drawing surfaces" (reference): the two wire marks and the `surface-mark` payload. A new section "Picking" (explanation) says how the host decides which group the pointer is over, with a Mermaid state diagram of the three states: over nothing, over a group, pressed on a group.
- `docs/specs.adoc` (reference): the pointer steps and what a dump shows for a picked group.
- `docs/conventions.adoc` ("The models") and `models/README.md`: `surface_pick` in the index of models.
- `docs/search-config.tsv`: add `term` rows for `Pick`, `PickProps`, `MarkEvent`, and `on_mark`.
- Release note: "A surface reports the mark under the pointer: `Pick`, `EndPick` and `on_mark`."

## Examples

This ships with a fixture and no example of its own. A screen of `tests/apps/surface` carries the specs.

Harbourline (`examples/business-dashboard`) is the app that shows picking: selecting a depot's bar selects that depot's row in the table beside it, which is how the Windows app is used.

## Decisions

- Run mark hit-testing inside `host/drawing/SurfacePick.swift` rather than duplicating geometry in Roc, because the host already owns the transformed paths, Core Text string boxes, and native-source outlines.
- Retain the 65,536-point frame cap for picking; the grid finds the groups near the pointer without a walk over all of them, and layered surfaces (`pure-roc/07`) let dense charts separate pickable marks onto their own layer.

## Performance

- **What can grow:** Pick groups, points per group and pointer moves per second. One pointer move must not parse the scene, rebuild outlines, run a Roc turn when the group under it is unchanged, or grow with the marks outside pick groups.
- **Record:** The pointer specs of `tests/apps/surface`, and a scenario in `bench/app` with 100, 1,000 and 10,000 groups and a scripted run of pointer moves. `tests/star/ui/perf.roc` as the plan says.
- **Expected cost:** A move inside one group, or over empty space, is zero turns, zero command bytes and no draw: `expect-work (roc-turn = 0)`. A move to a new group is at most one turn each for `Left` and `Entered`. With `on_hover` a refresh with a move is one turn, at any number of marks. This change adds `pick-test` to `idle_work`, the groups tested for the pointer. It is the few in the cells near the point, `constant` at all three sizes, and an outline is built once for a scene.
- **Look for:** A stroked outline built with `CGPath.copy` on every move instead of once per scene. A hit test on moves coalesced away. The whole pick table rebuilt when only the pointer moved, or for a surface with no handled `on_mark`.
- **Queries:** `turns` and `input_latency` for moves, `idle_work` for `pick-test`, `syncs` to show a move did no native work.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Ui.roc` exposes `PickHit`, `PickProps`, `Mark.Pick`, `Mark.EndPick`, `MarkChange`, `MarkEvent`, and `SurfaceProps.on_mark`, and strictly parses `surface-mark` payloads at the door.
- [ ] A surface has `on_hover` with `SurfaceHover`, and `Press` has `modifiers`, with a specification of each.
- [ ] `host/drawing/Drawing.swift` (`Scene.parse`) and `host/drawing/SurfacePick.swift` reject nested, unmatched, unclosed, or duplicate-id pick groups, test fills/strokes (8-point floor)/texts/clipped regions/native shapes back-to-front on the main thread coalesced to display refresh, and handle scene replacement and window exit cleanly.
- [ ] `models/surface_pick.qnt` passes `quint test` and `quint run --mbt` (all invariants and 2 witnesses); `host/tests/SurfacePickModelTests.swift` and `host/tests/SurfacePickTests.swift` pass under plain/ASan/TSan.
- [ ] `tests/star/ui/{correctness,perf}.roc` and `tests/apps/surface` specs pass; `docs/ui.adoc`, `docs/architecture-media.adoc`, `docs/specs.adoc`, `docs/conventions.adoc`, `models/README.md`, `docs/search-config.tsv`, and release notes are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows: `platform/Primitive.roc` (`MarkEvent`, `PickMode`), `docs/chart-activation.adoc`, `host/crates/host-scene/src/canvas.rs`.
- https://developer.apple.com/documentation/appkit/nsbezierpath/contains(_:)
- https://developer.apple.com/documentation/coregraphics/cgpath/copy(strokingwithwidth:linecap:linejoin:miterlimit:transform:)
