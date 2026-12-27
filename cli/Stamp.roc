import cli.Path
import Universal

## What the tool writes into the header of each program that Roc has linked: the
## macOS SDK version, which AppKit and the Swift runtime read to choose how they
## behave, and a UUID, by which macOS tells programs apart. See "The SDK version
## of a program" and "The UUID of a program" in docs/architecture-build.adoc.
# TODO(roc-sdk-version)
# TODO(roc-no-uuid)
Stamp := [].{

	## The one version that every program gets.
	sdk : Str
	sdk = "15.0"

	Problem : [NotAProgram, NoSdkVersion, UnknownSignature, NoRoom]

	## Write the version and a UUID into a thin program on disk. It keeps its
	## permissions. `owner` is what tells the app from another with the same code.
	program! : Str, Str => Try({}, _)
	program! = |file, owner| {
		path = Path.utf8(file)
		bytes = Path.read_bytes!(path)?
		named = Stamp.write(bytes, Stamp.sdk) ? |problem| NotStamped({ program: file, problem })
		stamped = Stamp.identify(named, owner) ? |problem| NotStamped({ program: file, problem })
		if stamped != bytes {
			Path.write_bytes!(path, stamped)?
		}
		Ok({})
	}

	## The version in a thin program's header.
	read : List(U8) -> Try(Str, Problem)
	read = |bytes| {
		{ sdk_at, .. } = layout(bytes)?
		Ok("${byte(bytes, sdk_at + 2).to_str()}.${byte(bytes, sdk_at + 1).to_str()}")
	}

	## The program with another version.
	write : List(U8), Str -> Try(List(U8), Problem)
	write = |bytes, version| {
		{ sdk_at, signature_at, .. } = layout(bytes)?
		sealed(put(bytes, sdk_at, encoded(version)), signature_at, { start: sdk_at, len: 4 })
	}

	## The program with a UUID made from its bytes and `owner`, so the same build
	## gives the same one. A program that has a UUID keeps it. The command goes
	## into the unused space between the load commands and the first section.
	identify : List(U8), Str -> Try(List(U8), Problem)
	identify = |bytes, owner| {
		{ signature_at, commands_end, content_at, has_uuid, .. } = layout(bytes)?
		if has_uuid {
			return Ok(bytes)
		}
		unused = bytes.sublist({ start: commands_end, len: uuid_size })
		if commands_end + uuid_size > content_at or unused.any(|b| b != 0) {
			return Err(NoRoom)
		}
		counts = le([Universal.le32(bytes, 16) + 1, Universal.le32(bytes, 20) + uuid_size.to_u32_wrap()])
		command = le([0x1B, uuid_size.to_u32_wrap()]).concat(uuid(bytes, owner))
		header = put(put(bytes.take_first(commands_end), 16, counts), commands_end, command)
		sealed(put(bytes, 0, header), signature_at, { start: 0, len: header.len() })
	}
}

## The size of `LC_UUID`: its kind, its size and 16 bytes.
uuid_size : U64
uuid_size = 24

## A UUID of version 8, whose bits the maker chooses (RFC 9562), from a hash.
uuid : List(U8), Str -> List(U8)
uuid = |bytes, owner| {
	content = Crypto.SHA256.hash(bytes).to_bytes()
	hash = Crypto.SHA256.hash(content.concat(owner.to_utf8())).to_bytes().take_first(16)
	versioned = put(hash, 6, [byte(hash, 6) % 16 + 0x80])
	put(versioned, 8, [byte(hash, 8) % 64 + 0x80])
}

