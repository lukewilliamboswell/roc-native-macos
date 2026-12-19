---
title: Replace workers with Mandelbrot, a fractal explorer
area: examples
kind: docs
size: M
depends_on: ["Set the bar for examples and check its layout rules in the gate", "Move about, gallery, player and visualizer to tests/apps as fixtures", "Check pure Roc with roc-star correctness and performance suites", "Add Grants and refuse services an app did not declare", "Take roc-signals engine 0.10.0 and own the platform's services"]
needs_roc_signals_release: no
touches: [examples/mandelbrot (new), examples/workers (moved to tests/apps/workers), scripts/src/Repo.roc, docs/images/mandelbrot.gif, docs/images/mandelbrot.png, docs/background.adoc, docs/services.adoc, docs/architecture-services.adoc, docs/examples.adoc, README.md, scripts/star.roc]
---

Mandelbrot lets a person explore the Mandelbrot set: zoom into a region, pan along an edge, raise the detail limit, and watch the picture arrive in horizontal bands computed across worker instances at once. It is the example whose work is pure Roc arithmetic fanned out across workers, where changing the view cancels in-flight bands. It replaces `examples/workers`, 668 lines across two tabs (`Mandelbrot` in 24 text rows and a `Lab` tab of crash, cancel, timeout, and file-inspection test tasks).

## What changes

`examples/workers` moves whole to `tests/apps/workers`, where its six specs keep covering crashes, cancel policies, timeouts, quitting with jobs running, and a job reading a file (`Repo.fixture_apps`). `Repo.matrix_apps` builds `tests/apps/workers` from its new path for the `matrix` stage (`scripts/src/Repo.roc`). `examples/mandelbrot` is new and needs no new platform feature beyond engine 0.10.0 and `Grants`:

- Header and grants: `app [main, grants]` with `grants = Grants.use([Grants.workers])` (checked with `expect Grants.check(grants) == Ok({})`).
- Picture on a `Ui.surface` filling the window, rendered progressively in two passes (`Coarse` at `160x100`, then `Full` at `320x200`): each `band` worker job returns its rows as run-length coalesced colour segments (`logic/Runs.roc`), and the page draws each run as `Fill(Rect(..), color)` (`platform/Ui.roc`) so busy views stay under 16 ms and well below the 65,536-mark surface limit.
- Controls: `Zoom In`, `Zoom Out`, arrow-key pan, `Detail` iteration slider/segmented choices (`100`, `250`, `600`, `1200`), `Places` dropdown of 6 named presets (Home, Seahorse Valley, Elephant Valley, Triple Spiral, Mini-brot, Antenna), and `Command-0` for Home.
- Status line: current centre coordinates, magnification, and `"Drawn by N jobs"`, plus a progress bar while bands arrive.
- Cancellation and stale-tile guard: store holds `serial : U64` and `job : [Idle, Render({ view : View, serial : U64, pass : [Coarse, Full] })]`. Any zoom, pan, detail, or place change increments `serial`, clears stale partial bands, and transitions `job` to a `Coarse` render. `Engine.watch_latest` cancels all prior in-flight band jobs (`on_cancel: Stop`); as an additional invariant, answers carrying an older `serial` are ignored in `Store`. Once all coarse bands arrive, `job` advances to `Full` unless superseded.
- Precision floor: when `View.zoom_at` detects `is_too_deep` (pixel step `span / width <= 1.0e-13` or non-finite values), it returns `Err(TooDeep)`, disables `Zoom In`, and shows `"This is as far as the numbers go"`.
- Last view persisted in local storage (`"mandelbrot-view"`), falling back to `View.home` if stored text is corrupt, non-finite, or out of bounds.
- `logic/main.roc` (`package [View, Escape, Bands, Runs, Palette] {}`, zero `pf.` imports):
  - `logic/View.roc`: `View := { cx : F64, cy : F64, span : F64, width : U32, height : U32, limit : U32 }`, `home`, `zoom_at : View, { factor : F64, nx : F64, ny : F64 } -> Try(View, [TooDeep, InvalidInput])` (rejects `NaN`/`Inf` or `factor <= 0`), `pan_by : View, { dx_frac : F64, dy_frac : F64 } -> View`, `is_too_deep : View -> Bool`, `encode : View -> Str`, `decode : Str -> Try(View, [BadView])`.
  - `logic/Escape.roc`: `count : { cr : F64, ci : F64, limit : U32 } -> U32` (cardioid/period-2 quick reject, returns `0..=limit`, `1` when `cr*cr + ci*ci > 4.0`).
  - `logic/Bands.roc`: `Band := { index : U32, top : U32, rows : U32, view : View }`, `split : { height : U32, bands : U32, view : View } -> List(Band)` (handles `height == 0` -> `[]`, clamps `bands` to `[1, height]` so zero empty bands are emitted).
  - `logic/Runs.roc`: `Run := { x : U32, width : U32, palette_index : U8 }`, `RowRuns := { y : U32, runs : List(Run) }`, `of : List(U32), { y : U32, limit : U32, palette_size : U8 } -> RowRuns`.
  - `logic/Palette.roc`: maps `(count, limit)` to palette index and semantic/high-contrast colors.
