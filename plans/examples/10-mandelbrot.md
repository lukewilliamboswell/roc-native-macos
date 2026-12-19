---
title: Replace workers with Mandelbrot, a fractal explorer
area: examples
kind: docs
size: M
depends_on: ["Set the bar for examples and check its layout rules in the gate", "Move about, gallery, player and visualizer to tests/apps as fixtures", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [examples/mandelbrot (new), examples/workers (moved to tests/apps/workers), scripts/src/Repo.roc, docs/images/mandelbrot.gif, docs/background.adoc, docs/architecture-services.adoc, docs/examples.adoc, docs/ui.adoc, README.md, scripts/star.roc]
---

Mandelbrot lets a person explore the Mandelbrot set: zoom into a place, pan along an edge, raise the detail, and watch the picture arrive in bands drawn by every core at once. It is the one example whose work is arithmetic in Roc, which is what worker jobs are for, and a move of the view cancels the bands still running. It replaces `examples/workers`, 668 lines in two tabs. One tab draws the set as 24 rows of text, eight bands of three rows (`examples/workers/src/main.roc:198`, `:512-516`). The other is a "Lab" whose tasks exist to be tested: one that crashes on purpose (`:49-50`), one that squares numbers, one that finishes late.

## What changes

`examples/workers` moves whole to `tests/apps/workers`, where its six specs keep covering crashes, cancel policies, timeouts, quitting with jobs running and a job reading a file. `Repo.matrix_apps` builds it from there for the `matrix` stage (`scripts/src/Repo.roc:45`). `examples/mandelbrot` is new and needs no new platform feature:

- The picture on a `Ui.surface`, filling the window. Each band job answers its rows as runs of one colour, and the page draws each run as a filled rectangle (`Fill(Rect(..), color)`, `platform/Ui.roc:848-849`, `:869-870`).
- Zoom In, Zoom Out and the arrow keys, a Detail slider for the iteration limit, and a Places dropdown of six named views (Seahorse Valley, Elephant Valley and others), with Home on Command-0.
- A status line: the centre, the magnification, and "Drawn by 8 jobs". A progress bar runs while bands arrive.
- A new view supersedes the old one: its bands are cancelled and the picture redraws coarse first, then at full size.
- At the depth where 64-bit numbers run out, the status line says "This is as far as the numbers go" and Zoom In is disabled.
- The last view kept in local storage.
- Comments that explain why a task is registered once and asked once a band, why a job answers data and the page draws it, how a new view stops the old jobs, and what to change to compute something else in bands.
- `assets/icon.png`, `macos.json`, a short `README.md`.

Mandelbrot is the app for work off the main thread and for input on a drawing surface. It carries these when they land:

| Feature | From |
|---|---|
| Bands that stop at once when the view moves; the time each band took; a picture sharpened in passes | "Stop a worker job that never allocates or calls the host", "Give a job its clocks and random bytes, pinned in specs", "Stream updates from a worker task to the page" |
| The picture as pixels | "Show an image from a file handle or from the app's own pixels" |
| Drag to pan, click to centre; scroll and pinch to zoom at the pointer | "Deliver pointer events on a drawing surface", "Report scroll and pinch gestures on a drawing surface" |
| The coordinates drawn over the picture | "Draw text on a drawing surface" |
| A dark window whose picture runs under a transparent title bar; full screen | "Set a window's scheme, material background and title bar style", "Open a window minimized, zoomed or full screen, and report its state" |
| Places the user saves, shown as a grid of small pictures | "Add Ui.tiles for a windowed grid of items" |
| A labelled progress bar | "Replace Ui.progress and Ui.busy with one Progress state, and add a spinner" |

Of the worker features it shows the fan-out: one task asked once a band across the pool, a new request cancelling the old, a job stopped in the middle of arithmetic, a job's own clock, and updates streamed as a picture sharpens. Music shows the other everyday shape, a user's file handed to a job.

It does not keep the Lab. A task that crashes or times out on purpose is a fixture's.

A use in the table above is written by whichever of its two issues lands second: this one where the feature exists by then, the feature's issue where this app does. The earlier of the two covers itself in its fixture, and both say so.

## Host work

None.

## Modelling

Quint: none here. "Model the worker pool's placement, cancel and timeout in Quint" owns the pool's model, and this app adds no host state.

roc-star, over `logic/`, which holds `View` (the centre and scale, and the arithmetic of zoom and pan), `Escape` (the iteration count of a point), `Bands` (rows split among jobs), `Runs` (a row of counts as runs of one colour) and `Palette`:

- `examples/mandelbrot/tests/star/correctness.roc`: `Bands.split` covers every row exactly once for any height and band count, and no band is empty; zooming at a point leaves that point under the pointer; zooming in then out at one point gives the view back within one part in a million; `Escape.count` never exceeds the limit, a point with a magnitude over 2 escapes on the first step, and the origin never escapes; `Runs.of` covers a row with no gap and no overlap and reproduces the counts it was given; `View.decode(View.encode(v))` is `v`, and `decode` answers for any text.
- `examples/mandelbrot/tests/star/perf.roc`: one band over 250 to 8,000 cells at a fixed limit, `max_growth: Linear`; `Runs.of` over the same sizes, `Linear`.

## Tests

Specs: `home` (the first picture, with `ROC_WORKERS=2` so the dump does not depend on the machine's cores), `zoom`, `supersede` (a second view cancels the first's bands, as today's `cancel.scm` shows for one task), `places`, `too-deep`, `saved`, `keyboard`, and `demo.scm`. `tests/apps/workers` keeps `crash`, `policies`, `quit`, `draw`, `file` and `cancel`.

## Documentation

- `examples/mandelbrot/README.md`, new and short: what the app is for, its picture, the two commands that run it, a link to the how-to.
- `docs/background.adoc`: a new section, "Do slow work off the main thread" (how-to), written against Mandelbrot: register a task, ask it once a band (`examples/workers/src/main.roc:45-46`, `:519-522` today), take the answers as data, and let a new view dispose the old site. A Mermaid sequence diagram shows the page, the pool and one band's answer.
- `docs/ui.adoc`, "Workers" (reference) and `docs/architecture-services.adoc`, "Workers" (explanation): where they name the `workers` example for a whole app they name Mandelbrot, and for a policy's spec they name the fixture.
- `docs/examples.adoc` (reference): the app's row, with what it is for, its keys and a link to the how-to.
- `README.md`: the tile.
- Release notes: "The workers example is replaced by Mandelbrot, a fractal explorer. The Lab is the fixture `tests/apps/workers`."

## Examples

This is the example, Mandelbrot (`examples/mandelbrot`). Its code teaches work off the main thread: a task asked once a band, data answered, and a new view cancelling the old. The workers drafts name it already. It absorbs the media area's proposed `sketch`: drag, scroll and pinch have their use here.

## Open questions

- Is a surface of filled rectangles fast enough for the picture? I recommend measuring first with `ROC_SURFACE_TIMING` at 320 by 200 cells, where a busy view is several thousand runs. If a redraw takes over 16 ms, the first version draws at 160 by 100 and the full-size picture waits for pixels. This was not measured.

## References

- `examples/workers/src/main.roc`; `docs/architecture.adoc`, "Workers".
- roc-native-windows: `tests/workers-fixture` (the Windows workers example is a fixture).
