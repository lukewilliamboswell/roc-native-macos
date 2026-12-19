---
title: Play local video in a view with AVPlayerLayer
area: media
kind: feature
size: L
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Move about, gallery, player and visualizer to tests/apps as fixtures", Check host state machines with Quint models in the gate, Validate logs of real host runs against the Quint models, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/Video.roc, platform/main.roc, host/Video.swift, host/VideoScript.swift, host/Views.swift, host/Dump.swift, host/Spec.swift, host/interfaces.json, host/tests/, models/video_view.qnt, tests/star/video/, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/media.adoc, docs/architecture-media.adoc, docs/architecture-build.adoc, docs/specs.adoc, docs/tool.adoc, docs/wire-numbers.adoc, docs/releasing.adoc, tests/apps/video]
---

An app can show a clip it ships, or one the user picked, with its own play, seek and volume controls around it. Today the platform has no video at all: the host imports AVFAudio for the audio session and nothing of AVFoundation's player (`host/Audio.swift:6`, `host/AudioAnalysis.swift:6`), and no element shows moving pictures. Windows has `Video.view`, decoded by Media Foundation and stepped through in specs.

## Proposed API

```roc
## platform/Video.roc
Video := [].{

	## A clip in the app's `assets/` (`"intro.mp4"`), or a whole file the
	## user gave the app. `NoVideo` clears the view.
	Source : [NoVideo, AssetSource(Str), FileSource(Engine.File)]

	## What the app asks for. `Status.state` says what is happening.
	Playback : [Playing, Paused]

	## `Contain` shows the whole frame, `Cover` crops it to fill the view,
	## `Fill` stretches it.
	Fit : [Contain, Cover, Fill]

	## Why a clip does not play. `NotWholeFile`: a slice of a file.
	## `Protected`: the clip is DRM-protected.
	Error : [Unreadable, NotWholeFile, UnsupportedFormat, Protected, DecodeFailed]

	## A new `sequence` makes the request happen again. `Step` moves one
	## frame and applies while paused.
	SeekRequest : [
		NoSeek,
		SeekMs({ sequence : U64, position_ms : U64 }),
		Step({ sequence : U64, direction : [Forward, Backward] }),
	]

	## Sent on every change and every 100 ms while playing. The natural
	## size is the clip's frame in pixels, upright.
	Status : {
		state : [Idle, Loading, Ready, Playing, Paused, Ended, Failed(Error)],
		position_ms : U64,
		duration_ms : U64,
		natural_width : U32,
		natural_height : U32,
	}

	## `label` names the view to VoiceOver. `volume` is held to 0 to 1 and
	## `playback_rate` to 0.25 to 4, with the pitch kept.
	ViewProps(ctx) := {
		label : Str,
		source : Signal(ctx, Source),
		playback : Signal(ctx, Playback),
		volume : Signal(ctx, F32) ?? Engine.const(1.0),
		mute : Signal(ctx, [Muted, Unmuted]) ?? Engine.const(Unmuted),
		playback_rate : Signal(ctx, F32) ?? Engine.const(1.0),
		fit : Signal(ctx, Fit) ?? Engine.const(Contain),
		seek_request : Signal(ctx, SeekRequest) ?? Engine.const(NoSeek),
		on_status : [Ignored, Handled(HandlerOf(ctx, Status))] ?? Ignored,
		width : Ui.Length ?? Fill,
		height : Ui.Length ?? Fixed(360),
		squeeze : Ui.Squeeze ?? Standard,
	}

	## A view that plays `source`. Removing it stops playback.
	view : ViewProps(ctx) -> Elem(ctx)
}
```

```roc
Video.view({
	label: "Intro",
	source: Engine.const(AssetSource("intro.mp4")),
	playback: cells.playback.signal(),
	on_status: Handled(Engine.handle(|status| [cells.video.set(status)])),
})
```