- `assets/icon.png` (1024x1024 PNG), `macos.json` (naming the app `"Mandelbrot"`), `README.md` (at most 40 lines).
- Top-level `##` doc comments explaining why a task is registered once and asked once per band, why jobs answer pure run data and the page draws it, how `Engine.watch_latest` + `serial` stop stale bands, and where to swap in another band computation.

Mandelbrot is the app for work off the main thread and for input on a drawing surface, and carries these features when they land:

| Feature | From |
|---|---|
| Preempted arithmetic bands, per-band job clock timing, streamed sharpening passes | "Stop a worker job that never allocates or calls the host", "Give a job its clocks and random bytes, pinned in specs", "Stream updates from a worker task to the page" |
| Pixel image surface rendering | "Show an image from a file handle or from the app's own pixels" |
| Drag to pan, click to centre, scroll and pinch to zoom at the pointer | "Deliver pointer events on a drawing surface", "Report scroll and pinch gestures on a drawing surface" |
| Coordinate overlay text on the surface | "Draw text on a drawing surface" |
| Dark window with transparent title bar and full screen | "Set a window's scheme, material background and title bar style", "Open a window minimized, zoomed or full screen, and report its state" |
| Saved places grid (`Ui.tiles`) | "Add Ui.tiles for a windowed grid of items" |
| Labelled `Ui.progress` | "Replace Ui.progress and Ui.busy with one Progress state, and add a spinner" |

Mandelbrot does not keep the `Lab` tab; intentional crashes, timeouts, and policy edge tests live in `tests/apps/workers`.

A use in the table above is written by whichever of its two issues lands second: this one where the feature exists by then, the feature's issue where this app does.

## Host work

None.

## Modelling

Quint: none here. `models/worker_pool.qnt` owns the worker pool's placement, cancel, and timeout model; Mandelbrot adds no host state.

roc-star, over `logic/` (registered in `scripts/star.roc`):

- `examples/mandelbrot/tests/star/correctness.roc`:
  - `Bands.split` partitions `0..<height` with no gaps, no overlaps, and no empty bands for any `height` (`0..4096`) and `bands` (`0..64`);
  - `View.zoom_at` keeps the point `(nx, ny)` fixed under the pointer and zooming in then out by reciprocal factors recovers the original view within `1.0e-6` when not `TooDeep`; non-finite inputs (`NaN`, `Inf`, `<= 0`) return `Err(InvalidInput)` and never panic;
  - `Escape.count` returns `<= limit`, returns `1` for magnitude `> 2.0`, and reaches `limit` (or `0` inside-set) at `(0, 0)`;
  - `Runs.of` covers `0..<row.len()` with zero gaps or overlaps and expands back to the exact palette indices;
  - `View.decode(View.encode(v)) == Ok(v)` for valid views, and `View.decode` refuses malformed/non-finite strings without crashing.
- `examples/mandelbrot/tests/star/perf.roc`: computing one band over 250 to 8,000 cells at fixed `limit` (`max_growth: Linear`), and `Runs.of` over 250 to 8,000 pixels (`max_growth: Linear`), with `expect` bounds.

## Tests

