app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.System
import star.Bench
import star.Star

target = Star.suite([
	Bench.workload({
		name: "read random bytes",
		cases: [64, 512, 4096, 32768, 65536],
		setup: |count| List.repeat(0, count + 1),
		run: |answer| System.bytes_answer(answer),
		measure: Bench.input(|answer| { bytes: answer.len() }),
		max_growth: Linear,
	}),
])
