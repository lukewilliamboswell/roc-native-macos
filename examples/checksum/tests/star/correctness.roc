app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import logic.Digest
import logic.Sums
import logic.Verdict
import star.Star
import star.Fuzz

## Check the pure operations used when files arrive and a digest is pasted.
target = Star.suite([pasted_text, valid_hex, parse_sums, round_trip, compare])

## Any accepted text has a stable 64-digit lowercase representation.
pasted_text = Fuzz.target_with({
	name: "pasted-text",
	generator: Fuzz.str,
	test: |text| match Digest.from_str(text) {
		Err(_) => Fuzz.keep
		Ok(value) => {
			hex = value.to_str()
			if hex.count_utf8_bytes() != 64 or !hex.to_utf8().all(|b| (b >= '0' and b <= '9') or (b >= 'a' and b <= 'f')) or Digest.from_str(hex) != Ok(value) {
				crash "Pasted digest lost canonical hex."
			}
			Fuzz.keep
		}
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "wrapped", revision: "1", make: || Str.repeat("01 aB\n", 16) })],
})

## Generate digits independently of the parser, wrapping each one in
## ASCII whitespace and varying case at every position.
valid_hex = Fuzz.target_with({
	name: "wrapped-digest",
	generator: Fuzz.bytes,
	test: |seed| {
		raw = seed.take_first(64).concat(List.repeat(0, 64)).take_first(64)
		var $wrapped = []
		var $plain = []
		for b in raw {
			lower = "0123456789abcdef".to_utf8().get((b % 16).to_u64()) ?? '0'
			digit = if (lower >= 'a' and (b // 16) % 2 == 1) lower - 32 else lower
			space = [9, 10, 11, 12, 13, 32].get((b % 6).to_u64()) ?? 32
			$wrapped = $wrapped.append(space).append(digit)
			$plain = $plain.append(lower)
		}
		value = Digest.from_str(Str.from_utf8($wrapped) ?? "") ?? crash "Valid wrapped digest was refused."
		if (value.to_str().to_utf8() == $plain) Fuzz.keep else crash "Mixed case changed the digest."
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "uppercase", revision: "1", make: || [27, 28, 29, 30, 31] })],
})

## Success always means at least one complete entry, and no partial result.
parse_sums = Fuzz.target_with({
	name: "sum-file",
	generator: Fuzz.bytes,
	test: |bytes| match Sums.parse(bytes) {
		Err(_) => Fuzz.keep
		Ok(list) => if (!list.is_empty() and Sums.parse(Sums.render(list).to_utf8()) == Ok(list)) Fuzz.keep else crash "Incomplete or unstable sum file."
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "gnu", revision: "1", make: || "${Str.repeat("a", 64)} *file\n".to_utf8() }),
		Fuzz.example({ name: "bsd", revision: "1", make: || "SHA256 (file (new)) = ${Str.repeat("a", 64)}".to_utf8() }),
		Fuzz.example({ name: "invalid-utf8", revision: "1", make: || [255] }),
	],
})

## A filename can begin with a star and include parentheses, whitespace,
## escaped newlines and Unicode. A macOS file name cannot contain NUL.
round_trip = Fuzz.target_with({
	name: "sum-round-trip",
	generator: Fuzz.list(Fuzz.str, 12),
	test: |words| {
		digest = Digest.from_str(Str.repeat("12", 32)) ?? crash "Invalid sample."
		names = if (words.is_empty()) [""] else words
		entries = names.map_with_index(
			|text, i| Sums.SumEntry.{ name: "* ${text.replace_each("\u(0000)", "")} (part)\\\n.txt", mode: if (i % 2 == 0) Text else Binary, digest },
		)
		if (Sums.parse(Sums.render(entries).to_utf8()) == Ok(entries)) Fuzz.keep else crash "Names or digest modes changed."
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "names", revision: "1", make: || ["*one", "two (2)", "雪.txt"] })],
})

## Each sample contains a guaranteed match and one mismatch at an exact
## generated digit. Waiting, failed and missing files count independently.
compare = Fuzz.target_with({
	name: "verdicts",
	generator: Fuzz.u64_in(0, 65_535),
	test: |raw| {
		# Mutation may supply any decoded U64. Always select a digit in 0..63.
		index = raw % 64
		text = Str.repeat("0", index).concat("f").concat(Str.repeat("0", 63 - index))
		zero = Digest.from_str(Str.repeat("0", 64)) ?? crash "Invalid zero."
		different = Digest.from_str(text) ?? crash "Invalid sample."
		source = Listed(Dict.empty().insert("file", zero))
		row = { name: "file", size: 10, outcome: Hashed(zero) }
		states = [row, { ..row, outcome: Hashed(different) }, { ..row, name: "missing" }, { ..row, outcome: Pending }, { ..row, outcome: ReadError("Read error") }].map(|entry| Verdict.evaluate(entry, source))
		counts = Verdict.summary(states)
		if counts.matches + counts.different + counts.waiting + counts.absent + counts.failed != states.len() {
			crash "The summary lost a file."
		}
		if (states == [Matches, Mismatch({ actual: different, expected: zero, diff_at: index }), NotInList, WaitingForExpected, Unreadable("Read error")]) Fuzz.keep else crash "Wrong verdict or first differing digit."
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "last", revision: "1", make: || 63 }), Fuzz.example({ name: "wide-index", revision: "1", make: || 65_217 })],
})
