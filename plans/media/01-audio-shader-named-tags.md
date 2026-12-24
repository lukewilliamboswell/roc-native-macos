---
title: Replace Bool and Some/None in Audio and Ui.Shader with named tags
area: media
kind: refactor
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Add Grants and refuse services an app did not declare", "Move about, gallery, player and visualizer to tests/apps as fixtures", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Audio.roc, platform/Ui.roc, host/audio/Audio.swift, host/drawing/SurfaceShaders.swift, tests/star/audio/, tests/star/surface/, docs/services.adoc, docs/ui.adoc, docs/architecture-media.adoc, docs/specs.adoc, docs/search-config.tsv, docs/releases/, tests/apps/audio, tests/apps/surface, examples/starter, cli/Bundle.roc]
---

`Audio` and `Ui.Shader` each have a few types the Roc style guide rules out, and the audio and shader issues that follow all add to these types. Fixing them first means each later change is written once. This issue also settles the shape of `Audio` that the engine upgrade left open: it stays one session. Today `Audio.Command` has `Bypass(Bool)` (`platform/Audio.roc:76`), `Audio.Eq` has `bypass : Bool` (`platform/Audio.roc:106`), `Audio.events` takes `{}` to mean "no input" (`platform/Audio.roc:155`), and `Ui.Shader` spells its stages `[None, Some(Str)]` and its params as a list of tuples (`platform/Ui.roc:928`).

## Proposed API

```roc
## platform/Audio.roc
Processing : [Equalized, Bypassed]

Command : [
	...
	## Switch EQ processing on or off while keeping band gains and preamp.
	Process(Processing),   # was Bypass(Bool)
	...
]

Eq : { processing : Processing, preamp_db : F32, gains_db : List(F32) }   # was bypass : Bool

## Why a subscription delivers nothing: the app already holds 16 of
## that kind.
WatchError : [TooManyWatches]   # was PortError

events : () -> Engine.Ask(Event, WatchError)   # was {} -> ...
status : { every_ms : U32 } -> Engine.Ask(Status, WatchError)
analysis : { every_ms : U32 } -> Engine.Ask(Snapshot, WatchError)

## platform/Ui.roc
Stage : [NoStage, Stage(Str)]
ShaderParam : { name : Str, value : Number }

ShaderProps := {
	warp : Stage ?? NoStage,
	composite : Stage ?? NoStage,
	params : List(ShaderParam) ?? [],
}

Shader : [NoShader, Shaders(ShaderProps)]
```

```roc
shader: Engine.const(Shaders({
	warp: Stage(zoom),
	params: [{ name: "push", value: Value(0.04) }, { name: "half_life", value: Value(0.4) }],
}))
```

`ShaderParam` has the same field names as Windows' `Ui.ShaderParameter` (`platform/Ui.roc:2457` in `roc-native-windows`), with a scene `Number` as its value so a native source can still drive it. `ShaderProps` is a props record with defaults, so a later field, such as textures, breaks no caller. `Audio.status` and `Audio.analysis` keep their `{ every_ms }` records, which are real input. `PortError` was roc-signals' `Port.Error` (`platform/Audio.roc:142-143` pre-upgrade); `WatchError` names the one way a subscription to a service the platform owns can fail, while missing `Grants.audio` stops at the host service dispatch table with a clear message (`.grant(.audio, denied: .stop)`).

`Audio` stays one session. "Take roc-signals engine 0.10.0 and own the platform's services" moves its four operations from ports to service requests and leaves open whether it should take Windows' shape, where `Audio.open` answers a `Track` handle and every call names a track (`platform/Audio.roc:17-34` in `roc-native-windows`). It shouldn't. A Windows track is a decoder and a voice of its own, and an app may hold 16. Here the session is one graph, and the EQ, the measuring tap, the `audio.*` sources a surface reads without a turn of the engine, and the timeline that keeps pictures in step with sound all hang off it (`docs/architecture-media.adoc`, "Audio"). A handle would promise several of those where the host has one. Windows apps use extra tracks for two things. Samples of the app's own get their own issue: "Stream PCM samples from a worker job to the audio output". A short sound says that something happened, and a notification does that with the sound of macOS. The `track` in a status or an event stays the number the app gave `Load`.

