import engine.EngineHost
import ServiceWire
import FileInternal
import Engine

## One local audio file played natively: a transport, a 10-band EQ and
## opt-in measurements of the signal (docs/services.adoc, "Audio").
##
## The platform supplies a native playback service. An app that plays audio
##
## - sends commands with `Audio.send(cmd)` from an effect plan (for a
##   user's action, that of an outbox with `Engine.on_post`);
## - follows `Audio.events()` for what happened (a source loaded, failed
##   or played to its end), `Audio.status({ every_ms })` for where playback
##   stands, and `Audio.analysis({ every_ms })` for measurements, each from
##   an `Engine.watch` site. Measuring runs only while a subscription (or a
##   native drawing surface) holds it.
##
## Times are milliseconds on the source's own timeline: `position_ms` is
## where playback has rendered to (what is heard is `latency_ms` behind it).
Audio := [].{

	## What the session is told, in the order the app sends it. A command
	## takes effect before any later one: a seek after a load seeks the new
	## source, and a load replaces the source and everything scheduled for
	## the old one.
	##
	## - `Load({ track, file })`: open the whole file (a slice of one is
	##   `Failed(Unsupported(…))`) and stop at its start. `track` is the
	##   app's own name for it, which every event and status carries. The
	##   session holds the file while it is loaded, whatever the app does with
	##   the handle.
	## - `LoadAsset({ track, path })`: open a file the app ships in its
	##   `assets/` (`"song.mp3"`, `"music/intro.m4a"`), found as
	##   `Ui.asset_image` finds an image, and stop at its start, as `Load`
	##   does, with the same events. A path that leaves `assets/`, or names
	##   nothing there, is `Failed(Unsupported(…))`. It holds no file handle,
	##   so it does not count against the app's 64.
	## - `Play`: play from where playback stands (from the start after it
	##   ended). `Resume`: continue after `Pause`, and nothing otherwise.
	## - `Pause`: hold the playhead. `Stop`: let go of what is scheduled and
	##   go back to the start.
	## - `Seek(ms)`: move the playhead, clamped to the duration. Playing
	##   goes on playing, paused stays paused, and stopped stays stopped.
	## - `Volume(v)`: the output volume, 0 to 1. It comes after the EQ and
	##   the measurements, so it changes neither.
	## - `Gain({ band, db })`: the gain of EQ band `band` (0 to 9, see
	##   `band_centres_hz`), -12 to +12 dB. `Preamp(db)`: the gain before the
	##   bands, -24 to +12 dB. `Process(Bypassed)`: the unprocessed signal at
	##   the same volume, keeping the settings for `Process(Equalized)`. `Flat`:
	##   every band and the preamp to 0 dB.
	## - `VisualOffset(ms)`: show the measurements a drawing surface reads
	##   (and `analysis` sends) `ms` milliseconds later than the sound they
	##   measure, -500 to +500: positive when the picture leads what the
	##   listener hears, negative when it trails. The session already allows
	##   for the output's reported latency; this is for what an output does
	##   not report (a Bluetooth speaker, a TV), so an app keeps one per
	##   `Status.output`, and sends it when the output changes.
	## - `Close`: stop, and let go of the file and the audio engine.
	##
	## A value out of range is clamped (status reports what applies), a value
	## that is not a number is ignored, and a band other than 0 to 9 is a
	## fatal error of the host.
	Command : [
		Load({ track : U64, file : Engine.File }),
		LoadAsset({ track : U64, path : Str }),
		Play,
		Resume,
		Pause,
		Stop,
		Seek(U64),
		Volume(F32),
		Gain({ band : U8, db : F32 }),
		Preamp(F32),
		Process(Processing),
		Flat,
		VisualOffset(F32),
		Close,
	]

	## Why a source does not play, each recoverable. Load another, or after
	## `Output` send `Play` to try again.
	##
	## - `Unsupported(why)`: a format the decoder does not play, or a slice
	##   of a file rather than a whole one.
	## - `Corrupt(why)`: the file is not the audio it claims to be.
	## - `Unreadable(why)`: the file was changed or deleted after the app got
	##   it. A file that only has a new name still opens.
	## - `Output(why)`: the audio output could not start. The file stays
	##   loaded and is `Stopped` where playback would have begun.
	Error : [Unsupported(Str), Corrupt(Str), Unreadable(Str), Output(Str)]

	## A source that opened: its length in milliseconds and in frames at its
	## own sample rate, and its channel count.
	Loaded : { track : U64, duration_ms : U64, frames : U64, sample_rate : U32, channels : U32 }

	## What happened, in order. `Ended` is natural completion, once per
	## start: a seek, a stop or a new load first discards any completion of
	## what came before, so an `Ended` always names the current source.
	Event : [Loaded(Loaded), Failed({ track : U64, error : Error }), Ended({ track : U64 })]

	## The transport:
	##
	## - `Idle`: nothing is loaded, also after `Close` and after a file that
	##   did not open.
	## - `Loading`: the file opens, or the audio output starts. `Play`,
	##   `Resume`, `Pause`, `Stop` and `Seek` wait for it, in order.
	## - `Stopped`, `Playing`, `Paused` and `Ended`: a file is loaded. When
	##   macOS stops the output, as it does when another device has another
	##   sample rate or channel count, playback is `Paused` where it was, and
	##   `Play` goes on with the output there is.
	State : [Idle, Loading, Stopped, Playing, Paused, Ended]

	## Whether the sound goes through the EQ, or past it with its settings kept.
	Processing : [Equalized, Bypassed]

	## The EQ as it applies: `gains_db` has one gain per band of
	## `band_centres_hz`, in order.
	Eq : { processing : Processing, preamp_db : F32, gains_db : List(F32) }

	## Where playback stands: sent when it subscribes, on every change, and
	## every `every_ms` while playing. Only the newest waits while the app is
	## busy. `latency_ms` is how long after its render a sample is heard (the
	## output's reported latency), which the measurements a surface reads
	## already allow for, and `visual_offset_ms` the `VisualOffset` that
	## applies. `output` is the device playing (its name, and its UID, which
	## stays the same across launches), both empty while no output runs
	## or under a spec's manual clock.
	## `generation` changes with every load, seek, stop and restart: a
	## drawing surface's `reset` signal, so its trails start again.
	Status : { track : U64, generation : U64, state : State, position_ms : U64, duration_ms : U64, volume : F32, latency_ms : F32, visual_offset_ms : F32, output : Output, eq : Eq }

	## An output device: its name, as the Sound settings show it, and its
	## Core Audio UID.
	Output : { name : Str, uid : Str }

	## One measurement of a 2048-sample window (43 ms at 48 kHz) of the
	## signal after the EQ and before the volume, the window nearest the
	## playhead, at most every `every_ms`, newest only.
	##
	## - `at_ms`: the window's centre on the source timeline.
	## - `rms_db`: the mean-square level, channel powers averaged, in dBFS
	##   (a full-scale sine reads -3); `peak_db`: the largest sample. Silence
	##   reads -120, the floor, never infinity.
	## - `bands_db`: the energy in each of the 24 bands of `band_edges_hz`
	##   (Hann window, 2048-point FFT, channel powers averaged), in dB
	##   relative to a full-scale sine whose energy is all in one band.
	## - `envelope`: the window's mono signal as 32 min/max pairs, -1 to 1.
	##
	## A seek, a stop or a new source discards the old measurements; paused
	## and ended sources send none until playback moves again.
	Snapshot : { track : U64, at_ms : F64, rms_db : F32, peak_db : F32, bands_db : List(F32), envelope : { min : List(F32), max : List(F32) } }

	## A subscription may be refused, or receive a malformed frame.
	AudioError : [Refused, Malformed]

	## A command for an effect plan. The service carries any file handle
	## separately from the command bytes.
	send : Command -> Engine.Ask(output, error)
	send = |command| Engine.command(EngineHost.service_command(encode(command)))

	## Session events, in order, for as long as the site lives.
	events : () -> Engine.Ask(Event, AudioError)
	events = || subscribe(341, [], read_event)

	## The transport's status, now and at least every `every_ms` (16 to
	## 60000) while playing.
	status : { every_ms : U32 } -> Engine.Ask(Status, AudioError)
	status = |p| subscribe(342, ServiceWire.put_u32([], p.every_ms), read_status)

	## Measurements while playing, at most every `every_ms` (16 to 60000).
	## The first subscription turns measuring on, and the last turns it off.
	analysis : { every_ms : U32 } -> Engine.Ask(Snapshot, AudioError)
	analysis = |p| subscribe(343, ServiceWire.put_u32([], p.every_ms), read_snapshot)

	## The EQ bands' centre frequencies in Hz, one octave wide each. A band
	## whose centre is above 45% of the source's sample rate (16 kHz for a
	## source below 35.6 kHz) is bypassed, keeping its gain.
	band_centres_hz : List(F32)
	band_centres_hz = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]

	## The 25 edges in Hz of the measurements' 24 bands, logarithmically
	## spaced from 40 Hz to 16 kHz: band `i` runs from edge `i` to edge
	## `i + 1`. A band above half the source's sample rate reads -120.
	band_edges_hz : List(F64)
	band_edges_hz = (0.U64).until(25).fold([], |edges, i| edges.append(40 * (400.F64).pow(i.to_f64() / 24)))
}

