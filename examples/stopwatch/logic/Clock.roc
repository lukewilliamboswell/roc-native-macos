## Display elapsed time and turn duration fields into milliseconds.
Clock := [].{

	## Display milliseconds as minutes, seconds and hundredths.
	format : U64 -> Str
	format = |ms| {
		centis = (ms // 10) % 100
		seconds = (ms // 1000) % 60
		minutes = ms // 60000
		pad = |n| if (n < 10) "0${n.to_str()}" else n.to_str()
		"${minutes.to_str()}:${pad(seconds)}.${pad(centis)}"
	}

	## Display whole seconds as M:SS, or H:MM:SS from an hour on. The menu bar has
	## little room, and hundredths of a second would never stand still there.
	short : U64 -> Str
	short = |ms| {
		seconds = ms // 1000
		pad = |n| if (n < 10) "0${n.to_str()}" else n.to_str()
		(hours, minutes) = (seconds // 3600, (seconds // 60) % 60)
		tail = pad(seconds % 60)
		if (hours == 0) "${minutes.to_str()}:${tail}" else "${hours.to_str()}:${pad(minutes)}:${tail}"
	}

	## Why the duration was refused.
	Problem : [Empty, NonNumeric(Str), Negative, SecondsOutOfRange, ZeroDuration, Overflow]

	## Accept decimal minutes and seconds for a duration from 0:01 to 999:59.
	parse_duration : { minutes : Str, seconds : Str } -> Try(U64, Problem)
	parse_duration = |{ minutes, seconds }| {
		mins = unsigned(minutes)?
		secs = unsigned(seconds)?
		if mins > 999 {
			Err(Overflow)
		} else if secs >= 60 {
			Err(SecondsOutOfRange)
		} else if mins == 0 and secs == 0 {
			Err(ZeroDuration)
		} else {
			Ok(mins * 60000 + secs * 1000)
		}
	}

	unsigned : Str -> Try(U64, Problem)
	unsigned = |text| {
		digits = |s| s.to_utf8().all(|byte| byte >= '0' and byte <= '9')
		if text.is_empty() {
			Err(Empty)
		} else if text.starts_with("-") and !text.drop_prefix("-").is_empty() and digits(text.drop_prefix("-")) {
			Err(Negative)
		} else if !digits(text) {
			Err(NonNumeric(text))
		} else {
			U64.from_str(text).map_err(|_| Overflow)
		}
	}

	## The most recent accepted timestamp for a running clock.
	LastSample : [Waiting, At(I64)]

	## The first sample sets the baseline. For later samples, keep the
	## previous timestamp until time moves past it. The positive difference
	## fits exactly in unsigned milliseconds, even across signed endpoints.
	advance : LastSample, I64 -> [Ignored, Sampled(U64)]
	advance = |last, at| match last {
		Waiting => Sampled(0)
		At(previous) if at > previous => Sampled(at.minus_wrap(previous).to_u64_wrap())
		At(_) => Ignored
	}

}

## Formatting keeps seconds and centiseconds at two decimal places.
expect Clock.format(83_456) == "1:23.45" and Clock.format(600_004) == "10:00.00"

## The short form drops the part of a second, and has hours only when it needs them.
expect Clock.short(999) == "0:00" and Clock.short(59 * 60_000 + 59_999) == "59:59" and Clock.short(3_723_000) == "1:02:03"

## A sample at the high-water mark or below adds nothing. A new sample
## above it adds only the new time.
expect {
	result = [1000, 2000, 1500, 2000, 2500].fold(
		{ last: Waiting, elapsed: 0.U64 },
		|reading, at|
			match Clock.advance(reading.last, at) {
				Ignored => reading
				Sampled(delta) => { last: At(at), elapsed: reading.elapsed + delta }
			},
	)
	result == { last: At(2500), elapsed: 1500 }
}

## The signed clock spans the full range of unsigned elapsed milliseconds.
expect Clock.advance(At(I64.lowest), I64.highest) == Sampled(U64.highest)

## The duration parser enforces both ends of each field and the whole string.
expect {
	Clock.parse_duration({ minutes: "999", seconds: "59" }) == Ok(59_999_000)
		and Clock.parse_duration({ minutes: "0", seconds: "01" }) == Ok(1000)
		and Clock.parse_duration({ minutes: "0", seconds: "00" }) == Err(ZeroDuration)
		and Clock.parse_duration({ minutes: "-1", seconds: "0" }) == Err(Negative)
		and Clock.parse_duration({ minutes: "1", seconds: "" }) == Err(Empty)
		and Clock.parse_duration({ minutes: "0", seconds: "60" }) == Err(SecondsOutOfRange)
		and Clock.parse_duration({ minutes: "1000", seconds: "0" }) == Err(Overflow)
		and Clock.parse_duration({ minutes: "18446744073709551616", seconds: "0" }) == Err(Overflow)
		and Clock.parse_duration({ minutes: "1", seconds: "90 seconds" }) == Err(NonNumeric("90 seconds"))
		and Clock.parse_duration({ minutes: " 1", seconds: "0" }) == Err(NonNumeric(" 1"))
}
