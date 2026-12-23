app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import GestureAnswers
import GestureCases
import star.Fuzz
import star.Star

target = Star.suite([
	Fuzz.target_with!({
		name: "gesture-cases",
		generator: Fuzz.constant({}),
		test!: |_| {
			wrong = GestureCases.wrong!()
			if (wrong.is_empty()) Fuzz.keep else crash Str.join_with(wrong, "\n")
		},
		show: Str.inspect,
		examples: [Fuzz.example({ name: "every case", revision: "1", make: || {} })],
	}),
	Fuzz.target_with!({
		name: "gesture-answers",
		generator: Fuzz.constant({}),
		test!: |_| {
			wrong = GestureAnswers.wrong!()
			if (wrong.is_empty()) Fuzz.keep else crash "Wrong: ${Str.join_with(wrong, "; ")}."
		},
		show: Str.inspect,
		examples: [Fuzz.example({ name: "every case", revision: "1", make: || {} })],
	}),
])
