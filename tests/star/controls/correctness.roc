app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.UiWords
import star.Fuzz
import star.Star

target = Star.suite([
	Fuzz.target_with({
		name: "progress-words",
		generator: { completed: Fuzz.u64, total: Fuzz.u64 }.Fuzz,
		test: |counts| {
			expected = if (counts.total == 0) { completed: 0, total: 1 } else { completed: counts.completed.min(counts.total), total: counts.total }
			word = UiWords.progress_word(Determinate(counts))
			if UiWords.parse_progress_word(word) != Ok(Determinate(expected)) or word != "${expected.completed.to_str()}/${expected.total.to_str()}" {
				crash "A progress count or range changed in transit."
			}
			for invalid in ["${word}/1", "+${word}", "${counts.completed.to_str()}/0", "0${word}"] {
				if UiWords.parse_progress_word(invalid) != Err(InvalidProgressWord(invalid)) {
					crash "An invalid progress word reached the native indicator."
				}
			}
			Fuzz.keep
		},
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "empty", revision: "1", make: || { completed: 0, total: 0 } }),
			Fuzz.example({ name: "zero-total", revision: "1", make: || { completed: 1, total: 0 } }),
			Fuzz.example({ name: "overfull", revision: "1", make: || { completed: 18446744073709551615, total: 1 } }),
			Fuzz.example({ name: "full-width", revision: "1", make: || { completed: 18446744073709551614, total: 18446744073709551615 } }),
		],
	}),
	Fuzz.target_with({
		name: "text-states",
		generator: { a: Fuzz.u64, b: Fuzz.u64, text: Fuzz.str }.Fuzz,
		test: |sample| {
			selection = UiWords.TextRange.{ start: sample.a, end: sample.b }
			state = UiWords.TextState.{ text: sample.text, selection }
			header = UiWords.text_range_word(selection)
			if UiWords.parse_text_state("${header}\n${sample.text}") != Ok(state) {
				crash "A field edit lost text or changed its range."
			}
			if UiWords.parse_text_state(header).is_ok() or UiWords.parse_text_state("1\n${sample.text}").is_ok() or UiWords.parse_text_state("x,3\n${sample.text}").is_ok() {
				crash "A malformed field edit was accepted."
			}
			Fuzz.keep
		},
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "unicode", revision: "1", make: || { a: 5, b: 1, text: "👩‍🚀,に\ne\u(0301)" } }),
			Fuzz.example({ name: "empty", revision: "1", make: || { a: 0, b: 0, text: "" } }),
		],
	}),
	Fuzz.target_with({
		name: "line-lists",
		generator: Fuzz.list(
			Fuzz.map2(
				Fuzz.u8,
				Fuzz.str,
				|which, text|
					match which % 5 {
						0 => ""
						1 => "${text}\r\n"
						2 => "\n${text}"
						_ => text
					},
			),
			24,
		),
		test: |items| if (lines_ok(items)) Fuzz.keep else crash "A suggestion changed or split across lines",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "empty-list", revision: "1", make: || [] }),
			Fuzz.example({ name: "empty-items", revision: "1", make: || ["", "", ""] }),
			Fuzz.example({ name: "line-ends", revision: "1", make: || ["A\nB", "\r", "", "P\r\nQ", " "] }),
			Fuzz.example({ name: "unchanged", revision: "1", make: || ["東京", "New York", "東京"] }),
		],
	}),
	Fuzz.target_with({
		name: "token-lists",
		generator: Fuzz.list(
			Fuzz.map2(
				Fuzz.u8,
				Fuzz.str,
				|kind, text|
					match kind % 5 {
						0 => " \t\r\n "
						1 => " ${text} "
						2 => "${text}\r\nsuffix"
						3 => "first,${text}"
						_ => text
					},
			),
			24,
		),
		test: |items| {
			got = UiWords.parse_token_lines(UiWords.token_lines(items))
			expected = items.map(|item| item.replace_each("\r", " ").replace_each("\n", " ").trim()).drop_if(Str.is_empty)
			if got != expected or !got.all(|item| item == item.trim() and !item.contains("\r") and !item.contains("\n")) {
				crash "A token was lost, split or changed during encoding."
			}
			if items == expected and got != items {
				crash "Encoding changed a clean token list."
			}
			Fuzz.keep
		},
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "blank", revision: "1", make: || ["", "\r\n", " \t "] }),
			Fuzz.example({ name: "clean", revision: "1", make: || ["東京", "New York", "a,b", "東京"] }),
			Fuzz.example({ name: "breaks", revision: "1", make: || [" a\rb ", "\nc", "a\r\nb"] }),
		],
	}),
	Fuzz.target_with({
		name: "choice-keys",
		generator: Fuzz.map2(
			Fuzz.list(Fuzz.map2(Fuzz.str, Fuzz.str, |key, label| { key, label }), 20),
			Fuzz.str,
			|items, key| { items, key },
		),
		test: |sample| if (choice_ok(sample)) Fuzz.keep else crash "A choice lost its label, key or index",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "empty", revision: "1", make: || { items: [], key: "" } }),
			Fuzz.example({ name: "blank-label", revision: "1", make: || { items: [{ key: "none", label: "" }], key: "none" } }),
			Fuzz.example({ name: "repetitions-and-lines", revision: "1", make: || repeated }),
		],
	}),
	Fuzz.target_with({
		name: "check-states",
		generator: Fuzz.map2(
			Fuzz.list(Fuzz.map(Fuzz.u8, |n| n % 2 == 0), 64),
			Fuzz.str,
			|items, word| { items, word },
		),
		test: |sample| if (check_state_ok(sample)) Fuzz.keep else crash "An aggregate checkbox lost its state or requested the wrong value",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "empty", revision: "1", make: || { items: [], word: "" } }),
			Fuzz.example({ name: "unchecked", revision: "1", make: || { items: [Bool.False, Bool.False], word: "false" } }),
			Fuzz.example({ name: "checked", revision: "1", make: || { items: [Bool.True, Bool.True], word: "true" } }),
			Fuzz.example({ name: "mixed", revision: "1", make: || { items: [Bool.True, Bool.False], word: "mixed" } }),
		],
	}),
	Fuzz.target_with({
		name: "whole-number-words",
		generator: Fuzz.map2(Fuzz.u64, Fuzz.str, |bits, noise| { number: bits.to_i64_wrap(), noise }),
		test: |sample| if (number_ok(sample)) Fuzz.keep else crash "A whole number did not round trip",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "minimum", revision: "1", make: || { number: -9223372036854775808, noise: "" } }),
			Fuzz.example({ name: "zero", revision: "1", make: || { number: 0, noise: "0" } }),
			Fuzz.example({ name: "maximum", revision: "1", make: || { number: 9223372036854775807, noise: "123" } }),
		],
	}),
	Fuzz.target_with({
		name: "colour-words",
		generator: Fuzz.map2(
			Fuzz.u64,
			Fuzz.list(Fuzz.u8, 16),
			|bits, bytes| { rgb: bits.to_u32_wrap(), word: Str.from_utf8(bytes) ?? Str.from_utf8_lossy(bytes.map(|b| b % 128)) },
		),
		test: |sample| if (colour_ok(sample)) Fuzz.keep else crash "An sRGB colour word did not round trip",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "black", revision: "1", make: || { rgb: 0, word: "#ff9500" } }),
			Fuzz.example({ name: "white", revision: "1", make: || { rgb: 0xffffff, word: "aBcDeF" } }),
			Fuzz.example({ name: "high-byte", revision: "1", make: || { rgb: 0xff000000, word: "00000" } }),
			Fuzz.example({ name: "maximum", revision: "1", make: || { rgb: 0xffffffff, word: "0000000" } }),
			Fuzz.example({ name: "non-hex", revision: "1", make: || { rgb: 0x123abc, word: "00000g" } }),
		],
	}),
])

