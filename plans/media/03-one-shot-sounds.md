---
title: Play short sounds over the playback session
area: media
kind: feature
size: S
depends_on: [Let an app list the audio outputs and choose one, Polish stopwatch into a stopwatch and a timer, Check host state machines with Quint models in the gate, Validate logs of real host runs against the Quint models, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/Audio.roc, host/Audio.swift, host/AudioScript.swift, host/interfaces.json, host/tests/, models/audio_session.qnt, tests/star/audio/, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/media.adoc, docs/architecture-media.adoc, docs/architecture-build.adoc, docs/specs.adoc, tests/apps/audio, examples/stopwatch]
---

An app can play a click, a chime or the system alert sound without disturbing the music. Today `Audio` is one session playing one file (`platform/Audio.roc:4-5`, `host/Audio.swift:1-4`): a `Load` replaces the source, so a sound effect would stop whatever was playing. Windows gives an app up to 32 independent tracks; this issue covers the case that needs them most often, a short sound over the top, and leaves a second full transport out.

## Proposed API

```roc
## A short sound: a file in the app's `assets/`, or the alert sound the
## user chose in Sound settings.
Sound : [Asset(Str), SystemAlert]

Command : [
	...
	## Play `sound` once, now, over whatever else is playing. `volume` is
	## 0 to 1 and is the sound's own: the session's `Volume`, EQ and
	## measurements don't apply to it. At most 16 play at once; one more
	## stops the oldest.
	PlaySound({ sound : Sound, volume : F32 }),
	## Stop every sound still playing.
	StopSounds,
]
```

```roc
saved = Engine.handle(|_| [cells.outbox.update(|box| box.post([PlaySound({ sound: Asset("saved.aiff"), volume: 0.6 })]))])
```

A sound has no handle, no position and no events. It plays to the session's route (`PlayTo`), or the system default when nothing set one. An asset is found as `Ui.asset_image` finds an image, and a name that isn't in `assets/`, or a file AppKit can't play, stops the app with an error naming it, as a missing image does (`host/Assets.swift:68-77`).

## Host work

Each sound is an `NSSound`, AppKit's own class for this: `NSSound(contentsOfFile:byReference:)` read once and kept by name for the process's life, as images are, and a copy of it for each playback, since one instance plays once at a time. `volume` sets the copy's volume and `playbackDeviceIdentifier` its output, from the session's route. `SystemAlert` is `NSSound.beep()`, which honours the user's alert sound and alert volume and takes no `volume`.

The session keeps the playing copies in a list of at most 16 and removes each when its delegate hears `sound(_:didFinishPlaying:)`. Everything runs on the main thread, while the batch is applied, and nothing is delivered back to Roc. `Close` and teardown stop them.

The sounds don't go through the `AVAudioEngine` graph, so the EQ, the tap and the `audio.*` surface sources never see them, and a visualizer doesn't flash on a click. `NSSound` is one new AppKit class symbol in `host/interfaces.json`; no library is new.

In a spec no sound plays to a device. The session records each `PlaySound` instead.

## Modelling

*Quint.* `models/audio_session.qnt` gains the sounds beside the session: the set of sounds playing (at most 16), each with the route it started on, and the finish callbacks AppKit has yet to make. The new actions are `playSound`, `soundFinished` and `stopSounds`, and the session's `playTo` and `deviceRemoved` now reach the sounds too. The invariants:

- never more than 16 sounds play, and the seventeenth stops the oldest and nothing else;
- each sound is released exactly once, by `soundFinished` or by `stopSounds`, whichever comes first;
- after `stopSounds` no sound plays, and a finish callback that comes later changes nothing;
- a sound never changes the session's state, position or generation.

Witness runs to keep: `stopSounds` racing a finish callback, and 17 sounds started in one turn. `host/tests/AudioSessionModelTests.swift` gains cases of the same names against the real sound pool, with a stub in place of `NSSound`.

