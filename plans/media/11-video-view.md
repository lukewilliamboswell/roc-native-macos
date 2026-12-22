---
title: Play local video in a view with AVPlayerLayer
area: media
kind: feature
size: L
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Move about, gallery, player and visualizer to tests/apps as fixtures", "Give each element kind one file for its view, attributes and events", Check host state machines with Quint models in the gate, Validate logs of real host runs against the Quint models, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/Video.roc, platform/main.roc, host/elements/VideoKind.swift (new), host/elements/ElementRegistry.swift, host/effects/Video.swift (new), host/driver/VideoScript.swift (new), host/driver/Spec.swift, host/app/Host.swift, host/interfaces.json, host/tests/VideoViewModelTests.swift (new), models/video_view.qnt, tests/star/video/, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/media.adoc, docs/architecture-media.adoc, docs/architecture-build.adoc, docs/specs.adoc, docs/tool.adoc, docs/wire-numbers.adoc, docs/releasing.adoc, docs/search-config.tsv, docs/releases/, tests/apps/video, scripts/, host/observe/, observatory/queries/resources.sql, docs/captures.adoc]
---

An app can show a clip it ships, or one the user picked, with its own play, seek and volume controls around it. Today the platform has no video at all: the host imports AVFAudio for the audio session (`host/audio/Audio.swift`) and nothing of AVFoundation's player, and no element shows moving pictures. Windows has `Video.view`, decoded by Media Foundation and stepped through in specs.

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

	## `label` names the view to VoiceOver. `volume` is clamped to 0 to 1
	## and `playback_rate` to 0.25 to 4, with pitch kept. Non-finite floats
	## keep 1.0.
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

This matches Windows' module (`platform/Video.roc` in `roc-native-windows`) with four adjustments: there is no `Grants.video` (reading an already-held `File` or packaged asset needs no extra permission or TCC consent, unlike hardware audio output), `description` is `label : Str`, sizes use `Ui.Length`, `on_status` uses `[Ignored, Handled(…)]`, and `Error` replaces `Unavailable` with `NotWholeFile` because `AVURLAsset` plays whole files by URL.

## Host work

*The view.* `ui-video` (`host/elements/VideoKind.swift`, registered in `ElementRegistry`) is an `NSView` whose layer hosts an `AVPlayerLayer` backed by one `AVPlayer` and `AVPlayerItem` over an `AVURLAsset`. `VideoKind` implements `ElementKind`'s `make`, `set`, `detach`, `isPaintOnly(_:)`, `dump`, `locators` (`["video"]`), and `matches` (matching by `label`), so `Dump.swift` and `Spec.swift` contain no `ui-video` or view-class switch (`expect-video` and `expect-probe` locate the view via `ElementKind.matches(locator: "video", ...)`). Because `AVPlayerLayer` sits in the view's layer tree, layout, clipping, and `Ui.overlay` work naturally and hardware decoding + window-server compositing touch no pixels in the app process. `fit` maps to `videoGravity` (`resizeAspect`, `resizeAspectFill`, `resize`).

*Controls and seek bounds.* Signal props lower to attributes `video-play`, `video-volume`, `video-muted`, `video-rate`, `video-fit`, and `video-seek` (`SEQUENCE,MS`, `SEQUENCE,+`, or `SEQUENCE,-`). Pure Roc clamps `volume` to `0.0...1.0` and `playback_rate` to `0.25...4.0` (replacing `NaN`/`Inf` with `1.0`), and the host re-clamps defensively. Seeks use zero tolerance (`kCMTimeZero`) clamped to `0...duration_ms` (if `duration` is still `indefinite` while `Loading`, coalesce and apply once `Ready`). While one seek is in flight, only the newest later `SeekRequest` waits; stale completion handlers mismatched on `(sourceGeneration, activeSeekSequence)` are discarded. `Step` calls `AVPlayerItem.step(byCount:)` only when `Ready`, `Paused`, or `Ended` and clamped at `0` / `duration_ms`. After `Ended`, a backward `SeekMs` restarts playback if `playback == Playing`.

