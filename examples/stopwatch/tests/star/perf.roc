app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import logic.Laps
import star.Bench
import star.Star

## Measure lap calculation and newest-first sorting together.
target = Star.suite([
	Bench.workload({ name: "lap-splits", cases: sizes, setup: times, run: Laps.splits, max_growth: NLogN }),
])

sizes : List(U64)
sizes = [250, 500, 1000, 2000, 4000, 8000]

## Record increasing total times with varying split lengths.
times : U64 -> List(U64)
times = |count| (0.U64).until(count).map(|index| index * 1200 + index % 3 * 100).collect()

## Each endpoint keeps all of its laps and reverses their capture order.
expect [250, 8000].all(
	|count| {
		laps = Laps.splits(times(count))
		laps.len() == count
			and (laps.first().map_ok(|lap| lap.number) ?? 0) == count
			and (laps.last().map_ok(|lap| lap.number) ?? 0) == 1
	},
)