This is Windows' module (`platform/Video.roc` there) with four changes. There is no `Grants.video` and no `NotGranted`: playing an asset or a file the user handed over reaches nothing a reviewer needs to be told about, the reasoning by which audio playback takes no grant. `description` is `label : Str`, and the size props are `Ui.Length`, as every macOS builder has them. `on_status` is `[Ignored, Handled(…)]`, the spelling `Ui.surface` uses. The errors lose `Unavailable`, since AVFoundation is always present, and gain `NotWholeFile`: `AVURLAsset` plays a file by URL and has no simple way to play a byte range, where Windows reads the granted range through a stream. `Audio.Load` refuses a slice for the same reason (`host/Audio.swift:125-128`).

## Host work

*The view.* `ui-video` is an `NSView` whose layer hosts an `AVPlayerLayer`, with one `AVPlayer` and one `AVPlayerItem` over an `AVURLAsset`. The layer is in the view's layer tree, so layout, clipping and `Ui.overlay` work as for any view, and controls can sit over the picture. AVFoundation decodes in hardware where the Mac can, and the window server composites the frames; the app's process never touches pixels. `fit` is the layer's `videoGravity`.

*Controls.* The signal props are attributes on the element: `video-play`, `video-volume`, `video-muted`, `video-rate`, `video-fit` and `video-seek` (`SEQUENCE,MS`, `SEQUENCE,+` or `SEQUENCE,-`), the words Windows uses (`platform/Video.roc:111-125` there). A seek is exact (zero tolerance both sides); while one is in flight only the newest later request is kept. A step is `AVPlayerItem.step(byCount:)`. After `Ended`, a seek starts playback again if `playback` is `Playing`.

*The source.* An asset is found by the asset lookup (`Assets.lookup`, `host/Assets.swift:52`), reporting a missing one as `Failed(Unreadable)` as `Audio.LoadAsset` reports and never stopping the app. A file reaches the host in a service command (`SERVICE_CMD`) bound to the view, with the file's token in the command's handle list, as Windows' `bind_source` does (`platform/Video.roc:139-154` there); the host resolves the token on the main thread and keeps its own copy of the `FileEntry` while the clip is loaded.

*Status.* A periodic time observer on the main queue every 100 ms, the item's status, and the end and failure notifications feed one `video-status` event with a text payload, `STATE,POSITION,DURATION,WIDTH,HEIGHT`, sent through `Host.send`: one turn each, never inside a batch, and never after the view has gone. AVFoundation posts its notifications on its own threads, so each handler only hops to the main thread. Errors map from `AVError`: an unrecognised container or missing decoder is `UnsupportedFormat`, protected content is `Protected`, anything else after the clip opened is `DecodeFailed`.

*Formats.* What AVFoundation plays: MP4, MOV and M4V with H.264 or HEVC video and AAC audio are documented and tested. Matroska and WebM don't play.

*The catalog.* Two libraries are new in `host/interfaces.json`: AVFoundation (`AVPlayer`, `AVPlayerItem`, `AVPlayerLayer`, `AVURLAsset`, the notification names and the video-gravity constants) and CoreMedia (`CMTimeMakeWithSeconds`, `CMTimeGetSeconds` and the zero-time constant). The host calls the C functions and the Objective-C classes, and avoids the Swift overlays' conveniences on `CMTime`, so that no overlay library has to join, the rule `host/AudioOutput.swift:26-28` already follows for Core Audio. The evidence for each symbol is its page on developer.apple.com, listed under References.

*The bundle.* Nothing: playing a local file needs no `Info.plist` key and no entitlement under the hardened runtime.

## Modelling

*Quint.* `models/video_view.qnt` models one view, its player and the callbacks that hop to the main thread. Its state is the view (mounted, gone), the source's generation, the status state (`Idle`, `Loading`, `Ready`, `Playing`, `Paused`, `Ended`, `Failed`), the wanted playback, the seek in flight and the newest seek waiting behind it, the highest seek sequence applied, and the callbacks in transit, each stamped with the generation it came from. The actions carry the host's names: `setSource`, `statusPosted`, `itemReady`, `itemFailed`, `setPlayback`, `requestSeek`, `seekPosted`, `seekCompleted`, `stepFrame`, `timeObserved`, `endPosted`, `playedToEnd`, `deliverStatus` and `unmount`. The invariants:

