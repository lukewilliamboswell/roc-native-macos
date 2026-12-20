app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.Ui
import star.Bench
import star.Star

sizes = [64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768, 65536]

target = Star.suite([
	Bench.workload({
		name: "encode-packaged-font",
		cases: sizes,
		setup: |size| {
			part = Str.repeat("a", size)
			Ui.PackagedFontProps.{ asset: "fonts/${part}.ttf", family: part }
		},
		run: Ui.encode_packaged_font,
		measure: Bench.input(|props| { bytes: props.asset.to_utf8().len() + props.family.to_utf8().len() }),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "decode-packaged-font",
		cases: sizes,
		setup: |size| {
			part = Str.repeat("a", size)
			"regular\nfonts/${part}.ttf\n${part}"
		},
		run: Ui.decode_packaged_font,
		measure: Bench.input(|word| { bytes: word.to_utf8().len() }),
		max_growth: Linear,
	}),
])
