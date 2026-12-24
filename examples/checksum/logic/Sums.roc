## Read a publisher's GNU or BSD SHA-256 list, preserving the exact names. No path in a
## list is opened, and one that leaves the list's folder names no file.
import Digest

## Read a sum list a chunk at a time. It can have any length, because each chunk gives
## its entries and nothing else is kept.
Sums := [].{

	## A GNU space means text and an asterisk means binary. BSD has no mode.
	SumEntry := { name : Str, digest : Digest, mode : [Text, Binary] }.{
		is_eq : _
	}

	## A file that the list names. `path` is as the list has it, from the list's folder,
	## and `base` its last part, which is all that a dropped file has.
	Listed : { path : Str, base : Str, digest : Digest }

	## Report physical line numbers even when the list contains blank lines.
	Error : [InvalidUtf8, EmptyList, MalformedLine({ line : U64, reason : Str })]

	## Whether a file is a list, by its name. A list is never counted as a download.
	is_list : Str -> Bool
	is_list = |name| {
		lower = name.with_ascii_lowercased()
		lower == "sha256sums" or lower.ends_with(".sha256") or lower.ends_with(".sha256sum")
	}

	## A list that is being read. `rest` is the start of a line whose end has not come yet.
	Reader :: { lines : U64, entries : U64, rest : List(U8) }.{

		start : Reader
		start = { lines: 0, entries: 0, rest: [] }

		## Take the next bytes of the list. They can end anywhere, also inside a character.
		read : Reader, List(U8) -> Try((List(Listed), Reader), Error)
		read = |reader, chunk| {
			bytes = reader.rest.concat(chunk)
			var $lines = reader.lines
			var $found = []
			var $start = 0.U64
			var $at = reader.rest.len()
			for byte in chunk {
				if byte == '\n' {
					$lines = $lines + 1
					$found = take_line($found, bytes.sublist({ start: $start, len: $at - $start }), $lines)?
					$start = $at + 1
				}
				$at = $at + 1
			}
			rest = bytes.drop_first($start)
			fits(rest, $lines + 1)?
			Ok(($found, { lines: $lines, entries: reader.entries + $found.len(), rest }))
		}

		## The list has ended. The last line can have no line break.
		finish : Reader -> Try(List(Listed), Error)
		finish = |{ lines, entries, rest }| {
			last = if (rest.is_empty()) [] else take_line([], rest, lines + 1)?
			if (entries + last.len() == 0) Err(EmptyList) else Ok(last)
		}
	}

	## GNU form preserves the mode and quotes backslashes and line breaks.
	render : List(SumEntry) -> Str
	render = |entries| Str.join_with(entries.map(render_entry), "")
}

## No path on macOS is as long as this.
longest_line : U64
longest_line = 16_384

## Refuse a line at the same length wherever the chunks of the list end.
fits : List(U8), U64 -> Try({}, Sums.Error)
fits = |line, number| if (line.len() > longest_line) Err(MalformedLine({ line: number, reason: "the line is too long" })) else Ok({})

## Check a line and add what it names. Blank lines name nothing.
take_line : List(Sums.Listed), List(U8), U64 -> Try(List(Sums.Listed), Sums.Error)
take_line = |found, bytes, number| {
	fits(bytes, number)?
	text = Str.from_utf8(bytes) ? |_| InvalidUtf8
	line = text.drop_suffix("\r")
	if line.trim().is_empty() {
		return Ok(found)
	}
	{ name, hex } = parse_line(line) ? |reason| MalformedLine({ line: number, reason })
	digest = Digest.from_str(hex) ? |_| MalformedLine({ line: number, reason: "expected 64 hex digits" })
	path = name.drop_prefix("./")
	Ok(found.append({ path, base: basename(path), digest }))
}

## A slash separates publisher directories. A literal backslash can be
## part of a macOS filename.
basename : Str -> Str
basename = |name| if (name.contains("/")) (name.split_on("/").last() ?? name) else name

