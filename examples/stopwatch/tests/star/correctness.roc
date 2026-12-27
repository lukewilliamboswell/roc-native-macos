app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import logic.Clock
import logic.Countdown
import logic.Laps
import star.Fuzz
import star.Model
import star.Star

target = Star.suite([
	Model.explore_target({
		name: "countdown",
		machine: countdown,
		options: search,
		show_state: |clock| Str.inspect((clock.phase(), clock.remaining_ms(), clock.target_ms())),
		show_event: Str.inspect,
	}),
	lap_splits,
	duration_text,
	duration_numbers,
	clock_format,
	clock_short,
])

Event : [Start, Tick(U64), Pause, Resume, Repeat, Reset, SetTarget(U64)]

search = { depth: 12, key: |clock| (Countdown.phase(clock), clock.remaining_ms(), clock.target_ms()) }

## Explore the actual transitions across two positive targets, including
## early, exact and overshooting ticks, and a refused zero target.
countdown : Model.Machine(Countdown, Event)
countdown = {
	init: Countdown.idle(3),
	enabled: |_| [Start, Tick(0), Tick(1), Tick(3), Tick(6), Pause, Resume, Repeat, Reset, SetTarget(0), SetTarget(5)],
	step: |before, event| match event {
		Start => before.start()
		Tick(delta) => before.tick({ delta_ms: delta })
		Pause => before.pause()
		Resume => before.resume()
		Repeat => before.repeat()
		Reset => before.reset()
		SetTarget(ms) => before.set_target(ms)
	},
	rules: [
		Model.always("The target is positive and bounds the remaining duration.", |clock| clock.target_ms() > 0 and clock.remaining_ms() <= clock.target_ms()),
		Model.always("A countdown is finished exactly at zero.", |clock| (clock.phase() == Finished) == (clock.remaining_ms() == 0)),
		Model.step_always(
			"Only a running countdown consumes time, saturating at zero.",
			|{ before, event, after }|
				match event {
					Tick(ms) if before.phase() == Running =>
						after.remaining_ms() == before.remaining_ms() - ms.min(before.remaining_ms()) and after.target_ms() == before.target_ms()
					Tick(_) => after == before
					_ => Bool.True
				},
		),
		Model.step_always("Pause and resume preserve the remaining duration.", |{ before, event, after }|
			if (event == Pause or event == Resume) after.remaining_ms() == before.remaining_ms() else Bool.True),
		Model.sometimes("A timer can reach zero.", |clock| clock.phase() == Finished),
		Model.step_sometimes("Repeat restarts a finished timer at its original duration.", |{ before, event, after }|
			before.phase() == Finished and event == Repeat and after.phase() == Running and after.remaining_ms() == before.target_ms()),
	],
}

## The finite model must reach its goals and exhaust the reachable states.
expect Model.explore(countdown, search).verdict == Holds(Exhausted)

## With non-decreasing timestamps, all gaps sum to the final timestamp.
## Distinct gaps always give the shortest and longest visible labels.
lap_splits = Fuzz.target_with({
	name: "lap-splits",
	generator: Fuzz.list(Fuzz.u64_in(0, 60_000_000), 100),
	test: |raw| {
		times = raw.sort_by(|value| value)
		laps = Laps.splits(times)
		split_times = laps.map(|lap| lap.split_ms)
		fastest = laps.keep_if(|lap| lap.mark == Fastest)
		slowest = laps.keep_if(|lap| lap.mark == Slowest)
		min = split_times.min() ?? 0
		max = split_times.max() ?? 0
		if laps.len() == times.len()
			and laps.fold(0, |total, lap| total + lap.split_ms) == (times.last() ?? 0)
			and laps.map_with_index(|lap, index| lap.number == laps.len() - index).all(|valid| valid)
			and (
				if min == max {
					fastest.is_empty() and slowest.is_empty()
				} else {
					!fastest.is_empty() and !slowest.is_empty()
						and fastest.all(|lap| lap.split_ms == min)
						and slowest.all(|lap| lap.split_ms == max)
				}
			) {
			Fuzz.keep
		} else {
			crash "Lap splits or labels disagree with the ordered clock samples."
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "tied-extremes", revision: "1", make: || [0, 0, 10, 20] }),
	],
})

