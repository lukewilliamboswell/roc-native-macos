---
title: Read the host's ROC_* variables once, into one Settings value
area: host-refactor
kind: refactor
size: M
depends_on: ["Move the host's Swift files into directories by concern"]
needs_roc_signals_release: no
touches: [host/core/Settings.swift (new), host/app/Main.swift, host/app/App.swift, host/app/Host.swift, host/app/Boot.swift, host/abi/Runtime.swift, host/window/Views.swift, host/window/Hover.swift, host/elements/Assets.swift, host/effects/Files.swift, host/workers/Workers.swift, host/drawing/Drawing.swift, host/drawing/SurfaceMetal.swift, host/drawing/SurfaceShaders.swift, host/audio/AudioOutput.swift, host/audio/AVTiming.swift, host/driver/Spec.swift, host/driver/Bench.swift, docs/architecture.adoc, docs/extending.adoc, host/tests/SettingsTests.swift (new)]
---

A contributor adding a setting writes one field and one line of parsing, and a test can make a host with the settings it wants. Today the host's 16 `ROC_*` variables are read at 20 places in 14 files, in three ways. Most are `static let`s read at first use (`host/workers/Workers.swift:832`, `839`, `863`; `host/effects/Files.swift:209`). Four are file-level globals (`specText` and `driven`, `host/driver/Spec.swift:9-10`; `countAllocations` and `poisonAllocations`, `host/abi/Runtime.swift:50`, `54`). `Host.trace` builds the whole environment dictionary again on every turn (`host/app/Host.swift:449`, called from `host/app/Host.swift:223`). `ROC_TRACE`, `ROC_SPEC`, `ROC_ASSETS` and `ROC_SURFACE_RENDERER` are each read in two places.

## Host work

`Settings` is a `Sendable`, immutable struct in `host/core/` (importing Foundation only) with one initialiser `init(environment: [String: String])` and one process-wide instance `Settings.current` created once at the start of `Main.main` (`host/app/Main.swift`, split from `host/App.swift:126` in milestone 1) from `ProcessInfo.processInfo.environment`. Every read site reads from `Settings.current` (or an injected `Settings` in unit tests), and no other file calls `getenv` (except `TMPDIR` in `host/workers/Workers.swift:276`, which is a system variable) or reads `ProcessInfo.processInfo.environment`.

### Fields and boundary rules

`Settings` captures all 16 `ROC_*` variables and their exact parsing/fallback rules:

- `specText: String?` (`ROC_SPEC`): `nil` when unset; raw string when set (including `""`, which `SpecSteps` rejects).
- `trace: Bool` (`ROC_TRACE != nil`).
- `bench: Bool` (`ROC_BENCH != nil`).
- `poisonAllocations: Bool` (`ROC_POISON != nil`).
- `countAllocations: Bool` (`ROC_SPEC != nil`).
- `assetsDir: String?` (`ROC_ASSETS`; non-empty overrides search path).
- `appearance: Appearance` (`ROC_APPEARANCE`: `"dark"` -> `.dark`, `"light"` -> `.light`, anything else -> `.system`).
- `storageSuite: String?` (`ROC_STORAGE_SUITE`).
- `saveDir: String?` (`ROC_SAVE_DIR`).
- `maxFileBytes: UInt64` (`ROC_MAX_FILE_BYTES`, parsed as `UInt64`, defaulting to `256 << 20` when unset or non-numeric; `0` is preserved as `0`).
- `maxOutputBytes: UInt64` (`ROC_MAX_OUTPUT_BYTES`, parsed as `UInt64`, defaulting to `256 << 20` when unset or non-numeric; `0` is preserved as `0`).
- `workers: Int` (`ROC_WORKERS`, parsed as `Int`; when `>= 1`, clamped to `min(given, 64)`; when unset, non-numeric, or `< 1`, defaults to `max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 1))`).
- `surfaceRenderer: String?` (`ROC_SURFACE_RENDERER`), `surfaceTiming: Bool` (`ROC_SURFACE_TIMING == "1"`), `surfaceShots: String?` (`ROC_SURFACE_SHOTS`), `avTiming: Bool` (`ROC_AV_TIMING == "1"`), `audioDevice: String?` (`ROC_AUDIO_DEVICE`).

A bad `ROC_SURFACE_RENDERER` (`host/drawing/SurfaceMetal.swift:45`) or `ROC_AUDIO_DEVICE` (`host/audio/AudioOutput.swift:82`) stays fatal where that subsystem starts up, so apps without surfaces or audio devices do not fail on unused settings and `Settings` keeps no Metal or CoreAudio dependency. Unknown `ROC_*` variables (such as `ROC_HOST_TOOLCHAIN` or compiler variables) are ignored rather than fatal.

The second half is `driven`. Six shipping files ask it directly and five more ask `Host.scripted`, which is the same constant (`host/window/Hover.swift:41`). `Host.scripted` is removed and `Settings` answers each question by name so callers never inspect `specText != nil` directly:

