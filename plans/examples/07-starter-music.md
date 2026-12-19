---
title: Give the starter a README and a place in the examples grid
area: examples
kind: docs
size: M
depends_on: ["Set the bar for examples and check its layout rules in the gate", "Check pure Roc with roc-star correctness and performance suites", "Organise the manual into one chapter per purpose and check it in the gate", "Add Grants and refuse services an app did not declare", "Take roc-signals engine 0.10.0 and own the platform's services"]
needs_roc_signals_release: no
touches: [examples/starter, cli/Bundle.roc (regenerated), cli/Init.roc, docs/images/starter.gif (new), docs/images/starter.png (new), docs/get-started.adoc, docs/examples.adoc, README.md]
---

A person who runs `macos.roc init` gets a README in their new project that says what the app does and where to change it, and a person browsing the examples sees the music player (`Music`) in the examples grid. Today `examples/starter` is the largest app in the repository (10 modules in `src/`, 10 in `logic/`, 13 specs, and `tests/star/` suites moved from `tests/fuzz/` by "Check pure Roc with roc-star correctness and performance suites"), yet it has no `README.md`, no `demo.scm`, and no tile in `README.md`. The only description of what `init` creates is in `docs/get-started.adoc` and in `cli/Init.roc`'s `Init.summary` output.

## What changes

Judged as a scaffold, the starter passes the bar except for these items, none of which needs a new UI builder:

- `examples/starter/src/main.roc`: export `app [main, grants]` with `grants = Grants.use([Grants.audio, Grants.workers])` (checked with `expect Grants.check(grants) == Ok({})`), and keep `.with_workers(...)` without `.with_ports(Audio.ports)` (removed by engine 0.10.0). Queue row rendering uses `Engine.Rows.from_list` (handling duplicate song ids cleanly) or `Engine.Rows.distinct`.
- `examples/starter/README.md`, tracked in `examples/starter` so `init` copies it into every new project (`scripts/src/Release.roc`, `Release.scaffold`): at most 40 lines, written for the author of a newly created app. Its first sentence states what Music does without naming platform APIs; it shows `docs/images/starter.png` (taken via `(screenshot ...)`), lists the `run`, `test`, and `macos.roc star` commands (no `fuzz` references), credits the bundled song with a link to `assets/CREDITS.md`, and links to `docs/get-started.adoc`. The map of the 20 modules stays in `src/main.roc`'s opening comment (updated to name `tests/star/` and `macos.roc star` instead of `tests/fuzz/` and `fuzz`).
- Top-level `##` doc comments across all 20 modules (`src/` and `logic/`) against Rule 13 of the example bar: each module states what it holds and where to read next, and each place an author would change first says so. `src/Media.roc` (the single module calling `Audio`) is the model. Any `# tag::...[]` / `# end::...[]` markers placed in `examples/starter` for `docs/get-started.adoc` includes are stripped automatically when `scripts/src/Bundle.roc` regenerates `cli/Bundle.roc` (`blueprint run check -- tool --update`), keeping `init`'s scaffold clean of AsciiDoc tags.
- Worker job: `examples/starter/src/Export.roc` (registered at `src/main.roc`) stays as the scaffold's worker job here. "Let a worker job read a sound file's decoded samples" replaces it later with `src/Scan.roc` (one job per queued song reading decoded frames) and moves the numbered task-teaching comment from `Export.roc` to `Scan.roc`. Lyrics stay a bounded read on the page.
- `tests/specs/demo.scm`: Play, toggle Lyrics on, switch a preset, and capture `docs/images/starter.gif` (for root `README.md` only) and `docs/images/starter.png` (for `examples/starter/README.md` and `docs/get-started.adoc`, since `roc-docs` rejects GIFs). `scripts/release.roc` excludes `demo.scm` from the examples archive, while `init` writes it so a new author has a demo to record with `macos.roc record`.
- `tests/specs/keyboard.scm`: queues and plays a track with keyboard steps alone (`focus`, `press`, shortcuts).
- Root `README.md` grid: adds Music first, captioned `"Music: what \`init\` writes"`.
- App name metadata: `init` names `macos.json` after the new directory (`cli/Init.roc`, `Meta.starter`), `examples/starter` tracks no `macos.json` (scaffold rule in `Repo.example_problems`), and `release -- archive` writes `macos.json` naming the archived copy `"Music"`.

Because every new app pays for the starter's size, `examples/starter` adopts a feature only when most apps need it and a music player has an honest use for it:

| Feature | From |
|---|---|
| Standard menu bar, Playback menu, context menu on queue rows | "Give every app the standard App, File, Edit, View, Window and Help menus", "Declare an app's commands and menus with Ui.menu_bar", "Add context menus and pull-down menu buttons" |
| Alerts before Clear Queue and Delete; unsaved-preset close guard; full screen showing the visual alone | "Ask a question in a native alert with Ui.alert", "Let a window hear its close request, and hold quit while work is unsaved", "Open a window minimized, zoomed or full screen, and report its state" |
| Default song opened from package as a `File` via drop path | "Open a packaged asset as a `File`" |
| Accepted file types on panels, save outcome reporting, Save back to opened preset | "Add accepted file types and a selection mode to `Ui.file_button`", "Report a save's outcome with `Files.save_file`", "Save changes back to a file the user opened" |
| `Grants.files`, and queue reopened at launch via bookmark | "Put the file picker, drop zone and Save behind Grants.files", "Reopen a chosen file after a relaunch with a bookmark" |
| Waveform behind the seek slider scanned by a job per queued song | "Let a worker job read a sound file's decoded samples" |
| Build variant in `config/` | "Select a build variant from `config/` with `--config`" |
| Audio output menu; song cover image; level meter; pointer-reactive/textured shaders; colour well in editor | "Let an app list the audio outputs and choose one", "Show an image from a file handle or from the app's own pixels", "Add Ui.stepper and Ui.level_indicator", "Let a surface's shaders read textures of the app's own", "Give a shader's frame the pointer, the appearance and the backing scale", "Add Ui.color_well to choose a colour" |
| Required control labels, Tab order, Reduce Motion stillness | "Require a label on every control that has no title of its own", "Keep Tab order in step with the tree and keep focus when a control goes", "Answer the system-setting media queries and report their changes" |

