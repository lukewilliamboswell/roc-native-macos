## A small JSON reader for release metadata, adapted from media-player.
## Number tokens retain their spelling so a release ID never loses digits
## to a signed or floating-point conversion. The schema checks its range.
JsonValue := [Null, Bool(Bool), Number(Str), Text(Str), Array(List(JsonValue)), Object(List((Str, JsonValue)))].{

	## Two values are equal when they are the same kind with equal parts,
	## an object's fields in the same order.
	is_eq : JsonValue, JsonValue -> Bool
	is_eq = |a, b|
		match (a, b) {
			(Null, Null) => Bool.True
			(Bool(x), Bool(y)) => x == y
			(Number(x), Number(y)) => x == y
			(Text(x), Text(y)) => x == y
			(Array(xs), Array(ys)) => xs.len() == ys.len() and List.map2(xs, ys, JsonValue.is_eq).all(|same| same)
			(Object(xs), Object(ys)) => xs.len() == ys.len() and List.map2(xs, ys, |(kx, vx), (ky, vy)| kx == ky and JsonValue.is_eq(vx, vy)).all(|same| same)
			_ => Bool.False
		}

	## How deeply arrays and objects may nest.
	deepest : U64
	deepest = 32

	## Why a text is not JSON: what was wrong, and the byte offset where.
	Problem : { at : U64, what : Str }

	## The value a text holds. Whitespace around it is allowed; anything
	## else after it is not.
	parse : Str -> Try(JsonValue, Problem)
	parse = |text| {
		bytes = text.to_utf8()
		start = JsonValue.skip_space(bytes, 0)
		parsed = JsonValue.value(bytes, start, 0)?
		end = JsonValue.skip_space(bytes, parsed.next)
		if end < bytes.len() {
			Err({ at: end, what: "unexpected text after the value" })
		} else {
			Ok(parsed.value)
		}
	}

	## One value starting at `at`, and where it ends.
	value : List(U8), U64, U64 -> Try({ value : JsonValue, next : U64 }, Problem)
	value = |bytes, at, depth|
		match bytes.get(at) {
			Err(_) => Err({ at, what: "expected a value, found the end" })
			Ok('{') => if (depth >= JsonValue.deepest) Err({ at, what: "nested too deeply" }) else JsonValue.object(bytes, JsonValue.skip_space(bytes, at + 1), depth + 1)
			Ok('[') => if (depth >= JsonValue.deepest) Err({ at, what: "nested too deeply" }) else JsonValue.array(bytes, JsonValue.skip_space(bytes, at + 1), depth + 1)
			Ok('"') => JsonValue.string(bytes, at + 1, []).map_ok(|s| { value: JsonValue.Text(s.text), next: s.next })
			Ok('t') => JsonValue.word(bytes, at, "true", JsonValue.Bool(Bool.True))
			Ok('f') => JsonValue.word(bytes, at, "false", JsonValue.Bool(Bool.False))
			Ok('n') => JsonValue.word(bytes, at, "null", JsonValue.Null)
			Ok(byte) if byte == '-' or (byte >= '0' and byte <= '9') => JsonValue.number(bytes, at)
			Ok(_) => Err({ at, what: "expected a value" })
		}

	## A literal word such as `true`.
	word : List(U8), U64, Str, JsonValue -> Try({ value : JsonValue, next : U64 }, Problem)
	word = |bytes, at, spelled, meant| {
		expected = spelled.to_utf8()
		if bytes.sublist({ start: at, len: expected.len() }) == expected {
			Ok({ value: meant, next: at + expected.len() })
		} else {
			Err({ at, what: "expected a value" })
		}
	}

	## A number: an optional minus, digits with no leading zero, then
	## an optional fraction and exponent.
	number : List(U8), U64 -> Try({ value : JsonValue, next : U64 }, Problem)
	number = |bytes, at| {
		digits_from = if (bytes.get(at) == Ok('-')) at + 1 else at
		var $end = digits_from
		while JsonValue.is_digit(bytes.get($end)) {
			$end = $end + 1
		}
		count = $end - digits_from
		if count == 0 {
			return Err({ at, what: "expected digits" })
		}
		if count > 1 and bytes.get(digits_from) == Ok('0') {
			return Err({ at, what: "a number has a leading zero" })
		}
		if bytes.get($end) == Ok('.') {
			var $frac = $end + 1
			while JsonValue.is_digit(bytes.get($frac)) {
				$frac = $frac + 1
			}
			if $frac == $end + 1 {
				return Err({ at, what: "a number's dot needs digits after it" })
			}
			$end = $frac
		}
		if JsonValue.is_exponent(bytes.get($end)) {
			$end = $end + 1
			if bytes.get($end) == Ok('-') or bytes.get($end) == Ok('+') {
				$end = $end + 1
			}
			if !JsonValue.is_digit(bytes.get($end)) {
				return Err({ at, what: "an exponent needs digits" })
			}
			while JsonValue.is_digit(bytes.get($end)) {
				$end = $end + 1
			}
		}
		text = Str.from_utf8(bytes.sublist({ start: at, len: $end - at })) ?? ""
		Ok({ value: JsonValue.Number(text), next: $end })
	}

	is_exponent : Try(U8, _) -> Bool
	is_exponent = |got| got == Ok('e') or got == Ok('E')

	is_digit : Try(U8, _) -> Bool
	is_digit = |got|
		match got {
			Ok(byte) => byte >= '0' and byte <= '9'
			Err(_) => Bool.False
		}

	## The rest of a string after its opening quote, unescaped.
	string : List(U8), U64, List(U8) -> Try({ text : Str, next : U64 }, Problem)
	string = |bytes, at, held| {
		var $at = at
		var $held = held
		var $done = Err({ at, what: "a string is not closed" })
		var $going = Bool.True
		while $going {
			match bytes.get($at) {
				Err(_) => {
					$going = Bool.False
				}
				Ok('"') => {
					$going = Bool.False
					$done = match Str.from_utf8($held) {
						Ok(text) => Ok({ text, next: $at + 1 })
						Err(_) => Err({ at, what: "a string is not UTF-8" })
					}
				}
				Ok('\\') =>
					match JsonValue.escape(bytes, $at + 1) {
						Ok(escaped) => {
							$held = $held.concat(escaped.bytes)
							$at = escaped.next
						}
						Err(problem) => {
							$going = Bool.False
							$done = Err(problem)
						}
					}
				Ok(byte) if byte < 0x20 => {
					$going = Bool.False
					$done = Err({ at: $at, what: "a string holds a control character" })
				}
				Ok(byte) => {
					$held = $held.append(byte)
					$at = $at + 1
				}
			}
		}
		$done
	}

	## The bytes an escape after a backslash stands for.
	escape : List(U8), U64 -> Try({ bytes : List(U8), next : U64 }, Problem)
	escape = |bytes, at|
		match bytes.get(at) {
			Ok('"') => Ok({ bytes: ['"'], next: at + 1 })
			Ok('\\') => Ok({ bytes: ['\\'], next: at + 1 })
			Ok('/') => Ok({ bytes: ['/'], next: at + 1 })
			Ok('b') => Ok({ bytes: [8], next: at + 1 })
			Ok('f') => Ok({ bytes: [12], next: at + 1 })
			Ok('n') => Ok({ bytes: ['\n'], next: at + 1 })
			Ok('r') => Ok({ bytes: ['\r'], next: at + 1 })
			Ok('t') => Ok({ bytes: ['\t'], next: at + 1 })
			Ok('u') => {
				high = JsonValue.hex4(bytes, at + 1)?
				if high >= 0xD800 and high <= 0xDBFF {
					# A surrogate pair: a second \u escape must follow.
					if bytes.sublist({ start: at + 5, len: 2 }) != ['\\', 'u'] {
						return Err({ at, what: "a surrogate is not paired" })
					}
					low = JsonValue.hex4(bytes, at + 7)?
					if low < 0xDC00 or low > 0xDFFF {
						return Err({ at, what: "a surrogate is not paired" })
					}
					point = 0x10000 + (high - 0xD800) * 0x400 + (low - 0xDC00)
					Ok({ bytes: JsonValue.utf8(point), next: at + 11 })
				} else if high >= 0xDC00 and high <= 0xDFFF {
					Err({ at, what: "a surrogate is not paired" })
				} else {
					Ok({ bytes: JsonValue.utf8(high), next: at + 5 })
				}
			}
			_ => Err({ at, what: "an unknown escape" })
		}

	## Four hexadecimal digits as a number.
	hex4 : List(U8), U64 -> Try(U32, Problem)
	hex4 = |bytes, at| {
		var $n = 0.U32
		for byte in bytes.sublist({ start: at, len: 4 }) {
			digit =
				if byte >= '0' and byte <= '9' {
					byte - '0'
				} else if byte >= 'a' and byte <= 'f' {
					byte - 'a' + 10
				} else if byte >= 'A' and byte <= 'F' {
					byte - 'A' + 10
				} else {
					return Err({ at, what: "a \\u escape needs four hex digits" })
				}
			$n = $n * 16 + digit.to_u32()
		}
		if bytes.len() < at + 4 {
			Err({ at, what: "a \\u escape needs four hex digits" })
		} else {
			Ok($n)
		}
	}

	## A code point's UTF-8 bytes.
	utf8 : U32 -> List(U8)
	utf8 = |point|
		if point < 0x80 {
			[point.to_u8_wrap()]
		} else if point < 0x800 {
			[(0xC0 + point // 64).to_u8_wrap(), (0x80 + point % 64).to_u8_wrap()]
		} else if point < 0x10000 {
			[(0xE0 + point // 4096).to_u8_wrap(), (0x80 + (point // 64) % 64).to_u8_wrap(), (0x80 + point % 64).to_u8_wrap()]
		} else {
			[(0xF0 + point // 262144).to_u8_wrap(), (0x80 + (point // 4096) % 64).to_u8_wrap(), (0x80 + (point // 64) % 64).to_u8_wrap(), (0x80 + point % 64).to_u8_wrap()]
		}

	## Only nesting consumes stack space, regardless of the number of items.
	array : List(U8), U64, U64 -> Try({ value : JsonValue, next : U64 }, Problem)
	array = |bytes, at, depth| {
		var $cursor = at
		var $items = []
		if bytes.get(at) != Ok(']') {
			while Bool.True {
				item = JsonValue.value(bytes, $cursor, depth)?
				$items = $items.append(item.value)
				$cursor = JsonValue.skip_space(bytes, item.next)
				match bytes.get($cursor) {
					Ok(',') => {
						$cursor = JsonValue.skip_space(bytes, $cursor + 1)
					}
					Ok(']') => {
						break
					}
					_ => return Err({ at: $cursor, what: "expected , or ] in an array" })
				}
			}
		}
		Ok({ value: JsonValue.Array($items), next: $cursor + 1 })
	}

	## Keep field order and catch repeated keys without rescanning every pair.
	object : List(U8), U64, U64 -> Try({ value : JsonValue, next : U64 }, Problem)
	object = |bytes, at, depth| {
		var $cursor = at
		var $fields = []
		var $keys = Dict.with_capacity(8)
		if bytes.get(at) != Ok('}') {
			while Bool.True {
				if bytes.get($cursor) != Ok('"') {
					return Err({ at: $cursor, what: "expected a key in quotes" })
				}
				key = JsonValue.string(bytes, $cursor + 1, [])?
				if $keys.contains(key.text) {
					return Err({ at: $cursor, what: "repeated object key" })
				}
				$keys = $keys.insert(key.text, {})
				colon = JsonValue.skip_space(bytes, key.next)
				if bytes.get(colon) != Ok(':') {
					return Err({ at: colon, what: "expected : after a key" })
				}
				item = JsonValue.value(bytes, JsonValue.skip_space(bytes, colon + 1), depth)?
				$fields = $fields.append((key.text, item.value))
				$cursor = JsonValue.skip_space(bytes, item.next)
				match bytes.get($cursor) {
					Ok(',') => {
						$cursor = JsonValue.skip_space(bytes, $cursor + 1)
					}
					Ok('}') => {
						break
					}
					_ => return Err({ at: $cursor, what: "expected , or } in an object" })
				}
			}
		}
		Ok({ value: JsonValue.Object($fields), next: $cursor + 1 })
	}

	## The first offset at or after `at` that is not JSON whitespace.
	skip_space : List(U8), U64 -> U64
	skip_space = |bytes, at| {
		var $at = at
		while JsonValue.is_space(bytes.get($at)) {
			$at = $at + 1
		}
		$at
	}

	is_space : Try(U8, _) -> Bool
	is_space = |got|
		match got {
			Ok(byte) => byte == ' ' or byte == '\n' or byte == '\r' or byte == '\t'
			Err(_) => Bool.False
		}

	## Write a compact JSON value suitable for the release list.
	encode : JsonValue -> Str
	encode = |json|
		match json {
			Null => "null"
			Bool(b) => if (b) "true" else "false"
			Number(text) => text
			Text(s) => JsonValue.quoted(s)
			Array(items) => "[${Str.join_with(items.map(JsonValue.encode), ",")}]"
			Object(fields) => "{${Str.join_with(fields.map(|(key, item)| "${JsonValue.quoted(key)}:${JsonValue.encode(item)}"), ",")}}"
		}

	## A string in quotes, with what JSON requires escaped.
	quoted : Str -> Str
	quoted = |text| {
		# Field names and most values need no escaping.
		if !text.to_utf8().any(|byte| byte < 0x20 or byte == '"' or byte == '\\') {
			return "\"${text}\""
		}
		var $out = ['"']
		for byte in text.to_utf8() {
			$out =
				match byte {
					'"' => $out.concat(['\\', '"'])
					'\\' => $out.concat(['\\', '\\'])
					'\n' => $out.concat(['\\', 'n'])
					'\r' => $out.concat(['\\', 'r'])
					'\t' => $out.concat(['\\', 't'])
					_ if byte < 0x20 => $out.concat(['\\', 'u', '0', '0', JsonValue.hex_digit(byte // 16), JsonValue.hex_digit(byte % 16)])
					_ => $out.append(byte)
				}
		}
		Str.from_utf8($out.append('"')) ?? "\"\""
	}

	hex_digit : U8 -> U8
	hex_digit = |n| if (n < 10) '0' + n else 'a' + n - 10

	## The field `key` of an object.
	field : JsonValue, Str -> Try(JsonValue, [Missing])
	field = |json, key|
		match json {
			Object(fields) =>
				match fields.find_first(|(name, _)| name == key) {
					Ok((_, found)) => Ok(found)
					Err(_) => Err(Missing)
				}
			_ => Err(Missing)
		}
}

## Read an object with keys in source order and values of several kinds.
expect JsonValue.parse("{\"a\": [1, -2, true, null], \"b\": \"x\"}") == Ok(JsonValue.Object([("a", JsonValue.Array([JsonValue.Number("1"), JsonValue.Number("-2"), JsonValue.Bool(Bool.True), JsonValue.Null])), ("b", JsonValue.Text("x"))]))

## Escapes read as what they stand for, including a surrogate pair.
expect JsonValue.parse("\"a\\n\\\"b\\u00e9\\ud83c\\udfb5\"") == Ok(JsonValue.Text("a\n\"bé🎵"))

## Plain Unicode and escaped controls both round-trip through JSON strings.
expect ["", "Écho 🎵", "first\nsecond", "\"", "\\", "\t", "\r"].all(
	|s| JsonValue.parse(JsonValue.encode(JsonValue.Text(s))) == Ok(JsonValue.Text(s)),
)

## Encoding then parsing gives the value back.
expect {
	value = JsonValue.Object([("name", JsonValue.Text("Ember \"Tunnel\"\n")), ("sizes", JsonValue.Array([JsonValue.Number("200"), JsonValue.Number("-380")])), ("layers", JsonValue.Array([JsonValue.Object([("on", JsonValue.Bool(Bool.False))]), JsonValue.Object([])]))])
	JsonValue.parse(JsonValue.encode(value)) == Ok(value)
}

## Preserve large integers and the full JSON number grammar.
expect ["18446744073709551615", "-3.125e+5", "0", "-0", "6E-12"].all(|s| JsonValue.parse(s) == Ok(JsonValue.Number(s)))

## A partial fraction, exponent or leading sign must fail.
expect ["+1", "1e", "-.5", "1.", "1.e1", "1E-"].all(|s| JsonValue.parse(s).is_err())

## Reject trailing commas, missing colons, leading zeroes and empty input.
expect JsonValue.parse("[1,]").is_err() and JsonValue.parse("{\"a\" 1}").is_err() and JsonValue.parse("01").is_err() and JsonValue.parse("").is_err()

## Reject duplicate keys, unpaired surrogates and trailing text.
expect JsonValue.parse("{\"a\": 1, \"a\": 2}").is_err() and JsonValue.parse("\"\\ud800\"").is_err() and JsonValue.parse("[1] x").is_err()

## Reject excessive nesting and accept a shallower array.
expect JsonValue.parse(Str.repeat("[", 40)).is_err() and JsonValue.parse("${Str.repeat("[", 20)}${Str.repeat("]", 20)}").is_ok()