- no status reaches Roc after `unmount`, and none from a generation older than the current source;
- at most one seek is in flight, and when it completes the newest waiting one runs and the rest are dropped;
- a seek sequence is applied at most once, however often the same prop value is synced;
- a position never exceeds the duration, and `Ended` is left only by a seek or a new source;
- the player's rate is 0 whenever the status is anything but `Playing`.

Witness runs to keep: a source replaced while the first is loading, three seeks requested during one in flight, `playedToEnd` racing a seek back to the start, and `unmount` with a time observation in transit. `host/tests/VideoViewModelTests.swift` replays the traces the model generates against the real view's state with the simulated clip, restates each witness as a case of the same name, and runs a seeded walk.

AVFoundation calls back on threads of its own, so the model is also validated from real runs, each view as one instance:

1. The main thread records `setSource`, `itemReady`, `itemFailed`, `setPlayback`, `requestSeek`, `seekCompleted`, `stepFrame`, `timeObserved`, `playedToEnd`, `deliverStatus` and `unmount`. AVFoundation's threads record `statusPosted`, `seekPosted` and `endPosted`, each before its handler hops. The arguments are the source's generation, a seek's sequence, a position in milliseconds, and a Bool for an item that became ready.
2. Three crossings are split: the item's status into `statusPosted` and `itemReady` or `itemFailed`, a seek's completion into `seekPosted` and `seekCompleted`, and the end notification into `endPosted` and `playedToEnd`. The time observer is asked for on the main queue, so `timeObserved` is one action. AVFoundation's callback threads may wait under `lossless`; the host has no code on a thread that decodes or draws the picture.
3. The rules take the most callbacks in transit as a constant, and the model defines `restore` and `matches`.
4. Under a spec the view makes no player, so the specs of the video fixture, `tests/apps/video`, record main-thread transitions and no crossing. The crossings come from the fixture's real-playback spec, which runs with `ROC_AV_TIMING=1`, and from a threaded case in `host/tests/` that posts the three callbacks from a second queue against the real view's state.

*roc-star.* `tests/star/video/correctness.roc`, over the staged platform: any text decodes as a status and never crashes, with malformed text giving `Idle` at zero; a status the suite writes itself decodes to the same record; a seek request encodes to a word the suite's own parser reads back to the same sequence and target; `volume` and `playback_rate` outside their ranges are written clamped. `tests/star/video/perf.roc` decodes status text with positions of 1 to 19 digits; the cost is declared `Linear` in the text's length.

## Tests

Under a spec the view makes no player. It resolves the source as it would for real, then simulates a clip of 10,000 ms at 1280 × 720, drawn with Core Graphics as a checkerboard with a marker at the position, which is what Windows' runner does (`docs/spec-runner.adoc`, "Step through video playback" there). No sound plays and AVFoundation is never called.

- The clip runs on the spec's frame clock: `(frame MS)` moves a playing clip on by `MS` times its rate, a paused one stays, and a `Step` moves it 33 ms. Status is delivered after each frame step and each seek.
- `(expect-video (video "Intro") :state "Playing" :position 500 :duration 10000)` reads the status, and `expect-probe` takes a `(video "label")` locator to find the marker.
- A dump shows `(video "Intro" :state paused :position 6750 :fit contain :frame …)`.

The specs cover play and pause, a seek, a step each way, the end of the clip, a missing asset, a slice of a file answering `NotWholeFile`, and a source replaced mid-play. They are specs of a new fixture app, `tests/apps/video`: one clip with a play button, a scrubber and step buttons over the picture.

Real decoding is checked apart, under the switch audio/visual sync already has. A spec that starts `(require-av-timing)` passes at once unless `ROC_AV_TIMING=1`. Its next step is `(frame-clock display)`, which the sync specs use to draw at the display's pace, and a video view mounted while that clock is selected makes a real player. The spec plays the packaged clip for a second and expects a position past 500 ms and the clip's natural size. No variable and no step is added for it.