## Roc's linker signs a program with a hash of each page, so each page that has
## changed gets its hash anew.
sealed : List(U8), [Unsigned, SignedAt(U64)], { start : U64, len : U64 } -> Try(List(U8), Stamp.Problem)
sealed = |changed, signature_at, { start, len }| match signature_at {
	Unsigned => Ok(changed)
	SignedAt(at) => {
		{ hashes_at, page_size, limit } = directory(changed, at)?
		first = start // page_size
		last = (start + len - 1) // page_size
		if start + len > limit or hashes_at + 32 * (last + 1) > changed.len() {
			return Err(UnknownSignature)
		}
		var $hashes = []
		var $page = first
		while $page <= last {
			from = $page * page_size
			size = if (from + page_size < limit) page_size else limit - from
			$hashes = $hashes.concat(Crypto.SHA256.hash(changed.sublist({ start: from, len: size })).to_bytes())
			$page = $page + 1
		}
		Ok(put(changed, hashes_at + 32 * first, $hashes))
	}
}

## Where a program's parts are, from its load commands: the version in
## `LC_BUILD_VERSION`, the linker's signature in `LC_CODE_SIGNATURE` if there is
## one, the end of the commands, and the first section in an `LC_SEGMENT_64`.
Layout : { sdk_at : U64, signature_at : [Unsigned, SignedAt(U64)], commands_end : U64, content_at : U64, has_uuid : Bool }

layout : List(U8) -> Try(Layout, Stamp.Problem)
layout = |bytes| {
	_ = Universal.slice(bytes) ? |_| NotAProgram
	count = Universal.le32(bytes, 16).to_u64()
	var $at = 32
	var $left = count
	var $sdk_at = 0
	var $signature_at = Unsigned
	var $content_at = bytes.len()
	var $has_uuid = Bool.False
	while $left > 0 {
		size = Universal.le32(bytes, $at + 4).to_u64()
		if size < 8 or $at + size > bytes.len() {
			return Err(NotAProgram)
		}
		match Universal.le32(bytes, $at) {
			0x32 if size >= 24 => {
				$sdk_at = $at + 16
			}
			0x1D if size >= 16 => {
				$signature_at = SignedAt(Universal.le32(bytes, $at + 8).to_u64())
			}
			0x1B => {
				$has_uuid = Bool.True
			}
			0x19 if size >= 72 => {
				$content_at = first_section(bytes, $at, size, $content_at)
			}
			_ => {}
		}
		$at = $at + size
		$left = $left - 1
	}
	if $sdk_at == 0 {
		return Err(NoSdkVersion)
	}
	if $at != 32 + Universal.le32(bytes, 20).to_u64() {
		return Err(NotAProgram)
	}
	Ok({ sdk_at: $sdk_at, signature_at: $signature_at, commands_end: $at, content_at: $content_at, has_uuid: $has_uuid })
}

## The lowest place in the file where a section of this segment starts, if it is
## below `lowest`. A section of zeros has no bytes in the file, and names place 0.
first_section : List(U8), U64, U64, U64 -> U64
first_section = |bytes, at, size, lowest| {
	var $lowest = lowest
	var $section = at + 72
	while $section + 80 <= at + size {
		start = Universal.le32(bytes, $section + 48).to_u64()
		if start > 0 and start < $lowest {
			$lowest = start
		}
		$section = $section + 80
	}
	$lowest
}

## The page hashes of a linker's signature: one code directory with SHA-256, and
## nothing that covers the directory itself. A certificate's signature would, and
## its program must not change.
directory : List(U8), U64 -> Try({ hashes_at : U64, page_size : U64, limit : U64 }, Stamp.Problem)
directory = |bytes, at| {
	be32 = |offset| Universal.read_be32(bytes, offset)
	start = at + be32(at + 16).to_u64()
	kinds = [be32(at), be32(at + 8), be32(at + 12), be32(start)]
	if kinds != [0xFADE0CC0, 1, 0, 0xFADE0C02] or bytes.sublist({ start: start + 36, len: 2 }) != [32, 2] {
		return Err(UnknownSignature)
	}
	page_size = match byte(bytes, start + 39) {
		12 => 4096
		14 => 16_384
		_ => return Err(UnknownSignature)
	}
	limit = be32(start + 32).to_u64()
	if limit > at {
		return Err(UnknownSignature)
	}
	Ok({ hashes_at: start + be32(start + 16).to_u64(), page_size, limit })
}

