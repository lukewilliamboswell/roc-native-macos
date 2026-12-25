---
title: Let an app list the audio outputs and choose one
area: media
kind: feature
size: M
depends_on: [Replace Bool and Some/None in Audio and Ui.Shader with named tags, "Move about, gallery, player and visualizer to tests/apps as fixtures", Check host state machines with Quint models in the gate, Validate logs of real host runs against the Quint models, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/Audio.roc, host/audio/Audio.swift, host/audio/AudioOutput.swift, host/audio/AudioAnalysis.swift, host/driver/AudioScript.swift, host/driver/Spec.swift, host/app/Host.swift, host/interfaces.json, host/tests/AudioSessionModelTests.swift (new), models/audio_session.qnt, tests/star/audio/, cli/Spec.roc, scripts/src/Spec.roc, docs/services.adoc, docs/media.adoc, docs/architecture-media.adoc, docs/architecture-build.adoc, docs/specs.adoc, docs/tool.adoc, docs/wire-numbers.adoc, docs/releasing.adoc, docs/search-config.tsv, docs/releases/, tests/apps/audio, examples/media-player, cli/Bundle.roc]
---

A player can show the Mac's output devices, play to the one the user picks, and recover when that device is unplugged. Today the session plays to the system's default output, and the only way to choose another is `Settings.current.audioDevice` (`ROC_AUDIO_DEVICE`), read once when the engine starts (`AudioOutput.choose` in `host/audio/AudioOutput.swift`). An app can see which device is playing (`Audio.Status.output`), but cannot list outputs or switch routes. When macOS stops the engine because the output changed, the session pauses and `Play` starts a new engine (`AudioService.pauseIfStopped`), but the app is not told that an output has gone, and playback does not follow the system default by itself.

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

Windows has `Audio.list_devices` as a one-shot ask and `set_device(track, output)` (`platform/Audio.roc:90-101` in `roc-native-windows`). Here the list is a subscription, because Core Audio reports arrivals and removals and a one-shot list goes stale as soon as headphones are plugged in. The choice is a command of the one session, as every other transport control is. A lost device is an event and a paused transport, where Windows has a `DeviceLost` status: the host reports that the device went, and the app decides whether to fall back to the default.

## Host work

`AudioOutput` already reads the device list, names and UIDs through `AudioObjectGetPropertyData` (`host/audio/AudioOutput.swift`) and sets a device with `auAudioUnit.setDeviceID`. This issue adds:

