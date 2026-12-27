## Turn HTTP status, transport and decode results into messages the
## reader can act on. No host or clock is needed to test the wording.
Outcome := [].{
	Headers : List((Str, Str))
	Result : [Http({ status : U16, project : Str, headers : Headers }), Limit({ headers : Headers, signed_in : Bool }), Timeout, Network, Insecure, Failed, Refused, TooLarge, DiskFull, NotJson, NotReleases, Empty, Interrupted]

	## A download without Content-Length has no fraction to show. A known
	## empty body gets an empty bar, and samples never overfill a bar.
	download : U64, [Known(U64), Unknown] -> [Indeterminate, Determinate({ completed : U64, total : U64 })]
	download = |done, length| match length {
		Unknown => Indeterminate
		Known(0) => Determinate({ completed: 0, total: 1 })
		Known(total) => Determinate({ completed: if (done > total) total else done, total })
	}

	## Header names ignore ASCII case. Space around a field value is optional.
	find_header : Headers, Str -> Try(Str, [Missing])
	find_header = |headers, name| {
		lower = name.with_ascii_lowercased()
		for (key, value) in headers {
			if key.with_ascii_lowercased() == lower {
				return Ok(value.trim())
			}
		}
		Err(Missing)
	}

	## Only a 403 or 429 with no remaining requests uses the reset header.
	limited : U16, Headers -> Bool
	limited = |status, headers| (status == 403 or status == 429) and Outcome.find_header(headers, "x-ratelimit-remaining") == Ok("0")

	## GitHub gives the next reset in epoch seconds. Ignore stale or
	## implausible values. Round up so the suggested minute is safe to try.
	retry_time : Headers, U64 -> Str
	retry_time = |headers, now| {
		raw = Outcome.find_header(headers, "x-ratelimit-reset") ?? ""
		if raw.is_empty() or raw.count_utf8_bytes() > 12 or !raw.to_utf8().all(|b| b >= '0' and b <= '9') {
			return "soon"
		}
		reset = U64.from_str(raw) ?? 0
		if reset <= now or reset - now > 7200 {
			return "soon"
		}
		minutes = (reset + 59) // 60
		clock = minutes % 1440
		day = if (minutes // 1440 > now // 86_400) " tomorrow" else ""
		"at ${two(clock // 60)}:${two(clock % 60)} UTC${day}"
	}

	# tag::release-message[]
	## The same Retry button is available after every failed load.
	sentence : { status_or_error : Result, now_epoch_s : U64 } -> Str
	sentence = |{ status_or_error, now_epoch_s }|
		match status_or_error {
			Limit({ headers, signed_in: Bool.True }) => "GitHub’s request limit was reached. Try again ${Outcome.retry_time(headers, now_epoch_s)}."
			Limit({ headers, signed_in: Bool.False }) => "GitHub allows 60 requests an hour without signing in. Try again ${Outcome.retry_time(headers, now_epoch_s)}."
			Http({ status: 404, project, .. }) => "No repository named ${project}."
			Http({ status, headers, .. }) if Outcome.limited(status, headers) =>
				"GitHub allows 60 requests an hour without signing in. Try again ${Outcome.retry_time(headers, now_epoch_s)}."
			Http({ status, .. }) => "GitHub returned HTTP ${status.to_str()}, so check the project name or try again later."
			Timeout => "GitHub did not answer in 10 seconds."
			Network => "Could not reach GitHub, so check your connection and try again."
			Insecure => "This Mac could not make a secure connection to GitHub, so check its date and time, or try another network."
			Failed => "The request to GitHub failed, so try again later."
			Refused => "Too many requests are in progress, so try again shortly."
			TooLarge => "This list of releases is too long to read."
			DiskFull => "The disk is full, so make room and try again."
			NotJson | NotReleases => "This is not a list of releases."
			Empty => "This project has no releases yet."
			Interrupted => "Reading the release notes was interrupted, so try again."
		}
	# end::release-message[]
}

two : U64 -> Str
two = |n| if (n < 10) "0${n.to_str()}" else n.to_str()

## The Dock bar follows only a known length, never a guessed one.
expect Outcome.download(7, Unknown) == Indeterminate
	and Outcome.download(7, Known(10)) == Determinate({ completed: 7, total: 10 })
	and Outcome.download(7, Known(2)) == Determinate({ completed: 2, total: 2 })
	and Outcome.download(7, Known(0)) == Determinate({ completed: 0, total: 1 })

## A reset partway through a minute waits until the following minute.
expect {
	headers = [("X-RateLimit-Remaining", " 0"), ("x-ratelimit-reset", "52320")]
	Outcome.limited(403, headers) and Outcome.limited(429, headers) and !Outcome.limited(500, headers)
		and !Outcome.limited(403, [])
		and Outcome.retry_time(headers, 52000) == "at 14:32 UTC"
		and Outcome.retry_time([("X-RATELIMIT-RESET", "86399")], 86000) == "at 00:00 UTC tomorrow"
}

## Reject past timestamps, absent values, overflow, and non-decimal values.
expect ["", " ", "0", "40", "41", "+55", "60.5", "60_", "xyz", "18446744073709551615", "9999999"].all(|raw| Outcome.retry_time([("X-RateLimit-Reset", raw)], 41) == "soon")

## An epoch outside the accepted header range cannot produce a stale time.
expect Outcome.retry_time([("x-ratelimit-reset", "5908722711110177151")], 5908722711110177150) == "soon"

## An ordinary forbidden response must not be reported as a rate limit.
expect Outcome.sentence({ status_or_error: Http({ status: 403, project: "user/repo", headers: [] }), now_epoch_s: 0 }).contains("HTTP 403")