| Today | Site | Becomes |
|---|---|---|
| `driven ? frameRect : super…` | `host/app/App.swift:16` | `screen`: `.live` or `.virtual` (`SpecScreen.room`, `host/driver/Spec.swift:16-18`) |
| `driven { return SpecScreen.room }` | `host/window/Views.swift:862` | the same `screen` |
| `driven ? nil : UserDefaults.standard` | `host/app/Boot.swift:53` | `storage`: `.standard`, `.suite(String)`, or `.ephemeral` |
| `!driven` before the alert | `host/abi/Runtime.swift:119` | `alerts`: `true` (shown) or `false` (suppressed) |
| `driven ? 2 : backingScaleFactor` | `host/drawing/Drawing.swift:479` | `scale`: `.window` or `.fixed(2)` |
| `driven` before the save panel | `host/effects/Files.swift:380` | `saves`: `.panel`, `.directory(String)`, or `.skipped` |
| `!Host.scripted` | `host/window/Hover.swift:33`, `host/audio/AVTiming.swift:77` | `pointer`: `.live` or `.scripted` |
| `Host.scripted` | `host/drawing/Drawing.swift:1204`, `host/drawing/SurfaceMetal.swift:48`, `642-643`, `host/drawing/SurfaceShaders.swift:467` | `frames`: `.display` or `.manual`, and the default renderer that follows |

A run with `ROC_SPEC` set gets the same answers it gets now. `SpecScreen.room`, which a `(screen-size W H)` step writes (`host/drawing/Drawing.swift:1414`), stays a mutable value owned by the driver; `Settings` only says a virtual screen is in use.

`roc_alloc` reads `countAllocations` and `poisonAllocations` on any thread, and on a worker's coroutine once instances run there. `Settings` is immutable after `main` creates it, so those reads stay plain loads with no lock and no thread dependence.

## Modelling

Quint: no state machine. `Settings` is written once before the first turn and never changes.

roc-star: no Roc changes, so no suite. The tool's side of these variables (`cli/`) is untouched.

## Tests

No spec changes; every spec runs under the same settings as before. Once "Unit-test the Swift host in the check gate" lands, `host/tests/SettingsTests.swift` builds `Settings` from literal dictionaries: an empty one gives every default, `ROC_SPEC` alone gives the eight driven answers in the table, `ROC_STORAGE_SUITE` with `ROC_SPEC` gives the suite, and `ROC_WORKERS` is clamped to 1 through 64 as `host/workers/Workers.swift:839` clamps it. This is the "environment readings passed in at construction" that issue asks for.

## Documentation

- `docs/architecture.adoc`, "Host structure" (explanation): rule 7 loses its mark, and "The directories" lists `Settings` under `host/core/`.
- `docs/extending.adoc`, "Change the host" (how-to): one step, "add a setting": a field, a line of parsing and a case in `SettingsTests`.
- `docs/tool.adoc`, "Environment variables" (reference), is unchanged, because no variable changes.
- No line in the release notes.

## Examples

No home among the nine apps and no fixture: no app's code changes and every spec runs under the settings it had.

## Acceptance Criteria

- [ ] `host/core/Settings.swift` imports Foundation only, defines `Settings`, and reads all 16 `ROC_*` variables once at startup in `Main.main`; no other host file calls `getenv` (except `TMPDIR`) or reads `ProcessInfo.processInfo.environment`.
- [ ] `Host.scripted` and global `driven` checks are replaced by named `Settings` properties (`screen`, `storage`, `alerts`, `scale`, `saves`, `pointer`, `frames`), with `SpecScreen.room` remaining mutable in `host/driver/Spec.swift`.
- [ ] `host/tests/SettingsTests.swift` verifies empty-env defaults, `ROC_SPEC` virtual settings, `ROC_STORAGE_SUITE`, `ROC_WORKERS` clamping (`1...64`, invalid/zero fallback), `ROC_MAX_FILE_BYTES`/`ROC_MAX_OUTPUT_BYTES` parsing, `ROC_APPEARANCE`, and invalid-value handling.
- [ ] Every existing spec, `bench/rows` and `bench/grid` smoke check, and `blueprint run check` pass without dump changes.
- [ ] `docs/architecture.adoc` and `docs/extending.adoc` are updated and `blueprint run docs` builds cleanly.

## References

- "Make a Developer ID app ignore the ROC_ development variables" (security) adds its lock to this one reader, so it lands after this issue and needs no separate `Environment.swift`.
- "Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE" (observatory) reads `ROC_HOST_OBSERVE` in `Main.main`; the variable's settings become fields here, and no second variable is read.
- `roc-native-windows/host/src/observe/config.rs`, one place that reads the observatory's settings.
- `docs/tool.adoc`, "Environment variables" (previously `docs/apps.adoc:1042`): the 16 variables.
