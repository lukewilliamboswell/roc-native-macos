---
title: Let a worker job read a sound file's decoded samples
area: media
kind: feature
size: M
depends_on: ["Give a job's handles kinds, caps and a close when the job ends", "Open a packaged asset as a `File`", "Split Workers.swift so a hosted effect family is one file", "Move about, gallery, player and visualizer to tests/apps as fixtures", "Check pure Roc with roc-star correctness and performance suites", "Stop a job that outgrows its `memory_limit`"]
needs_roc_signals_release: no
touches: [platform/Audio.roc, platform/AudioDecodeHost.roc (new), platform/main.roc, glue/SwiftGlue.roc, host/RocGlueCore.swift, host/RocGlueAudioDecode.swift, host/roc_swift_abi.h, host/audio/AudioDecode.swift (new), host/audio/Audio.swift, host/workers/HostedAudioDecode.swift (new), host/tests/, tests/star/audio/, docs/services.adoc, docs/media.adoc, docs/get-started.adoc, docs/architecture-services.adoc, docs/architecture-media.adoc, docs/wire-numbers.adoc, docs/examples.adoc, docs/search-config.tsv, docs/releases/, tests/apps/audio, examples/media-player, cli/Bundle.roc]
---

A worker job can open a sound file it was given and read its samples a chunk at a time, so an app can draw a track's waveform or measure its loudness without holding the whole track in memory. Today nothing gives Roc decoded sound: `Audio` plays files inside the host (`host/audio/Audio.swift`), the measuring tap sees only live playback (`docs/architecture-media.adoc`, "Audio"), and `file.read!` yields raw encoded bytes rather than PCM samples.

## Proposed API

In `platform/Audio.roc`, beside `open_pcm!`:

```roc
## How a job wants a sound file's samples. `SourceChannels` keeps the
## file's channels, interleaved in the file's order; `MixedToMono`
## averages them into one.
DecodeProps := {
	channels : [SourceChannels, MixedToMono] ?? SourceChannels,
}

## Why a sound file did not open. `Unsupported`, `Corrupt` and `Unreadable` match the
## errors `Load` reports for the same file. `TooManyDecoders`: the job
## holds 4 open, or the app 16.
DecoderError : [WrongContext, Unsupported(Str), Corrupt(Str), Unreadable(Str), TooManyDecoders]

## Why a read stopped. `DecodeFailed`: the file's data is damaged from
## here on. `InvalidCount`: fewer than 1 frame or more than 65,536.
ReadError : [DecodeFailed, InvalidCount, WrongContext]

## A sound file open for decoding. It belongs to the job that opened it,
## and closes when Roc drops it or the job ends.
Decoder :: { ... }.{

	## Frames a second, channels per frame, and length in frames. Fixed on open.
	format : Decoder -> { sample_rate : U32, channels : U8, frames : U64 }

	## Read up to `max_frames` (1..65,536) interleaved float samples.
	## Non-finite samples become 0. An empty list means end of file.
	read_frames! : Decoder, U32 => Try(List(F32), ReadError)

	## Read lazily in chunks of up to `max_frames` (1..65,536) interleaved
	## float samples until end of file. A failure is the last item.
	chunks : Decoder, U32 -> Stream(Try(List(F32), ReadError))

	to_inspect : Decoder -> Str
}

## In a worker task's job: open a whole `File` the job holds for decoding.
open_decoder! : File, DecodeProps => Try(Decoder, DecoderError)
```

```roc
scan : Worker.Task(File, Wave.Peaks, [OpenFailed(Audio.DecoderError), ReadFailed(Audio.ReadError)])
scan = Worker.task({
	name: "app.example/scan-track",
	run!: |file| {
		decoder = Audio.open_decoder!(file, { channels: MixedToMono }) ? OpenFailed
		fold!(decoder, Wave.start(decoder.format().frames, 1_000))
	},
})

fold! = |decoder, wave| {
	samples = decoder.read_frames!(16_384) ? ReadFailed
	if (samples.is_empty()) {
		Ok(Wave.finish(wave))
	} else {
		fold!(decoder, Wave.add(wave, samples))
	}
}
```

