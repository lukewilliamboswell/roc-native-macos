app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.Ui
import star.Fuzz
import star.Star

target = Star.suite([
	Fuzz.target_with({
		name: "accessible-label",
		generator: Fuzz.map2(
			Fuzz.u8,
			Fuzz.str,
			|kind, text| match kind % 6 {
				0 => ""
				1 => Str.repeat(" \t\n\r", kind.to_u64())
				2 => " ${text} \t"
				3 => Str.repeat("\u(200E)\u(200F)", kind.to_u64())
				4 => " \u(200B) "
				_ => text
			},
		),
		test: |raw| {
			if raw.trim().is_empty() {
				if Ui.accessible_label(raw) != Unnamed or Ui.label_attr_word(raw) != "" {
					crash "A blank label was named."
				}
			} else if Ui.accessible_label(raw) != Named(raw) or Ui.label_attr_word(raw).to_utf8() != raw.to_utf8() {
				crash "A nonblank label changed."
			}
			Fuzz.keep
		},
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "empty", revision: "1", make: || "" }),
			Fuzz.example({ name: "whitespace", revision: "1", make: || " \t\r\n" }),
			Fuzz.example({ name: "direction-marks", revision: "1", make: || "\u(200E)\u(200F)" }),
			Fuzz.example({ name: "zero-width-space", revision: "1", make: || "\u(200B)" }),
			Fuzz.example({ name: "verbatim", revision: "1", make: || "  音量 🎵  " }),
		],
	}),
])
