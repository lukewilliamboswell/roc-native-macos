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

	## Why the duration was refused, and by which field.
	Problem : [Empty(Field), NotWhole(Field), OutOfRange(Field), ZeroDuration]

	Field : [Minutes, Seconds]

	## What the person can do about it.
	explain : Problem -> Str
	explain = |problem| match problem {
		Empty(Minutes) => "Enter the minutes."
		Empty(Seconds) => "Enter the seconds."
		NotWhole(Minutes) => "Write the minutes as a whole number."
		NotWhole(Seconds) => "Write the seconds as a whole number."
		OutOfRange(Minutes) => "Enter 0 to 999 minutes."
		OutOfRange(Seconds) => "Enter 0 to 59 seconds."
		ZeroDuration => "Set at least 1 second."
	}

	## Accept decimal minutes and seconds for a duration from 0:01 to 999:59.
	## Spaces around a number don't matter. One with a minus is out of range, "-0" too.
	parse_duration : { minutes : Str, seconds : Str } -> Try(U64, Problem)
	parse_duration = |{ minutes, seconds }| {
		mins = whole(minutes, Minutes, 999)?
		secs = whole(seconds, Seconds, 59)?
		if (mins == 0 and secs == 0) Err(ZeroDuration) else Ok(mins * 60000 + secs * 1000)
	}

	whole : Str, Field, U64 -> Try(U64, Problem)
	whole = |typed, field, most| {
		text = typed.trim()
		digits = text.drop_prefix("-")
		if text.is_empty() {
			Err(Empty(field))
		} else if digits.is_empty() or !digits.to_utf8().all(|byte| byte >= '0' and byte <= '9') {
			Err(NotWhole(field))
		} else {
			match U64.from_str(text) {
				Ok(value) if value <= most and digits == text => Ok(value)
				_ => Err(OutOfRange(field))
			}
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
		and Clock.parse_duration({ minutes: "-1", seconds: "0" }) == Err(OutOfRange(Minutes))
		and Clock.parse_duration({ minutes: "-0", seconds: "1" }) == Err(OutOfRange(Minutes))
		and Clock.parse_duration({ minutes: "1", seconds: "" }) == Err(Empty(Seconds))
		and Clock.parse_duration({ minutes: "0", seconds: "60" }) == Err(OutOfRange(Seconds))
		and Clock.parse_duration({ minutes: "1000", seconds: "0" }) == Err(OutOfRange(Minutes))
		and Clock.parse_duration({ minutes: "18446744073709551616", seconds: "0" }) == Err(OutOfRange(Minutes))
		and Clock.parse_duration({ minutes: "1", seconds: "90 seconds" }) == Err(NotWhole(Seconds))
		and Clock.parse_duration({ minutes: " 1", seconds: "0 " }) == Ok(60_000)
		and Clock.parse_duration({ minutes: "1 0", seconds: "0" }) == Err(NotWhole(Minutes))
		and Clock.parse_duration({ minutes: "  ", seconds: "0" }) == Err(Empty(Minutes))
}
