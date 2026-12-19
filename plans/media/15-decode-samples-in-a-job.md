---
title: Let a worker job read a sound file's decoded samples
area: media
kind: feature
size: M
depends_on: ["Give a job's handles kinds, caps and a close when the job ends", "Open a packaged asset as a `File`", "Report a save's outcome with `Files.save_file`", "Move about, gallery, player and visualizer to tests/apps as fixtures", Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/Audio.roc, platform/AudioDecodeHost.roc (new), platform/main.roc, glue/SwiftGlue.roc, host/RocGlue.swift, host/roc_swift_abi.h, host/AudioDecode.swift (new), host/Audio.swift, host/Workers.swift, host/tests/, tests/star/audio/, docs/ui.adoc, docs/media.adoc, docs/get-started.adoc, docs/architecture-services.adoc, docs/architecture-media.adoc, docs/wire-numbers.adoc, docs/examples.adoc, tests/apps/audio, examples/starter, cli/Bundle.roc]
---

A worker job can open a sound file it was given and read its samples a chunk at a time, so an app can draw a track's waveform or measure its loudness without the track ever sitting whole in memory. Today nothing gives Roc decoded sound. The playback session opens a file and plays it inside the host (`host/Audio.swift:227-231`), the measuring tap sees only what is playing now (`docs/architecture.adoc`, "Audio", Analysis), and a job that holds a `File` can read its bytes (`platform/main.roc:45`), which for an MP3 are not samples. Windows has no counterpart either, as the last section says.

## Proposed API

In `platform/Audio.roc`, beside `open_pcm!`:

```roc
## How a job wants a sound file's samples. `SourceChannels` keeps the
## file's channels, interleaved in the file's order; `MixedToMono`
## averages them into one.
DecodeProps := {
	channels : [SourceChannels, MixedToMono] ?? SourceChannels,
}

## Why a sound file did not open. `Unsupported` and `Corrupt` are the
## tags, with the words, that `Load` fails with for the same file.
## `TooManyDecoders`: the job has 4 open, or the app 16.
DecoderError : [WrongContext, Unsupported(Str), Corrupt(Str), TooManyDecoders]

## Why a read stopped. `DecodeFailed`: the file's data is damaged from
## here on. `InvalidCount`: fewer than 1 frame or more than 65,536.
ReadError : [DecodeFailed, InvalidCount, WrongContext]

## A sound file open for decoding. It belongs to the job that opened it,
## and it is closed when Roc drops it or the job ends.
Decoder :: { ... }.{

	## What the decoder delivers: frames a second, samples in each frame,
	## and the file's length in frames. Fixed when it opens.
	format : Decoder -> { sample_rate : U32, channels : U8, frames : U64 }

	## The next frames, at most `max_frames`, interleaved, each sample
	## from -1 to 1. An empty list is the end of the file.
	read_frames! : Decoder, U32 => Try(List(F32), ReadError)
}

## In a worker task's job: open a sound file the job holds.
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
	if samples.is_empty() {
		Ok(Wave.finish(wave))
	} else {
		fold!(decoder, Wave.add(wave, samples))
	}
}
```

Samples are `F32` at the file's own rate, the form `write_samples!` takes in "Stream PCM samples from a worker job to the audio output", so a job can read from a decoder and write to a stream with nothing between them but its own arithmetic. A float file can hold samples beyond -1 to 1, and they are delivered as they are; one that is not a number is delivered as 0.

What the platform adds stops at the samples. Peaks, loudness and anything else computed from them are the app's Roc. They are not bound to the host or to `Ui`, so they have no place in `platform/`, and no maintained package holds them today: Music's own `logic/Wave.roc` is the first user, and a package is worth making when a second app wants the same arithmetic.

## Host work

*Hosted functions.* A new module, `platform/AudioDecodeHost.roc`, has `open!`, `read!` and `status!`, bound in `platform/main.roc`'s `hosted` block as `roc_audio_decode_open`, `roc_audio_decode_read` and `roc_audio_decode_status`. Only `platform/Audio.roc` imports it. `roc_audio_` is the prefix Windows records for audio's hosted functions (`roc-native-windows/docs/allocations.adoc`, "Hosted function names"). The module is apart from `AudioHost`, the PCM stream's. The glue lists by module the hosted functions the Zig runtime defines, `AudioHost` is on that list because its writes park, and a decode never parks, so these three are Swift's. `read!` returns a `List(F32)`, a shape `glue/SwiftGlue.roc` learns here as a return value (the stream issue adds it as an argument), and `blueprint run build -- glue` regenerates `host/RocGlue.swift` and `host/roc_swift_abi.h`. A read that returns an empty list is followed by one `status!`, which tells the end of the file from a failure. On the page's instance each of the three answers `WrongContext`.