- Specs: `home` (initial render under `ROC_WORKERS=2` and `(await-work)` so dumps are deterministic across machines), `zoom`, `supersede` (issuing a second view mid-render cancels the first view's bands via `watch_latest`), `places`, `too-deep` (reaching the `TooDeep` floor disables `Zoom In` and shows `"This is as far as the numbers go"`), `saved` (relaunch under simulated storage restores view; corrupt stored view falls back to `home`), `keyboard` (arrows, `+`/`-`, `Cmd-0`), and `demo.scm` (recording `docs/images/mandelbrot.gif` for root `README.md` only and `docs/images/mandelbrot.png` via `(screenshot ...)` for `examples/mandelbrot/README.md` and `docs/background.adoc`). At least one spec stays portable (no `(renderer metal)`, accepted by `Spec.portable`).
- `tests/apps/workers` keeps `crash`, `policies`, `quit`, `draw`, `file`, and `cancel` (`Repo.fixture_apps`, run by `fixtures` stage and `matrix` stage).
- Unit `expect`s with `##` doc comments in `logic/{View,Escape,Bands,Runs,Palette}.roc` and `src/main.roc` (`roc test`).

## Documentation

- `examples/mandelbrot/README.md`, new and at most 40 lines: what Mandelbrot is for, `docs/images/mandelbrot.png`, run/test commands, and link to `docs/background.adoc`.
- `docs/background.adoc`: new section `[#slow-work-off-main-thread]`, `"Do slow work off the main thread"` (how-to, `// spec: examples/mandelbrot/tests/specs/home.scm`), including code from `examples/mandelbrot` covering task registration, fanning out one job per band, receiving run data, and cancelling superseded jobs, with a Mermaid sequence diagram.
- `docs/services.adoc` (`"Workers"`) and `docs/architecture-services.adoc` (`"Workers"`): reference `examples/mandelbrot` for whole-app fan-out and `tests/apps/workers` for policy/crash specs.
- `docs/examples.adoc` (reference): Mandelbrot row with purpose, keys (`Arrows`, `Cmd-0`, `+`, `-`), what its code teaches, and link to `docs/background.adoc`.
- `README.md`: Mandelbrot tile (`docs/images/mandelbrot.gif`) replaces `workers`.
- Release notes: "The `workers` example is replaced by Mandelbrot, a fractal explorer. The Lab test screen moves to `tests/apps/workers`."

## Examples

This is the example, Mandelbrot (`examples/mandelbrot`). Its code teaches work off the main thread: fanning a pure computation across worker tasks and cancelling superseded work cleanly.

## Decisions

- **Render `Ui.surface` with coarse-then-full pass and run-length coalescing**: Compute a `160x100` coarse pass first (`< 16 ms` and well under 65,536 surface marks via horizontal run coalescing in `logic/Runs.roc`), followed by `320x200` full pass, and switch full pass to pixel buffers when "Show an image from a file handle or from the app's own pixels" lands.
- **Guard against stale band answers with both `Engine.watch_latest` and `serial : U64`**: `watch_latest` cancels superseded jobs in the host pool, and checking `answer.serial == current_serial` in Roc ensures an answer that raced ahead of cancellation can never paint over a newer view.

## Acceptance Criteria

- [ ] `examples/workers` is moved to `tests/apps/workers` with its 6 specs passing in `blueprint run check -- fixtures` and `Repo.matrix_apps` updated to `tests/apps/workers`.
- [ ] `examples/mandelbrot/logic/{View,Escape,Bands,Runs,Palette}.roc` (zero `pf.` imports) implement precision-bounded zoom/pan, non-empty band splitting, run-length coalescing, and `##`-documented `expect`s.
- [ ] `examples/mandelbrot/src/main.roc` exports `grants = Grants.use([Grants.workers])`, fans out coarse-then-full band jobs via `Engine.watch_latest` with `serial` superseding, disables `Zoom In` on `TooDeep`, and includes `##` doc comments.
- [ ] `examples/mandelbrot/{macos.json,README.md,assets/icon.png}` pass `Repo.example_problems` (README <= 40 lines, icon 1024x1024 PNG).
- [ ] `examples/mandelbrot/tests/star/correctness.roc` and `perf.roc` (`max_growth: Linear` for band computation and `Runs.of` over 250..8,000 cells) pass under `scripts/star.roc` and `macos.roc star`.
- [ ] Specs `home` (`ROC_WORKERS=2`), `zoom`, `supersede`, `places`, `too-deep`, `saved`, `keyboard`, and `demo` pass under `blueprint run check -- examples` (at least one portable spec), refreshing `docs/images/mandelbrot.{gif,png}`.
- [ ] `docs/background.adoc`, `docs/services.adoc`, `docs/architecture-services.adoc`, `docs/examples.adoc`, and `README.md` are updated and pass `blueprint run check -- manual`, `blueprint run docs`, and `blueprint run check`.

## References

- `examples/workers/src/main.roc`; `docs/architecture-services.adoc` ("Workers").
- Windows precedent (`roc-native-windows`): `tests/workers-fixture`.