byte : List(U8), U64 -> U8
byte = |bytes, at| bytes.get(at) ?? 0

put : List(U8), U64, List(U8) -> List(U8)
put = |bytes, at, new| bytes.take_first(at).concat(new).concat(bytes.drop_first(at + new.len()))

## `15.0` as the header has it, little-endian: patch, minor, and two bytes of major.
encoded : Str -> List(U8)
encoded = |version| match version.split_on(".").map(U8.from_str) {
	[Ok(major), Ok(minor)] => [0, minor, major, 0]
	_ => crash "Stamp: ${version} is not a version like 15.0"
}

le : List(U32) -> List(U8)
le = |values| values.map(|n| [0, 8, 16, 24].map(|by| n.shr_zf_wrap(by).to_u8_wrap())).join()

be : List(U32) -> List(U8)
be = |values| values.fold([], Universal.put_be32)

## A program of three pages of 4 KiB, whose first section starts at `text_at`,
## with the commands that matter after another of `other` bytes.
sample : U32, [Signed, Plain], { other : U32, text_at : U32 } -> List(U8)
sample = |cputype, signing, { other, text_at }| {
	signature = if (signing == Signed) le([0x1D, 16, 10_000, 200]) else le([0x2A, 16, 10_000, 200])
	version = le([0x32, 24, 1, 0x000B0000, 0x000B0000, 0])
	section = List.repeat(0, 48).concat(le([text_at])).concat(List.repeat(0, 28))
	zeros = List.repeat(0, 80)
	segment = le([0x19, 232]).concat(List.repeat(0, 64)).concat(section).concat(zeros)
	first = le([0x2A, other]).concat(List.repeat(7, other.to_u64() - 8))
	commands = first.concat(version).concat(signature).concat(segment)
	header = le([0xFEEDFACF, cputype, 0, 2, 4, commands.len().to_u32_wrap(), 0, 0]).concat(commands)
	unused = List.repeat(0, text_at.to_u64() - header.len())
	code = header.concat(unused).concat(List.repeat(0xA5, 10_000 - text_at.to_u64()))
	if signing == Plain {
		return code
	}
	hashes = page_hashes(code).join()
	directory_bytes = be([0xFADE0C02, 140, 0x20400, 0x20002, 44, 44, 0, 3, 10_000]).concat([32, 2, 0, 12]).concat(be([0]))
	code.concat(be([0xFADE0CC0, 160, 1, 0, 20])).concat(directory_bytes).concat(hashes)
}

roomy : { other : U32, text_at : U32 }
roomy = { other: 16, text_at: 1000 }

page_hashes : List(U8) -> List(List(U8))
page_hashes = |bytes| {
	code = bytes.take_first(10_000)
	[0, 1, 2].map(|page| Crypto.SHA256.hash(code.sublist({ start: page * 4096, len: 4096 })).to_bytes())
}

## Whether each page's hash in the signature is the page's.
holds : List(U8) -> Bool
holds = |bytes| bytes.drop_first(10_000 + 20 + 44) == page_hashes(bytes).join()

## Only the version and the hash of its page change, so each page's hash holds.
expect [Universal.arm64, Universal.x86_64].all(
	|cputype| {
		before = sample(cputype, Signed, roomy)
		after = Stamp.write(before, "15.0") ?? []
		hashes = 10_000 + 20 + 44
		Stamp.read(before) == Ok("11.0")
			and Stamp.read(after) == Ok("15.0")
			and after.len() == before.len()
			and holds(after)
			and after.drop_first(hashes + 32) == before.drop_first(hashes + 32)
			and Stamp.write(after, "11.0") == Ok(before)
	},
)