*Decoding.* A new file, `host/AudioDecode.swift`, holds one class. It opens the file with `AVAudioFile(forReading:commonFormat:interleaved:)`, asking for 32-bit float, interleaved, which makes AVFAudio convert whatever is on disk as it reads. It keeps one `AVAudioPCMBuffer` of 65,536 frames, made at open. A read asks `read(into:frameCount:)` for the frames wanted, held to what is left before `length`, and copies the samples out of `floatChannelData`, averaging each frame's channels when the job asked for `MixedToMono`. `sample_rate` and the channel count come from the file's `processingFormat` and `frames` from its `length`. Apple's page says reads are always sequential and move `framePosition` on, which is all this issue uses.

*The same decoder as playback.* `Load` opens its file with `AVAudioFile` too (`host/Audio.swift:230`), so a file that plays also scans. The failure of an open goes through the function `Load` uses, `AudioService.openFailure` (`host/Audio.swift:844-862`), and a file with no frames or a slice of a file gets the tag and words `Load` gives them (`host/Audio.swift:229`, `:126`). A decoder has its own `AVAudioFile` and never touches the session's, so a scan and playback of one file don't disturb each other.

*Inside the job's call.* Every call runs synchronously inside the job's guarded call, on whichever executor is running the job, as `roc_task_read` does (`docs/architecture.adoc`, "Workers", "Hosted effects"). Nothing runs on the main thread, and nothing is posted to it.

*A read holds its executor.* A read decodes where it was asked and never parks. For its length the executor serves no other job, and neither a stop nor the end of a slice reaches the job, since "Preempt a job that computes past its slice" switches a job out only in Roc's code. That is the reason a read is bounded at 65,536 frames, about a second and a half of sound at 44.1 kHz: the bound on the frames is the bound on how long one call keeps an executor. The only thing a read can block on is the disk, as `file.read!` can. `docs/architecture.adoc` lists each hosted call that holds an executor ("Let a worker job wait without holding a pool slot"), and a decoder's read joins that list with its bound. The issue calls neither of the runtime's waits and adds nothing under `host/zig/`.

*Another thread.* A job runs on a coroutine, and after a wait or at the end of a slice it may resume on another executor thread. A scan computes for seconds, so its reads come from several threads, one at a time, and a decoder opened on one thread is read on others. Apple's pages for `AVAudioFile` say nothing about threads. The session already passes a file between threads, opening it on the file jobs' queue and scheduling it from the main thread (`host/Audio.swift:227-231`, `:400`), but it never calls `read(into:frameCount:)` itself. So a host test names this use, `decoderReadFromOtherThreads` (under Tests), and the issue lands with it passing. The host keeps nothing of a thread between calls: each call opens and drains its own autorelease pool, and the file and its buffer belong to the decoder.

If that test fails, a decoder gets a thread of its own, which opens, reads and closes its `AVAudioFile`, so the file sees one thread for its whole life. A read pins the decoder's slot, hands the thread its request and parks at the decoder's event with `zl_event_wait`. The thread sets the event when the samples are ready, and the three hosted functions move to Zig, as every hosted function that parks is. It has to be a thread, since Dispatch runs a serial queue's blocks on whichever thread it picks. The cap of 16 decoders an app is then a cap of 16 such threads, and nothing an app sees changes.

*Stopping.* The stop flag is read where the host already is, at the start of each hosted call (`docs/architecture.adoc`, "Workers", "Containment"), so a stopped scan ends at its next read at the latest, and the 65,536 frames of one read bound how long a stop inside a read goes unnoticed. Inside a read, the Roc list is allocated before the decoder is looked up, because an allocation is the one point in the call that can unwind, and an unwind there must not skip a release of the decoder.

*The handle.* A decoder is a host resource of its own kind in the job's handle table, as "Give a job's handles kinds, caps and a close when the job ends" sets out: Roc holds a box, the host holds the `AVAudioFile` and its buffer, the last drop of the box closes it at the job's next hosted call, and the ledger closes it once when the job returns, is stopped, faults or the app quits. Closing releases the `AVAudioFile`, which Apple's page says closes a file opened for reading, and that does not wait. The decoder keeps its own copy of the file's `FileEntry`, so a temporary file a job built stays on disk while it is being decoded. The kind's number is 81, which Windows' table leaves unassigned beside audio's 80, and the caps are 4 a job and 16 an app. A decoder stays in the job that opened it: the type has no wire form, so no input or answer can carry one.

*The catalog.* Nothing should join `host/interfaces.json`. `AVAudioFile`, `AVAudioPCMBuffer` and `AVAudioFormat` are AVFAudio class symbols the catalog already holds, and everything this issue calls on them is an Objective-C message, which needs no symbol of its own. The build's audit has the last word. AudioToolbox's `ExtAudioFile` functions would do the same job and were passed over: they are five new symbols and a `CFURL`, and a second way into the decoder whose errors could differ from `Load`'s.

