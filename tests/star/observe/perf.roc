app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
	tool: "../../../cli/test.roc",
}

import star.Bench
import star.Star
import tool.Observe

target = Star.suite([
	Bench.workload({
		name: "observe-capture-path-length",
		cases: [1024, 2048, 4096, 8192, 16_384, 32_768],
		setup: |size| {
			path = "-${Str.join_with(List.repeat("a'b ", size), "")}.db"
			{ capture: path, query_file: "compare.sql", reading: Compare({ other: path }) }
		},
		run: Observe.sqlite_args,
		measure: Bench.input(|args| { bytes: args.capture.count_utf8_bytes() }),
		max_growth: Linear,
	}),
])
