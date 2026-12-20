app [target] {
	scripts: "../../../scripts/src/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import scripts.CaptureCheck
import star.Bench
import star.Star

target = Star.suite([
	Bench.workload({
		name: "judge capture rows",
		cases: [64, 128, 256, 512, 1024, 2048],
		setup: rows,
		run: CaptureCheck.judge_capture,
		measure: Bench.input(|value| { rows: value.violations.len() }),
		max_growth: Linear,
	}),
])

rows : U64 -> { meta : CaptureCheck.SpecMetadata, violations : List(CaptureCheck.RuleViolation), expected : List(CaptureCheck.ExpectedOutcome) }
rows = |size| {
	meta: { example: "tests/apps/workers", spec: "test.scm", capture_path: "test.db" },
	violations: List.repeat({ rule: "worker", detail: "timeout" }, size),
	expected: [{ outcome: Timeout, count: size // 2 }],
}

expect CaptureCheck.judge_capture(rows(16)).len() == 8
