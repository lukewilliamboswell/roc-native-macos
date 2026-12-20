app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.UiWords
import star.Bench
import star.Star

target = Star.suite([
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
