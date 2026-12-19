---
title: Let an app list the audio outputs and choose one
area: media
kind: feature
size: M
depends_on: [Replace Bool and Some/None in Audio and Ui.Shader with named tags, "Move about, gallery, player and visualizer to tests/apps as fixtures", Check host state machines with Quint models in the gate, Validate logs of real host runs against the Quint models, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/Audio.roc, host/Audio.swift, host/AudioOutput.swift, host/AudioScript.swift, host/Spec.swift, host/interfaces.json, host/tests/, models/audio_session.qnt, tests/star/audio/, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/media.adoc, docs/architecture-media.adoc, docs/architecture-build.adoc, docs/specs.adoc, docs/tool.adoc, docs/wire-numbers.adoc, docs/releasing.adoc, tests/apps/audio, examples/starter, cli/Bundle.roc]
---

A player can show the Mac's output devices, play to the one the user picks, and recover when that device is unplugged. Today the session plays to the system's default output, and the only way to choose another is the `ROC_AUDIO_DEVICE` environment variable, read once when the engine is made (`host/AudioOutput.swift:76-85`, called at `host/Audio.swift:287`). An app can see which device is playing (`Audio.Status.output`, `platform/Audio.roc:118-122`) but can't list the others or change it. The host also doesn't observe `AVAudioEngineConfigurationChange`, so when the hardware changes under a running engine, the engine stops and nothing restarts it.

## Proposed API

```roc
## Where the session plays: the system's default output, following it when
## the user changes it in Sound settings, or one device by its UID.
Route : [SystemDefault, Device({ uid : Str })]

Command : [
	...
	## Play to `route` from now on. Playing goes on playing on the new
	## output, at the same position.
	PlayTo(Route),
]

## The outputs the Mac has now, in Core Audio's order, and the one the
## system plays to by default.
Outputs : { devices : List(Output), system_default : [NoOutput, Default(Output)] }

## The outputs now, and again whenever a device arrives, leaves, or the
## system's default changes. Only the newest waits.
outputs : () -> Engine.Ask(Outputs, WatchError)

Event : [
	...
	## The device the session was told to play to has gone. Playback is
	## paused where it stood; send `PlayTo` and `Resume` to carry on.
	OutputLost({ track : U64, output : Output }),
]

Status : { ..., route : Route, output : Output, ... }
```

```roc
Engine.watch(Engine.const({}), |_| [Audio.outputs()], Engine.react(|_, outs| [cells.outputs.set(outs ?? none)]))

choose = Engine.handle(|uid| [cells.outbox.update(|box| box.post([PlayTo(Device({ uid }))]))])
```

Windows has `Audio.list_devices` as a one-shot ask and `set_device(track, output)` (`platform/Audio.roc:90-101` there). Here the list is a subscription, because Core Audio reports arrivals and removals and a one-shot list goes stale as soon as headphones are plugged in. The choice is a command of the one session, as every other transport control is. A lost device is an event and a paused transport, where Windows has a `DeviceLost` status: the host reports that the device went, and the app decides whether to fall back to the default.

## Host work

`AudioOutput` already reads the device list, names and UIDs through `AudioObjectGetPropertyData` (`host/AudioOutput.swift:46-71`) and sets a device with `auAudioUnit.setDeviceID` (`:84`). This issue adds:

