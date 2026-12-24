---
title: Send a surface only the marks that changed
area: pure-roc
kind: fix
size: M
depends_on: []
needs_roc_signals_release: to be decided
touches: [platform/Ui.roc, host/drawing, host/elements/SurfaceKind.swift, bench/app, docs/ui.adoc, docs/architecture-media.adoc]
---

Moving one mark of a drawing costs the same however many marks it has. Today a scene is one text attribute, so one changed mark encodes, sends and parses all of them.

`bench/app`'s `surface` scenario moves one mark of 250, 1,000 and 4,000:

| Count | 250 | 1,000 | 4,000 |
|---|---|---|---|
| `command-bytes` | 7,842 | 32,237 | 135,111 |
| `allocations` | 272 | 1,004 | 3,996 |

[Compose a surface from layers](07-surface-layers.md) sends a layer only when it changes. That helps a crosshair over a chart, but a layer whose own mark changes is still sent whole.

## The change

* A scene's marks have keys, and the engine compares them as it compares the rows of a list. A write reaches only the mark it changed.
* A key names a whole balanced group. `Save` to its `Restore`, `Clip` with the marks up to that `Restore`, and `Pick` to its `EndPick` are one keyed unit, so a change never moves or removes half of a group. A mark outside any group is a unit of its own.
* The host keeps the marks it has parsed. It takes one mark added, changed, moved or removed, and redraws the area that the mark covered and now covers.
* The Metal renderer writes only the changed mark's part of its buffer.

## Tests

* `bench/app/tests/specs/surface.scm` declares the step `(expect-growth constant)`. Remove its `growth` limit.
* A host test adds, moves, changes and removes random single marks and whole groups in a kept scene and compares its pixels with the same scene sent whole.

## Performance

- **What can grow:** the marks of a scene, the points in one mark, and the changes a second while a person drags. Moving one mark must not depend on the others. Changing every mark may cost in proportion.
- **Record:** `bench/app`'s `surface` scenario at 250, 1,000 and 4,000 marks, and the specs of `tests/apps/surface`, and Mandelbrot's.
- **Expected cost:** for one moved mark, `command-bytes` follows that mark alone, and `allocations` and `allocated-bytes` are the same at each size, which `expect-growth constant` judges. No count follows what the host parses and redraws, so this change records the marks it decoded as `mark-decode`, beside `mark-draw`, which counts the marks drawn on the main thread. The first is one, and the second is the marks that touch the changed area.
- **Look for:** the app building its whole scene again to change one mark, a dictionary of keys rebuilt at each write, the whole Metal buffer written for one mark, and a redraw of the whole surface.
- **Queries:** `growth`, `turns`, `syncs` and `frames`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance criteria

- [ ] The tests above pass, and the limits that name this plan are gone.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
