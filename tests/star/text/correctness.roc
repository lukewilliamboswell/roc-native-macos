app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.Ui
import star.Fuzz
import star.Star

target = Star.suite([
	Fuzz.target_with({
		name: "packaged-font-attributes",
		generator: Fuzz.str,
		test: |word| if (font_cases(word)) Fuzz.keep else crash "Packaged font fields changed in transit or accepted a malformed value",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "empty", revision: "1", make: || "" }),
			Fuzz.example({ name: "unicode", revision: "1", make: || "Å 東京" }),
			Fuzz.example({ name: "separators", revision: "1", make: || "../\n\r\u(0000)" }),
		],
	}),
])

font_cases : Str -> Bool
font_cases = |word| {
	clean = word.replace_each("/", "_").replace_each("\n", "_").replace_each("\r", "_").replace_each("\u(0000)", "_")
	asset = "fonts/${clean}.ttf"
	family = "Family ${clean}"
	round_trip = [Regular, Bold, Italic, BoldItalic].all(
		|face| {
			props = Ui.PackagedFontProps.{ asset, family, face }
			match Ui.encode_packaged_font(props) {
				Ok(encoded) => Ui.decode_packaged_font(encoded) == Ok(props)
				Err(_) => Bool.False
			}
		},
	)
	round_trip
		and Ui.encode_packaged_font({ asset: "", family }) == Err(EmptyAsset)
		and Ui.encode_packaged_font({ asset, family: "" }) == Err(EmptyFamily)
		and Ui.encode_packaged_font({ asset: "fonts/../${clean}.ttf", family }) == Err(PathTraversal)
		and ["\n", "\r", "\u(0000)"].all(
			|character|
				Ui.encode_packaged_font({ asset: "fonts/${character}${clean}.ttf", family }) == Err(InvalidFontFieldCharacter)
					and Ui.encode_packaged_font({ asset, family: "Family ${character}${clean}" }) == Err(InvalidFontFieldCharacter),
		)
}

## Every face has its own stable token in the first field.
expect {
	faces : List(Ui.FontFace)
	faces = [Regular, Bold, Italic, BoldItalic]
	faces.map(|face| Ui.encode_packaged_font({ asset: "font.ttf", family: "Plex", face }))
		== ["regular", "bold", "italic", "bold-italic"].map(|word| Ok("${word}\nfont.ttf\nPlex"))
}