*The source.* Assets resolve via `Assets.lookup` (`host/elements/Assets.swift`), reporting missing files as `Failed(Unreadable)` without crashing. `FileSource` binds via a `SERVICE_CMD` (`347` in `docs/wire-numbers.adoc`, `.free` `Authority` in `ServiceTable`) carrying the file handle token; the host resolves the token on `@MainActor`, rejects slices (`start != 0 || len != entry.size`) with `Failed(NotWholeFile)`, and retains its own `FileEntry` copy until the source clears or unmounts.

*Status, errors, and teardown.* A periodic time observer on `DispatchQueue.main` (100 ms interval via `AVPlayer.addPeriodicTimeObserver`), KVO on `AVPlayerItem.status` (`AVPlayerItem.observe(\.status)`), and `NotificationCenter.default.addObserver(forName:object:queue:nil, using:)` for `AVPlayerItemDidPlayToEndTimeNotification` / `AVPlayerItemFailedToPlayToEndTimeNotification` emit `video-status` (`STATE,POSITION,DURATION,WIDTH,HEIGHT`) through `Host.send` / `TurnQueue` on `@MainActor`, never inside a batch. All three observer registrations must capture `[weak view]` (never strong `self`/`view`) to avoid retain cycles. Because KVO and `NotificationCenter` observers registered with `queue: nil` fire on background AVFoundation threads, each callback must extract plain `Sendable` values (status raw value, mapped `Error` / `NSError` domain and code, clamped duration/position in ms, upright `natural_width`/`natural_height`, and `sourceGeneration`) inside the callback before hopping to `@MainActor` via `MainActorHop.post` (never spawning raw `Task {` outside the allowed wrappers and never passing `AVPlayerItem`, `Notification`, or `AVPlayer` across actor boundaries). On `@MainActor`, handlers verify mounted state and `sourceGeneration` before emitting status. `CMTimeGetSeconds` guards `.isNumeric` and non-negative values (`0` fallback); `natural_width`/`natural_height` read `presentationSize` (clamped `>= 0`). `AVError` maps `.contentIsProtected` / `.contentNotAuthorized` / `.applicationIsNotAuthorized` -> `Protected`, `.fileFormatNotRecognized` / `.invalidSourceMedia` / `.decoderNotFound` -> `UnsupportedFormat`, `.fileIsDirectory` / `.noSuchFile` -> `Unreadable`, and other playback errors -> `DecodeFailed`. Store every observer token (`timeObserver` paired with the exact `AVPlayer` that created it, KVO `NSKeyValueObservation` tokens, and `NotificationCenter` `NSObjectProtocol` tokens) on `@MainActor`. On `NoVideo`, source replacement, `ElementKind.detach()`, or `Host.teardown()`, perform all cleanup in explicit `@MainActor` `detach()`/`teardown()` (never in `deinit`, which is `nonisolated` in Swift 6 on macOS 15.0): pause `AVPlayer`, call `removeTimeObserver` on the exact `AVPlayer` if non-nil, invalidate all KVO observations and remove all `NotificationCenter` tokens, call `replaceCurrentItem(with: nil)`, clear `playerLayer.player = nil`, and drop `FileEntry`.

*Formats.* MP4, MOV, and M4V (H.264 / HEVC video, AAC audio) are documented and tested; Matroska and WebM fail with `UnsupportedFormat`.