## Without a signature, only the version changes.
expect {
	before = sample(Universal.x86_64, Plain, roomy)
	after = Stamp.write(before, "26.2") ?? []
	Stamp.read(after) == Ok("26.2") and after.take_first(64) == before.take_first(64) and after.drop_first(68) == before.drop_first(68)
}

## The UUID is one more load command in the unused space. Nothing else changes
## but the header's two counts and the hashes of the pages.
expect [Universal.arm64, Universal.x86_64].all(
	|cputype| {
		before = sample(cputype, Signed, roomy)
		after = Stamp.identify(before, "org.me.counter 1.0") ?? []
		end = 32 + 16 + 24 + 16 + 232
		command = after.sublist({ start: end, len: 24 })
		after.len() == before.len()
			and holds(after)
			and after.take_first(16) == before.take_first(16)
			and after.sublist({ start: 16, len: 8 }) == le([5, 16 + 24 + 16 + 232 + 24])
			and after.sublist({ start: 24, len: end - 24 }) == before.sublist({ start: 24, len: end - 24 })
			and command.take_first(8) == le([0x1B, 24])
			and byte(command, 14) // 16 == 8
			and byte(command, 16) // 64 == 2
			and after.sublist({ start: end + 24, len: 10_000 - end - 24 }) == before.sublist({ start: end + 24, len: 10_000 - end - 24 })
	},
)

## The same program and app have the same UUID, and another app, or another
## program, has its own. A program that has one keeps it.
expect {
	named = |cputype, owner| Stamp.identify(sample(cputype, Plain, roomy), owner).map_ok(|bytes| bytes.sublist({ start: 328, len: 16 }))
	once = Stamp.identify(sample(Universal.arm64, Signed, roomy), "one") ?? []
	named(Universal.arm64, "one") == named(Universal.arm64, "one")
		and named(Universal.arm64, "one") != named(Universal.arm64, "two")
		and named(Universal.arm64, "one") != named(Universal.x86_64, "one")
		and Stamp.identify(once, "two") == Ok(once)
}

## A command that crosses into the second page renews both hashes.
expect {
	before = sample(Universal.arm64, Signed, { other: 3784, text_at: 5000 })
	after = Stamp.identify(before, "one") ?? []
	changed = page_hashes(before).map2(page_hashes(after), |a, b| a != b)
	holds(after) and changed == [Bool.True, Bool.True, Bool.False]
}

## The space must be large enough, and unused.
expect {
	fits = sample(Universal.arm64, Signed, { other: 16, text_at: 344 })
	tight = sample(Universal.arm64, Signed, { other: 16, text_at: 343 })
	used = put(fits, 330, [1])
	Stamp.identify(fits, "one").is_ok() and [tight, used].map(|bytes| Stamp.identify(bytes, "one")) == [Err(NoRoom), Err(NoRoom)]
}

## What it can't change without harm, it refuses.
expect {
	signed = sample(Universal.arm64, Signed, roomy)
	two_blobs = put(signed, 10_008, [0, 0, 0, 2])
	one_page = put(signed, 10_000 + 20 + 39, [0])
	short = signed.take_first(10_000 + 20 + 44 + 31)
	uncovered = put(signed, 10_000 + 20 + 32, [0, 0, 0, 65])
	endless = put(signed, 36, [0, 0, 0, 0])
	no_version = put(signed, 48, [0x2A, 0, 0, 0])
	miscounted = put(signed, 20, [0, 0, 0, 0])
	refused = [Err(NotAProgram), Err(NotAProgram), Err(NotAProgram), Err(NoSdkVersion), Err(NotAProgram)].concat(List.repeat(Err(UnknownSignature), 4))
	programs = [signed.take_first(40), [1, 2], endless, no_version, miscounted, two_blobs, one_page, short, uncovered]
	programs.map(|bytes| Stamp.write(bytes, "15.0")) == refused and programs.map(|bytes| Stamp.identify(bytes, "one")) == refused
}

expect encoded(Stamp.sdk).len() == 4
