app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.Engine
import pf.Ui
import pf.UiWords
import star.Bench
import star.Star

target = Star.suite([
	Bench.workload({
		name: "alert-message",
		cases: [64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768, 65536],
		setup: |size| Str.repeat("a", size),
		run: encode_message,
		measure: Bench.input(|message| { bytes: message.to_utf8().len() }),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "dock-progress",
		cases: [1, 4, 16, 64, 256, 1024, 4096],
		setup: |size| Determinate({ completed: 18446744073709540000 + size, total: 18446744073709551615 }),
		run: UiWords.dock_progress_word,
		max_growth: Constant,
	}),
	Bench.workload({
		name: "dock-badge",
		cases: [1, 4, 16, 64, 256, 1024, 4096],
		setup: |size| Badge(Str.repeat("a", size)),
		run: UiWords.dock_badge_word,
		max_growth: Linear,
	}),
])

## Measure the actual mount batch, including the engine's text command.
encode_message : Str -> U64
encode_message = |message|
	Engine.mounts(
		Engine.program(
			|| Ui.alert(
				Engine.const(message),
				{ presentation: Engine.const(Presented), detail: Engine.const(""), buttons: [{ title: "OK", on_press: Engine.handle(|_| []) }] },
			),
		),
	)

## Every additional byte in the question reaches the command stream.
expect encode_message(Str.repeat("x", 65536)) == encode_message(Str.repeat("x", 64)) + 65536 - 64