*The catalog.* `AVFoundation` (`/System/Library/Frameworks/AVFoundation.framework/Versions/A/AVFoundation`) joins `host/interfaces.json` with `_OBJC_CLASS_$_AVPlayer`, `_OBJC_CLASS_$_AVPlayerItem`, `_OBJC_CLASS_$_AVPlayerLayer`, `_OBJC_CLASS_$_AVURLAsset`, `_AVPlayerItemDidPlayToEndTimeNotification`, `_AVPlayerItemFailedToPlayToEndTimeNotification`, `_AVPlayerItemFailedToPlayToEndTimeErrorKey`, `_AVLayerVideoGravityResizeAspect`, `_AVLayerVideoGravityResizeAspectFill`, and `_AVLayerVideoGravityResize`. `CoreMedia` (`/System/Library/Frameworks/CoreMedia.framework/Versions/A/CoreMedia`) joins with `_CMTimeMakeWithSeconds`, `_CMTimeGetSeconds`, and `_kCMTimeZero`. The host avoids Swift `CMTime` overlay helpers so `libswiftCoreMedia.dylib` never enters the catalog. Every symbol cites developer.apple.com documentation. No `Info.plist` key or entitlement is needed.

## Modelling

*Quint.* `models/video_view.qnt` (`module video_view_rules`, `const` bounds, `step = any { nondet ... }` without `lastAction`, `allInvariants`) models one view, its player, and cross-thread callbacks. State: mounted/gone, `sourceGeneration`, `statusState` (`Idle`, `Loading`, `Ready`, `Playing`, `Paused`, `Ended`, `Failed`), wanted `playback`, `seekInFlight`, newest waiting seek, highest applied seek sequence, and in-flight callbacks stamped with `sourceGeneration`. Actions: `setSource`, `statusPosted`, `itemReady`, `itemFailed`, `setPlayback`, `requestSeek`, `seekPosted`, `seekCompleted`, `stepFrame`, `timeObserved`, `endPosted`, `playedToEnd`, `deliverStatus`, and `unmount`. Invariants:

- no status reaches Roc after `unmount`, nor from an older `sourceGeneration`;
- at most one seek is in flight, and when it completes only the newest waiting seek runs;
- a seek sequence is applied at most once across repeated attribute syncs;
- `position_ms <= duration_ms`, and `Ended` transitions only on a seek or new source;
- player rate is `0` whenever `statusState != Playing`.

Witnesses: `sourceReplacedWhileLoadingTest`, `threeSeeksDuringInFlightTest`, `playedToEndRacingSeekTest`, and `unmountWithTimeObservationInFlightTest`. `host/tests/VideoViewModelTests.swift` replays traces against the view's state machine with simulated clips, restates all four witnesses, and runs a seeded walk.

Capture validation (`ROC_HOST_OBSERVE=lossless`):
1. `@MainActor` records `setSource`, `itemReady`, `itemFailed`, `setPlayback`, `requestSeek`, `seekCompleted`, `stepFrame`, `timeObserved`, `playedToEnd`, `deliverStatus`, and `unmount`. AVFoundation callbacks record `statusPosted`, `seekPosted`, and `endPosted` before hopping.
2. Those three crossings split into posted and delivered actions (`timeObserved` runs on `DispatchQueue.main`).
3. `const` bounds cover max callbacks in transit, and `restore` and `matches` are defined.
4. Under specs, views simulate playback on `@MainActor`; crossings come from `tests/apps/video`'s real-playback spec (`ROC_AV_TIMING=1` via `Settings.current.avTiming`) and a threaded `host/tests/` case.

*roc-star.* `tests/star/video/correctness.roc`: arbitrary text decodes via pure `parse_status` without crashing (malformed text yields `Idle` at `0`); round-trips encoded status and seek requests; `volume` and `playback_rate` clamp to `[0, 1]` and `[0.25, 4]`, and `NaN`/`Inf` yield `1.0`. `tests/star/video/perf.roc` decodes status text with `1..19`-digit positions with `max_growth: Linear`.

## Tests

Under normal specs (`Settings.current.avTiming == false`), `ui-video` creates no `AVPlayer` and touches no hardware: it resolves the source (`Assets.lookup` / `FileEntry` slice check) and simulates a `10,000 ms`, `1280 x 720` clip drawn in Core Graphics as a checkerboard with a position marker.

