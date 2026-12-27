app [target] {
	scripts: "../../../scripts/src/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import scripts.CaptureCheck
import star.Fuzz
import star.Star

target = Star.suite([inventory])

inventory = Fuzz.target_with({
	name: "capture-inventory",
	generator: Fuzz.u8,
	test: |size| {
		ran = List.repeat("", size.to_u64() % 31).map_with_index(|_, i| "spec-${i.to_str()}.db")
		found = ran.drop_first(1).concat(ran.take_first(1))
		if CaptureCheck.verify_capture_set({ ran, found }) != [] or CaptureCheck.verify_capture_set({ ran, found: found.append("extra.db") }).is_empty() {
			crash "the gate ignored an extra capture or depended on file order"
		}
		if !ran.is_empty() and CaptureCheck.verify_capture_set({ ran, found: found.drop_first(1) }).is_empty() {
			crash "the gate ignored a missing capture"
		}
		Fuzz.keep
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "empty", revision: "1", make: || 0 })],
})
