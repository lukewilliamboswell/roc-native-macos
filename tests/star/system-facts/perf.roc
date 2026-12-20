app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.SystemFacts
import star.Bench
import star.Star

target = Star.suite([
	Bench.workload({
		name: "apply changes",
		cases: [64, 128, 256, 512, 1024, 2048, 4096],
		setup: sequence,
		run: |changes| changes.fold(SystemFacts.usual, SystemFacts.apply),
		measure: Bench.input(|changes| { changes: changes.len() }),
		max_growth: Linear,
	}),
])

## Alternate all five settings. Construct the input outside the measured run.
sequence : U64 -> List(SystemFacts.Change)
sequence = |count|
	List.repeat({}, count).map_with_index(
		|_, i| match i % 10 {
			0 => Scheme(Dark)
			1 => Contrast(Increased)
			2 => Motion(Reduced)
			3 => Transparency(Reduced)
			4 => Colors(Inverted)
			5 => Scheme(Light)
			6 => Contrast(Standard)
			7 => Motion(Full)
			8 => Transparency(Full)
			_ => Colors(Normal)
		},
	)
