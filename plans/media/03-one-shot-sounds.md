---
title: Play short sounds over the playback session
area: media
kind: feature
size: S
depends_on: [Let an app list the audio outputs and choose one, Polish stopwatch into a stopwatch and a timer, Check host state machines with Quint models in the gate, Validate logs of real host runs against the Quint models, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/Audio.roc, host/audio/Audio.swift, host/driver/AudioScript.swift, host/elements/Assets.swift, host/interfaces.json, host/tests/AudioSessionModelTests.swift, models/audio_session.qnt, tests/star/audio/, cli/Spec.roc, scripts/src/Spec.roc, host/observe/, observatory/queries/resources.sql, docs/captures.adoc, docs/services.adoc, docs/media.adoc, docs/architecture-media.adoc, docs/architecture-build.adoc, docs/specs.adoc, docs/search-config.tsv, docs/releases/, tests/apps/audio, examples/stopwatch]
---

An app can play a click, a chime or the system alert sound without disturbing the music. Today `Audio` is one session playing one file (`platform/Audio.roc`, `host/audio/Audio.swift`): a `Load` replaces the source, so a sound effect would stop whatever was playing. Windows gives an app up to 32 independent tracks; this issue covers the case that needs them most often, a short sound over the top, leaving a second full transport out.

## Proposed API

```roc
## A short sound: a file in the app's `assets/`, or the alert sound the
## user chose in Sound settings.
Sound : [Asset(Str), SystemAlert]

Command : [
	...
	## Play `sound` once, now, over whatever else is playing. `volume` is
	## clamped to 0..1 (non-finite floats clamp to 0) and is the sound's
	## own: the session's `Volume`, EQ and measurements don't apply to it.
	## At most 16 asset sounds play at once; a 17th stops the oldest.
	PlaySound({ sound : Sound, volume : F32 }),
	## Stop every asset sound still playing.
	StopSounds,
]
```

```roc
saved = Engine.handle(|_| [cells.outbox.update(|box| box.post([PlaySound({ sound: Asset("saved.aiff"), volume: 0.6 })]))])
```

A sound has no handle, no position and no events. It plays to the session's route (`PlayTo`), or the system default when nothing set one. Both `PlaySound` and `StopSounds` are `Audio.Command`s (`SERVICE_CMD` `340`), so they require `Grants.audio` (`.grant(.audio, denied: .stop)`). An asset resolves through `Assets.lookup` (`host/elements/Assets.swift`); a name missing from `assets/` or unreadable by `NSSound` stops the app with `fatal`, matching `Ui.asset_image`.

## Host work

The first `PlaySound` of an asset looks its name up at once and asks `Files.queue` for its bytes. The main thread doesn't wait. When they arrive it makes the `NSSound(data:)`, keeps it by name for the process's life, and plays each `PlaySound` that waited for it. A play waits only while its file is read the first time. One that waits takes one of the 16 places, so `StopSounds` and eviction drop it like any other. Each playback calls `copy()` so overlapping plays are independent `NSSound` instances. `volume` is clamped to `0.0...1.0` (`!v.isFinite -> 0.0`) on both the Roc encoder and the host, and `playbackDeviceIdentifier` is set to `uid` when `route` is `Device({ uid })` (or `nil` for `SystemDefault`). `SystemAlert` calls `NSSound.beep()`, honouring the user's alert sound and alert volume without consuming one of the 16 asset-sound slots.

On `@MainActor`:
- `activeSounds` holds at most `16` playing `NSSound` copies. On a 17th `PlaySound`, the oldest entry is removed from `activeSounds` *first*, its delegate cleared (`delegate = nil`), and `stop()` called so `sound(_:didFinishPlaying:)` never double-removes a later sound.
- Each playing copy sets a delegate removing it from `activeSounds` on `sound(_:didFinishPlaying:)`.
- `StopSounds`, `Close`, `Host.teardown`, and `deviceRemoved` (for active copies whose `playbackDeviceIdentifier` matches the unplugged UID) remove affected copies, clear `delegate = nil`, and call `stop()`.
- Sounds bypass `AVAudioEngine`, so EQ, analysis taps, and `audio.*` surface sources remain untouched and never interfere with the Core Audio render thread.
- `NSSound` (`_OBJC_CLASS_$_NSSound`) joins `AppKit` in `host/interfaces.json` with developer.apple.com documentation as evidence.

Under a spec (`manual` clock), no `NSSound` plays to hardware; `AudioService` records each `PlaySound` request instead.

## Modelling

*Quint.* `models/audio_session.qnt` (`module audio_session_rules`) adds active one-shot sounds beside the session: active pool (`<= 16` slots), each sound's route, and pending AppKit finish callbacks. New actions: `playSound`, `soundLoaded`, `soundFinished`, `stopSounds`; `playTo` and `deviceRemoved` also interact with active sounds. Invariants:

- at most `MAX_SOUNDS = 16` sounds play, and a 17th stops only the oldest;
- each sound is stopped/released once (by `soundFinished`, `stopSounds`, `deviceRemoved`, or eviction);
- after `stopSounds`, no sound plays and late `soundFinished` callbacks change nothing;
- an asset is read once, and a waiting play that was stopped or evicted never starts;
- sounds never alter the session's transport state, cursor, or generation.

Witnesses: `stopSoundsWhileLoadingTest`, `stopSoundsRacingFinishTest` and `seventeenthSoundEvictsOldestTest`. `host/tests/AudioSessionModelTests.swift` adds cases against the real sound pool with a stub `SoundPlayer`.

