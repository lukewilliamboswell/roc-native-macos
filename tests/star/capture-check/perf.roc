app [target] {
	scripts: "../../../scripts/src/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import scripts.CaptureCheck
import star.Bench
import star.Star

target = Star.suite([
	Bench.workload({
		name: "match captures with specs",
		cases: [64, 128, 256, 512, 1024, 2048],
		setup: files,
		run: CaptureCheck.verify_capture_set,
		measure: Bench.input(|value| { files: value.ran.len() }),
		max_growth: Linear,
	}),
])

files : U64 -> { ran : List(Str), found : List(Str) }
files = |size| {
	ran = List.repeat("", size).map_with_index(|_, i| "spec-${i.to_str()}.db")
	{ ran, found: ran.drop_first(size // 2).concat(ran.take_first(size // 2)) }
}

expect CaptureCheck.verify_capture_set(files(16)) == []
