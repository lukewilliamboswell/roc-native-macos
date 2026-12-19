---
title: Report which mark of a surface the pointer is over
area: pure-roc
kind: feature
size: M
depends_on: ["Deliver pointer events on a drawing surface", "Draw text on a drawing surface", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Drawing.swift, host/SurfacePick.swift, host/Hover.swift, host/Script.swift, host/Spec.swift, host/Dump.swift, cli/Spec.roc, scripts/src/Spec.roc, models/surface_pick.qnt, docs/ui.adoc, docs/architecture-media.adoc, docs/specs.adoc, tests/star/ui, host/tests/SurfacePickModelTests.swift, tests/apps/surface, models/README.md]
---

An app can tell which bar, point or region the user is pointing at or has clicked, by an id it chose. Once pointer events land a surface reports where the pointer is, as a fraction of its scene box, and the app would have to redo the host's geometry to learn what is drawn there: stroke widths, curves and the extent of a text, which Roc can't measure. Today the host hit-tests nothing inside a surface; its only pointer code is the hover tracker, which finds views (`host/Hover.swift:24-37`). Windows does the hit test in its host and reports the mark (`platform/Primitive.roc:1560-1578` there).

## Proposed API

```roc
## What part of a pickable group answers the pointer: what it paints,
## with a stroke at least 8 points wide for the test, or its bounding box.
PickHit : [Painted, Bounds]

## The marks from here to the matching `EndPick` are one pickable group.
## `id` is the app's own number for it and is what events report. Groups
## don't nest. Where groups overlap, the one drawn last wins.
PickProps := {
	id : U32,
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

## `at` is the pointer in the scene's units.
MarkEvent : { id : U32, change : MarkChange, at : Point }

PointerProps(ctx) := {
	...
	on_mark : [Ignored, Handled(HandlerOf(ctx, MarkEvent))] ?? Ignored,
}
```

```roc
scene = bars.map(|bs| bs.map_with_index(|b, i| [Pick({ id: i.to_u32() }), Fill(Rect(b.area), b.color), EndPick]).join())
input: Interactive({ zone: "bars", on_mark: Handled(Engine.handle(|ev| select(ev))) })
```

`PointerProps` is the record "Deliver pointer events on a drawing surface" adds; this issue adds one field to it.

Windows reports `layer` and `id` with world and DIP coordinates, the button, the modifiers and the pointer kind, and has `Context` and `Focus` kinds (`platform/Primitive.roc:1560-1578` there). Here an id is unique across the surface, so there is no layer name; the button is folded into the change; and focus arrives with "Reach a surface's pickable marks from the keyboard and VoiceOver". Windows' `PickMode` has five values (`platform/Primitive.roc:310` there); `Painted` and `Bounds` are the two that `Viz`, `Charts` and `GeoMap` need once a stroke's hit width has a floor.

## Host work

Two marks join the wire grammar: `pick ID HIT` and `end-pick`. `Scene.parse` (`host/Drawing.swift:82-120`) records each group's marks and its bounding box under the transform in force. A second `pick` before an `end-pick`, an unmatched `end-pick`, and two groups with one id are scene errors naming the line.

A new `host/SurfacePick.swift` answers "which group is at this point":

- It walks the groups from last drawn to first and skips any whose box misses the point.
- A fill is tested with `NSBezierPath.contains(_:)` under the fill's rule. A stroke is tested against its stroked outline, from `CGPath.copy(strokingWithWidth:lineCap:lineJoin:miterLimit:transform:)`, at the pen's width or 8 points if that is wider. A text is tested against its box.
- A shape driven by a native source (`Wave`, `Ring`, `Bars`, `Lissajous`) is tested by its `area`.

The host keeps two facts per surface: the group the pointer is over and the group a press began on. On each pointer move, press and release the surface takes from the pointer issue, it runs the test and sends what changed as a custom event with a text payload, `surface-mark` (`ID CHANGE X Y`), the way a surface's shader status travels (`host/Views.swift:281-284`). `Ui.roc` parses the text once at the door.

When a new scene arrives, the host runs the test again at the last pointer position and sends `Left` and `Entered` for what changed, so a group that disappears under the pointer never stays entered. When the surface leaves its window it sends nothing more.