- A fourth subscription, a service kind of its own beside `events`, `status` and `analysis`, served by the audio service (today's `AudioService`, `host/Audio.swift:110-112`). Each change is a non-final frame, and only the newest waits while the app is busy.
- Two Core Audio listeners on the system object, for the device list (`kAudioHardwarePropertyDevices`) and the default output (`kAudioHardwarePropertyDefaultOutputDevice`), added with `AudioObjectAddPropertyListenerBlock` on `DispatchQueue.main`, so each change is handled on the main thread between turns. They are added with the first `outputs` subscription or the first `PlayTo`, and removed at teardown. Both functions are new CoreAudio symbols in `host/interfaces.json`, with Apple's pages under References as their evidence; CoreAudio is already a catalog library.
- `PlayTo`: stop the engine, set the output unit's device, start it, schedule the segment again from the cursor and start the player if it was playing. This is a new generation, as a seek is (`host/Audio.swift:420`), so nothing scheduled for the old output is counted. The output latency is measured again (`measureOutput`, `host/Audio.swift:466`) and the status is published, so the app sees the new `output` and sends its `VisualOffset` for it. A UID that names no device is `Failed({ track, error: Output(…) })` and the route is unchanged.
- An observer for `AVAudioEngineConfigurationChange`. AVFAudio posts it on an internal queue after the engine has stopped itself, so the handler only hops to the main thread; there the session connects its nodes again at the source's format and restarts as `PlayTo` does. If the routed device is gone, the session pauses, keeps the cursor and emits `OutputLost`. The engine is never released inside the handler, which Apple's documentation warns can deadlock.

`ROC_AUDIO_DEVICE` stays as the route a session starts with, for the timing harness. Under a spec's manual clock nothing plays to a device, so `PlayTo` only records the route.

## Modelling

*Quint.* `models/audio_session.qnt` models the playback session, which has no model today, with the route this issue adds. Its state is the session's state (`Idle`, `Loading`, `Ready`, `Playing`, `Paused`, `Ended`, `Failed`), the track and generation numbers, the load in flight on the file queue, the seek in flight, the route asked for, the device in use, the set of devices present with the system default, and what another thread has posted to the main thread and the main thread has not yet run. The actions carry the host's names: `load`, `loadPosted`, `loadFinished`, `loadFailed`, `play`, `pause`, `resume`, `stop`, `seek`, `playbackPosted`, `playedToEnd`, `playTo`, `deviceArrived`, `deviceRemoved`, `defaultChanged`, `configurationPosted` and `configurationChanged`. The invariants:

- a load that finishes after a newer `load` changes nothing, and no event carries a generation older than the last one sent;
- the engine never runs on a device that is gone: after `deviceRemoved` for the device in use the state is `Paused` at the position it had, with one `OutputLost`;
- under `SystemDefault` the device in use is the default once `defaultChanged` is delivered, and playback carries on;
- `playTo` naming a device that isn't present fails and leaves the route and the device in use as they were;
- position never exceeds duration, and `Ended` is reached only from `Playing`;
- a notification that arrives after `stop` or a new `load` restarts nothing.

Witness runs to keep: the device removed mid-play, the device removed while a seek is in flight, a load finishing after the route changed, and `configurationChanged` arriving twice for one unplug. `host/tests/AudioSessionModelTests.swift` replays the traces the model generates against the real `AudioService` on the manual clock with the simulated device list, restates each witness as a case of the same name, and runs a seeded walk.

Three of the session's participants are off the main thread, so the model is also validated from real runs:

1. The main thread records `load`, `loadFinished`, `loadFailed`, `play`, `pause`, `resume`, `stop`, `seek`, `playedToEnd`, `playTo`, `deviceArrived`, `deviceRemoved`, `defaultChanged` and `configurationChanged`. The file jobs' queue records `loadPosted` once the file is open or has failed (`host/Audio.swift:227-232`). AVFAudio's completion thread records `playbackPosted` (`host/Audio.swift:400-403`), and the queue AVFAudio posts a configuration change on records `configurationPosted`. The arguments are the generation, a device's number in the order the host first saw it, a position in milliseconds, and a Bool for a load that opened.
2. Each of those three crossings is split into its posted action, recorded before the hop, and its delivered action, recorded when the hop runs on the main thread. The Core Audio listeners are asked for on the main queue, so the host's code for a device change starts on the main thread and is one action. Both AVFAudio threads may wait under `lossless`: the host already hops from each with `DispatchQueue.main.async`, which a render thread could never do. Nothing is recorded on the render thread, where the session's only code is the measuring tap (`host/AudioAnalysis.swift:318`), and the model has no action for it.
3. The rules take the number of devices and the most hops in transit as constants, and the model defines `restore` and `matches`.
4. Captures come from Music's `transport.scm` and from `completion.scm`, `replace.scm` and `stall.scm` of the audio fixture, `tests/apps/audio`. Under the manual clock a load still opens its file on the file queue and a segment's completion still hops from AVFAudio's thread, so those specs record real crossings. No CI Mac loses a device, so a threaded case in `host/tests/` posts configuration changes from a second queue while the main thread loads and seeks.

*roc-star.* `tests/star/audio/correctness.roc` gains targets: an `Outputs` answer the suite writes decodes to the same devices and default; an answer whose default is not in the list still decodes; `PlayTo(Device({ uid }))` carries any `uid` through the bytes unchanged, non-ASCII included. `tests/star/audio/perf.roc` decodes answers of 1 to 256 devices with `max_growth: Linear`.

## Tests

A spec can't depend on the devices of the Mac it runs on, so the manual clock gets a simulated list:

- `(audio-outputs "Speakers" "Headphones")` in the setup names the simulated devices (UIDs are the names), with the first as the default.
- `(audio-output-lost "Headphones")` and `(audio-output-found "Headphones")` remove and add one, through the same code the Core Audio listeners call.
- `(expect-audio-status … :route "Headphones" :output "Headphones")` reads the route and the device.

The specs choose a device, lose it mid-play (expecting `Paused` at the same position and the event), find it again and resume, and send `PlayTo` for a device that was never there (expecting `Failed` and the route unchanged). Losing and finding devices on cue is contrived, so they are specs of the audio fixture, `tests/apps/audio`; Music gets one spec, which picks the second output from its menu and expects the status to name it. `cli/Spec.roc` and its copy in `scripts/src/` get the new steps.

## Documentation

- `docs/ui.adoc`, "Audio" (reference): `Route`, `PlayTo`, `Audio.outputs`, `OutputLost` and `Status.route`; that the default is `SystemDefault` and follows the system's choice; what happens when the chosen device is unplugged.
- `docs/media.adoc` gains "Let the user choose where sound plays" (how-to): list the outputs, keep the choice by UID, and offer the default when the device goes. Its code is Music's, and it links to the reference.
- `docs/architecture-media.adoc`, "Audio" (explanation): the two Core Audio listeners, the configuration-change observer, the queues they call back on and the hop to the main thread. A Mermaid state diagram shows the session's states and where a lost device leads from each. `docs/architecture-build.adoc`, "Linker inputs: no Apple SDK files": the two listener symbols in CoreAudio's entry.
- `docs/specs.adoc`, "Drawing surfaces and audio" (reference): the three steps and the new `expect-audio-status` keys. `docs/tool.adoc`, "Environment variables" (reference): `ROC_AUDIO_DEVICE` is the route a session starts with, and it stays the one variable for the output.
- `docs/wire-numbers.adoc`, "Service kinds" (reference): the kind of the `outputs` subscription.
- `docs/releasing.adoc` (how-to): a check by hand, unplugging headphones while a song plays.
- Release notes: "`Audio.outputs` lists the output devices and `PlayTo` chooses one; playback pauses with `OutputLost` when its device goes."

## Examples

Music (`examples/starter`) is the home. Its player panel gains an output menu beside the volume, listing the Mac's devices with the system default first. The choice is kept by UID in the saved preferences, so the app plays through the same headphones at the next launch when they are there and through the default when they aren't. When the chosen device is unplugged mid-song the player pauses, says which device went, and offers to carry on through the default. The change reaches `init` through the regenerated `cli/Bundle.roc`.

What a reader learns from the new code: how a subscription feeds a menu, why a device is remembered by its UID and never by its place in the list, and how an app answers an event the user did not cause. The comments say which line to change for an app that should stop on a lost device and not offer the default.

Music's `logic/` package gains `Outputs.choose`, which picks the device to show as selected from the remembered UID, the list and the default, and `Prefs` gains the route. `examples/starter/tests/star/correctness.roc` checks that `choose` always names a device in the list or none, prefers the remembered one whenever it is present, and that preferences with a route round trip through their saved form.

Music's README gains no section: the walkthrough is the how-to in the manual.

## Open questions

- Does `SystemDefault` follow a change of the default while playing? AVAudioEngine's output node tracks the default device, and I expect the configuration-change path to cover it, but I could only confirm from the documentation that the notification fires for a change of channel count or sample rate. Recommendation: handle the default-output listener explicitly, by restarting on it, and don't rely on the notification.
- Should a lost device fall back to the default by itself? Recommendation: no. Sound jumping from headphones to speakers is the surprise users complain about, and the app has the facts to decide.

## References

- Windows precedent: `platform/Audio.roc` (`Device`, `Output`, `set_device`, `list_devices`, `Status.DeviceLost`), `host/src/effects/audio/native.rs`, `docs/releases/0.5.0.adoc` ("Audio and video playback") in roc-native-windows.
- https://developer.apple.com/documentation/avfaudio/avaudioengineconfigurationchangenotification
- https://developer.apple.com/documentation/coreaudio/audioobjectaddpropertylistenerblock(_:_:_:_:)
- https://developer.apple.com/documentation/coreaudio/kaudiohardwarepropertydevices
- https://developer.apple.com/documentation/coreaudio/kaudiohardwarepropertydefaultoutputdevice
- https://developer.apple.com/documentation/audiotoolbox/auaudiounit/setdeviceid(_:)