## Host work

After the engine upgrade, `Audio` commands (`SERVICE_CMD` 340) and status/event/analysis answers (`SERVICE_FX` 341..343) cross as binary `ServiceWire` bytes that `platform/Audio.roc` writes and reads and `host/audio/Audio.swift` handles through `Reader`. `Processing` crosses as one `U8` byte (`0` = `Equalized`, `1` = `Bypassed`) in both the `Process` command and the `Status` payload. A tag byte outside `0..1` calls `fatal` on the host (matching unknown commands in `host/audio/Audio.swift`) and yields a decode error in Roc's pure reader (never crashing). A 17th subscription of one kind (`events`, `status`, or `analysis`) answers `TooManyWatches` in a terminal frame; cancelling a subscription frees its slot immediately so a later subscription succeeds.

`Gain`, `Preamp`, `Volume`, and `VisualOffset` retain their existing validation: out-of-range values clamp (`-12..12` dB, `-24..12` dB, `0..1`, `-500..500` ms), `NaN`/non-finite floats leave the prior value unchanged, and an EQ band index outside `0..9` calls `fatal` at the host seam.

The shader attributes on the wire do not change. `shader-warp`, `shader-composite` and `shader-params` stay text written by `platform/Ui.roc` (`shader_source` and `shader_params_text`) from the new types (`NoStage` writes an empty attribute; `Stage("")` writes empty source which fails shader compilation at line 0), so `host/drawing/SurfaceShaders.swift` is untouched.

Nothing runs on a new thread and no symbol joins `host/interfaces.json`.

A file that was edited or deleted after the user chose it fails to load as `Corrupt` today, which tells the listener that the file is damaged. `Audio.Error` gains `Unreadable(Str)` for it, the word that `Files` uses, and Music says to choose the file again.

## Modelling

*Quint.* This issue adds no state machine. It renames types and wire bytes on the main thread, and the playback session's transitions stay as they are; "Let an app list the audio outputs and choose one" adds the session's model.

*roc-star.* It adds the first suites for the two modules it touches, over the staged platform (`tests/star/host/` stubs if needed):

- `tests/star/audio/correctness.roc`: every `Command` encodes to bytes the suite's own reader decodes to the same command; a `Status` the suite writes as the host would decodes to the same record for both `Equalized` and `Bypassed`; arbitrary/truncated bytes or invalid `Processing` tag bytes (`> 1`) decode cleanly to `Err` without crashing.
- `tests/star/audio/perf.roc`: decoding an analysis frame of 64 to 4,096 bins, and encoding a list of 16 to 1,024 commands, each with `max_growth: Linear`.
- `tests/star/surface/correctness.roc`: for any `ShaderProps`, `shader-params` has one line per param in order with each name intact; `NoStage` writes empty text and `Stage(source)` writes `source` unchanged.
- `tests/star/surface/perf.roc`: scene text of 64 to 4,096 marks with `max_growth: Linear`, so a surface with many marks never costs more than its size.

## Tests

The `expect`s in `platform/Audio.roc` (with `##` doc comments) pin the binary encoding of commands (including `Process(Bypassed)` and `Process(Equalized)`) and `Status` decoding, plus negative cases for malformed tag bytes and truncated payloads. The `eq.scm` spec of `tests/apps/audio` updates `:bypass` to `:processing bypassed` / `:processing equalized`, and the `shader-*-metal.scm` specs of `tests/apps/surface` cover the shader types end to end. No spec step is new and nothing new is simulated.

## Documentation