*Bounds.* 1 to 65,536 frames a read; 4 decoders a job and 16 an app; the whole file only, as `Load`. A job's memory during a scan is one chunk and what the app keeps of it: at 16,384 mono frames a read, 64 KiB.

## Modelling

*Quint.* No model of its own. A decoder is used by one job, a job is in one place at a time, and nothing else takes part in a read; its mint, its drop and its one close on every way a job can end are the handle table's, which `models/handle_table.qnt` already checks once "Give a job's handles kinds, caps and a close when the job ends" has landed. The decoder is one more kind to that model and to the transitions `HandleTable` records, so it adds no action and no call to the recorder.

*roc-star.* `tests/star/audio/correctness.roc` gains targets over the staged platform: any bytes decode as an open answer or are refused, and never crash; an answer the suite writes itself decodes to the same rate, channels and length; each status byte maps to one tag; a `max_frames` of 0 or over 65,536 is `InvalidCount` before any hosted call. `tests/star/audio/perf.roc` gains no workload, since an open answer has a fixed size and the samples cross as a list Roc does not parse.

## Tests

Nothing is simulated. A spec's job opens a fixture file with the real decoder, which reads and decodes and needs no audio device; a device is only needed to play. The fixtures are WAV, since PCM decodes to the same samples on every Mac.

The specs are in the audio fixture, `tests/apps/audio`, which gains a scan screen: a file, a Scan button, and the format with the peak of each of eight buckets as text. They use the fixtures the app has (`tones-44100.wav`, `silence-44100.wav`, `invalid.wav`) and run under `(worker-pool 1)` with `(await-work)`:

- the tones file gives its rate, its channel count, its length in frames and peaks that match the tones' level; the silence file gives eight zeros;
- `MixedToMono` of a two-channel file gives one sample a frame, with a small stereo WAV added to the fixtures if none of them is stereo;
- `invalid.wav` answers `Corrupt`, a slice of a file answers `Unsupported`, and a fifth decoder in one job answers `TooManyDecoders`;
- a scan stopped half way leaves `(expect-workers …)` with the job stopped and nothing answered.

Host tests in `host/tests/` cover what a spec can't see. `decoderReadFromOtherThreads` opens a decoder on one thread and reads its chunks from three others in turn, never two at once, for a WAV, an MP3 and an AAC file, and expects the samples and the length that one thread reading them all gets. A second case runs the same scan as a job on four executors with `System.sleep!(1)` between reads, expects the same answer, and fails if every read ran on one thread, so it cannot pass without the job having moved. A read of 65,536 frames of the MP3 is timed and the time reported, with no gate on it. A decoder dropped mid-scan is closed at the next hosted call, and one held when the job is stopped is closed once by the ledger. Reads of every size from 1 to 65,536 frames add up to the file's length. An MP3 and an AAC file decode to within one frame of the length the file states and to samples within a tolerance of a reference, since a compressed decoder's output is not promised to be the same on every macOS.

## Documentation

- `docs/ui.adoc`, "Audio" (reference): `open_decoder!`, `Decoder.format` and `read_frames!`; the layout of the samples; that the decoder is the one `Load` uses and fails as it does; the bounds and each error.
- `docs/media.adoc` gains "Scan a sound file in a worker job" (how-to): send the file to a task, open it, read it in chunks and answer a summary. Its code is Music's `src/Scan.roc`, and it links to the reference. `docs/get-started.adoc`, "How an app is laid out" (reference) names `src/Scan.roc` where it names the starter's worker module.
- `docs/architecture-services.adoc`, "Workers", "Hosted effects" (explanation): the three hosted functions, that a decoder is read from whichever executor runs its job, that a read holds its executor and for how many frames at most, and why the list is allocated first. `docs/architecture-media.adoc`, "Audio" (explanation): that a decoder and the session each have their own `AVAudioFile`.
- `docs/wire-numbers.adoc`, "Hosted function names" and "Handle kind numbers" (reference): the three `roc_audio_decode_` functions and kind 81.
- `docs/examples.adoc` (reference): Music's row says its scrubber shows the track's waveform.
- Release notes: "A worker job can read a sound file's decoded samples with `Audio.open_decoder!` and `read_frames!`."

## Examples

Music (`examples/starter`) is the home, and the scan becomes the scaffold's worker in this issue. Music's one job today builds a preset's export file (`examples/starter/src/Export.roc:33-34`, registered at `src/main.roc:50`), and Music keeps that job until this issue lands. This issue replaces it in one change. The export saves the preset's text from the page with `Text(…)`, which "Report a save's outcome with `Files.save_file`" provides. The export task, its registration and the `Building` state go, and `Scan.task` takes the registration's place. So `init` writes an app with a worker before this issue and after it.