## A line's name and the digits of its digest. They share the line's memory,
## because a list can have many lines and few are wanted.
##
## The digest is fixed width at one end. Reading BSD from the right
## preserves closing parentheses and " = " inside the filename.
parse_line : Str -> Try({ name : Str, hex : Str }, Str)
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
		return named(name, hex_text(bytes.take_last(64))?)
	}
	escaped = line.starts_with("\\")
	bytes = line.drop_prefix("\\").to_utf8()
	hex = hex_text(bytes.take_first(64))?
	if bytes.get(64) != Ok(' ') {
		return Err("expected a space after the digest")
	}
	if bytes.get(65) != Ok(' ') and bytes.get(65) != Ok('*') {
		return Err("expected a second space or an asterisk before the name")
	}
	name = if (escaped) unescape(bytes.drop_first(66))? else {
		Str.from_utf8(bytes.drop_first(66)) ? |_| "expected a file name"
	}
	named(name, hex)
}

## A sum file has exactly 64 consecutive ASCII hex digits per digest.
hex_text : List(U8) -> Try(Str, Str)
hex_text = |bytes| {
	digits = bytes.len() == 64 and bytes.all(|byte| (byte >= '0' and byte <= '9') or (byte >= 'a' and byte <= 'f') or (byte >= 'A' and byte <= 'F'))
	if (digits) Str.from_utf8(bytes).map_err(|_| "expected 64 hex digits") else Err("expected 64 hex digits")
}

## Neither an empty name nor a directory identifies a download.
named : Str, Str -> Try({ name : Str, hex : Str }, Str)
named = |name, hex| if (name.is_empty() or name.ends_with("/")) Err("expected a file name") else Ok({ name, hex })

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

## Read a whole list in pieces of a size.
read_all : List(U8), U64 -> Try(List(Sums.Listed), Sums.Error)
read_all = |bytes, size| {
	var $reader = Sums.Reader.start
	var $rest = bytes
	var $found = []
	while !$rest.is_empty() {
		(found, reader) = $reader.read($rest.take_first(size))?
		$found = $found.concat(found)
		$reader = reader
		$rest = $rest.drop_first(size)
	}
	Ok($found.concat($reader.finish()?))
}

listed : Str, Digest -> Sums.Listed
listed = |path, digest| { path, base: basename(path), digest }

## GNU markers are distinct from a leading star or space in a name.
## BSD uses the final separator, even when the name contains one too.
expect {
	hex = Str.repeat("A", 64)
	digest = Digest.from_str(hex)?
	list = "${hex}  *a b\r\n${hex} * b\nSHA256 (./Folder/fi) = le) = ${hex}".to_utf8()
	[1, 70, 1000].all(|size| read_all(list, size) == Ok([listed("*a b", digest), listed(" b", digest), { path: "Folder/fi) = le", base: "fi) = le", digest }]))
}

## Reading and writing preserve the distinction between literal slash
## escapes and line breaks, including on a binary-mode line.
expect {
	digest = Digest.from_str(Str.repeat("7", 64))?
	name = "*Café (2)\\n\nfile\r"
	read_all(Sums.render([Sums.SumEntry.{ name, digest, mode: Binary }]).to_utf8(), 1000) == Ok([listed(name, digest)])
}

## An invalid line rejects even a valid prefix. Keep source line numbers.
expect read_all([0xff], 9) == Err(InvalidUtf8)
expect read_all("\n  \r\n".to_utf8(), 9) == Err(EmptyList)
expect read_all([], 9) == Err(EmptyList)
expect {
	hex = Str.repeat("a", 64)
	match read_all("${hex}  report\n\nwrong".to_utf8(), 50) {
		Err(MalformedLine({ line: 3, .. })) => Bool.True
		_ => Bool.False
	}
}

## A file without line breaks is not gathered in memory. Where a chunk ends makes no
## difference, before the limit or at it.
expect [1000, longest_line // 2, longest_line, longest_line + 1, longest_line + 2].all(
	|size| [[], ['\n']].all(|end| read_all(List.repeat('a', longest_line + 1).concat(end), size) == Err(MalformedLine({ line: 1, reason: "the line is too long" }))),
)

## Reject bad delimiters, missing names, binary text and truncated digest bytes.
expect {
	hex = Str.repeat("a", 64)
	["${hex} bad", "${hex}  ", "${hex} *folder/", "SHA256 () = ${hex}", "${hex} *a\u(0000)b", "\\${hex} *bad\\x", "${Str.repeat("0", 63)}é  bad"].all(|line| read_all(line.to_utf8(), 1000).is_err())
}

expect ["SHA256SUMS", "App.sha256", "App.SHA256SUM"].all(Sums.is_list) and !Sums.is_list("App.sha256.zip")
