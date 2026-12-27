## Measure how a search and an order of the token table grow with its rows.
## See correctness.roc for what holds for any palette.
app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import logic.Tokens
import star.Bench
import star.Star

target = Star.suite([
	Bench.workload({
		name: "find and sort tokens",
		cases: [250, 1000, 4000, 16000],
		setup: sample,
		run: |rows| {
			question = Tokens.question(rows, "colour", By(Use, Descending))
			rows
				.keep_if(|{ row, .. }| Tokens.is_shown(question, row))
				.sort_with(|a, b| Tokens.place(question, a.row).order_relative_to(Tokens.place(question, b.row)))
				.len()
		},
		max_growth: NLogN,
	}),
])

## Rows in both sections, with uses that are not in order. Two in three match.
sample : U64 -> List({ key : U64, row : Tokens.Row({}) })
sample = |count| Tokens.rows(
	(0.U64).until(count).map(
		|index| {
			section: if (index % 2 == 0) Colors else TextStyles,
			name: "Token ${index.to_str()}",
			use: "${((index * 307) % count).to_str()} ${if (index % 3 == 0) "Text" else "Colour"}",
			look: {},
		},
	).collect(),
)

## Both ends of the workload have every token and the two headings.
expect [250, 16000].all(|count| sample(count).len() == count + 2)