- `(frame MS)` advances playing clips by `MS * rate` (clamped at `10_000`), leaves paused clips fixed, and `Step` moves `33 ms`, delivering `video-status` after frames/seeks.
- `(expect-video (video "Intro") :state "Playing" :position 500 :duration 10000)` and `expect-probe` `(video "label")` verify state and marker pixels; dumps show `(video "Intro" :state paused :position 6750 :fit contain :frame …)`.
- `tests/apps/video` tests play/pause, seek (and out-of-range clamp), step forward/backward, end-of-clip, missing asset (`Unreadable`), file slice (`NotWholeFile`), source replacement mid-play, and unmount cleanup.
- Real AVFoundation decoding is gated behind `(require-av-timing)` + `(frame-clock display)` when `ROC_AV_TIMING=1` (`Settings.current.avTiming`), playing the packaged test clip for 1 s and asserting position `> 500 ms` and non-zero natural size.

## Documentation

- `docs/ui.adoc` gains "Video" (reference): `Video.view`, props, formats, defaults, 100 ms updates, exact seeking, errors, and slice restriction.
- `docs/media.adoc` gains "Play a video clip" (how-to) quoting `tests/apps/video`.
- `docs/architecture-media.adoc` gains "Video" (explanation): `AVPlayerLayer`, wire attributes/commands, `[weak view]` observer registration with plain `Sendable` extraction before `MainActorHop.post` hops, explicit `@MainActor` `detach()`/`teardown()` order, simulated clip, and Mermaid state diagram. `docs/architecture-build.adoc`: `AVFoundation` and `CoreMedia` catalog entries.
- `docs/specs.adoc`: `expect-video`, `(video …)` locator, and `(frame-clock display)` video behaviour. `docs/tool.adoc`: `ROC_AV_TIMING`.
- `docs/wire-numbers.adoc`: `SERVICE_CMD` `347`. `docs/search-config.tsv`: `Video.view`. `docs/releasing.adoc`: manual clip check.
- Release notes: "`Video.view` plays a packaged or chosen MP4 or MOV clip, with play, seek, step, rate and volume from signals."

## Examples

Ships with `tests/apps/video` (no example app added; keeping `examples/starter` lean without bundling video clips in `cli/Bundle.roc`).

## Decisions

- **Generate the fixture clip with an in-repo script**: Generate a deterministic 10-second test pattern + tone clip via a script under `scripts/` so `THIRD_PARTY_LICENSES.md` / SBOM provenance is clear.
- **No `Grants.video`**: Playing a packaged asset or an already-held `File` handle via `AVPlayerLayer` touches no system capture hardware or cross-app resource, so `SERVICE_CMD` `347` uses `.free` `Authority` in `ServiceTable`.
- **Defer `Audio.Route` prop and `AVPlayerItemVideoOutput` shader sampling**: Keep video audio on the default output (`audioOutputDeviceUniqueID` as follow-up) and keep zero-copy `AVPlayerLayer` compositing without GPU pixel readback.
- **Use `AVPlayerLayer` instead of `AVPlayerView` (AVKit)**: App controls live in Roc UI rather than AVKit chrome, leaving PiP and AirPlay out of scope.
- **Clean up `AVPlayer` and all observer tokens in explicit `@MainActor` `detach()`/`teardown()`, never `deinit`**: Capture `[weak view]` on periodic time, KVO, and `NotificationCenter` observers, extract plain `Sendable` values on background AVFoundation threads before `MainActorHop.post`, and call `removeTimeObserver` on the exact `AVPlayer` plus invalidate KVO/NotificationCenter tokens in `@MainActor` `detach()`/`teardown()`, because `deinit` is `nonisolated` under Swift 6 on macOS 15.0.

## Performance