## The ports themselves, as the host serves them (`host/audio/Audio.swift`).
## Audio.swift reads the command byte followed by its fixed operands.
encode : Audio.Command -> { kind : U16, payload : List(U8), handles : List(EngineHost.HostHandle) }
encode = |command| {
	payload = match command {
		Load({ track, file }) => {
			range = FileInternal.file_range(file)
			body = ServiceWire.put_u64(ServiceWire.put_u64(ServiceWire.put_u64([0], track), range.start), range.len)
			return { kind: 340, payload: body, handles: [range.handle] }
		}
		LoadAsset({ track, path }) => ServiceWire.put_str(ServiceWire.put_u64([1], track), path)
		Play => [2]
		Resume => [3]
		Pause => [4]
		Stop => [5]
		Seek(ms) => ServiceWire.put_u64([6], ms)
		Volume(v) => ServiceWire.put_u32([7], v.to_bits())
		Gain({ band, db }) => ServiceWire.put_u32([8, band], db.to_bits())
		Preamp(db) => ServiceWire.put_u32([9], db.to_bits())
		Process(Equalized) => [10, 0]
		Process(Bypassed) => [10, 1]
		Flat => [11]
		VisualOffset(ms) => ServiceWire.put_u32([12], ms.to_bits())
		Close => [13]
	}
	{ kind: 340, payload, handles: [] }
}