## Feed arbitrary text to each field independently. Any accepted input must
## consist of decimal digits, with or without spaces around them, and give the duration claimed by the result.
duration_text = Fuzz.target_with({
	name: "duration-text",
	generator: { minutes: Fuzz.str, seconds: Fuzz.str }.Fuzz,
	test: |fields| {
		valid = |{ minutes, seconds }| match Clock.parse_duration({ minutes, seconds }) {
			Err(_) => Bool.True
			Ok(ms) => {
				digits = |text| !text.is_empty() and text.to_utf8().all(|byte| byte >= '0' and byte <= '9')
				mins = U64.from_str(minutes.trim()) ?? U64.highest
				secs = U64.from_str(seconds.trim()) ?? U64.highest
				digits(minutes.trim()) and digits(seconds.trim()) and mins <= 999 and secs <= 59 and ms > 0 and ms == mins * 60_000 + secs * 1000
			}
		}
		if valid(fields) and valid({ minutes: "1", seconds: fields.seconds }) and valid({ minutes: fields.minutes, seconds: "1" }) {
			Fuzz.keep
		} else {
			crash "The duration parser accepted an invalid field."
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "unsigned-overflow", revision: "1", make: || { minutes: "18446744073709551616", seconds: "00" } }),
		Fuzz.example({ name: "negative", revision: "1", make: || { minutes: "1", seconds: "-01" } }),
		Fuzz.example({ name: "minus-zero", revision: "1", make: || { minutes: "-0", seconds: "" } }),
	],
})

## Cover plausible numeric edits densely, including both bounds, negatives
## and zero. Accepted fields must round-trip to the expected milliseconds.
duration_numbers = Fuzz.target_with({
	name: "duration-numbers",
	generator: { minutes: Fuzz.i64_in(-10, 1010), seconds: Fuzz.i64_in(-10, 70) }.Fuzz,
	test: |{ minutes, seconds }| {
		answer = Clock.parse_duration({ minutes: minutes.to_str(), seconds: seconds.to_str() })
		valid = minutes >= 0 and minutes <= 999 and seconds >= 0 and seconds <= 59 and (minutes > 0 or seconds > 0)
		if if valid {
			(answer == Ok((minutes * 60_000 + seconds * 1000).to_u64_wrap()))
		} else {
			answer.is_err()
		} {
			Fuzz.keep
		} else {
			crash "The duration parser disagrees with the numeric bounds."
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "empty-duration", revision: "1", make: || { minutes: 0, seconds: 0 } }),
		Fuzz.example({ name: "sixty-seconds", revision: "1", make: || { minutes: 0, seconds: 60 } }),
	],
})

## Read the formatted fields back and recover the original time truncated to hundredths.
clock_format = Fuzz.target_with({
	name: "clock-format",
	generator: Fuzz.u64_in(0, 60_000_000),
	test: |ms| {
		text = Clock.format(ms)
		valid = match text.split_on(":") {
			[minutes, tail] => match tail.split_on(".") {
				[seconds, centis] if seconds.to_utf8().len() == 2 and centis.to_utf8().len() == 2 =>
					match (U64.from_str(minutes), U64.from_str(seconds), U64.from_str(centis)) {
						(Ok(m), Ok(s), Ok(c)) => s < 60 and c < 100 and m * 60_000 + s * 1000 + c * 10 == ms - ms % 10
						_ => Bool.False
					}
				_ => Bool.False
			}
			_ => Bool.False
		}
		if valid {
			Fuzz.keep
		} else {
			crash "Clock text did not represent its input as m:ss.cc."
		}
	},
	show: Str.inspect,
	examples: [
		# Each side of a second and a minute, and more minutes than an hour has.
		Fuzz.example({ name: "zero", revision: "1", make: || 0 }),
		Fuzz.example({ name: "before-a-minute", revision: "1", make: || 59_999 }),
		Fuzz.example({ name: "a-minute", revision: "1", make: || 60_000 }),
		Fuzz.example({ name: "past-an-hour", revision: "1", make: || 3_661_019 }),
	],
})

## Read the short form back and recover the whole seconds.
clock_short = Fuzz.target_with({
	name: "clock-short",
	generator: Fuzz.u64_in(0, 60_000_000),
	test: |ms| {
		fields = Clock.short(ms).split_on(":")
		seconds = fields.fold(0.U64, |total, field| total * 60 + (U64.from_str(field) ?? 0))
		padded = fields.drop_first(1).all(|field| field.to_utf8().len() == 2)
		if seconds == ms // 1000 and padded and fields.len() == (if (ms < 3_600_000) 2 else 3) and fields.first() != Ok("") {
			Fuzz.keep
		} else {
			crash "Short clock text did not represent its input as m:ss or h:mm:ss."
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "before-an-hour", revision: "1", make: || 3_599_999 }),
		Fuzz.example({ name: "an-hour", revision: "1", make: || 3_600_000 }),
	],
})
