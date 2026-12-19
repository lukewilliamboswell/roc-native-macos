---
title: Develop inside an app bundle with `macos.roc dev --bundle`
area: tooling
kind: feature
size: M
depends_on: ["Choose a build profile with `--profile dev`, `size` or `speed`", "Make a Developer ID app ignore the ROC_ development variables", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [cli/App.roc, cli/Dev.roc (new), cli/MacOS.roc, host/App.swift, docs/develop.adoc, docs/tool.adoc]
---

An author working on a feature that macOS gives only to a bundled app, such as notifications, a URL scheme, a document type or a menu bar app with no Dock icon, keeps a fast edit loop: `roc macos.roc dev --bundle` builds a development `.app` in seconds, runs it, and rebuilds and relaunches it on Command-R. Today `dev` runs a bare program with no `Info.plist`, so `macos.json`, the icon and the bundle identifier do not apply (`docs/apps.adoc:523-526`), and the only bundled run is `roc macos.roc run`, which builds both architectures through LLVM (`cli/App.roc:128`, `cli/App.roc:135`) and has no reload. Several roadmap issues say their feature answers `NoBundle` or is never delivered under `dev` for this reason, and one adds an environment variable to stand in for an `Info.plist` key.

## Proposed API

```sh
roc macos.roc dev            # as today: the bare program, hot reloading in place
roc macos.roc dev --bundle   # .macos/dev/<name>.app; Command-R rebuilds and relaunches
```

```roc
## Where `dev` runs the app.
DevHome : [Bare, Bundled]
```

Plain `dev` is unchanged and stays the default: Roc's development backend loads new code into the running program, and the window and its storage stay (`docs/apps.adoc:528-540`). That only works for the program Roc itself starts, which the tool cannot place inside a bundle. So `--bundle` trades the in-place reload for a restart, which is how the Windows tool reloads always: its `dev` rebuilds and restarts the process when the app exits with a reload status (`roc-native-windows/docs/apps.adoc`, "Reload during development").

What survives a `--bundle` reload is local storage, which lives in the bundle identifier's `UserDefaults` domain. Session storage, the window's state and work in flight start again.

## Host work

- A development bundle is one whose `Info.plist` holds the `RocDevelopmentVariables` key that "Make a Developer ID app ignore the ROC_ development variables" defines. In such a bundle the host offers Reload, which today appears only in a bare program (`host/App.swift:89-91`).
- Reload in a development bundle ends the app with status 82, through the normal termination path so storage is flushed. Under `ROC_SPEC` it remounts in place as `reload()` does now (`host/App.swift:76-87`), which is what a spec's `(reload)` step needs. So two things the host already knows decide it, the development key and whether a spec drives the run, and no variable is new.
- Main thread only. No new system symbol.

## Tool work

A new pure module `cli/Dev.roc` holds the loop as a function from the last outcome to the next act: build, run, or stop. `dev --bundle` on a Mac:

1. writes `.macos/dev/<name>.app` with the `Info.plist` `build` would write for `macos.json` plus the development key, the icon, and `assets/` copied as `build` copies them;
2. builds `src/main.roc` for this Mac's architecture alone with the `Dev` profile, into a staging file, and moves it into the bundle only when the build succeeded;
3. runs `Contents/MacOS/<name>` with inherited standard streams;
4. on exit status 82 goes to step 2; on any other status stops with it. A build that fails prints Roc's errors and relaunches the last program that built.

`dev --bundle` takes the metadata flags `run` takes, which plain `dev` refuses (`cli/MacOS.roc:86`). It is refused off a Mac with the sentence `dev` has today.

## Modelling

Quint: none. The host's part is one exit status; nothing interleaves with it.

roc-star: `tests/star/tool/correctness.roc` gains a `Model` search over `Dev`'s loop, with events `Built`, `BuildFailed`, `Exited(82)` and `Exited(other)`. It holds that a failed build is never run, that the loop stops only on a status other than 82, and that a relaunch after a failed build runs the last program that built. The loop does constant work a step, so there is no performance suite.

## Tests

A host unit test covers the choice: Reload in a development bundle asks to end with status 82, and under `ROC_SPEC` it remounts in place. The loop is covered by the suite above and by `expect`s in `cli/Dev.roc`. The bundle's consumer test, on a Mac, runs `dev --bundle` on the scaffolded app far enough to check the bundle it wrote: the `Info.plist` with the development key, the icon, and one architecture. `cli/MacOS.roc` `expect`s cover the flag and the metadata flags beside it. Nothing in the gate presses Command-R in a running bundle, so the whole loop, with a storage value read after the relaunch, is a check by hand that `docs/contributing.adoc` lists.

## Documentation

- `docs/develop.adoc`, "Reload as you save" (how-to): a "Develop inside the bundle" part saying when to use it (the feature needs an `Info.plist` or a bundle identifier), what a reload keeps and loses in each mode, and that the two modes have separate storage because their `UserDefaults` domains differ. `docs/tool.adoc`, "Commands": the `dev` row.
- `docs/architecture.adoc`, "Boot and lifecycle": status 82.
- Release notes: "`macos.roc dev --bundle` runs the app from a development bundle, for features that need one."

## Examples

No app's code changes, and there is no fixture. The apps that carry bundle-only features are Stopwatch (`examples/stopwatch`: notifications and the status item), To-Do (`examples/todos`: its URL scheme) and Checksum (`examples/checksum`: document types and open requests). The how-to for each of those features in `docs/desktop.adoc` says to run the app with `dev --bundle`; a `README.md` gives only its run line.

## Open questions

- A development bundle opened from Finder quits on Command-R, since nothing is there to rebuild it. I'd accept that and title the item "Rebuild and Reload": the bundle is made by `dev --bundle` and meant to be run by it. The alternative is a variable the tool sets, which is one more switch.
- Whether `--bundle` should become the default once several features need a bundle. I'd keep the bare program as the default while in-place reload works only there, and revisit if Roc can hot reload a program at a path the tool chooses.
- Whether launching `Contents/MacOS/<name>` directly registers the bundle's URL schemes and document types with Launch Services, or whether the tool must start it with `open`. I have not tested it; the issue that delivers opened URLs settles it, and `open --stdout`/`--stderr` keep the streams if `open` is needed.

## References

- `roc-native-windows/docs/apps.adoc`, "Reload during development"
- `docs/apps.adoc` today, "Hot reloading"
- `docs/contributing.adoc:106-112` (the bare program and the bundle keep separate `UserDefaults` domains)
