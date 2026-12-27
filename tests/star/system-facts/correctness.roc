app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.SystemFacts
import star.Fuzz
import star.Star

target = Star.suite([
	Fuzz.target_with({
		name: "facts",
		generator: { initial: Fuzz.u8, changes: Fuzz.list(Fuzz.u8, 64) }.Fuzz,
		test: |input| if (holds(input)) Fuzz.keep else crash "A system setting changed another field or missed its query",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "default", revision: "1", make: || { initial: 0, changes: [] } }),
			Fuzz.example({ name: "restore", revision: "1", make: || { initial: 31, changes: [0, 2, 4, 6, 8] } }),
			Fuzz.example({ name: "last-wins", revision: "1", make: || { initial: 21, changes: [1, 0, 1, 7, 9, 4, 2, 8, 3, 5] } }),
		],
	}),
])

## An independent list in field order catches swapped or repeated queries.
names : List(Str)
names = [
	"(prefers-color-scheme: dark)",
	"(prefers-contrast: more)",
	"(prefers-reduced-motion: reduce)",
	"(prefers-reduced-transparency: reduce)",
	"(inverted-colors: inverted)",
]

## The decoder exposes exactly the five independent declarations above.
expect SystemFacts.queries == names

## Decode the five independent bits directly. Compare the entire record
## after every write, including repeated writes and changes back to normal.
holds : { initial : U8, changes : List(U8) } -> Bool
holds = |{ initial, changes }| {
	pairs = names.map_with_index(|name, i| (name, if (initial.to_u64() // ([1.U64, 2, 4, 8, 16].get(i) ?? 1) % 2 == 1) Matches else DoesNotMatch))
	lookup = |name| pairs.find_first(|(key, _)| key == name).map_ok(|(_, found)| found).map_err(|_| Undeclared)
	for omitted in names {
		if SystemFacts.from_matches(|name| if (name == omitted) Err(Undeclared) else lookup(name)) != Err(Undeclared(omitted)) {
			return False
		}
	}
	var $expected = SystemFacts.{
		scheme: if (initial % 2 == 1) Dark else Light,
		contrast: if (initial // 2 % 2 == 1) Increased else Standard,
		motion: if (initial // 4 % 2 == 1) Reduced else Full,
		transparency: if (initial // 8 % 2 == 1) Reduced else Full,
		colors: if (initial // 16 % 2 == 1) Inverted else Normal,
	}
	decoded = SystemFacts.from_matches(lookup)
	if decoded != Ok($expected) {
		return False
	}
	var $actual = decoded ?? SystemFacts.usual
	for byte in changes {
		which = byte % 10
		next : SystemFacts.Change
		next = match which {
			0 => Scheme(Light)
			1 => Scheme(Dark)
			2 => Contrast(Standard)
			3 => Contrast(Increased)
			4 => Motion(Full)
			5 => Motion(Reduced)
			6 => Transparency(Full)
			7 => Transparency(Reduced)
			8 => Colors(Normal)
			_ => Colors(Inverted)
		}
		$actual = $actual.apply(next)
		$expected = match which // 2 {
			0 => { ..$expected, scheme: if (which == 1) Dark else Light }
			1 => { ..$expected, contrast: if (which == 3) Increased else Standard }
			2 => { ..$expected, motion: if (which == 5) Reduced else Full }
			3 => { ..$expected, transparency: if (which == 7) Reduced else Full }
			_ => { ..$expected, colors: if (which == 9) Inverted else Normal }
		}
		if $actual != $expected {
			return False
		}
	}
	True
}

## Exercise all launch settings against the same interleaved trace.
expect List.repeat({}, 32).map_with_index(|_, i| i.to_u8_wrap()).all(|initial| holds({ initial, changes: [9, 3, 7, 1, 5, 8, 6, 4, 2, 0] }))