- `docs/ui.adoc`, "Shaders" (reference): `Stage`, `ShaderParam` and `ShaderProps` in place of the tuple and `[None, Some(Str)]`.
- `docs/services.adoc`, "Audio" (reference): `Process(Processing)`, `Eq.processing`, `events(())`, and `WatchError` (`TooManyWatches`).
- `docs/architecture-media.adoc`, "Audio" (explanation): the binary command and status layout, the 16-subscription cap per kind, and why the playback session has no track handles.
- `docs/specs.adoc`, "Drawing surfaces and audio" (reference): `expect-eq`'s `:processing`.
- `docs/search-config.tsv`: update `Audio` / `Shader` term entries if renamed.
- Release notes: "`Audio.Bypass(Bool)` is now `Process([Equalized, Bypassed])`, `Eq.bypass` is `Eq.processing`, `Audio.events` takes `()`, and a shader's stages and params are `Stage` and `{ name, value }` records."

## Examples

Music (`examples/starter`) is the home, and it gains no screen. Its `Media.roc`, `Visual.roc`, `Panels.roc`, `Editor.roc` and `Store.roc` use the old spellings, so they change in the same commit, and `cli/Bundle.roc` is regenerated with `blueprint run check -- tool --update`. The fixtures `tests/apps/audio` and `tests/apps/surface` change with them.

What a reader learns from the changed code: a choice with a fixed set of answers is a tag that says what it does. `Process(Bypassed)` reads at the place it is written, where `Bypass(Bool.True)` sent the reader to the module to find out which way round it was. The comment on Music's EQ switch says so in one line.

## Decisions

- **Keep `Ui.hover`'s `Bool` out of scope**: `Ui.hover`'s `on_hover : HandlerOf(ctx, Bool)` (`platform/Ui.roc`) is left to the controls vocabulary refactor so all UI control `Bool`s are renamed together.
- **Keep `Audio` as one playback session**: Retain the single-session model rather than introducing Windows-style `Track` handles, leaving worker PCM streaming to its own plan.

## Performance

- **What can grow:** Commands in an outbox, analysis bins, shader params and marks. A rename must not add work to any of them.
- **Record:** Music's specs and the `eq` and `shader-*-metal` specs, recorded before and after, and the roc-star suites `tests/star/audio/perf.roc` and `tests/star/surface/perf.roc` (linear). No new stress scenario, because no new part can grow.
- **Expected cost:** The same turns, commands, views and sizes asked as before. Command bytes and allocations stay equal or fall. A 17th subscription is refused at no cost to the others.
- **Look for:** Shader source or params sent again when unchanged, because the new records are rebuilt on each update. An extra list made to turn params into text.
- **Queries:** `compare`, `turns`, `syncs` and `allocations`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Audio.roc` uses `Processing : [Equalized, Bypassed]`, `Command.Process(Processing)`, `Eq.processing`, `WatchError : [TooManyWatches]`, and `events : () -> Engine.Ask(Event, WatchError)` with zero `Bool` flags, `[Some, None]` tags, or `{} ->` signatures.
- [ ] `platform/Ui.roc` uses `Stage : [NoStage, Stage(Str)]`, `ShaderParam : { name : Str, value : Number }`, `ShaderProps := { ... }`, and `Shader : [NoShader, Shaders(ShaderProps)]`.
- [ ] `host/audio/Audio.swift` enforces `Processing` tag bytes (`0`/`1`, `fatal` on invalid byte) and the 16-subscription limit per audio kind (`TooManyWatches` terminal frame, freed on cancel).
- [ ] `tests/star/audio/{correctness,perf}.roc` and `tests/star/surface/{correctness,perf}.roc` pass all round-trip, malformed-input, and `max_growth: Linear` checks.
- [ ] A file that was edited or deleted before `Load` answers `Failed(Unreadable(…))` and not `Corrupt`, in a host test and in Music's message.
- [ ] `examples/starter` (with regenerated `cli/Bundle.roc`), `tests/apps/audio`, `tests/apps/surface`, `docs/services.adoc`, `docs/ui.adoc`, `docs/architecture-media.adoc`, and `docs/specs.adoc` are updated and pass `blueprint run check` and `blueprint run docs`.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `platform/Ui.roc` (`ShaderParameter`), `platform/Audio.roc:17-34` (`Track`, `set_mute : Track, [Muted, Unmuted]`) in `roc-native-windows`.
- The Roc style guide: "A closed set is a tag union", "No optionals", "Records over tuples", "A function that needs no input takes zero arguments".