- Service dispatch and `Grants.audio`: Add the `outputs` subscription as `SERVICE_FX` `344` beside `340..343` (`ServiceTable`), carrying `.grant(.audio, denied: .stop)` like the rest of `Audio` (and `WatchError` `[TooManyWatches]` when >16 subscriptions of that kind exist). Each change encodes as binary `ServiceWire` bytes in a non-final frame, coalesced so only the newest waits while Roc is busy.
- Core Audio listeners: Register listeners on `kAudioObjectSystemObject` for `kAudioHardwarePropertyDevices` and `kAudioHardwarePropertyDefaultOutputDevice` using `AudioObjectAddPropertyListenerBlock` on `DispatchQueue.main` (capturing `[weak self]` and hopping onto `@MainActor` between turns), and unregister via `AudioObjectRemovePropertyListenerBlock` on teardown. Both functions join `CoreAudio` in `host/interfaces.json` with Apple's developer documentation as evidence. Register lazily on the first `outputs` subscription or first `PlayTo` command, and never call them from the audio render thread.
- `PlayTo` and sample-rate / channel-count changes: Validate `uid` (empty or unknown UID emits `Failed({ track, error: Output(...) })` without changing `route` or the active device). Otherwise bump `generation`, stop the player, detach `AudioAnalysis`'s render notify before reconnecting nodes, set the output unit's device (or reset to the system default device for `SystemDefault`), rebuild/reconnect `player -> eq -> mainMixerNode` if needed so `mainMixerNode` adapts cleanly to the new hardware sample rate and channel count, re-attach `AudioAnalysis` at the new format, start the engine, re-measure `outputLatency`, reschedule from `cursor`, and resume playing if it was playing. Publish `Status` with the new `route` and `output` so the app updates its per-device `VisualOffset`.
- `AVAudioEngineConfigurationChange` recovery and RT-safe teardown: AVFAudio posts this notification on an internal queue after stopping the engine. The `nonisolated` observer captures `[weak self]`, extracts no non-`Sendable` AVFAudio objects across threads, only hops to `@MainActor` via `Task { @MainActor [weak self] in ... }` / `DispatchQueue.main.async`, and never releases or mutates `AVAudioEngine` inside the notification callback itself (preventing Apple's documented deadlock). On `@MainActor`, coalesce duplicate notifications for the same device removal:
  - If `route == Device({ uid })` and that UID is no longer present, pause (preserving `cursor`), keep `route`, clear the dead engine/tap if needed, and emit `OutputLost({ track, output })` once for that unplug.
  - If `route == SystemDefault` and a default device exists, detach/reconnect nodes at the source format and restart playback from `cursor` (emitting `OutputLost` only if no output device remains).
  - Keep the audio measuring tap (`AURenderCallback` in `host/audio/AudioAnalysis.swift`) strictly RT-safe under Swift 6: `nonisolated` C-convention callback with no Swift `@MainActor` thunk, zero ARC retain/release, zero heap allocations, and zero blocking or spinning locks on Core Audio render threads (try-once `os_unfair_lock_trylock`, dropping and counting `busy` immediately on contention instead of spinning, keeping blocking lock acquisition strictly for `offline` main-thread rendering).
  - On `AudioService` teardown, detach the render notify, stop `AVAudioEngine`, remove the `AVAudioEngineConfigurationChange` observer token, unregister both Core Audio property listener blocks, stop `AudioAnalysis`'s worker thread, and deallocate all `UnsafeMutablePointer` buffers owned by `AudioAnalysis` so teardown releases every resource cleanly.

`Settings.current.audioDevice` (`ROC_AUDIO_DEVICE`, ignored in non-dev Developer ID bundles) remains the startup initial route for the timing harness. Under a spec's manual clock nothing plays to hardware, so `PlayTo` records the route and updates `Status`.

## Modelling

*Quint.* `models/audio_session.qnt` (`module audio_session_rules`, `const` bounds, `step = any { nondet ... }` without `lastAction`, `allInvariants`) models the playback session with routes. Its state is the session state (`Idle`, `Loading`, `Ready`, `Playing`, `Paused`, `Ended`, `Failed`), track and generation numbers, load in flight on the file queue, seek in flight, requested route, active device, device set + system default, and cross-thread hops in transit. Actions carry the host's names: `load`, `loadPosted`, `loadFinished`, `loadFailed`, `play`, `pause`, `resume`, `stop`, `seek`, `playbackPosted`, `playedToEnd`, `playTo`, `deviceArrived`, `deviceRemoved`, `defaultChanged`, `configurationPosted` and `configurationChanged`. Invariants:

- a load that finishes after a newer `load` changes nothing, and no event carries a generation older than the last one sent;
- the engine never runs on a device that is gone: after `deviceRemoved` for a chosen `Device({ uid })`, state is `Paused` at the preserved cursor with one `OutputLost`;
- under `SystemDefault`, the device in use tracks the system default once `defaultChanged` delivers, and playback carries on (or pauses with `OutputLost` if `NoOutput`);
- `playTo` naming a missing device fails and leaves `route` and the active device unchanged;
- position never exceeds duration, and `Ended` is reached only from `Playing`;
- a completion arriving after `stop` or a newer `load` restarts nothing.

Witness runs: `deviceRemovedMidPlayTest`, `deviceRemovedWhileSeekInFlightTest`, `loadFinishedAfterRouteChangedTest`, and `duplicateConfigChangeOnOneUnplugTest`. `host/tests/AudioSessionModelTests.swift` replays generated traces against `AudioService` on the manual clock with simulated devices, restates all four witnesses as test cases, and runs a seeded walk.

Three participants run off `@MainActor`, so the model is also validated from real captures (`ROC_HOST_OBSERVE=lossless`):

1. `@MainActor` records `load`, `loadFinished`, `loadFailed`, `play`, `pause`, `resume`, `stop`, `seek`, `playedToEnd`, `playTo`, `deviceArrived`, `deviceRemoved`, `defaultChanged` and `configurationChanged`. The file queue records `loadPosted` (`host/audio/Audio.swift`). AVFAudio's completion thread records `playbackPosted`, and AVFAudio's configuration-change queue records `configurationPosted`. Arguments are generation, 1-based device index, position in ms, and success flag.
2. Each of those three crossings splits into posted before the hop and delivered on `@MainActor`. Core Audio listeners fire on the main queue, so device changes run directly on `@MainActor`. Nothing is recorded on the Core Audio render thread (`AudioAnalysis.rendered`).
3. `const` bounds cover max devices and max hops in transit, and the model defines `restore` and `matches`.
4. Captures come from Music's `transport.scm` and `completion.scm`, `replace.scm`, and `stall.scm` in `tests/apps/audio`, plus a threaded `host/tests/` case posting configuration changes from a background queue while the main thread loads and seeks.

*roc-star.* `tests/star/audio/correctness.roc` adds targets: `Outputs` bytes encode and decode to identical devices and `system_default` (including when `system_default` is absent from `devices` or `NoOutput`); `PlayTo(Device({ uid }))` preserves arbitrary UTF-8 `uid`s; invalid/truncated `Outputs` bytes return `Err` without crashing. `tests/star/audio/perf.roc` decodes `Outputs` answers of 1 to 256 devices with `max_growth: Linear`.

## Tests

Spec steps use a simulated device list on the manual clock:

- `(audio-outputs "Speakers" "Headphones")` in setup sets simulated devices (UIDs equal names, first is system default).
- `(audio-output-lost "Headphones")` and `(audio-output-found "Headphones")` drive the same paths as Core Audio listeners.
- `(expect-audio-status … :route "Headphones" :output "Headphones")` inspects `route` and `output`.

`tests/apps/audio` tests choosing an output, losing it mid-play (expecting `Paused` at the same position and `OutputLost`), re-plugging and resuming, switching `SystemDefault`, and `PlayTo` for a missing UID (`Failed` with unchanged route). `examples/media-player` gets one spec picking the second output from its menu. `cli/Spec.roc` and `scripts/src/Spec.roc` add the steps.

## Documentation

- `docs/services.adoc`, "Audio" (reference): `Route`, `PlayTo`, `Audio.outputs`, `OutputLost`, `Status.route`, `SystemDefault` tracking, and `OutputLost` behaviour on unplug.
- `docs/media.adoc` gains "Let the user choose where sound plays" (how-to): list outputs, store UID, and recover from `OutputLost`, quoting Music.
- `docs/architecture-media.adoc`, "Audio" (explanation): Core Audio listeners, `AVAudioEngineConfigurationChange` main-actor hop, RT-safe `AURenderCallback` rules, `AudioService`/`AudioAnalysis` teardown order, and a Mermaid state diagram showing `OutputLost` transitions. `docs/architecture-build.adoc`: Core Audio listener symbols.
- `docs/specs.adoc`, "Drawing surfaces and audio" (reference): `audio-outputs`, `audio-output-lost`, `audio-output-found`, and `:route`/`:output` keys on `expect-audio-status`. `docs/tool.adoc`: `ROC_AUDIO_DEVICE` as initial startup route.
- `docs/wire-numbers.adoc`: `SERVICE_FX` `344` for `Audio.outputs`.
- `docs/search-config.tsv`: add `Audio.outputs`, `PlayTo`, `OutputLost`.
- `docs/releasing.adoc` (how-to): manual check unplugging headphones during playback.
- Release notes: "`Audio.outputs` lists the output devices and `PlayTo` chooses one; playback pauses with `OutputLost` when a chosen device goes."

## Examples

Music (`examples/media-player`) is the home. Its player panel adds an output menu beside volume listing devices with system default first. Selection persists by UID in saved preferences; on unplug mid-song, the player pauses, names the lost device, and offers to resume on the default. `cli/Bundle.roc` regenerates via `blueprint run check -- tool --update`.

Music's `logic/` package gains `Outputs.choose` and route persistence in `Prefs`. `examples/media-player/tests/star/correctness.roc` verifies `Outputs.choose` always picks an available device or none, prefers the remembered UID when present, and round-trips `Prefs` with `Route`.

## Decisions

- **Handle `kAudioHardwarePropertyDefaultOutputDevice` explicitly**: Restart the `SystemDefault` session on the Core Audio default-output listener rather than assuming `AVAudioEngineConfigurationChange` fires for every default-device switch.
- **Do not auto-switch a chosen `Device({ uid })` on unplug**: Pause and emit `OutputLost` instead of jumping from unplugged headphones to built-in speakers, letting the app decide how to recover.
- **Keep `Audio.outputs` behind `Grants.audio` via `.stop`**: Consistent with `SERVICE_FX` `341..343` in `ServiceTable`, missing `Grants.audio` is a startup/dispatch stop rather than a per-call error variant.
- **Keep render callbacks RT-safe and teardown leak-free**: Keep `AudioAnalysis`'s `AURenderCallback` `nonisolated` with zero `@MainActor` thunks, zero ARC retain/release, zero allocations, and no spinning lock retries on realtime Core Audio threads (immediate try-once drop on contention), and release all Core Audio listener blocks, notification observers, worker threads, and `AudioAnalysis` raw buffers during `AudioService`/`AudioAnalysis` teardown.

## Performance

- **What can grow:** Output devices, device changes and subscriptions (up to 16). An idle app must do nothing, and a change must cost in proportion to the devices.
- **Record:** The output specs of `tests/apps/audio`, Music's spec that picks an output, the roc-star suite `tests/star/audio/perf.roc`, and a scenario in `bench/app` with 1, 16 and 256 simulated devices.
- **Expected cost:** No timer and no polling: listeners only. One frame for each change to each subscription, with only the newest waiting. `PlayTo` is one command and one restart. An unplug gives one `OutputLost`.
- **Look for:** An unchanged list sent because Core Audio notified twice. The engine graph rebuilt twice for one change. The whole player redrawn for a `Status` that differs only in position.
- **Queries:** `turns`, `syncs`, `effects`, `allocations` and `transitions` (`deviceRemoved`, `configurationChanged`, `playTo`).

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Audio.roc` adds `Route`, `PlayTo(Route)`, `Outputs`, `outputs : () -> Engine.Ask(Outputs, WatchError)`, `OutputLost`, and `Status.route`, with binary `ServiceWire` codecs (`SERVICE_FX` `344` in `docs/wire-numbers.adoc`) and `.grant(.audio, denied: .stop)` in `ServiceTable`.
- [ ] `host/audio/AudioOutput.swift`, `host/audio/Audio.swift`, and `host/audio/AudioAnalysis.swift` use `Settings.current.audioDevice`, register/unregister `AudioObjectAddPropertyListenerBlock` / `AudioObjectRemovePropertyListenerBlock` (cataloged in `host/interfaces.json`), rebuild/re-measure on `PlayTo` and `SystemDefault` switches, handle `AVAudioEngineConfigurationChange` off the callback thread without deadlocks or duplicate `OutputLost` events, keep `AURenderCallback` strictly RT-safe (no `@MainActor` thunk, no ARC retain/release, no allocations or spinning locks on Core Audio render threads), and cleanly release all observers, listeners, worker threads, and raw buffers on teardown.
- [ ] `models/audio_session.qnt` passes `quint parse`, `quint typecheck`, `quint test` (all 4 witnesses), and `quint run --invariant=allInvariants --mbt`; `host/tests/AudioSessionModelTests.swift` and `blueprint run check -- models` (capture validation on Music and `tests/apps/audio`) pass.
- [ ] `tests/star/audio/{correctness,perf}.roc` and `examples/media-player/tests/star/correctness.roc` pass; `tests/apps/audio` and `examples/media-player` specs pass (with `cli/Bundle.roc` regenerated).
- [ ] `docs/services.adoc`, `docs/media.adoc`, `docs/architecture-media.adoc`, `docs/architecture-build.adoc`, `docs/specs.adoc`, `docs/tool.adoc`, `docs/wire-numbers.adoc`, `docs/releasing.adoc`, and `docs/search-config.tsv` are updated and pass `blueprint run check` and `blueprint run docs`.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `platform/Audio.roc:90-101` (`Device`, `Output`, `set_device`, `list_devices`, `Status.DeviceLost`), `host/src/effects/audio/native.rs`, `docs/releases/0.5.0.adoc` ("Audio and video playback") in `roc-native-windows`.
- https://developer.apple.com/documentation/avfaudio/avaudioengineconfigurationchangenotification
- https://developer.apple.com/documentation/coreaudio/audioobjectaddpropertylistenerblock(_:_:_:_:)
- https://developer.apple.com/documentation/coreaudio/audioobjectremovepropertylistenerblock(_:_:_:_:)
- https://developer.apple.com/documentation/coreaudio/kaudiohardwarepropertydevices
- https://developer.apple.com/documentation/coreaudio/kaudiohardwarepropertydefaultoutputdevice
- https://developer.apple.com/documentation/audiotoolbox/auaudiounit/setdeviceid(_:)
