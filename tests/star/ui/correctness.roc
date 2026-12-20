app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.Engine
import pf.ProgramCore
import pf.ServiceWire
import pf.Ui
import star.Fuzz
import star.Star

target = Star.suite([
	Fuzz.target_with({
		name: "shortcut-wire",
		generator: Fuzz.list(Fuzz.u8, 24),
		test: |sample| if (shortcut_ok(sample)) Fuzz.keep else crash "A shortcut lost a chord, changed its order or mounted duplicate attributes.",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "plain", revision: "1", make: || [0] }),
			Fuzz.example({ name: "all-modifiers", revision: "1", make: || [15, 16, 9, 3, 4, 8, 1, 2, 4] }),
			Fuzz.example({ name: "multibyte", revision: "1", make: || [63, 32, 47, 32] }),
		],
	}),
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

shortcut_ok : List(U8) -> Bool
shortcut_ok = |sample| {
	chords = sample.map(chord)
	program = ProgramCore.program(|| Ui.shortcut(chords, { on_key: Engine.handle(|_| []) }))
	(_, commands, _) = (ProgramCore.driver(program).init)([])
	word = Str.join_with(sample.map(chord_word), "")
	name = ServiceWire.put_str([0, 8, 1, 0, 0, 0].concat(List.repeat(0, 13)), "ui-shortcut").append(0)
	keymap = ServiceWire.put_str([21, 1, 0, 0, 0, 4], word)
	listener = ServiceWire.put_str([11, 1, 0, 0, 0, 0, 0, 0, 0], "keydown").concat([4, 16, 0, 0, 0])
	commands == name.concat(keymap).concat(listener)
}

chord : U8 -> Engine.Chord
chord = |bits| {
	key = chord_key(bits)
	base = if (bits % 2 == 1) Ui.control(key) else Ui.plain_key(key)
	alt = if (bits // 2 % 2 == 1) Ui.with_alt(base) else base
	shift = if (bits // 4 % 2 == 1) Ui.with_shift(alt) else alt
	if (bits // 8 % 2 == 1) shift.primary() else shift
}

chord_word : U8 -> Str
chord_word = |bits| {
	key = chord_key(bits)
	ctrl = if (bits % 2 == 1) "C" else "-"
	alt = if (bits // 2 % 2 == 1) "A" else "-"
	shift = if (bits // 4 % 2 == 1) "S" else "-"
	primary = if (bits // 8 % 2 == 1) "P" else "-"
	"pa${ctrl}${alt}${shift}-${primary}${key.count_utf8_bytes().to_str()}:${key}"
}

chord_key : U8 -> Str
chord_key = |bits| match bits // 16 % 5 {
	0 => "a"
	1 => "ArrowRight"
	2 => " "
	3 => "é"
	_ => "⇥"
}
