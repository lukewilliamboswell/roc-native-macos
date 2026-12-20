app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import logic.Digest
import logic.Sums
import logic.Verdict
import star.Star
import star.Bench

## Separately measure reading a sum file and looking up downloaded files.
## Measure lookups against a full index, then scale both collections together.
## Only the latter reveals a linear scan per file as quadratic growth.
target = Star.suite([
	Bench.workload({
		name: "parse SHA256SUMS",
		cases: sizes,
		setup: |count| Sums.render(entries(count)).to_utf8(),
		run: Sums.parse,
		max_growth: Linear,
	}),
	Bench.workload({
		name: "match against 16,000 entries",
		cases: sizes,
		setup: inputs,
		run: match_rows,
		max_growth: NLogN,
	}),
	Bench.workload({
		name: "grow the sum list and downloads together",
		cases: sizes,
		setup: |count| batch(count, count),
		run: match_rows,
		max_growth: NLogN,
	}),
])

sizes : List(U64)
sizes = [250, 500, 1000, 2000, 4000, 8000, 16000]

## Different names exercise the index even when their files are identical.
entries : U64 -> List(Sums.SumEntry)
entries = |count| {
	digest = Digest.from_str(Str.repeat("0123456789abcdef", 4)) ?? crash "Invalid sample digest."
	(0.U64).until(count).map(|i| Sums.SumEntry.{ name: "archive-${(100000 + i).to_str()}.zip", digest, mode: Binary }).collect()
}

## Construct the index outside the measured comparison.
Inputs : { files : List(Verdict.Row), source : Verdict.Expected }

inputs : U64 -> Inputs
inputs = |count| batch(16000, count)

batch : U64, U64 -> Inputs
batch = |index_size, count| {
	all = entries(index_size)
	source = Listed(Sums.to_dict(all))
	files = all.take_last(count).map(|entry| { name: entry.name, size: 1337, outcome: Hashed(entry.digest) })
	{ files, source }
}

## Include the decisions in the measured output.
match_rows : Inputs -> Verdict.Counts
match_rows = |{ files, source }|
	Verdict.summary(files.map(|row| Verdict.evaluate(row, source)))

## Both lookup workloads must find every download at either end of the range.
expect [250, 16000].all(
	|count| {
		items = entries(count)
		found = Sums.parse(Sums.render(items).to_utf8()) ?? []
		values = inputs(count)
		found.len() == count and values.files.len() == count and match_rows(values).matches == count and match_rows(batch(count, count)).matches == count
	},
)