The model is validated from captures, as "Let an app list the audio outputs and choose one" sets out, and this issue adds no crossing to it. The three new actions are recorded on the main thread, where the batch is applied and where the delegate hears a sound finish, with the sound's number and the count playing as arguments. The cap of 16 joins the model's constants. Captures come from the sound specs of `tests/apps/audio` and from Stopwatch's timer spec.

*roc-star.* `tests/star/audio/correctness.roc` gains targets: `PlaySound` encodes either `Sound` to bytes the suite reads back to the same value; a volume outside 0 to 1, or one that is not a number, is written held to that range. The existing command-list workload in `perf.roc` gains `PlaySound` among its commands; its growth stays `Linear`.

## Tests

No spec plays a sound: under a spec the host records each request and plays nothing.

- `(expect-sounds "saved.aiff" "alert")` lists the sounds asked for since the last such expectation, in order.
- The specs of the audio fixture, `tests/apps/audio`, cover a packaged sound, the system alert, a sound started while a song plays (the session's status unchanged), `StopSounds`, and a seventeenth sound.
- Stopwatch's timer spec runs a countdown to zero on the spec's clock and expects the chime once.

## Documentation

- `docs/ui.adoc`, "Audio" (reference): `PlaySound`, `StopSounds` and `Sound`; that sounds overlap, follow the session's route and ignore the EQ; the limit of 16; that a missing asset stops the app.
- `docs/media.adoc` gains "Play a sound when something happens" (how-to): package the sound, send `PlaySound` from the handler, and choose the system alert for a refused input. Its code is Stopwatch's, and it links to the reference.
- `docs/architecture-media.adoc`, "Audio" (explanation): why sounds stay out of the engine's graph. `docs/architecture-build.adoc`, "Linker inputs: no Apple SDK files": the `NSSound` symbols in AppKit's entry, with Apple's pages under References as their evidence.
- `docs/specs.adoc`, "Drawing surfaces and audio" (reference): `expect-sounds`.
- Release notes: "`Audio.PlaySound` plays a packaged sound or the system alert over whatever is playing."

## Examples

Stopwatch (`examples/stopwatch`) is the home. "Polish stopwatch into a stopwatch and a timer" builds its countdown tab and its `logic/Countdown.roc`, with no chime and no setting. This issue adds the sound and its setting to the Timer tab: the timer plays a packaged chime when it reaches zero, "Chime at zero" on the tab turns the chime off, and the system alert plays when the person types a time it can't use. The setting is a switch, written by the second to land of this issue and "Add Ui.toggle_switch, Ui.radio_group and a mixed state for checkboxes"; if this issue lands first the setting is a checkbox until then. A kitchen timer is the plainest reason an app plays a short sound.

What a reader learns from the new code: where an effect that makes a noise belongs, which is the handler of the one transition that earns it. `Countdown` reports `Finished` once, and the comment beside the `PlaySound` says why the chime hangs off that transition and never off a tick that reads zero, which can come twice.

`examples/stopwatch/tests/star/correctness.roc` gains one property over `logic/Countdown.roc`: the countdown reaches `Finished` exactly once however the clock's ticks fall around zero, so the chime plays once. No performance workload is added; a countdown's cost doesn't grow with anything.

Stopwatch's README gains no section: the walkthrough is the how-to in the manual.

## Open questions

- Is a second full transport wanted (two files with their own positions, for a crossfade)? Recommendation: not yet. The session's EQ, tap and timeline assume one graph and one source (`docs/architecture.adoc`, "Audio"), and no example needs it. If it comes, it is a `player` field on every command, which is a larger break than this.
- Should a sound's formats be limited? `NSSound` plays what Core Audio decodes (AIFF, WAV, MP3, AAC). Recommendation: document those four and test WAV and AIFF.

## References

- Windows precedent: `platform/Audio.roc` (`open`, `Track`), `docs/architecture.adoc` ("Playback and system measurements": 16 tracks per owner, 32 per app) in roc-native-windows.
- https://developer.apple.com/documentation/appkit/nssound
- https://developer.apple.com/documentation/appkit/nssound/playbackdeviceidentifier
- https://developer.apple.com/documentation/appkit/nssound/beep()
