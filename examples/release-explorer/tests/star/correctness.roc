app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import logic.Release
import logic.Repo
import logic.Outcome
import star.Star
import star.Fuzz

## Check both sides of the API boundary without making a request.
target = Star.suite([arbitrary_body, round_trip, names, replies, limits, progress])

## Check all transfer sizes, including an empty body and a short estimate.
progress = Fuzz.target_with({
	name: "download-progress",
	generator: { done: Fuzz.u64, length: Fuzz.u64 }.Fuzz,
	test: |input| {
		if Outcome.download(input.done, Unknown) != Indeterminate {
			crash "An unknown download length gave a percentage."
		}
		match Outcome.download(input.done, Known(input.length)) {
			Determinate({ completed, total }) => {
				limit = if (input.length == 0) 1 else input.length
				expected = if (input.length < input.done) input.length else input.done
				if (total == limit and completed == expected and completed <= total) Fuzz.keep else crash "The download bar left its byte range."
			}
			Indeterminate => crash "A known length did not produce a download bar."
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "empty", revision: "1", make: || { done: 5, length: 0 } }),
		Fuzz.example({ name: "overrun", revision: "1", make: || { done: 18446744073709551615, length: 1 } }),
	],
})

## Any UTF-8 body gives either a stable list or a typed error.
arbitrary_body = Fuzz.target_with({
	name: "response-body",
	generator: Fuzz.str,
	test: |text| match Release.decode(text) {
		Err(NotJson) | Err(NotReleases) => Fuzz.keep
		Ok(items) => if (Release.decode(Release.encode(items)) == Ok(items)) Fuzz.keep else crash "Decoded page changed on re-encoding."
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "surrogate", revision: "1", make: || "[{\"tag_name\":\"\\ud83d\\ude80\",\"id\":1}]" })],
})

## Distinct IDs and array positions distinguish even identical names.
round_trip = Fuzz.target_with({
	name: "release-round-trip",
	generator: Fuzz.list(Fuzz.str, 12),
	test: |notes| {
		items = notes.map_with_index(
			|body, i| Release.{
				id: i,
				tag_name: "v${i.to_str()}",
				name: "Release ${i.to_str()}",
				published_at: "2026-01-01",
				status: if (i % 2 == 0) Stable else Prerelease,
				body,
				page: "https://example.com/${i.to_str()}",
				assets: [{ name: "a-${body}", size_bytes: i, download_url: "https://example.com/bundle", content_type: "application/zip" }],
			},
		)
		if (Release.decode(Release.encode(items)) == Ok(items)) Fuzz.keep else crash "Release worker fields did not round trip."
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "controls", revision: "1", make: || ["🎵", "a\nb", "\\\"", "\u(0000)"] })],
})

## Use a separate character whitelist to check accepted URL segments.
component : Str, Str -> Bool
component = |s, allowed| {
	bytes = allowed.to_utf8()
	s.to_utf8().all(|b| bytes.contains(b))
}

valid : Str -> Bool
valid = |text| match text.split_on("/") {
	[owner, name] => {
		common = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-"
		!owner.is_empty() and owner.count_utf8_bytes() <= 39 and !owner.starts_with("-") and !owner.ends_with("-") and component(owner, common)
			and !name.is_empty() and name.count_utf8_bytes() <= 100 and name != "." and name != ".." and component(name, "${common}._")
	}
	_ => Bool.False
}

names = Fuzz.target_with({
	name: "repository-url",
	generator: { a: Fuzz.str, b: Fuzz.str }.Fuzz,
	test: |{ a, b }| {
		for text in [a, "${a}/${b}", "owner/${b}", "${a}/app"] {
			match Repo.parse(text) {
				Ok(project) => if !valid(text) or project.to_url() != "https://api.github.com/repos/${text}/releases" {
					crash "Invalid repository URL."
				}
				Err(_) => if valid(text) {
					crash "Valid repository rejected."
				}
			}
		}
		Fuzz.keep
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "dots", revision: "1", make: || { a: "roc-lang", b: ".." } }), Fuzz.example({ name: "lengths", revision: "1", make: || { a: Str.repeat("a", 39), b: Str.repeat("b", 100) } })],
})

## Every status and failure kind has a message suitable for the window.
replies = Fuzz.target_with({
	name: "outcome",
	generator: Fuzz.u64_in(100, 599),
	test: |seed| {
		n = if (seed >= 100 and seed < 600) seed else 100 + seed % 500
		problems : List(Outcome.Result)
		problems = [Http({ status: n.to_u16_wrap(), project: "sample/notes", headers: [] }), Timeout, Network, Insecure, Failed, Refused, TooLarge, DiskFull, Interrupted, NotJson, NotReleases, Empty, Limit({ headers: [], signed_in: Bool.True })]
		for problem in problems {
			text = Outcome.sentence({ status_or_error: problem, now_epoch_s: 0 })
			if text.is_empty() or !text.ends_with(".") or ["Err(", "Ok(", "{", "}", "Network(", "Timeout("].any(|piece| text.contains(piece)) {
				crash "A failure was not explained in words."
			}
		}
		Fuzz.keep
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "not-found", revision: "1", make: || 404 })],
})

## Check the rendered day and minute against epoch seconds, including midnight.
limits = Fuzz.target_with({
	name: "retry-time",
	generator: { now: Fuzz.u64_in(0, 86399), delta: Fuzz.u64_in(0, 7201), malformed: Fuzz.str }.Fuzz,
	test: |seed| {
		# Corpus mutations may supply any U64, including values outside the generator.
		now = seed.now % 86400
		delta = seed.delta % 7202
		malformed = seed.malformed
		reset = now + delta
		tell = |raw| Outcome.retry_time([("X-RateLimit-Reset", raw)], now)
		if tell("x${malformed}") != "soon" or tell(now.to_str()) != "soon" {
			crash "Invalid reset time accepted."
		}
		word = tell(reset.to_str())
		if delta == 0 or delta > 7200 {
			if word != "soon" {
				crash "Implausible reset time."
			}
		} else {
			hour = U64.from_str(Str.from_utf8_lossy(word.to_utf8().sublist({ start: 3, len: 2 }))) ?? 24
			minute = U64.from_str(Str.from_utf8_lossy(word.to_utf8().sublist({ start: 6, len: 2 }))) ?? 60
			at = (if (word.ends_with("tomorrow")) 86400 else 0) + hour * 3600 + minute * 60
			if hour >= 24 or minute >= 60 or at < reset or at >= reset + 60 {
				crash "Displayed time is not the next usable minute."
			}
		}
		Fuzz.keep
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "midnight", revision: "1", make: || { now: 86398, delta: 1, malformed: "-5" } })],
})
