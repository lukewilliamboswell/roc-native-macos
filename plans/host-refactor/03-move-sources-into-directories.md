---
title: Move the host's Swift files into directories by concern
area: host-refactor
kind: refactor
size: S
depends_on: ["Compile host sources from subdirectories of host/", "Write the host's standing rules and layout into the architecture chapter"]
needs_roc_signals_release: no
touches: [host/, docs/architecture.adoc, docs/contributing.adoc, docs/conventions.adoc, AGENTS.md, scripts/src/Build.roc, scripts/audio_fixtures.roc, bench/grid/README.adoc]
---

A contributor opening `host/` sees which files belong to the window, the effects, the workers and the spec driver, and a new feature has a directory to land in. Today the 34 Swift files sit side by side with the generated glue and the catalog, and the roadmap adds a file or more for each of about twenty controls, several windows, a menu bar, an observatory and four worker effect families. This issue moves files and changes nothing in them.

## Host work

Every file keeps its name. `git mv` only:

| Directory | Files |
|---|---|
| `host/` | `RocGlue.swift`, `roc_swift_abi.h`, `interfaces.json`, `PROVENANCE.md` (unmoved) |
| `host/abi/` | `Runtime.swift`, `Engine.swift` |
| `host/app/` | `App.swift`, `Host.swift`, `Boot.swift`, `Model.swift`, `Templates.swift` |
| `host/window/` | `Views.swift`, `Frames.swift`, `Hover.swift`, `Keys.swift` |
| `host/elements/` | `Lists.swift`, `Assets.swift` |
| `host/effects/` | `Effects.swift`, `Http.swift`, `Files.swift`, `Ports.swift` |
| `host/workers/` | `Workers.swift` |
| `host/drawing/` | `Drawing.swift`, `SurfaceMetal.swift`, `SurfaceShaders.swift`, `SurfaceSource.swift` |
| `host/audio/` | `Audio.swift`, `AudioAnalysis.swift`, `AudioOutput.swift`, `AudioSurfaceSources.swift`, `AVTiming.swift` |
| `host/driver/` | `Spec.swift`, `Simulated.swift`, `Script.swift`, `Dump.swift`, `AudioScript.swift`, `Bench.swift` |

`host/core/` is not made here, and neither is `host/zig/`, which "Build the Zig worker runtime on zio into libhost.a" adds for the worker runtime's Zig source. "Read the host's ROC_* variables once, into one Settings value" gives it its first file and "Collect the AppKit-free logic in host/core and compile it alone" the rest, because filling it means splitting files. Files that mix concerns today (`Views.swift` holds view classes, the attribute switch, the look grammar, layout and the control actions in 1,106 lines) go where most of their lines belong and are split by the issues that follow.

What the move does to the build, measured on a copy of the host at commit `02ce4f9` with the pinned Xcode 26.3:

- 33 of the 34 objects are byte for byte the same.
- `Drawing.o` differs in 19 bytes: three `mov w2, #0x18` become `#0x20` (the length of `../../host/Drawing.swift` against `../../host/drawing/Drawing.swift`, passed to `swift_isEscapingClosureAtFileLocation`), and the 16 bytes of `__swift_modhash` follow from that. No path text is in any object.
- The set of undefined symbols is the same, so the audit is unaffected.
- The host fingerprint changes, since it hashes each source under its path, and CI's `libhost` cache misses once.

The generated glue names three host files in comments (`glue/SwiftGlue.roc`), by file name only, so the committed glue does not change.

## Modelling

Quint: a pure move changes no state machine.

roc-star: no Roc logic changes; the `expect` in `scripts/src/Build.roc:304` that spells two source paths is updated to the new ones.

## Tests

No spec, dump or fixture changes. The reviewer's check, which the pull request states with its output: run `blueprint run build -- host --reproduce` on the parent commit and on this one, and compare `shasum -a 256 build/host-arm64mac/*.o build/host-x64mac/*.o`. Every line but `Drawing.o`'s matches for each target. `blueprint run check` passes with the specs untouched.

## Documentation

- Every chapter that names a host file gets the new path: today `docs/architecture.adoc` does in 18 places and `docs/contributing.adoc` in 2, and after "Organise the manual into one chapter per purpose and check it in the gate" those lines are spread over the architecture chapters.
- `docs/architecture.adoc`, "Host structure", "The directories" (explanation) becomes true as written, and `docs/conventions.adoc`, "Where things go" (reference) lists the directories.
- `AGENTS.md`'s list of generated files is already right, since the glue does not move.
- No line in the release notes.

## Examples

No home among the nine apps and no fixture: files move and no app's code changes.

## Open questions

- Whether `Drawing.swift` should stay at `host/` so that all 34 objects are identical. I recommend moving it: the difference is three immediates the runtime only prints in a diagnostic, and a file left behind for the sake of this one comparison would stay misplaced for good.

## References

- `roc-native-windows/host/src/`: `window/`, `effects/`, `spec/`, `observe/`, `controls/`, the directories this layout follows where the two hosts have the same concern.
- `roc-native-windows/docs/architecture.adoc`, "Standing rules": "Moving code into a crate is a commit of its own with no change in behaviour and the existing tests unaltered."
