## The 32 bytes of a SHA-256 digest. This module deals only in the result. The
## host reads the file and computes the digest. Only the rows in sight need hex,
## so the bytes stay as they came.
Digest :: List(U8).{
	is_eq : _
	to_hash : _
	encoder_for : _
	parser_for : _

	## Ignore ASCII whitespace when pasting a wrapped digest. InvalidHex
	## points at the first bad character in the original text, counting from zero.
	from_str : Str -> Try(Digest, [WrongLength({ expected : U64, actual : U64 }), InvalidHex({ index : U64, char : Str })])
	from_str = |text| {
		bytes = text.to_utf8()
		var $bytes = List.with_capacity(32)
		var $high = 0.U8
		var $count = 0.U64
		var $index = 0.U64
		for byte in bytes {
			if !(byte == ' ' or (byte >= 9 and byte <= 13)) {
				if !((byte >= '0' and byte <= '9') or (byte >= 'a' and byte <= 'f') or (byte >= 'A' and byte <= 'F')) {
					return Err(InvalidHex({ index: $index, char: first_char(bytes.drop_first($index)) }))
				}
				value = if (byte <= '9') byte - '0' else byte % 32 + 9
				if $count % 2 == 0 {
					$high = value
				} else if $count < 64 {
					$bytes = $bytes.append($high * 16 + value)
				}
				$count = $count + 1
			}
			$index = $index + 1
		}
		if $count != 64 {
			return Err(WrongLength({ expected: 64, actual: $count }))
		}
		Ok(Digest.($bytes))
	}

	## A successful host calculation supplies exactly 32 bytes.
	from_bytes : List(U8) -> Try(Digest, [WrongSize])
	from_bytes = |bytes| if (bytes.len() == 32) Ok(Digest.(bytes)) else Err(WrongSize)

	## The lowercase hex shown in a file row and written to reports.
	to_str : Digest -> Str
	to_str = |Digest.(bytes)| {
		var $digits = List.with_capacity(64)
		for byte in bytes {
			$digits = $digits.append(hex_digit(byte // 16)).append(hex_digit(byte % 16))
		}
		Str.from_utf8($digits) ?? crash "Hex digits are ASCII."
	}

	## Report the position of the first differing hex digit, starting at zero.
	first_diff : Digest, Digest -> [Identical, DiffersAt(U64)]
	first_diff = |Digest.(actual), Digest.(expected)| {
		var $index = 0.U64
		for byte in actual {
			other = expected.get($index) ?? crash "Every digest has 32 bytes."
			if byte != other {
				return DiffersAt(2 * $index + (if (byte // 16 == other // 16) 1 else 0))
			}
			$index = $index + 1
		}
		Identical
	}
}

hex_digit : U8 -> U8
hex_digit = |value| if (value < 10) '0' + value else 'a' + value - 10

## Before the first refusal every byte was ASCII, so this starts at a
## character boundary. Include the entire offending UTF-8 character.
first_char : List(U8) -> Str
first_char = |bytes| {
	for count in [1, 2, 3, 4] {
		match Str.from_utf8(bytes.take_first(count)) {
			Ok(char) => return char
			Err(_) => {}
		}
	}
	"?"
}

## Pasted line breaks, tabs and both cases normalize to the same value.
expect {
	pasted = Digest.from_str(Str.repeat(" aB\tCd\r\n", 16))?
	raw = Digest.from_bytes(List.repeat([0xab, 0xcd], 16).join())?
	pasted == raw and pasted.to_str() == Str.repeat("abcd", 16) and pasted.first_diff(raw) == Identical
}

## A short or overlong string reports its digit count. A Unicode error
## contains the bad character rather than a fragment of its encoding.
expect Digest.from_str(" \n A ") == Err(WrongLength({ expected: 64, actual: 1 }))
expect Digest.from_str(Str.repeat("0", 65)) == Err(WrongLength({ expected: 64, actual: 65 }))
expect Digest.from_str("0 A✓f") == Err(InvalidHex({ index: 3, char: "✓" }))
expect Digest.from_str("a🧭") == Err(InvalidHex({ index: 1, char: "🧭" }))
expect Digest.from_bytes([]) == Err(WrongSize)

## A difference in either end of the digest has the correct index.
expect {
	zero = Digest.from_str(Str.repeat("0", 64))?
	rest = Str.repeat("0", 63)
	zero.first_diff(Digest.from_str("a${rest}")?) == DiffersAt(0) and zero.first_diff(Digest.from_str("${rest}a")?) == DiffersAt(63)
}

## The second digit of a byte can be the first that differs.
expect {
	left = Digest.from_str("a0${Str.repeat("0", 62)}")?
	left.first_diff(Digest.from_str("af${Str.repeat("0", 62)}")?) == DiffersAt(1)
}

## Every byte keeps its value in hex and back.
expect {
	digests = List.repeat({}, 8).map_with_index(
		|_, row| {
			bytes = List.repeat({}, 32).map_with_index(|_, at| (row * 32 + at).to_u8_wrap())
			Digest.from_bytes(bytes) ?? crash "A digest has 32 bytes."
		},
	)
	digests.all(|digest| Digest.from_str(digest.to_str()) == Ok(digest))
}