Every part runs on the main thread. Moves are tested at most once per display refresh, with the newest position. No class or symbol is new: `NSBezierPath` and Core Graphics paths are in `host/interfaces.json`; the build's audit will say if the stroking copy adds one.

## Modelling

Quint: `models/surface_pick.qnt`.

- State: the set of group ids in the current scene, the id under the pointer or none, the id a press began on or none, whether the surface is in a window, and the list of events sent.
- Actions, named as the host's transitions: `pointerMoved(id)`, `pointerLeft`, `pressed`, `released`, `sceneReplaced(ids)`, `surfaceRemoved`.
- Invariants: for each id, `Entered` and `Left` alternate, starting with `Entered`; `Clicked(id)` is sent only after `Pressed(id)` with no `Left(id)` between; no event names an id that was absent from the scene when it was sent; nothing is sent after `surfaceRemoved`.
- Witnesses: `pressThenSceneDropsIdTest`, a press, then a scene without that id, then a release, which sends `Left` and no `Clicked`; and `sameIdsStillPointerTest`, a scene replaced with the same ids under a still pointer, which sends nothing.
- The model's `step` calls each action directly inside `any { … }`, with `nondet` names equal to the action's parameter names. It keeps no `lastAction`.
- Replay only: every transition is on the main thread.
- The host test is `host/tests/SurfacePickModelTests.swift`. It replays the traces the model generates against `SurfacePick`, restates the two witnesses as cases of the same names, `pressThenSceneDropsIdTest` and `sameIdsStillPointerTest`, and runs a seeded walk. A spec performs the same actions end to end with the steps below.

roc-star: `tests/star/ui/correctness.roc` gains the pairing rule (every `Pick` has its `EndPick`, no nesting) for generated scenes built through a helper, and the `surface-mark` payload parser: every well-formed payload decodes, and the decoder rejects any other text without crashing the suite. No new performance workload; `scene_text` stays `Linear` with groups.

## Tests

- `(pointer-move (surface "Bars") X Y)` over a bar, then off it: the app's log shows `Entered 2` then `Left 2`.
- A press and release on one bar gives `Pressed`, `Clicked`; a press on one and a release on another gives no `Clicked`.
- Two overlapping groups: the later one answers.
- A thin diagonal line 1 point wide is picked 3 points to its side, and missed 6 points away.
- A text group is picked anywhere in its box.
- A scene replaced under a still pointer sends `Left` for the group that went.

All use the pointer steps of "Deliver pointer events on a drawing surface", which synthesize events and ignore the real mouse.

## Documentation

- `docs/ui.adoc`, "Drawing", a new section "Picking" (reference): groups, the two hit rules, the 8-point floor, the order events arrive in, and that ids are the app's.
- `docs/architecture-media.adoc`, "Drawing surfaces" (reference): the two wire marks and the `surface-mark` payload. A new section "Picking" (explanation) says how the host decides which group the pointer is over, with a Mermaid state diagram of the three states: over nothing, over a group, pressed on a group.
- `docs/specs.adoc` (reference): the pointer steps and what a dump shows for a picked group.
- `models/README.md`: `surface_pick` in the index of models.
- Release note: "A surface reports the mark under the pointer: `Pick`, `EndPick` and `on_mark`."

## Examples

This ships with a fixture and no example of its own. A screen of `tests/apps/surface` carries the specs.

Harbourline (`examples/business-dashboard`) is the app that shows picking: selecting a depot's bar selects that depot's row in the table beside it, which is how the Windows app is used.

## Open questions

- Should Roc do the hit test from the pointer position? Recommendation: no. The host already holds each path as it will draw it, and only the host knows a text's box and a source-driven shape's current outline.
- Is one bound of 65,536 points a frame enough when the test walks every group? Recommendation: keep it. The box check rejects most groups, and "Compose a surface from layers that each have a view transform" lets an app keep pickable marks on their own layer.

## References

- Windows: `platform/Primitive.roc` (`MarkEvent`, `PickMode`), `docs/chart-activation.adoc`, `host/crates/host-scene/src/canvas.rs`.
- https://developer.apple.com/documentation/appkit/nsbezierpath/contains(_:)
- https://developer.apple.com/documentation/coregraphics/cgpath/copy(strokingwithwidth:linecap:linejoin:miterlimit:transform:)