A use in the table above is written by whichever of its two issues lands second: this one where the feature exists by then, the feature's issue where this app does.

## Host work

None. `cli/Init.roc`'s `Init.summary` gains a line naming `README.md` and `tests/star/` (replacing any stale `tests/fuzz/` or `macos.roc fuzz` wording in `Init.summary` and `Init` `expect`s, and `cli/Bundle.roc` is regenerated with `blueprint run check -- tool --update`).

## Modelling

Quint: none. No host state machine changes.

roc-star: `examples/starter/tests/star/correctness.roc` and `examples/starter/tests/star/perf.roc` (established by "Check pure Roc with roc-star correctness and performance suites") already cover `logic/` (`Lyrics`, `Pairing`, `Queue`, `Eq`, `Preset`, `Library`, `Gallery`, `Scene`, `Prefs`, `JsonValue`) with `Star.suite`, `Fuzz.target_with`, and `max_growth: Linear` benchmarks for `Lyrics.from_lrc`, `JsonValue.parse`, and `Queue.added`. This issue verifies those suites continue passing without `tests/fuzz/` remnants.

## Tests

- All 13 existing specs stay (at least one portable spec without `(renderer metal)`).
- `tests/specs/keyboard.scm` and `tests/specs/demo.scm` are new.
- `blueprint run check -- tool` fails until `cli/Bundle.roc` is regenerated via `blueprint run check -- tool --update` (stripping `# tag::...[]` / `# end::...[]` comments); `blueprint run check -- bundle` verifies that `init` writes `README.md` (`cli/Init.roc`) and passes `macos.roc star --check`.

## Documentation

- `examples/starter/README.md`, new and at most 40 lines.
- `docs/get-started.adoc` (tutorial): updates "How an app is laid out" to list `README.md` and `tests/star/`, updates "Work on the starter" tasks so each names its module and spec (`// spec: ...` + `include::...` with `# tag::...[]` markers stripped from `cli/Bundle.roc`), and ensures zero `apps.adoc` or `fuzz` references remain.
- `docs/examples.adoc` (reference): Music row with purpose, keys (`Space`, `Cmd-L`, etc.), what its code teaches, and link to `docs/get-started.adoc`.
- `README.md`: adds the Music tile (`docs/images/starter.gif`) first in the examples grid.
- Release notes: "`init` writes a README for the new app, a `keyboard` spec, and a `demo` spec."

## Examples

This is the example, Music (`examples/starter`). Its code teaches a whole app in modules: where state lives, where effects are asked for, the one module where audio meets the platform, and the everyday worker (a file or text handed to a job, with the answer coming back as data).

## Decisions

- **Exclude video, mini player, metronome, chapter markers, and App Sandbox from starter**: Keep the starter focused on a music player so every `macos.roc init` project does not carry extra media assets, windows, or sandbox entitlements; video playback and App Sandbox live in their fixtures (`tests/apps/video`, `tests/apps/sandbox`) and Releases (`examples/releases`).
- **Keep `examples/starter` without a tracked `macos.json` and strip `# tag::...[]` lines in `Bundle.roc`**: `init` generates `macos.json` per user app and `release -- archive` writes `"Music"` for the archive copy; stripping AsciiDoc tag lines during `blueprint run check -- tool --update` keeps manual includes compiling from `examples/starter` while keeping generated scaffolds free of doc tags.
- **Reference `macos.roc star` and `tests/star/` directly**: With `tests/fuzz/` replaced by `tests/star/`, `examples/starter/README.md`, `src/main.roc`, and `cli/Init.roc` document only `macos.roc star`.

## Acceptance Criteria

- [ ] `examples/starter/README.md` (<= 40 lines, referencing `docs/images/starter.png`, `macos.roc star`, `assets/CREDITS.md`, and `docs/get-started.adoc`), `src/main.roc` (`grants = Grants.use([Grants.audio, Grants.workers])`, `tests/star/` comments), and `##` doc comments across all 20 `src/` and `logic/` modules pass `Repo.example_problems`.
- [ ] `cli/Init.roc` summary and `expect`s list `README.md` and `tests/star/` (zero `tests/fuzz/` references), and `cli/Bundle.roc` is regenerated via `blueprint run check -- tool --update` with `# tag::...[]` / `# end::...[]` lines stripped.
- [ ] `examples/starter/tests/star/{correctness,perf}.roc` pass under `scripts/star.roc` and `macos.roc star`.
- [ ] All 13 existing specs plus `keyboard.scm` and `demo.scm` pass under `blueprint run check -- examples` (at least one portable spec), refreshing `docs/images/starter.{gif,png}`.
- [ ] `blueprint run check -- tool`, `blueprint run check -- bundle`, `blueprint run check -- manual`, `blueprint run docs`, and `blueprint run check` pass with `docs/get-started.adoc`, `docs/examples.adoc`, and `README.md` updated.

## References

- Windows precedent (`roc-native-windows`): `examples/media-player/README.md` (Aurora), `examples/media-player/scaffold.txt`.
- This repository: `cli/Init.roc`, `scripts/src/Release.roc` (`scaffold`, `bundle_module`), `scripts/src/Bundle.roc`, `docs/get-started.adoc`.
