## A SHA-256 digest in canonical lowercase hex. This module deals only in
## the result. The host reads the file and computes the digest.
Digest :: Str.{
	is_eq : _
	to_hash : _

	## Ignore ASCII whitespace when pasting a wrapped digest. InvalidHex
	## points at the first bad character in the original text, counting from zero.
	from_str : Str -> Try(Digest, [WrongLength({ expected : U64, actual : U64 }), InvalidHex({ index : U64, char : Str })])
	from_str = |text| {
		bytes = text.to_utf8()
		var $digits = List.with_capacity(64)
		var $count = 0.U64
		var $index = 0.U64
		for byte in bytes {
			if !(byte == ' ' or (byte >= 9 and byte <= 13)) {
				if !((byte >= '0' and byte <= '9') or (byte >= 'a' and byte <= 'f') or (byte >= 'A' and byte <= 'F')) {
					return Err(InvalidHex({ index: $index, char: first_char(bytes.drop_first($index)) }))
				}
				if $count < 64 {
					$digits = $digits.append(if (byte >= 'A' and byte <= 'F') byte + 32 else byte)
				}
				$count = $count + 1
			}
			$index = $index + 1
		}
		if $count != 64 {
			return Err(WrongLength({ expected: 64, actual: $count }))
		}
		Ok(Digest.(Str.from_utf8($digits) ?? crash "Hex digits are ASCII."))
	}

	## A successful host calculation supplies exactly 32 bytes.
	from_bytes : List(U8) -> Try(Digest, [WrongSize])
	from_bytes = |bytes| {
		if bytes.len() != 32 {
			return Err(WrongSize)
		}
		alphabet = "0123456789abcdef".to_utf8()
		var $digits = List.with_capacity(64)
		for byte in bytes {
			$digits = $digits.append(alphabet.get((byte // 16).to_u64()) ?? crash "High nibble outside 0..15.")
				.append(alphabet.get((byte % 16).to_u64()) ?? crash "Low nibble outside 0..15.")
		}
		Ok(Digest.(Str.from_utf8($digits) ?? crash "Hex digits are ASCII."))
	}

	## The form shown in a file row and written to reports.
	to_str : Digest -> Str
	to_str = |Digest.(text)| text

	## Report the position of the first differing hex digit, starting at zero.
	first_diff : Digest, Digest -> [Identical, DiffersAt(U64)]
	first_diff = |actual, expected| {
		if actual == expected {
			return Identical
		}
		right = expected.to_str().to_utf8()
		var $index = 0.U64
		for digit in actual.to_str().to_utf8() {
			if right.get($index) != Ok(digit) {
				return DiffersAt($index)
			}
			$index = $index + 1
		}
		Identical
	}
}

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
