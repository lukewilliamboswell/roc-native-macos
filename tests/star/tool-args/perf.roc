app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
	tool: "../../../cli/test.roc",
}

import star.Bench
import star.Star
import tool.Command
import tool.Observing

sizes : List(U64)
sizes = [1024, 2048, 4096, 8192, 16_384, 32_768]

target = Star.suite([
	Bench.workload({
		name: "observe-argument-count",
		cases: sizes,
		setup: |size| ["test", "--observe=lossless"].concat(List.repeat("presets", size)),
		run: Command.parse,
		measure: Bench.input(|args| { arguments: args.len() }),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "observe-setting-length",
		cases: sizes,
		setup: setting,
		run: Observing.parse,
		measure: Bench.input(|text| { bytes: text.count_utf8_bytes() }),
		max_growth: Linear,
	}),
])

setting : U64 -> Str
setting = |size| "max=${Str.join_with(List.repeat("0", size), "")}1,lossless,to=a, b"

expect Observing.parse(setting(32)) == Ok({ max_mib: 1, pressure: Wait, to: At("a, b") })
