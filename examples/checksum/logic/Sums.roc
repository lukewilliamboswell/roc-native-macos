## Read a publisher's GNU or BSD SHA-256 list, preserving the exact names.
## Only the comparison index strips directory components. No path in a list
## is opened or interpreted as a local file.
import Digest

## Find the digests of some files in a sum list, a chunk at a time. The list
## can be far longer than what is looked for, so only that is kept.
Sums := [].{

	## A GNU space means text and an asterisk means binary. BSD has no mode.
	SumEntry := { name : Str, digest : Digest, mode : [Text, Binary] }.{
		is_eq : _
	}

	## Report physical line numbers even when the list contains blank lines.
	Error : [InvalidUtf8, EmptyList, MalformedLine({ line : U64, reason : Str })]

	## The digests that were found, each with the position of its name, and the
	## positions of the names to which the list gives different digests.
	Found : { digests : List((U64, Digest)), ambiguous : List(U64) }

	## A list that is being read. `wanted` gives each name its position, and
	## `rest` is the start of a line whose end has not come yet.
	Search :: { wanted : Dict(Str, U64), found : Dict(U64, Digest), ambiguous : Set(U64), lines : U64, entries : U64, rest : List(U8) }.{

		## Look for files by the names that a drop supplies.
		of : List(Str) -> Search
		of = |names| {
			wanted: names.fold_with_index(Dict.with_capacity(names.len()), |all, name, at| all.insert(name, at)),
			found: Dict.empty(),
			ambiguous: Set.empty(),
			lines: 0,
			entries: 0,
			rest: [],
		}

		## Take the next bytes of the list. They can end anywhere, also inside
		## a character.
		read : Search, List(U8) -> Try(Search, Error)
		read = |search, chunk| {
			bytes = search.rest.concat(chunk)
			var $search = { ..search, rest: [] }
			var $start = 0.U64
			var $at = search.rest.len()
			for byte in chunk {
				if byte == '\n' {
					$search = take_line($search, bytes.sublist({ start: $start, len: $at - $start }))?
					$start = $at + 1
				}
				$at = $at + 1
			}
			rest = bytes.drop_first($start)
			fits(rest, $search.lines + 1)?
			Ok({ ..$search, rest })
		}

		## The list has ended. Say what it has for the names.
		finish : Search -> Try(Found, Error)
		finish = |search| {
			last = if (search.rest.is_empty()) search else take_line({ ..search, rest: [] }, search.rest)?
			if last.entries == 0 {
				return Err(EmptyList)
			}
			digests = last.found.to_list().drop_if(|(at, _)| last.ambiguous.contains(at))
			Ok({ digests, ambiguous: last.ambiguous.to_list() })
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

## Check a line, and keep its digest if a file with that name is wanted. A
## drop supplies a basename, even if the publisher listed a path. Two
## different digests for it leave that file without one, and the others keep
## theirs.
take_line : Sums.Search, List(U8) -> Try(Sums.Search, Sums.Error)
take_line = |search, bytes| {
	number = search.lines + 1
	fits(bytes, number)?
	text = Str.from_utf8(bytes) ? |_| InvalidUtf8
	line = text.drop_suffix("\r")
	if line.trim().is_empty() {
		return Ok({ ..search, lines: number })
	}
	{ name, hex } = parse_line(line) ? |reason| MalformedLine({ line: number, reason })
	read = { ..search, lines: number, entries: search.entries + 1 }
	match search.wanted.get(basename(name)) {
		Err(_) => Ok(read)
		Ok(at) => {
			digest = Digest.from_str(hex) ? |_| MalformedLine({ line: number, reason: "expected 64 hex digits" })
			match search.found.get(at) {
				Err(_) => Ok({ ..read, found: read.found.insert(at, digest) })
				Ok(held) => Ok(if (held == digest) read else { ..read, ambiguous: read.ambiguous.insert(at) })
			}
		}
	}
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

## Read a whole list at once.
look_up : List(Str), List(U8) -> Try(Sums.Found, Sums.Error)
look_up = |names, bytes| Sums.Search.of(names).read(bytes)?.finish()

## GNU markers are distinct from a leading star or space in a name.
## BSD uses the final separator, even when the name contains one too.
expect {
	hex = Str.repeat("A", 64)
	digest = Digest.from_str(hex)?
	list = "${hex}  *a b\r\n${hex} * b\nSHA256 (Folder/fi) = le) = ${hex}".to_utf8()
	look_up([" b", "absent", "fi) = le", "*a b"], list) == Ok({ digests: [(3, digest), (0, digest), (2, digest)], ambiguous: [] })
}

## Reading and writing preserve the distinction between literal slash
## escapes and line breaks, including on a binary-mode line.
expect {
	digest = Digest.from_str(Str.repeat("7", 64))?
	name = "*Café (2)\\n\nfile\r"
	look_up([name], Sums.render([Sums.SumEntry.{ name, digest, mode: Binary }]).to_utf8()) == Ok({ digests: [(0, digest)], ambiguous: [] })
}

## An invalid line rejects even a valid prefix. Keep source line numbers.
expect look_up([], [0xff]) == Err(InvalidUtf8)
expect look_up([], "\n  \r\n".to_utf8()) == Err(EmptyList)
expect look_up([], []) == Err(EmptyList)
expect {
	hex = Str.repeat("a", 64)
	match look_up([], "${hex}  report\n\nwrong".to_utf8()) {
		Err(MalformedLine({ line: 3, .. })) => Bool.True
		_ => Bool.False
	}
}

## A file without line breaks is not gathered in memory, and a line that is
## complete in one chunk may be no longer.
expect [[], ['\n']].all(|end| look_up([], List.repeat('a', longest_line + 1).concat(end)) == Err(MalformedLine({ line: 1, reason: "the line is too long" })))

## Where a chunk ends makes no difference to that, before the limit or at it.
expect [1, longest_line // 2, longest_line, longest_line + 1].all(
	|first| {
		line = List.repeat('a', longest_line + 1)
		read = Sums.Search.of([]).read(line.take_first(first)).map_ok(|search| search.read(line.drop_first(first)))
		answer = match read {
			Ok(Ok(search)) => search.finish()
			Ok(Err(problem)) => Err(problem)
			Err(problem) => Err(problem)
		}
		answer == Err(MalformedLine({ line: 1, reason: "the line is too long" }))
	},
)

## Reject bad delimiters, missing names, binary text and truncated digest bytes.
expect {
	hex = Str.repeat("a", 64)
	["${hex} bad", "${hex}  ", "${hex} *folder/", "SHA256 () = ${hex}", "${hex} *a\u(0000)b", "\\${hex} *bad\\x", "${Str.repeat("0", 63)}é  bad"].all(|line| look_up([], line.to_utf8()).is_err())
}

## Matching by basename must not let one path override a different digest.
## It says so for a file that is wanted, and still answers for the others.
expect {
	left = Str.repeat("0", 64)
	right = Str.repeat("1", 64)
	list = "${left}  one/app\n${right}  two/app\n${left}  tool\n${left}  app\n".to_utf8()
	digest = Digest.from_str(left)?
	look_up(["app", "tool"], list) == Ok({ digests: [(1, digest)], ambiguous: [0] }) and look_up(["other"], list) == Ok({ digests: [], ambiguous: [] })
}