Capture validation (`ROC_HOST_OBSERVE=lossless`): all four new actions run on `@MainActor`, and the file queue records `soundPosted` before the hop to `soundLoaded`. It adds `MAX_SOUNDS = 16` as a `const` bound. Captures come from `tests/apps/audio` sound specs and `examples/stopwatch`'s timer spec.

*roc-star.* `tests/star/audio/correctness.roc` adds targets: `PlaySound` encodes `Asset(name)` and `SystemAlert` to bytes decoded back identically; out-of-range volumes clamp to `[0.0, 1.0]` and `NaN`/`Inf` encode as `0.0`. `tests/star/audio/perf.roc` mixes `PlaySound` into the command-list encoding workload, keeping `max_growth: Linear`.

## Tests

Under specs, `AudioService` logs `PlaySound` requests without playing hardware audio:

- `(expect-sounds "saved.aiff" "alert")` verifies recorded sounds in order since the previous expectation (`cli/Spec.roc`, `scripts/src/Spec.roc`, `host/driver/AudioScript.swift`, `host/driver/Spec.swift`).
- `tests/apps/audio` specs cover packaged sound, `SystemAlert`, overlapping sound while music plays (session `Status` unchanged), `StopSounds`, and 17 simultaneous sounds evicting the oldest.
- `examples/stopwatch` timer spec runs a countdown to zero on the spec clock and asserts the chime once.

## Documentation

- `docs/services.adoc`, "Audio" (reference): `PlaySound`, `StopSounds`, `Sound`, polyphony cap (16), volume clamping (`NaN -> 0`), route following, EQ bypass, and missing-asset `fatal`.
- `docs/media.adoc` gains "Play a sound when something happens" (how-to) quoting Stopwatch.
- `docs/architecture-media.adoc`, "Audio" (explanation): why one-shot sounds stay outside `AVAudioEngine`. `docs/architecture-build.adoc`: `NSSound` in `AppKit` catalog entry.
- `docs/specs.adoc`, "Drawing surfaces and audio" (reference): `expect-sounds`.
- `docs/search-config.tsv`: `PlaySound`, `StopSounds`.
- Release notes: "`Audio.PlaySound` plays a packaged sound or the system alert over whatever is playing."

## Examples

Stopwatch (`examples/stopwatch`) is the home. Its Timer tab plays a packaged chime once when `logic/Countdown.roc` emits `Finished`, gated by a "Chime at zero" switch (`Ui.toggle_switch`), and plays `SystemAlert` on invalid time input. `examples/stopwatch/tests/star/correctness.roc` verifies `Countdown` emits `Finished` once regardless of how clock ticks cross zero. Stopwatch's README gains no section.

## Decisions

- **Keep one `AVAudioEngine` transport**: A second full file transport (two independent seeks/positions for crossfades) is left out of scope because EQ, taps, and timeline assume one session graph.
- **Document AIFF, WAV, MP3, and AAC; test WAV and AIFF**: Rely on Core Audio formats supported by `NSSound` and pin deterministic PCM fixtures (`WAV`/`AIFF`) in specs.
- **Clamp non-finite `PlaySound` volume to `0.0`**: Ensure `NaN` or `Inf` volume never plays at full volume; both the Roc encoder and host enforce `0.0...1.0`.

## Performance

- **What can grow:** Sounds a second, distinct assets and their size. At most 16 copies may be live, however many are played.
- **Record:** The sound specs of `tests/apps/audio`, Stopwatch's timer spec, and a scenario in `bench/app` with 10, 100 and 1,000 `PlaySound` commands.
- **Expected cost:** One command in the turn that asked, and no further turn, event or timer. An asset is read once for each name, on the file queue, whatever its size. Memory is flat after the sounds end.
- **Look for:** The file read again at each play. Bytes read or copied on the main thread. Finished copies still held.
- **Queries:** `turns`, `slow_ticks`, `resources` and `transitions` (`playSound`, `soundLoaded`, `soundFinished`). `samples` gains `sounds_live`, the copies playing or waiting, which `resources` shows and which is 0 after the sounds end.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Audio.roc` adds `Sound : [Asset(Str), SystemAlert]`, `Command.PlaySound`, and `Command.StopSounds` with binary codecs clamping non-finite volumes to `0.0` and out-of-range volumes to `0.0...1.0`.
- [ ] `host/audio/Audio.swift` reads an asset once off the main thread, enforces the 16-sound cap (evicting oldest cleanly before `stop()`), clears delegates on eviction/`StopSounds`/`Close`/`deviceRemoved`/teardown, keeps `SystemAlert` via `NSSound.beep()`, and catalogs `_OBJC_CLASS_$_NSSound` in `host/interfaces.json`.
- [ ] `models/audio_session.qnt` passes `quint parse`, `quint typecheck`, `quint test` (all three new witnesses), and `quint run --invariant=allInvariants --mbt`; `host/tests/AudioSessionModelTests.swift` and `blueprint run check -- models` pass.
- [ ] `tests/star/audio/{correctness,perf}.roc`, `examples/stopwatch/tests/star/correctness.roc`, `tests/apps/audio` sound specs, and `examples/stopwatch` timer spec pass.
- [ ] `docs/services.adoc`, `docs/media.adoc`, `docs/architecture-media.adoc`, `docs/architecture-build.adoc`, `docs/specs.adoc`, `docs/search-config.tsv`, and release notes are updated and pass `blueprint run check` and `blueprint run docs`.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `platform/Audio.roc` (`open`, `Track`), `docs/architecture.adoc` ("Playback and system measurements") in `roc-native-windows`.
- https://developer.apple.com/documentation/appkit/nssound
- https://developer.apple.com/documentation/appkit/nssound/playbackdeviceidentifier
- https://developer.apple.com/documentation/appkit/nssound/beep()
