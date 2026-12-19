---
title: Give the starter a README and a place in the examples grid
area: examples
kind: docs
size: M
depends_on: ["Set the bar for examples and check its layout rules in the gate"]
needs_roc_signals_release: no
touches: [examples/starter, cli/Bundle.roc (regenerated), cli/Init.roc, docs/images/starter.gif (new), docs/get-started.adoc, docs/examples.adoc, README.md]
---

A person who runs `macos.roc init` gets a README in their new project that says what the app does and where to change it, and a person browsing the examples sees the music player among them. Today the starter is the most finished app in the repository and the least shown. It is 6,334 lines of Roc: ten modules in `src/`, ten in `logic/`, six fuzz targets and thirteen specs. It has no README, so the only description of the project `init` writes is in the manual (`docs/apps.adoc:29-51`) and in the summary `init` prints (`cli/Init.roc:92-110`). It has no demo spec and no tile in `README.md`'s grid, which shows nine other examples.

## What changes

Judged as a scaffold, the starter passes the bar except for these, none of which needs a platform feature:

- `README.md`, tracked in `examples/starter`, so `init` writes it (the scaffold is every tracked file, `scripts/src/Release.roc:98-105`). It is short and written for the author of the new app: what the app does, its picture, the commands that run and test it, the song's credit with a link to `assets/CREDITS.md`, and a link to the manual's "Get started". The map of the modules stays where a reader of the code meets it, in `src/main.roc`'s opening comment (`examples/starter/src/main.roc:24-41`).
- A pass over the comments of all twenty modules against rule 13 of the bar: each module says what it holds and where to read next, and each place an author would change first says so. `src/Media.roc`, the one module that speaks to `Audio`, is the model.
- A worker job the player needs, so the scaffold keeps one. Today its only job builds the export file (`examples/starter/src/Export.roc:33-34`, registered at `src/main.roc:50`), and it stays as it is here. "Let a worker job read a sound file's decoded samples" replaces it with the waveform scan, one job a queued song that reads the decoded samples and answers the levels the scrubber draws, and moves the numbered comment that teaches a task from `Export.roc` (`:17-25`) to `src/Scan.roc` in the same change. Lyrics stay a bounded read on the page.
- `tests/specs/demo.scm`: Play, Lyrics on, a preset change. It records `docs/images/starter.gif`. The release archive leaves demos out (`scripts/release.roc:203-209`); `init` writes it, which gives a new author a demo to record.
- A tile in `README.md`'s grid, first, captioned "Music: what `init` writes".
- A `keyboard` spec that queues and plays a track with keys alone.
- The app's name. `init` names the app after its directory, and the archive's copy is named "starter". `release -- archive` writes the archived copy a `macos.json` naming it "Music".

The starter is what every author begins from, and every change to it regenerates `cli/Bundle.roc`. So it takes a feature when most apps need that feature, and when a music player has an honest use for it:

| Feature | From |
|---|---|
| The standard menu bar, a Playback menu, a context menu on queue rows | "Give every app the standard App, File, Edit, View, Window and Help menus", "Declare an app's commands and menus with Ui.menu_bar", "Add context menus and pull-down menu buttons" |
| Alerts before Clear Queue and Delete; a guard on an unsaved preset; full screen showing the picture alone | "Ask a question in a native alert with Ui.alert", "Let a window hear its close request, and hold quit while work is unsaved", "Open a window minimized, zoomed or full screen, and report its state" |
| The default song opened from the package as a `File`, by the path a dropped song takes | "Open a packaged asset as a `File`" |
| File types on its panels, a save that reports its outcome, Save back to an opened preset | "Add accepted file types and a selection mode to `Ui.file_button`", "Report a save's outcome with `Files.save_file`", "Save changes back to a file the user opened" |
| `Grants.files`, and the queue reopened at launch | "Put the file picker, drop zone and Save behind Grants.files", "Reopen a chosen file after a relaunch with a bookmark" |
| The waveform behind the seek slider, scanned by one job a queued song | "Let a worker job read a sound file's decoded samples" |
| A build variant in `config/` | "Select a build variant from `config/` with `--config`" |
| An output menu; song covers; a level meter; presets that read textures and follow the pointer; a colour well in the editor | "Let an app list the audio outputs and choose one", "Show an image from a file handle or from the app's own pixels", "Add Ui.stepper and Ui.level_indicator", "Let a surface's shaders read textures of the app's own", "Give a shader's frame the pointer, the appearance and the backing scale", "Add Ui.color_well to choose a colour" |
| Named sliders, Tab order through its panels, stillness under Reduce Motion | "Require a label on every control that has no title of its own", "Keep Tab order in step with the tree and keep focus when a control goes", "Answer the system-setting media queries and report their changes" |

