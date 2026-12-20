app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.Engine
import pf.Ui
import star.Bench
import star.Star

target = Star.suite([
	Bench.workload({
		name: "region text",
		cases: [64, 128, 256, 512, 1024],
		setup: |size| List.repeat({}, size).map_with_index(
			|_, i| {
				key: i.to_str(),
				label: "Area\t北\\南",
				value: Value("Total\r\n42"),
				area: { x: i.to_f64(), y: -1.25, width: 1, height: 2.5 },
			},
		),
		run: Ui.regions_text,
		max_growth: Linear,
	}),
	Bench.workload({
		name: "prevent-keymap",
		cases: [8, 16, 32, 64, 128, 256, 512],
		setup: |size| List.repeat({}, size).map_with_index(|_, i| Ui.with_shift(Ui.control(i.to_str()))),
		run: Engine.Keymap.prevent,
		max_growth: Linear,
	}),
])