When a song joins the queue, the page asks one `scan-track` job for it, with the song's `File` as the job's input. The job opens the file as mono, reads 16,384 frames at a time, and folds each chunk into 1,000 buckets, each holding the loudest sample in its part of the track and the mean level there. It answers those 2,000 bytes, and the page keeps them with the song. A dropped album asks once a song and the pool spreads the jobs, and a song taken out of the queue stops its job. The default song is scanned the same way, through the `File` that "Open a packaged asset as a `File`" gives it.

The scrubber shows the result. A strip on a drawing surface sits behind the seek slider and draws one bar a bucket: the peak in a light tint, the mean level darker inside it, and everything before the playhead in the accent colour, so a person sees the quiet intro and the loud chorus before they seek to them. Until the scan answers, the strip is a flat line, and a file that can't be scanned shows the flat line and plays or fails as it did before. The slider stays the control, so seeking by keyboard and with VoiceOver is unchanged.

What a reader learns from the new code, in `src/Scan.roc` and `logic/Wave.roc`:

- how a job walks a large input in chunks through a handle the host owns, so memory stays flat for a three-minute song and a three-hour recording alike. The export job it replaces took a string and answered a file, and Mandelbrot's jobs have no input but numbers;
- that the handle has no close call: the decoder goes when the job's last reference to it does, and when the job is stopped;
- how a job turns ten million samples into an answer sized for the picture, so little crosses back to the page;
- where the line between the platform and the app falls: decoding is the host's, because it is Core Audio's, and the peaks are a fold in `logic/` with properties of its own.

It still teaches what the export job taught: a task declared, registered and asked from an effect site, and its answer turned into writes. The numbered comment that teaches those steps moves from `src/Export.roc` to `src/Scan.roc`. Lyrics are untouched: the page reads a lyric file with its bounded read, as today (`examples/starter/src/Words.roc:150-160`). Music has one job, with real work in it.

`examples/starter/tests/star/correctness.roc` gains properties over `logic/Wave.roc`: for any samples and any way of cutting them into chunks, folding the chunks gives the peaks that folding the whole list gives; each bucket's peak is the largest magnitude among its samples and its mean level never exceeds its peak; the answer has the number of buckets asked for, for any length, a length of zero included. `perf.roc` folds 1,024 to 1,048,576 samples in chunks with `max_growth: Linear`, which would catch a list copied at every chunk.

Music gets a spec, `waveform.scm`: it drops `tests/fixtures/clicks.wav`, waits for the job, and probes the strip at a click and between two clicks. The contrived cases stay in `tests/apps/audio`. Music's README gains no section: the walkthrough is the how-to in the manual.

## Open questions

- Should a decoder seek? `AVAudioFile` allows it by setting `framePosition`. It would let a job scan one region, or let several jobs share one long file. Recommendation: leave it out until an app needs it; a second function is easy to add and a scan reads from the start.
- Should a job be able to ask for a sample rate? Recommendation: no. A waveform and a level don't need one, and it would bring `AVAudioConverter` into the catalog.
- Should the host compute the peaks itself? Accelerate's `vDSP_maxmgv` and `vDSP_measqv` are in the catalog and would be faster. Recommendation: no. The samples serve more than a waveform (loudness, beat detection, a visual of the app's own, sound sent on to a PCM stream), and arithmetic over them is the app's.
- A track's title, artist and artwork. The examples draft asks for them from a host effect. Recommendation: a separate issue once "Play local video in a view with AVPlayerLayer" has brought AVFoundation into the catalog, since its asset metadata reads every format the player plays.

## References

- Windows precedent: none for decoded samples in a job. `Audio.watch_waveform` (`platform/Audio.roc:130-143` in roc-native-windows) is a page subscription to at most 1,024 mono 8-bit samples of the playing signal about every 50 ms, which its media player draws as a scope (`examples/media-player/src/main.roc:389`, `:492`). Its decoder (`host/src/effects/audio/decode.rs`) feeds playback only, and `platform/AudioHost.roc` has `boxed!`, `open!` and `write!` for PCM output alone. The API here is shaped after its `PcmStream` so that it could be taken there.
- `examples/starter/src/Export.roc:17-34` (the scaffold's job today), `examples/starter/src/Player.roc:204-223` (the transport and its slider), `examples/starter/tests/fixtures/clicks.wav`.
- https://developer.apple.com/documentation/avfaudio/avaudiofile
- https://developer.apple.com/documentation/avfaudio/avaudiofile/init(forreading:commonformat:interleaved:)
- https://developer.apple.com/documentation/avfaudio/avaudiofile/read(into:framecount:)
- https://developer.apple.com/documentation/avfaudio/avaudiofile/close()
- https://developer.apple.com/documentation/avfaudio/avaudiopcmbuffer/floatchanneldata
