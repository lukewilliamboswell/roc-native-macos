app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
	time: "https://github.com/lukewilliamboswell/roc-time/releases/download/0.6.1/roc-time-BXJSgpnY5WHHL3ww6LnqE4M8K3uYU8p9G5bvvn2pdQAb.tar.zst",
}

import star.Fuzz
import star.Star
import BuilderCost

target = Star.suite([
	Fuzz.target_with!({
		name: "builder-cost",
		generator: Fuzz.constant({}),
		test!: |_| {
			missing = BuilderCost.missing(BuilderCost.builders, BuilderCost.changes)
			if !missing.is_empty() {
				crash "Add a case to BuilderCost.builders, and for a name in _s to BuilderCost.changes, for ${Str.join_with(missing, ", ")}."
			}
			over = BuilderCost.over!(BuilderCost.builders).concat(BuilderCost.over_changed!(BuilderCost.changes))
			if (over.is_empty()) Fuzz.keep else crash "A builder costs more than it may.\n${Str.join_with(over, "\n")}"
		},
		show: Str.inspect,
		examples: [Fuzz.example({ name: "every builder", revision: "1", make: || {} })],
	}),
])
