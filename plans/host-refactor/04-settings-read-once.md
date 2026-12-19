---
title: Read the host's ROC_* variables once, into one Settings value
area: host-refactor
kind: refactor
size: M
depends_on: ["Move the host's Swift files into directories by concern"]
needs_roc_signals_release: no
touches: [host/core/Settings.swift (new), host/app/App.swift, host/app/Host.swift, host/app/Boot.swift, host/abi/Runtime.swift, host/window/Views.swift, host/window/Hover.swift, host/elements/Assets.swift, host/effects/Files.swift, host/workers/Workers.swift, host/drawing/, host/audio/AudioOutput.swift, host/audio/AVTiming.swift, host/driver/Spec.swift, host/driver/Bench.swift, docs/architecture.adoc, host/tests/SettingsTests.swift (new)]
---

A contributor adding a setting writes one field and one line of parsing, and a test can make a host with the settings it wants. Today the host's 16 `ROC_*` variables are read at 20 places in 14 files, in three ways. Most are `static let`s read at first use (`host/Workers.swift:832`, `839`, `863`; `host/Files.swift:209`). Four are file-level globals (`specText` and `driven`, `host/Spec.swift:9-10`; `countAllocations` and `poisonAllocations`, `host/Runtime.swift:50`, `54`). `Host.trace` builds the whole environment dictionary again on every turn (`host/Host.swift:449`, called from `host/Host.swift:223`). `ROC_TRACE`, `ROC_SPEC`, `ROC_ASSETS` and `ROC_SURFACE_RENDERER` are each read in two places.

## Host work

`Settings` is a struct of plain values with one initialiser that takes an environment dictionary, and one process-wide instance made first thing in `Main.main` (`host/App.swift:126`) from the real environment. Every read site takes its value from it. The variables and their meanings do not change, and neither does any failure sentence: a bad `ROC_SURFACE_RENDERER` (`host/SurfaceMetal.swift:45`) or `ROC_AUDIO_DEVICE` (`host/AudioOutput.swift:82`) is still fatal where it is used.

The second half is `driven`. Six shipping files ask it directly and five more ask `Host.scripted`, which is the same constant (`host/Hover.swift:41`). Each asks a different question, and `Settings` answers each by name so the code says what it depends on:

| Today | Site | Becomes |
|---|---|---|
| `driven ? frameRect : super…` | `host/App.swift:16` | `screen`: the real one, or a virtual one of a given size (`SpecScreen`, `host/Spec.swift:16-18`) |
| `driven { return SpecScreen.room }` | `host/Views.swift:862` | the same `screen` |
| `driven ? nil : UserDefaults.standard` | `host/Boot.swift:53` | `storage`: the user's defaults, a named suite, or memory |
| `!driven` before the alert | `host/Runtime.swift:119` | `alerts`: shown or not |
| `driven ? 2 : backingScaleFactor` | `host/Drawing.swift:479` | `scale`: the window's, or a fixed 2 |
| `driven` before the save panel | `host/Files.swift:380` | `saves`: a panel, a directory, or skipped |
| `!Host.scripted` | `host/Hover.swift:33`, `host/AVTiming.swift:77` | `pointer`: live or scripted |
| `Host.scripted` | `host/Drawing.swift:1204`, `host/SurfaceMetal.swift:48`, `642-643`, `host/SurfaceShaders.swift:467` | `frames`: display-paced or stepped, and the default renderer that follows |

A run with `ROC_SPEC` set gets the same answers it gets now. `SpecScreen.room`, which a `(screen-size W H)` step writes (`host/Drawing.swift:1414`), stays a mutable value owned by the driver; `Settings` only says a virtual screen is in use.

`roc_alloc` reads `countAllocations` and `poisonAllocations` on any thread, and on a worker's coroutine once instances run there. `Settings` is immutable after `main` makes it, so those reads stay plain loads and nothing about them depends on the thread.

`Settings` goes in `host/core/` and imports Foundation only. `TMPDIR` (`host/Workers.swift:276`) is the system's variable and is read as before.

## Modelling

Quint: no state machine. `Settings` is written once before the first turn and never changes.

roc-star: no Roc changes, so no suite. The tool's side of these variables (`cli/`) is untouched.

## Tests

No spec changes; every spec runs under the same settings as before. Once "Unit-test the Swift host in the check gate" lands, `host/tests/SettingsTests.swift` builds `Settings` from literal dictionaries: an empty one gives every default, `ROC_SPEC` alone gives the eight driven answers in the table, `ROC_STORAGE_SUITE` with `ROC_SPEC` gives the suite, and `ROC_WORKERS` is clamped to 1 through 64 as `host/Workers.swift:839` clamps it. This is the "environment readings passed in at construction" that issue asks for.

## Documentation

- `docs/architecture.adoc`, "Host structure" (explanation): rule 7 loses its mark, and "The directories" lists `Settings` under `host/core/`.
- `docs/contributing.adoc`, "Change the host" (how-to): one step, "add a setting": a field, a line of parsing and a case in `SettingsTests`.
- `docs/tool.adoc`, "Environment variables" (reference), is unchanged, because no variable changes.
- No line in the release notes.

## Examples

No home among the nine apps and no fixture: no app's code changes and every spec runs under the settings it had.

## Open questions

- Whether an unknown `ROC_*` variable should stop the app with one sentence. I recommend leaving it for a later issue: it changes behaviour, and the build script's `ROC_HOST_TOOLCHAIN` and any variable the compiler reads would have to be allowed by name.

## References

- "Make a Developer ID app ignore the ROC_ development variables" (security) adds its lock to this one reader, so it should land after this issue and drop its own `host/Environment.swift`.
- "Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE" (observatory) reads `ROC_HOST_OBSERVE` in `Main.main`; the variable's settings become fields here, and no second variable is read.
- `roc-native-windows/host/src/observe/config.rs`, one place that reads the observatory's settings.
- `docs/tool.adoc`, "Environment variables" (today `docs/apps.adoc:1042`): the 16 variables.