repeated = {
	items: [{ key: "a", label: "A\rB\nC" }, { key: "b", label: "A\rB\nC" }, { key: "a", label: "" }],
	key: "b",
}

## Check each index, plus the requested key whether it is present or absent.
choice_ok : { items : List(UiWords.Choice), key : Str } -> Bool
choice_ok = |{ items, key }| {
	labels = UiWords.choice_labels_word(items)
	if items.is_empty() {
		return labels == "" and UiWords.choice_index(items, key) == NotFound and UiWords.choice_value_word(items, key) == "none" and UiWords.choice_key_at(items, 0).is_err()
	}
	lines = if (labels == "") [""] else labels.split_on("\n")
	if lines.len() != items.len() {
		return Bool.False
	}
	var $index = 0
	for item in items {
		line = lines.get($index) ?? return Bool.False
		safe = item.label.to_utf8().map(|c| if (c == '\n' or c == '\r') ' ' else c)
		if line.to_utf8() != safe or UiWords.choice_key_at(items, $index) != Ok(item.key) or UiWords.choice_key(items, $index.to_str()) != Ok(item.key) {
			return Bool.False
		}
		if !first_match(items, item.key) {
			return Bool.False
		}
		$index = $index + 1
	}
	first_match(items, key)
		and UiWords.choice_key_at(items, items.len()) == Err(IndexOutOfBounds({ index: items.len(), count: items.len() }))
		and UiWords.choice_key_at(items, 18446744073709551615).is_err()
}