Samples are `F32` at the source rate, matching `write_samples!`. Non-finite (`NaN`/`Inf`) samples sanitize to `0.0` before `MixedToMono` averages channels so one corrupt sample does not poison a frame. `chunks` is an additive pure-Roc `Stream.custom` view over `read_frames!`: it checks `max_frames` in `1..65_536` (yielding `Err(InvalidCount)` once and ending), stops cleanly on an empty list (EOF), and yields any `ReadError` as its final item before stopping. `to_inspect` formats the decoder's fixed format for `inspect`/`dbg` (for example, `"Audio.Decoder(44100 Hz, 2 ch, 132300 frames)"`) without exposing raw handle numbers. Peak and loudness math stays in app Roc (`logic/Wave.roc` in Music).

## Host work

*Hosted functions.* `platform/AudioDecodeHost.roc` declares `open!`, `boxed! : U64 => Box(U64)`, `read!`, and `status!`, bound in `platform/main.roc` as `roc_audio_decode_open`, `roc_audio_decode_boxed`, `roc_audio_decode_read`, and `roc_audio_decode_status` (`roc_audio_decode_` in `docs/wire-numbers.adoc`). Because `glue/SwiftGlue.roc` cannot return a `RocBox` inside `List(U8)` or a `RocRecord`, `open!` returns encoded status/token bytes (`List(U8)`) and, on success, `platform/Audio.roc` calls `AudioDecodeHost.boxed!(token)` to wrap the minted `HandleKind.audioDecode = 81` handle into `Box(U64)`. Because decoding does not park, these four stay in Swift (`host/workers/HostedAudioDecode.swift`) rather than Zig, and `glue/SwiftGlue.roc` adds `List(F32)` return-value marshalling (`RocF32` / `RocList(F32)` `_Static_assert` layout checks on `sizeof`/`alignof` in `host/roc_swift_abi.h`, `releaseFloats` in `host/RocGlueCore.swift`, and `AudioDecodeHost` callbacks in `host/RocGlueAudioDecode.swift`, generated via `blueprint run build -- glue`). Calling any of the four on the page or in `prepare!` returns `WrongContext` (`254`).

*Decoding, bounds, and corrupt containers.* `host/audio/AudioDecode.swift` opens whole files (`start == 0 && len == entry.size`; slices fail with `Unsupported`) using `AVAudioFile(forReading:commonFormat:.pcmFormatFloat32, interleaved: true)` and one preallocated `AVAudioPCMBuffer` of `65_536` frames.
- On open, verify `file.length > 0`, `processingFormat.sampleRate > 0`, and `processingFormat.channelCount >= 1 && <= 32`; zero-length or invalid formats fail with `Corrupt` via `AudioService.openFailure` (`host/audio/Audio.swift`), keeping the same error mapping as `Load`.
- Each `read_frames!(max_frames)` validates `1...65_536` in Roc (`InvalidCount` before calling host) and re-checks on the host, clamping the requested frame count to `min(max_frames, remainingFrames)` so reading past `length` never over-allocates.
- If `AVAudioFile.read(into:frameCount:)` throws mid-stream, OR returns `frameLength == 0` while `framePosition < length` (truncated/corrupt container), latch a `decodeFailed` flag on the decoder so `status!` reports `DecodeFailed` instead of false EOF, and subsequent `read_frames!` calls keep returning `DecodeFailed`.
- Wrap synchronous Swift reads in `autoreleasepool { ... }` (allowed because these calls never park) and sanitize every `!sample.isFinite` to `0.0` before channel averaging (`MixedToMono`) and copying into the Roc `List(F32)`.

*Executor containment, unwinding, and cross-thread safety.* Reads run synchronously inside the job's guarded call (`65_536` frames bounds executor hold time to ~1.5 s of 44.1 kHz audio). The stop flag is checked at the start of every hosted call; `read!` allocates the Roc `List(F32)` *before* looking up/mutating the decoder so an `out_of_memory` unwind never skips cleanup. Because jobs may resume on different executor threads between reads, `host/tests/` runs `decoderReadFromOtherThreads` (WAV, MP3, AAC across 3 threads sequentially, plus a 4-executor `System.sleep!(1)` job test). If `AVAudioFile.read(into:)` proves thread-affine on any macOS version, the fallback moves decoding onto one per-decoder thread parked with `zl_event_wait` without changing the Roc API.