The starter is paid for by every new app, so it grows only by what a music player needs. It does not take chapter markers on its waveform, a mini player window, a metronome, video or the App Sandbox trial. The surface issues that proposed the waveform for `examples/player` ship with cases in `tests/apps/surface`. The dark window with a transparent title bar goes to Mandelbrot, and the sandbox to Releases. Local video and generated sound have no home in the final set and ship with fixtures: a music video beside a song would be honest here, and I recommend against it for the size it adds to every scaffold.

The move of its six fuzz targets from `tests/fuzz/main.roc` to `tests/star/correctness.roc`, and its `perf.roc`, are in "Check pure Roc with roc-star correctness and performance suites". The README's test command is written for whichever of the two is in the tree, and that issue updates it.

A use in the table above is written by whichever of its two issues lands second: this one where the feature exists by then, the feature's issue where this app does. The earlier of the two covers itself in its fixture, and both say so.

## Host work

None. `cli/Init.roc`'s summary (`:92-110`) gains a line naming the README.

## Modelling

Quint: none. No host state machine changes.

roc-star: no suite is added here. The starter's `logic/` package holds `Lyrics`, `Pairing`, `Queue`, `Eq`, `Preset`, `Library`, `Gallery`, `Scene`, `Prefs` and `JsonValue` (`examples/starter/logic/main.roc:24`). Its correctness suite is the six targets it has today: LRC parsing never crashes and round trips, JSON round trips, a preset decodes or reports its fields and round trips, and the queue keeps its invariants (`examples/starter/tests/fuzz/main.roc`). The tooling issue moves them and adds the growth checks for `Lyrics.from_lrc`, JSON decoding and `Queue.added`.

## Tests

The thirteen specs stay. `keyboard` is new. The `tool` stage fails until `cli/Bundle.roc` is regenerated with `blueprint run check -- tool --update`, and the bundle's consumer test then checks that `init` wrote `README.md` (`cli/Init.roc:141` lists the files it expects).

## Documentation

- `examples/starter/README.md`, new and short.
- `docs/get-started.adoc` (tutorial): it keeps its account of what `init` writes and gains the README in "How an app is laid out". "Work on the starter" (how-to) stays the place for changing the app, and each task there names the module and the spec.
- `docs/examples.adoc` (reference): the app's row, with what it is for, its keys and a link to the how-to.
- `README.md`: the grid.
- Release notes: "`init` writes a README for the new app, and a demo spec."

## Examples

This is the example, Music (`examples/starter`). Its code teaches a whole app in modules: where state lives, where effects are asked for, the one module where audio meets the platform, and the everyday worker: a file handed to a job, with the answer or a failure coming back as data. Today that job builds the export file; from "Let a worker job read a sound file's decoded samples" it scans a queued song for the levels behind the seek slider. Mandelbrot teaches the other shape, arithmetic fanned out and superseded. What other areas add goes into the code with its comments and into "Work on the starter": the menus' keys, the `grants` line, asking before a destructive action, and the walk through a failing LRC input from the roc-star issue. Nothing is added to the README.

## References

- roc-native-windows: `examples/media-player/README.md` (Aurora, the project its `init` writes), `examples/media-player/scaffold.txt`.
- This repository: `cli/Init.roc`, `scripts/src/Release.roc:98-105`, `docs/apps.adoc:53-186`.
