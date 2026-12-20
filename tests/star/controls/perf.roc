app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.UiWords
import star.Bench
import star.Star

target = Star.suite([
	Bench.workload({
		name: "edit payloads",
		cases: [16, 32, 64, 128, 256, 512, 1024, 2048, 4096],
		setup: |bytes| "0,1\n${Str.repeat("a", bytes - 4)}",
		run: UiWords.parse_text_state,
		max_growth: Linear,
	}),
	Bench.workload({
		name: "suggestion-lines",
		cases: [16, 32, 64, 128, 256, 512, 1024, 2048, 4096],
		setup: suggestions,
		run: UiWords.lines,
		measure: Bench.input(|items| { suggestions: items.len() }),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "token lines",
		cases: [16, 32, 64, 128, 256, 512, 1024, 2048, 4096],
		setup: |size| List.repeat("North Sydney", size),
		run: UiWords.token_lines,
		measure: Bench.input(|items| { tokens: items.len() }),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "check states",
		cases: [16, 32, 64, 128, 256, 512, 1024, 2048, 4096],
		setup: |size| List.repeat(Bool.True, size),
		run: UiWords.check_state,
		measure: Bench.input(|items| { items: items.len() }),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "choice-attributes",
		cases: [16, 32, 64, 128, 256, 512, 1024, 2048, 4096],
		setup: menu,
		run: encode,
		measure: Bench.input(|sample| { choices: sample.items.len() }),
		max_growth: Linear,
	}),
])

menu : U64 -> { items : List(UiWords.Choice), key : Str }
menu = |size| {
	items = List.repeat({}, size).map_with_index(|_, i| { key: i.to_str(), label: "Side\npanel" })
	{ items, key: (size - 1).to_str() }
}

encode = |sample| (UiWords.choice_labels_word(sample.items), UiWords.choice_value_word(sample.items, sample.key))

## The workload includes both label cleaning and a scan to the last key.
expect encode(menu(2)) == ("Side panel\nSide panel", "1")

suggestions : U64 -> List(Str)
suggestions = |size| List.repeat("North\nSydney", size)

## Each 12-byte item retains its length and every pair has a separator.
expect UiWords.lines(suggestions(4096)).count_utf8_bytes() == 13 * 4096 - 1
