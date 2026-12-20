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
	Fuzz.target_with({
		name: "split-words",
		generator: Fuzz.str,
		test: |word| if (valid_split(word)) Fuzz.keep else crash "A split word changed meaning",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "expanded", revision: "1", make: || "expanded" }),
			Fuzz.example({ name: "primary-hidden", revision: "1", make: || "first" }),
			Fuzz.example({ name: "secondary-hidden", revision: "1", make: || "second" }),
			Fuzz.example({ name: "trailing-space", revision: "1", make: || "second " }),
		],
	}),
])

valid = |window| {
	word = ListWords.window_word(window)
	ListWords.window_of(word) == Ok(window)
		and ["", "40", "40 0", "-1 10", "40 12 0", " 40 12", "4x 12", "40 1\t", "40 １２", "${word}x"].all(|bad| ListWords.window_of(bad) == Err(BadWindow))
}

expect valid(ListWords.first_window)

## Check the exact native spellings, including unrecognised event payloads.
valid_split = |word| {
	decoded = match word {
		"expanded" => Ok(Expanded)
		"first" => Ok(FirstCollapsed)
		"second" => Ok(SecondCollapsed)
		_ => Err(BadSplitCollapse(word))
	}
	ListWords.parse_split_collapse(word) == decoded
		and [Expanded, FirstCollapsed, SecondCollapsed].all(|value| ListWords.parse_split_collapse(ListWords.split_collapse_word(value)) == Ok(value))
		and [SideBySide, Stacked].map(ListWords.split_axis_word) == ["side-by-side", "stacked"]
		and [Thin, Thick, PaneSplitter].map(ListWords.split_divider_word) == ["thin", "thick", "pane-splitter"]
}

## The two axes, three divider styles and all collapse states have distinct words.
expect ["expanded", "first", "second", "second ", "", "FIRST"].all(valid_split)