*Handle lifecycle & catalog.* `HandleKind.audioDecode = 81` (`docs/wire-numbers.adoc`), capped at `4` per job and `16` per app (`TooManyDecoders`), holding its own `FileEntry` copy (`close()` releases `AVAudioFile` immediately without blocking). No symbol joins `host/interfaces.json` (`AVAudioFile`, `AVAudioPCMBuffer`, and `AVAudioFormat` are already cataloged).

## Modelling

*Quint.* No separate model: a decoder belongs strictly to one job and never moves across instances; its mint, drop, pin, and close on job exit/stop/fault are already verified by `models/handle_table.qnt` (`HandleKind` `81`).

*roc-star.* `tests/star/audio/correctness.roc`: arbitrary bytes decode as an open answer or `Err` without crashing; encoded format answers round-trip `sample_rate`, `channels`, and `frames`; error bytes map cleanly; `max_frames == 0` or `> 65_536` returns `InvalidCount` before any hosted call; `Decoder.chunks` stops cleanly on an empty chunk (EOF), yields any `ReadError` once as its final item, and yields `Err(InvalidCount)` once for out-of-range `max_frames` before any hosted call; `Decoder.to_inspect` includes the format fields and no raw token.

## Tests

- `tests/apps/audio` adds a scan screen and specs (`(worker-pool 1)`, `(await-work)`): `tones-44100.wav` format/peaks, `silence-44100.wav` zero peaks, `MixedToMono` on stereo WAV, `invalid.wav` -> `Corrupt`, a file rewritten since it was chosen -> `Unreadable`, file slice -> `Unsupported`, 5th decoder -> `TooManyDecoders`, and cancelled mid-scan job.
- `host/tests/`: `decoderReadFromOtherThreads` (WAV, MP3, AAC read across threads), multi-executor `System.sleep!(1)` migration scan, handle drop mid-scan + stop cleanup, 1-to-65,536 boundary reads summing to `frames`, and truncated-stream `DecodeFailed` test.

## Documentation

- `docs/services.adoc`, "Audio" (reference): `DecodeProps`, `DecoderError`, `ReadError`, `Decoder`, `open_decoder!`, `read_frames!`, `chunks`, `to_inspect`, sample layout, `WrongContext` (`254`), `1..65_536` frame cap, `4`/`16` handle caps, and `AVAudioFile` error parity with `Load`.
- `docs/media.adoc` gains "Scan a sound file in a worker job" (how-to) quoting Music's `src/Scan.roc`. `docs/get-started.adoc`: update worker file name to `src/Scan.roc`.
- `docs/architecture-services.adoc`, "Workers", "Hosted effects": `AudioDecodeHost` functions, `65_536`-frame executor bound, allocate-before-lookup rule. `docs/architecture-media.adoc`, "Audio": independent `AVAudioFile` per decoder.
- `docs/wire-numbers.adoc`: `roc_audio_decode_` prefix and `HandleKind` `81`. `docs/examples.adoc`: Music waveform scrubber. `docs/search-config.tsv`: `open_decoder!`, `read_frames!`, `Decoder.chunks`.
- Release notes: "A worker job can read a sound file's decoded samples with `Audio.open_decoder!` and `read_frames!`."

## Examples

Music (`examples/media-player`) replaces `src/Export.roc` (presets save directly from the page via `Files.save_file` with `Text(...)`) with `src/Scan.roc` + `logic/Wave.roc`, scanning each queued song into 1,000 peak/mean buckets drawn behind the scrubber slider. `examples/media-player/tests/star/correctness.roc` verifies chunk-splitting invariance, `mean <= peak`, and bucket count; `perf.roc` folds `1,024..1,048,576` samples with `max_growth: Linear`. Music gets `waveform.scm`; `cli/Bundle.roc` regenerates via `blueprint run check -- tool --update`.

## Decisions