subscribe : U16, List(U8), (List(U8) -> Try(a, Audio.AudioError)) -> Engine.Ask(a, Audio.AudioError)
subscribe = |kind, payload, read| EngineHost.service_ask(
	{
		kind,
		payload,
		handles: [],
		policy: { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: Subscription, exclusive: 0 },
		local_refusal: None,
	},
	|result| match result {
		Answered({ tag, payload: bytes, handles: [] }) if tag == kind => read(bytes)
		Refused | Answered({ tag: 253, payload: [], handles: [] }) => Err(Refused)
		_ => Err(Malformed)
	},
)

read_event : List(U8) -> Try(Audio.Event, Audio.AudioError)
read_event = |bytes| {
	track = ServiceWire.get_u64(bytes, 1) ? |_| Malformed
	match bytes.get(0) {
		Ok(0) if bytes.len() == 33 => {
			duration_ms = ServiceWire.get_u64(bytes, 9) ? |_| Malformed
			frames = ServiceWire.get_u64(bytes, 17) ? |_| Malformed
			sample_rate = ServiceWire.get_u32(bytes, 25) ? |_| Malformed
			channels = ServiceWire.get_u32(bytes, 29) ? |_| Malformed
			Ok(Loaded({ track, duration_ms, frames, sample_rate, channels }))
		}
		Ok(1) => {
			(why, end) = ServiceWire.get_str(bytes, 10) ? |_| Malformed
			if end != bytes.len() {
				return Err(Malformed)
			}
			error = match bytes.get(9) {
				Ok(0) => Unsupported(why)
				Ok(1) => Corrupt(why)
				Ok(2) => Output(why)
				Ok(3) => Unreadable(why)
				_ => return Err(Malformed)
			}
			Ok(Failed({ track, error }))
		}
		Ok(2) if bytes.len() == 9 => Ok(Ended({ track: track }))
		_ => Err(Malformed)
	}
}

## Audio samples, times and gains keep their IEEE 754 bit patterns.
get_float : List(U8), U64 -> Try(F32, Audio.AudioError)
get_float = |bytes, at| Ok(F32.from_bits(ServiceWire.get_u32(bytes, at) ? |_| Malformed))

get_floats : List(U8), U64, U64 -> Try(List(F32), Audio.AudioError)
get_floats = |bytes, start, count| {
	var $values = List.with_capacity(count)
	# TODO(range-loop)
	while $values.len() < count {
		$values = $values.append(get_float(bytes, start + $values.len() * 4)?)
	}
	Ok($values)
}

