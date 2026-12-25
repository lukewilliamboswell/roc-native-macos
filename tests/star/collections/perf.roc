app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.ListWords
import star.Bench
import star.Star

target = Star.suite([
	Bench.workload({
		name: "column words",
		cases: [4, 8, 16, 32, 64, 128, 256],
		setup: columns,
		run: round_trip,
		measure: Bench.input(|items| { columns: items.len() }),
		max_growth: Linear,
	}),
])

columns : U64 -> List(ListWords.Column)
columns = |size|
	List.repeat({}, size).map_with_index(
		|_, index| {
			key: "col${index.to_str()}",
			heading: "Café\\\tcity\n",
			width: Points(100),
			min_width: 40,
			max_width: AtMost(200),
			align: Leading,
			resize: Resizable,
			sort: Unsortable,
		},
	)

round_trip : List(ListWords.Column) -> ListWords.Columns
round_trip = |items| {
	word = ListWords.columns_word(Columns(items)) ?? crash "The workload supplied invalid columns"
	ListWords.parse_columns(word) ?? crash "The workload could not decode its columns"
}

expect round_trip(columns(4)) == Columns(columns(4))