- **No separate `Grants.audio` check on `open_decoder!`**: Decoding reads samples from a `File` handle the app already owns inside a `Grants.workers` job and touches no audio output hardware, so `Grants.workers` + `File` authority suffice (unlike `open_pcm!`, which opens hardware output).
- **Keep `open_decoder!` sequential without seek or resampling**: Leave `framePosition` seeking, `AVAudioConverter` resampling, `vDSP` host peak math, and ID3/artwork tag extraction out of scope here.
- **Synchronous `AVAudioFile` reads verified by `decoderReadFromOtherThreads`**: Keep `roc_audio_decode_*` in Swift without a per-decoder thread unless `decoderReadFromOtherThreads` reveals thread affinity.

## Performance

- **What can grow:** Track length in frames, channels, frames a read (up to 65,536) and tracks scanned. A job's live memory and its answer must not grow with the track.
- **Record:** The scan specs of `tests/apps/audio`, Music's `waveform.scm`, the roc-star suite for the peak fold (linear), and a scenario in `bench/app` with files of 10, 100 and 1,000 seconds.
- **Expected cost:** Job allocations and time grow linearly, with one list for each read and one reused decode buffer. The answer is 1,000 buckets whatever the length. The page takes one turn for each scanned track.
- **Look for:** Samples kept across reads. A peak list that is copied at every chunk. A track scanned again on each visit, or its 1,000 marks sent again at each playback position.
- **Queries:** `workers` (`alloc_calls`, `alloc_bytes`, `run_ms`), `turns`, `syncs` and `resources`. The peak of the job's live bytes, from "Stop a job that outgrows its `memory_limit`", is `constant` in the length, and `(expect-workers :peak-mib-at-most 8)` bounds it in a spec.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Audio.roc` and `platform/AudioDecodeHost.roc` expose `DecodeProps`, `DecoderError`, `ReadError`, `Decoder`, `open_decoder!`, `format`, `read_frames!`, `chunks` (`Stream.custom` validating `1..65_536`, stopping on EOF, yielding errors as final item), and `to_inspect`, with `AudioDecodeHost` (`open!`, `boxed!`, `read!`, `status!`); `glue/SwiftGlue.roc` supports `List(F32)` returns with `RocF32`/`RocList(F32)` `_Static_assert` layout checks, `releaseFloats` in `host/RocGlueCore.swift`, and `AudioDecodeHost` glue in `host/RocGlueAudioDecode.swift` (`blueprint run build -- glue`); `roc_audio_decode_*` and `HandleKind` `81` are recorded in `docs/wire-numbers.adoc`.
- [ ] `host/audio/AudioDecode.swift` and `host/workers/HostedAudioDecode.swift` validate whole files, `1..65_536` frame bounds, `4`/`16` caps, non-finite float sanitization (`NaN`/`Inf -> 0`), truncated-stream `DecodeFailed` latching, `WrongContext` (`254`), and allocate-before-lookup unwind safety.
- [ ] `host/tests/` (`decoderReadFromOtherThreads`, multi-executor migration, truncated container, drop/stop cleanup), `tests/star/audio/correctness.roc`, `tests/apps/audio` scan specs, and `examples/media-player` `waveform.scm` + `roc-star` suites pass (`cli/Bundle.roc` regenerated).
- [ ] `docs/services.adoc`, `docs/media.adoc`, `docs/get-started.adoc`, `docs/architecture-services.adoc`, `docs/architecture-media.adoc`, `docs/wire-numbers.adoc`, `docs/examples.adoc`, and `docs/search-config.tsv` are updated and pass `blueprint run check` and `blueprint run docs`.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: none for worker decoded samples (`Audio.watch_waveform` at `platform/Audio.roc:130-143` and `examples/media-player/src/main.roc:389`, `:492` in `roc-native-windows`; `roc-native-windows/docs/allocations.adoc`).
- `examples/media-player/src/Export.roc:17-34`, `examples/media-player/src/Player.roc`, `examples/media-player/tests/fixtures/clicks.wav`.
- https://developer.apple.com/documentation/avfaudio/avaudiofile
- https://developer.apple.com/documentation/avfaudio/avaudiofile/init(forreading:commonformat:interleaved:)
- https://developer.apple.com/documentation/avfaudio/avaudiofile/read(into:framecount:)
- https://developer.apple.com/documentation/avfaudio/avaudiofile/close()
- https://developer.apple.com/documentation/avfaudio/avaudiopcmbuffer/floatchanneldata
