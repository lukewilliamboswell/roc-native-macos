## Read a publisher's GNU or BSD SHA-256 list, preserving the exact names.
## Only the comparison index strips directory components. No path in a list
## is opened or interpreted as a local file.
import Digest

## Parse and index the complete sum list before publishing any matches.
Sums := [].{

	## A GNU space means text and an asterisk means binary. BSD has no mode.
	SumEntry := { name : Str, digest : Digest, mode : [Text, Binary] }.{
		is_eq : _
	}

	## Report physical line numbers even when the list contains blank lines.
	Error : [InvalidUtf8, EmptyList, MalformedLine({ line : U64, reason : Str })]

	## Validate the whole file before handing any entries to the caller.
	parse : List(U8) -> Try(List(SumEntry), Error)
	parse = |bytes| {
		text = Str.from_utf8(bytes) ? |_| InvalidUtf8
		var $number = 0.U64
		# Reserve for typical fixtures without allocating an entry for every
		# newline in a large file made mostly of empty lines.
		var $entries = List.with_capacity((bytes.len() // 68).min(16_384))
		var $remaining = text
		while !$remaining.is_empty() {
			{ before: physical, after: rest } = $remaining.split_first("\n") ?? { before: $remaining, after: "" }
			$remaining = rest
			$number = $number + 1
			line = physical.drop_suffix("\r")
			if !line.trim().is_empty() {
				match parse_line(line) {
					Ok(entry) => {
						$entries = $entries.append(entry)
					}
					Err(reason) => return Err(MalformedLine({ line: $number, reason }))
				}
			}
		}
		if ($entries.is_empty()) Err(EmptyList) else Ok($entries)
	}

	## GNU form preserves the mode and quotes backslashes and line breaks.
	render : List(SumEntry) -> Str
	render = |entries| Str.join_with(entries.map(render_entry), "")

	## A drop supplies a basename, even if the publisher listed a path.
	to_dict : List(SumEntry) -> Dict(Str, Digest)
	to_dict = |entries| entries.fold(Dict.with_capacity(entries.len()), |index, entry| index.insert(basename(entry.name), entry.digest))

	## Refuse an ambiguous list instead of silently choosing one digest
	## when different folders have downloads with the same name.
	checked_index : List(SumEntry) -> Try(Dict(Str, Digest), [ConflictingName(Str)])
	checked_index = |entries| {
		index = Sums.to_dict(entries)
		for entry in entries {
			name = basename(entry.name)
			if index.get(name) != Ok(entry.digest) {
				return Err(ConflictingName(name))
			}
		}
		Ok(index)
	}
}

## A slash separates publisher directories. A literal backslash can be
## part of a macOS filename.
basename : Str -> Str
basename = |name| if (name.contains("/")) (name.split_on("/").last() ?? name) else name

## The digest is fixed width at one end. Reading BSD from the right
## preserves closing parentheses and " = " inside the filename.
parse_line : Str -> Try(Sums.SumEntry, Str)
parse_line = |line| {
	if line.contains("\u(0000)") or line.contains("\r") {
		return Err("unexpected control character")
	}
	if line.starts_with("SHA256 (") {
		bytes = line.drop_prefix("SHA256 (").to_utf8()
		if bytes.len() < 68 {
			return Err("expected a file name and 64 hex digits")
		}
		before = Str.from_utf8(bytes.drop_last(64)) ? |_| "expected a SHA-256 digest"
		if !before.ends_with(") = ") {
			return Err("expected ) = before the digest")
		}
		name = before.drop_suffix(") = ")
		digest = parse_hex(bytes.take_last(64))?
		return make_entry(name, digest, Text)
	}
	escaped = line.starts_with("\\")
	bytes = line.drop_prefix("\\").to_utf8()
	digest = parse_hex(bytes.take_first(64))?
	if bytes.get(64) != Ok(' ') {
		return Err("expected a space after the digest")
	}
	mode = match bytes.get(65) {
		Ok(' ') => Text
		Ok('*') => Binary
		_ => return Err("expected a second space or an asterisk before the name")
	}
	name = if (escaped) unescape(bytes.drop_first(66))? else {
		Str.from_utf8(bytes.drop_first(66)) ? |_| "expected a file name"
	}
	make_entry(name, digest, mode)
}

## A sum file has exactly 64 consecutive ASCII hex digits per digest.
parse_hex : List(U8) -> Try(Digest, Str)
parse_hex = |bytes| {
	text = Str.from_utf8(bytes) ? |_| "expected 64 hex digits"
	Digest.from_str(text).map_err(|_| "expected 64 hex digits")
}

## Neither an empty name nor a directory identifies a download.
make_entry : Str, Digest, [Text, Binary] -> Try(Sums.SumEntry, Str)
make_entry = |name, digest, mode|
	if (name.is_empty() or name.ends_with("/")) Err("expected a file name") else Ok(Sums.SumEntry.{ name, digest, mode })

## Decode escapes only on a GNU line marked with an initial backslash.
unescape : List(U8) -> Try(Str, Str)
unescape = |name| {
	var $escaping = Bool.False
	var $out = []
	for byte in name {
		if $escaping {
			next = match byte {
				'\\' => '\\'
				'n' => '\n'
				'r' => '\r'
				_ => return Err("unknown file name escape")
			}
			$out = $out.append(next)
			$escaping = Bool.False
		} else if byte == '\\' {
			$escaping = Bool.True
		} else {
			$out = $out.append(byte)
		}
	}
	if $escaping {
		return Err("unfinished file name escape")
	}
	Str.from_utf8($out).map_err(|_| "expected a file name")
}

## Mark an escaped name in front of the digest, as GNU sha256sum does.
render_entry : Sums.SumEntry -> Str
render_entry = |entry| {
	name = entry.name
	mode = if (entry.mode == Text) " " else "*"
	escaped = name.replace_each("\\", "\\\\").replace_each("\r", "\\r").replace_each("\n", "\\n")
	prefix = if (name == escaped) "" else "\\"
	"${prefix}${entry.digest.to_str()} ${mode}${escaped}\n"
}

## GNU markers are distinct from a leading star or space in a name.
## BSD uses the final separator, even when the name contains one too.
expect {
	hex = Str.repeat("A", 64)
	entries = Sums.parse("${hex}  *a b\r\n${hex} * b\nSHA256 (Folder/fi) = le) = ${hex}".to_utf8())?
	entries.map(|e| (e.name, e.mode)) == [("*a b", Text), (" b", Binary), ("Folder/fi) = le", Text)] and
		Sums.parse(Sums.render(entries).to_utf8()) == Ok(entries) and Sums.to_dict(entries).get("fi) = le") == Digest.from_str(hex)
}

## Reading and writing preserve the distinction between literal slash
## escapes and line breaks, including on a binary-mode line.
expect {
	digest = Digest.from_str(Str.repeat("7", 64))?
	entries = [Sums.SumEntry.{ name: "*Café (2)\\n\nfile\r", digest, mode: Binary }]
	Sums.parse(Sums.render(entries).to_utf8()) == Ok(entries)
}

## An invalid line rejects even a valid prefix. Keep source line numbers.
expect Sums.parse([0xff]) == Err(InvalidUtf8)
expect Sums.parse("\n  \r\n".to_utf8()) == Err(EmptyList)
expect {
	hex = Str.repeat("a", 64)
	match Sums.parse("${hex}  report\n\nwrong".to_utf8()) {
		Err(MalformedLine({ line: 3, .. })) => Bool.True
		_ => Bool.False
	}
}

## Reject bad delimiters, missing names, binary text and truncated digest bytes.
expect {
	hex = Str.repeat("a", 64)
	["${hex} bad", "${hex}  ", "${hex} *folder/", "SHA256 () = ${hex}", "${hex} *a\u(0000)b", "\\${hex} *bad\\x", "${Str.repeat("0", 63)}é  bad"].all(|line| Sums.parse(line.to_utf8()).is_err())
}

## Matching by basename must not let one path override a different digest.
expect {
	left = Str.repeat("0", 64)
	right = Str.repeat("1", 64)
	entries = Sums.parse("${left}  one/app\n${right}  two/app\n".to_utf8())?
	Sums.checked_index(entries) == Err(ConflictingName("app"))
}