- **What can grow:** Video views, clip length and size, and seeks while scrubbing. No frame of video may pass through the app, and a still view must cost nothing.
- **Record:** The specs of `tests/apps/video`, its real playback under `ROC_AV_TIMING=1`, the roc-star suite `tests/star/video/perf.roc`, and a scenario in `bench/app` with 1, 4 and 16 views.
- **Expected cost:** At most 10 status turns a second for each playing view with a handler, and none paused or ended. One seek in flight and one waiting. A status turn changes only what shows the position. Turns do not depend on clip length or size.
- **Look for:** An unchanged status sent. An observer running with `on_status: Ignored` or after `detach`. A chosen file read whole, or players and items left after a source change.
- **Queries:** `turns`, `syncs`, `allocations` and `resources`. `samples` gains `videos_playing` and `video_frame_shortfall`: while a view plays, each sample compares its track's `currentVideoFrameRate` with the clip's own rate times the playback rate, and records the frames missing in a second. It is read only while a capture runs, with the recorder's own sample and no timer of its own, and `resources` shows it. Before a bound uses `video_frame_shortfall`, check it against a real clip that plays without loss and one that is made to drop frames, on a Mac with a display. If AVFoundation's rate does not show the loss, the count is not used as a bound.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Video.roc` defines `Source`, `Playback`, `Fit`, `Error`, `SeekRequest`, `Status`, `ViewProps`, `view`, pure decoders/clampers, and `SERVICE_CMD` `347` (`.free` `Authority`, recorded in `docs/wire-numbers.adoc`).
- [ ] `host/elements/VideoKind.swift` (registered in `ElementRegistry`, implementing `ElementKind` `isPaintOnly(_:)`, `dump`, `locators`, and `matches`) and `host/effects/Video.swift` implement `AVPlayerLayer`, exact zero-tolerance clamped seeks, `[weak view]` periodic time / KVO / `NotificationCenter` observers that extract plain `Sendable` values on AVFoundation threads before generation-guarded `MainActorHop.post` hops, explicit `@MainActor` `detach()`/`teardown()` (never `deinit`) calling `removeTimeObserver` on the exact `AVPlayer` and invalidating all KVO/NotificationCenter tokens while dropping `FileEntry`, and `AVFoundation`/`CoreMedia` symbols in `host/interfaces.json`.
- [ ] `models/video_view.qnt` passes `quint parse`, `quint typecheck`, `quint test` (all 4 witnesses), and `quint run --invariant=allInvariants --mbt`; `host/tests/VideoViewModelTests.swift` and `blueprint run check -- models` pass.
- [ ] `tests/star/video/{correctness,perf}.roc` and `tests/apps/video` specs (simulated playback without hardware, plus `(require-av-timing)` path under `ROC_AV_TIMING=1`) pass.
- [ ] `docs/ui.adoc`, `docs/media.adoc`, `docs/architecture-media.adoc`, `docs/architecture-build.adoc`, `docs/specs.adoc`, `docs/tool.adoc`, `docs/wire-numbers.adoc`, `docs/releasing.adoc`, and `docs/search-config.tsv` are updated and pass `blueprint run check` and `blueprint run docs`.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `platform/Video.roc`, `host/src/video/mod.rs`, `host/src/video/native.rs`, `docs/spec-runner.adoc` ("Step through video playback"), `docs/architecture.adoc` ("Images, shaders and playback"), `docs/releases/0.5.0.adoc`, `examples/media-player/logic/Transport.roc` in `roc-native-windows`.
- https://developer.apple.com/documentation/avfoundation/avplayer
- https://developer.apple.com/documentation/avfoundation/avplayerlayer
- https://developer.apple.com/documentation/avfoundation/avplayeritem/step(bycount:)
- https://developer.apple.com/documentation/avfoundation/avplayer/addperiodictimeobserver(forinterval:queue:using:)
- https://developer.apple.com/documentation/coremedia/cmtime-u58