first_match : List(UiWords.Choice), Str -> Bool
first_match = |items, key|
	match UiWords.choice_index(items, key) {
		NotFound => !items.any(|item| item.key == key) and UiWords.choice_value_word(items, key) == "none"
		Index(index) =>
			UiWords.choice_key_at(items, index) == Ok(key)
				and !items.take_first(index).any(|earlier| earlier.key == key)
				and UiWords.choice_value_word(items, key) == index.to_str()
	}

number_ok : { number : I64, noise : Str } -> Bool
number_ok = |{ number, noise }|
	UiWords.parse_whole_number(number.to_str()) == Ok(number)
		and UiWords.level_threshold_word(From(number)) == number.to_str()
		and UiWords.level_threshold_word(NoThreshold) == "none"
		and ["", "abc", "nan", "1.5", "99999999999999999999", "-9223372036854775809", "${noise}x"].all(|word|
			UiWords.parse_whole_number(word) == Err(InvalidWholeNumber(word)))

## A different label never hides the earlier occurrence of a repeated key.
expect choice_ok(repeated)

## Exercise the full signed range before the generated cases run.
expect [-9223372036854775808, 0, 9223372036854775807].all(|number| number_ok({ number, noise: "" }))

## Compare against the original UTF-8 bytes to catch changes to any other character.
lines_ok : List(Str) -> Bool
lines_ok = |items| {
	encoded = UiWords.lines(items)
	actual = if (encoded.is_empty()) [] else encoded.split_on("\n")
	var $index = 0.U64
	for item in items {
		if !item.is_empty() {
			line = actual.get($index) ?? return Bool.False
			expected = item.to_utf8().map(|c| if (c == '\r' or c == '\n') ' ' else c)
			if line.to_utf8() != expected {
				return Bool.False
			}
			$index = $index + 1
		}
	}
	actual.len() == $index
}

## No empty first or last entry survives, and a single space is a suggestion.
expect lines_ok(["", "Lisbon", "New\nYork", "\r", "🌃", ""]) and lines_ok(["", ""])

colour_ok : { rgb : U32, word : Str } -> Bool
colour_ok = |{ rgb, word }| {
	lower = UiWords.hex6(rgb)
	upper = Str.from_utf8(lower.to_utf8().map(|b| if (b >= 'a' and b <= 'f') b - 32 else b)) ?? crash "Hex digits must be ASCII"
	bytes = word.to_utf8()
	valid = bytes.len() == 6 and bytes.all(|b| "0123456789abcdefABCDEF".to_utf8().contains(b))
	UiWords.parse_hex6(lower) == Ok(rgb % 0x1000000)
		and UiWords.parse_hex6(upper) == UiWords.parse_hex6(lower)
		and UiWords.parse_hex6(word).is_ok() == valid
}

check_state_ok : { items : List(Bool), word : Str } -> Bool
check_state_ok = |{ items, word }| {
	state = UiWords.check_state(items)
	count = items.count_if(|on| on)
	want = if (count == 0) Unchecked else if (count == items.len()) Checked else Mixed
	next = state != Checked
	applied = UiWords.check_state(items.map(|_| next))
	request_ok = items.is_empty() or applied == (if (next) Checked else Unchecked)
	parsed = match word {
		"true" => Ok(Checked)
		"false" => Ok(Unchecked)
		"mixed" => Ok(Mixed)
		_ => Err(InvalidCheckState(word))
	}
	state == want and UiWords.parse_check_state(UiWords.check_state_word(state)) == Ok(state) and UiWords.parse_check_state(word) == parsed and request_ok
}
