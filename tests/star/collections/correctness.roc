app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.ListWords
import star.Fuzz
import star.Star

target = Star.suite([
	Fuzz.target_with({
		name: "window-words",
		generator: Fuzz.map2(Fuzz.u64, Fuzz.u64, |start, count| { start, count: if (count == 0) 1 else count }),
		test: |window|
			if (valid(window)) Fuzz.keep else crash "A window failed to round trip or a malformed word was accepted",
		show: Str.inspect,
		examples: [Fuzz.example({ name: "first-window", revision: "1", make: || ListWords.first_window })],
	}),
])

valid = |window| {
	word = ListWords.window_word(window)
	ListWords.window_of(word) == Ok(window)
		and ["", "40", "40 0", "-1 10", "40 12 0", " 40 12", "4x 12", "40 1\t", "40 １２", "${word}x"].all(|bad| ListWords.window_of(bad) == Err(BadWindow))
}

expect valid(ListWords.first_window)
