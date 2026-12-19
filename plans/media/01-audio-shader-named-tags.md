---
title: Replace Bool and Some/None in Audio and Ui.Shader with named tags
area: media
kind: refactor
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Move about, gallery, player and visualizer to tests/apps as fixtures", Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/Audio.roc, platform/Ui.roc, host/Audio.swift, tests/star/audio/, tests/star/surface/, docs/ui.adoc, docs/architecture-media.adoc, docs/specs.adoc, tests/apps/audio, tests/apps/surface, examples/starter, cli/Bundle.roc]
---

`Audio` and `Ui.Shader` each have a few types the Roc style guide rules out, and the audio and shader issues that follow all add to these types. Fixing them first means each later change is written once. This issue also settles the shape of `Audio` that the engine upgrade left open: it stays one session. Today `Audio.Command` has `Bypass(Bool)` (`platform/Audio.roc:76`), `Audio.Eq` has `bypass : Bool` (`platform/Audio.roc:106`), `Audio.events` takes `{}` to mean "no input" (`platform/Audio.roc:155`), and `Ui.Shader` spells its stages `[None, Some(Str)]` and its params as a list of tuples (`platform/Ui.roc:928`).

## Proposed API

```roc
## platform/Audio.roc
Processing : [Equalized, Bypassed]

Command : [
	...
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

`ShaderParam` has the same field names as Windows' `Ui.ShaderParameter` (`platform/Ui.roc:2457` there), with a scene `Number` as its value so a native source can still drive it. `ShaderProps` is a props record with defaults, so a later field, such as textures, breaks no caller. `Audio.status` and `Audio.analysis` keep their `{ every_ms }` records, which are real input. `PortError` is roc-signals' `Port.Error` (`platform/Audio.roc:142-143`), which leaves with the ports; `WatchError` names the one way a subscription to a service the platform owns can fail.

`Audio` stays one session. "Take roc-signals engine 0.10.0 and own the platform's services" moves its four operations from ports to service requests and leaves open whether it should take Windows' shape, where `Audio.open` answers a `Track` handle and every call names a track (`platform/Audio.roc:17-34` there). It shouldn't. A Windows track is a decoder and a voice of its own, and an app may hold 16. Here the session is one graph, and the EQ, the measuring tap, the `audio.*` sources a surface reads without a turn of the engine, and the timeline that keeps pictures in step with sound all hang off it (`docs/architecture.adoc`, "Audio"). A handle would promise several of those where the host has one. The two things Windows apps use extra tracks for get their own issues: "Play short sounds over the playback session" and "Stream PCM samples from a worker job to the audio output". The `track` in a status or an event stays the number the app gave `Load`.

## Host work

After the engine upgrade a command and a status cross as bytes that `platform/Audio.roc` writes and reads and the host handles with its `Reader`. `Processing` is one byte in each, in the place of today's `Bool` (the `"Bypass"` command at `host/Audio.swift:160`, and `"bypass"` in the status at `:709`). A byte that names no tag stays a fatal error, as an unknown command is now (`host/Audio.swift:174`). A seventeenth subscription of one kind is answered `TooManyWatches` in a final frame.

The shader attributes on the wire don't change. `shader-warp`, `shader-composite` and `shader-params` are text that `platform/Ui.roc` writes from the new types (`platform/Ui.roc:1373-1392`), so `host/SurfaceShaders.swift` is untouched.

Nothing runs on a new thread and no catalog entry changes.

## Modelling

*Quint.* This issue adds no state machine. It renames values on the wire, and the playback session's transitions stay as they are; "Let an app list the audio outputs and choose one" adds the session's model.

*roc-star.* It adds the first suites for the two modules it touches, over the staged platform.

- `tests/star/audio/correctness.roc`: every `Command` encodes to bytes the suite's own reader decodes to the same command; a `Status` the suite writes as the host would decodes to the same record, for either `Processing`; any bytes decode as a status, an event or a snapshot, or are refused, and never crash.
- `tests/star/audio/perf.roc`: decoding an analysis frame of 64 to 4,096 bins, and encoding a list of 16 to 1,024 commands, each with `max_growth: Linear`.
- `tests/star/surface/correctness.roc`: for any `ShaderProps`, the params text has one line a param, in order, with each name intact; `NoStage` writes no attribute and `Stage(source)` writes the source unchanged.
- `tests/star/surface/perf.roc`: the scene text of 64 to 4,096 marks with `max_growth: Linear`, so a surface with many marks never costs more than its size.

## Tests

The module's `expect`s pin the encoding of a command and a status (today's pin the JSON, `platform/Audio.roc:197` and `:214`), so they change with it. The `eq.scm` spec of the audio fixture, `tests/apps/audio`, covers the bypass through `(expect-eq :bypass …)`, which becomes `:processing bypassed`, and the `shader-*-metal.scm` specs of the surface fixture, `tests/apps/surface`, cover the shader types end to end. No step is new and nothing new is simulated.

## Documentation

- `docs/ui.adoc`, "Shaders" (reference): `Stage`, `ShaderParam` and `ShaderProps` in place of the tuple and `Some`/`None`. "Audio" (reference): `Process(Processing)`, `Eq.processing` and `events(())`.
- `docs/architecture-media.adoc`, "Audio" (explanation): the command and status bytes, the limit of 16 subscriptions a kind, and a paragraph on why the session has no track handles.
- `docs/specs.adoc`, "Drawing surfaces and audio" (reference): `expect-eq`'s `:processing`.
- Release notes: "`Audio.Bypass(Bool)` is now `Process([Equalized, Bypassed])`, `Eq.bypass` is `Eq.processing`, and a shader's stages and params are `Stage` and `{ name, value }` records."

## Examples

Music (`examples/starter`) is the home, and it gains no screen. Its `Media.roc`, `Visual.roc`, `Panels.roc`, `Editor.roc` and `Store.roc` use the old spellings, so they change in the same commit, and `cli/Bundle.roc` is regenerated with `blueprint run check -- tool --update`. The fixtures `tests/apps/audio` and `tests/apps/surface` change with them.

What a reader learns from the changed code: a choice with a fixed set of answers is a tag that says what it does. `Process(Bypassed)` reads at the place it is written, where `Bypass(Bool.true)` sent the reader to the module to find out which way round it was. The comment on Music's EQ switch says so in one line.

## Open questions

`Ui.hover`'s `on_hover : HandlerOf(ctx, Bool)` (`platform/Ui.roc:796`) has the same problem. I'd leave it to whoever owns the controls vocabulary, so one issue renames every control's Bool together.

## References

- Windows precedent: `platform/Ui.roc` (`ShaderParameter`), `platform/Audio.roc` (`set_mute : Track, [Muted, Unmuted]`) in roc-native-windows.
- The Roc style guide: "A closed set is a tag union", "No optionals", "Records over tuples", "A function that needs no input takes zero arguments".