## Documentation

- `docs/ui.adoc` gains "Video" after "Audio" (reference): the builder and its props, the formats that play, the defaults, the 100 ms status interval, exact seeking, each error, and that a slice of a file doesn't play.
- `docs/media.adoc` gains "Play a video clip" (how-to): package a clip, show it, and drive play and seek from signals. Its code is the screen of `tests/apps/video`, which the gate runs, and it links to the reference.
- `docs/architecture-media.adoc` gains a "Video" section after "Audio" (explanation): the layer, the attributes and the status event on the wire, the threads AVFoundation calls back on, and the simulated clip, with a Mermaid state diagram of the view's status from `Idle` to `Ended`. `docs/architecture-build.adoc`, "Linker inputs: no Apple SDK files": AVFoundation and CoreMedia join the list of libraries.
- `docs/specs.adoc` (reference): `expect-video` under "Expectations", the `(video …)` locator under "Locators", and under "Drawing surfaces and audio" that a video view plays for real while the frame clock is `display`. In `docs/tool.adoc`, the row for `ROC_AV_TIMING` in "Environment variables" names video beside audio.
- `docs/wire-numbers.adoc`, "Service kinds" (reference): the command that binds a file to a video view.
- `docs/releasing.adoc` (how-to): a check by hand beside "Audio/visual sync by hand", for picture, colour and lip sync on a real clip.
- Release notes: "`Video.view` plays a packaged or chosen MP4 or MOV clip, with play, seek, step, rate and volume from signals."

## Examples

This issue ships with a fixture and no example. None of the nine apps shows video. Music is the nearest, and it is the scaffold `init` writes: every new app would start with a video player in it, and its `cli/Bundle.roc` would carry the clip. The feature's screen is `tests/apps/video`, which ships a short clip of its own.

An author still has code to read. The fixture's screen is small and commented, and the how-to in the manual quotes it: how play and seek are signals, why a seek carries a sequence number, and how the status event feeds a scrubber.

## Open questions

- Where does the fixture's clip come from? It needs a licence the SBOM can state. Recommendation: a ten-second test pattern with a tone and a frame counter, encoded once on a Mac by a small script kept under `scripts/`, so the repository holds the recipe and the result.
- Should video take a grant, as Windows' `Grants.video` does? Recommendation: no, for the reason above. This is the security area's call.
- Should the clip's sound follow `Audio`'s route? `AVPlayer.audioOutputDeviceUniqueID` takes the same Core Audio UID. Recommendation: add a `route : Signal(ctx, Audio.Route)` prop here if output choice has landed, and as a follow-up if not. Windows plays video sound on the default device whatever the music uses.
- Should a shader be able to read the video's frames? `AVPlayerItemVideoOutput` hands out pixel buffers a Metal surface could sample. Recommendation: a later issue. It gives up the zero-copy path above and belongs with shader textures.
- Picture in picture and AirPlay come with `AVPlayerView` (AVKit), which this design doesn't use because its controls aren't the app's. Recommendation: leave them out.

## References

- Windows precedent: `platform/Video.roc`, `host/src/video/mod.rs`, `host/src/video/native.rs`, `docs/spec-runner.adoc` ("Step through video playback"), `docs/architecture.adoc` ("Images, shaders and playback"), `docs/releases/0.5.0.adoc`, `examples/media-player/logic/Transport.roc` in roc-native-windows.
- https://developer.apple.com/documentation/avfoundation/avplayer
- https://developer.apple.com/documentation/avfoundation/avplayerlayer
- https://developer.apple.com/documentation/avfoundation/avplayeritem/step(bycount:)
- https://developer.apple.com/documentation/avfoundation/avplayer/addperiodictimeobserver(forinterval:queue:using:)
- https://developer.apple.com/documentation/avfoundation/avplayer/audiooutputdeviceuniqueid
- https://developer.apple.com/documentation/avfoundation/avplayeritemvideooutput