## Ten EQ gains follow the fixed transport fields. The two device names
## are the only variable-length fields.
read_status : List(U8) -> Try(Audio.Status, Audio.AudioError)
read_status = |bytes| {
	track = ServiceWire.get_u64(bytes, 0) ? |_| Malformed
	generation = ServiceWire.get_u64(bytes, 8) ? |_| Malformed
	state = match bytes.get(16) {
		Ok(0) => Idle
		Ok(1) => Loading
		Ok(2) => Stopped
		Ok(3) => Playing
		Ok(4) => Paused
		Ok(5) => Ended
		_ => return Err(Malformed)
	}
	position_ms = ServiceWire.get_u64(bytes, 17) ? |_| Malformed
	duration_ms = ServiceWire.get_u64(bytes, 25) ? |_| Malformed
	volume = get_float(bytes, 33)?
	latency_ms = get_float(bytes, 37)?
	visual_offset_ms = get_float(bytes, 41)?
	processing = match bytes.get(45) {
		Ok(0) => Equalized
		Ok(1) => Bypassed
		_ => return Err(Malformed)
	}
	preamp_db = get_float(bytes, 46)?
	gains_db = get_floats(bytes, 50, 10)?
	(name, next) = ServiceWire.get_str(bytes, 90) ? |_| Malformed
	(uid, end) = ServiceWire.get_str(bytes, next) ? |_| Malformed
	if end != bytes.len() {
		return Err(Malformed)
	}
	Ok({ track, generation, state, position_ms, duration_ms, volume, latency_ms, visual_offset_ms, output: { name, uid }, eq: { processing, preamp_db, gains_db } })
}

## A window has 24 bands and 32 points on each edge of its envelope.
read_snapshot : List(U8) -> Try(Audio.Snapshot, Audio.AudioError)
read_snapshot = |bytes| {
	if bytes.len() != 376 {
		return Err(Malformed)
	}
	track = ServiceWire.get_u64(bytes, 0) ? |_| Malformed
	at_ms = F64.from_bits(ServiceWire.get_u64(bytes, 8) ? |_| Malformed)
	rms_db = get_float(bytes, 16)?
	peak_db = get_float(bytes, 20)?
	bands_db = get_floats(bytes, 24, 24)?
	min = get_floats(bytes, 120, 32)?
	max = get_floats(bytes, 248, 32)?
	Ok({ track, at_ms, rms_db, peak_db, bands_db, envelope: { min, max } })
}

expect {
	[encode(Seek(1500)).payload, encode(Play).payload, encode(Gain({ band: 3, db: -12 })).payload, encode(Process(Bypassed)).payload, encode(Process(Equalized)).payload, encode(LoadAsset({ track: 2, path: "a" })).payload]
		== [[6, 220, 5, 0, 0, 0, 0, 0, 0], [2], [8, 3, 0, 0, 64, 193], [10, 1], [10, 0], [1, 2, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 97]]
}

expect {
	ended = ServiceWire.put_u64([2], 7)
	failed_as = |code| ServiceWire.put_str(ServiceWire.put_u64([1], 7).append(code), "bad header")
	failed = failed_as(1)
	read_event(ended) == Ok(Ended({ track: 7 })) and read_event(failed) == Ok(Failed({ track: 7, error: Corrupt("bad header") })) and read_event(failed_as(3)) == Ok(Failed({ track: 7, error: Unreadable("bad header") })) and read_event(failed_as(4)) == Err(Malformed) and read_event(ended.append(0)) == Err(Malformed) and read_event(failed.drop_last(1)) == Err(Malformed)
}

expect {
	header = ServiceWire.put_u64(ServiceWire.put_u64([], 7), 8).append(3)
	fixed = ServiceWire.put_u32(ServiceWire.put_u64(ServiceWire.put_u64(header, 100), 1000), (0.5.F32).to_bits())
	status = ServiceWire.put_str(ServiceWire.put_str(fixed.concat(List.repeat(0, 53)), "Écoute"), "uid")
	match read_status(status) {
		Ok(s) => s.track == 7 and s.generation == 8 and s.state == Playing and s.volume == 0.5 and s.eq.gains_db.len() == 10 and s.output == { name: "Écoute", uid: "uid" } and read_status(status.append(0)).is_err()
		Err(_) => Bool.False
	}
}

expect {
	bytes = ServiceWire.put_u64(ServiceWire.put_u64([], 9), (0.125.F64).to_bits()).concat(List.repeat(0, 360))
	match read_snapshot(bytes) {
		Ok(s) => s.track == 9 and s.at_ms == 0.125 and s.bands_db.len() == 24 and s.envelope.min.len() == 32 and s.envelope.max.len() == 32 and read_snapshot(bytes.drop_last(1)).is_err()
		Err(_) => Bool.False
	}
}

expect {
	edges = Audio.band_edges_hz
	(edges.len(), (edges.first() ?? 0).to_str(), (edges.last() ?? 0) > 15999 and (edges.last() ?? 0) < 16001) == (25, "40", Bool.True)
}
