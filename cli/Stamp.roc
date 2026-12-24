import cli.Path
import Universal

## The macOS SDK version that a program names in its header, which the tool writes
## into each program that Roc has linked. AppKit and the Swift runtime read it to
## choose how they behave. See "The SDK version of a program" in
## docs/architecture-build.adoc.
# TODO(roc-sdk-version)
Stamp := [].{

	## The one version that every program gets.
	sdk : Str
	sdk = "15.0"

	Problem : [NotAProgram, NoSdkVersion, UnknownSignature]

	## Write the version into a thin program on disk. It keeps its permissions.
	program! : Str => Try({}, _)
	program! = |file| {
		path = Path.utf8(file)
		bytes = Path.read_bytes!(path)?
		stamped = Stamp.write(bytes, Stamp.sdk) ? |problem| NotStamped({ program: file, problem })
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

	## The program with another version. Roc's linker signs a program with a hash
	## of each page, so the header's page gets its hash anew.
	write : List(U8), Str -> Try(List(U8), Problem)
	write = |bytes, version| {
		{ sdk_at, signature_at } = layout(bytes)?
		changed = put(bytes, sdk_at, encoded(version))
		match signature_at {
			Unsigned => Ok(changed)
			SignedAt(at) => {
				{ hashes_at, page_size, limit } = directory(bytes, at)?
				page = sdk_at // page_size
				if sdk_at + 4 > limit or hashes_at + 32 * (page + 1) > bytes.len() {
					return Err(UnknownSignature)
				}
				start = page * page_size
				len = if (start + page_size < limit) page_size else limit - start
				hash = Crypto.SHA256.hash(changed.sublist({ start, len })).to_bytes()
				Ok(put(changed, hashes_at + 32 * page, hash))
			}
		}
	}
}

## Where the version is, and the linker's signature if there is one:
## `LC_BUILD_VERSION` and `LC_CODE_SIGNATURE` among the load commands.
layout : List(U8) -> Try({ sdk_at : U64, signature_at : [Unsigned, SignedAt(U64)] }, Stamp.Problem)
layout = |bytes| {
	_ = Universal.slice(bytes) ? |_| NotAProgram
	count = Universal.le32(bytes, 16).to_u64()
	var $at = 32
	var $left = count
	var $sdk_at = 0
	var $signature_at = Unsigned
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
			_ => {}
		}
		$at = $at + size
		$left = $left - 1
	}
	if ($sdk_at == 0) Err(NoSdkVersion) else Ok({ sdk_at: $sdk_at, signature_at: $signature_at })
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

## A program of three pages of 4 KiB, with the commands that matter between others.
sample : U32, [Signed, Plain] -> List(U8)
sample = |cputype, signing| {
	signature = if (signing == Signed) le([0x1D, 16, 10_000, 200]) else le([0x2A, 16, 10_000, 200])
	version = le([0x32, 24, 1, 0x000B0000, 0x000B0000, 0])
	header = le([0xFEEDFACF, cputype, 0, 2, 3, 56, 0, 0]).concat(le([0x1B, 16, 7, 7])).concat(version).concat(signature)
	code = header.concat(List.repeat(0xA5, 10_000 - header.len()))
	if signing == Plain {
		return code
	}
	hashes = [0, 1, 2].map(|page| Crypto.SHA256.hash(code.sublist({ start: page * 4096, len: 4096 })).to_bytes()).join()
	directory_bytes = be([0xFADE0C02, 140, 0x20400, 0x20002, 44, 44, 0, 3, 10_000]).concat([32, 2, 0, 12]).concat(be([0]))
	code.concat(be([0xFADE0CC0, 160, 1, 0, 20])).concat(directory_bytes).concat(hashes)
}

## Only the version and the hash of its page change, so each page's hash holds.
expect [Universal.arm64, Universal.x86_64].all(
	|cputype| {
		before = sample(cputype, Signed)
		after = Stamp.write(before, "15.0") ?? []
		hash = |page| Crypto.SHA256.hash(after.take_first(10_000).sublist({ start: page * 4096, len: 4096 })).to_bytes()
		hashes = 10_000 + 20 + 44
		Stamp.read(before) == Ok("11.0")
			and Stamp.read(after) == Ok("15.0")
			and after.len() == before.len()
			and [0, 1, 2].all(|page| after.sublist({ start: hashes + 32 * page, len: 32 }) == hash(page))
			and after.drop_first(hashes + 32) == before.drop_first(hashes + 32)
			and Stamp.write(after, "11.0") == Ok(before)
	},
)

## Without a signature, only the version changes.
expect {
	before = sample(Universal.x86_64, Plain)
	after = Stamp.write(before, "26.2") ?? []
	Stamp.read(after) == Ok("26.2") and after.take_first(64) == before.take_first(64) and after.drop_first(68) == before.drop_first(68)
}

## What it can't change without harm, it refuses.
expect {
	signed = sample(Universal.arm64, Signed)
	two_blobs = put(signed, 10_008, [0, 0, 0, 2])
	one_page = put(signed, 10_000 + 20 + 39, [0])
	short = signed.take_first(10_000 + 20 + 44 + 31)
	uncovered = put(signed, 10_000 + 20 + 32, [0, 0, 0, 65])
	endless = put(signed, 36, [0, 0, 0, 0])
	no_version = put(signed, 48, [0x2A, 0, 0, 0])
	actual = [signed.take_first(40), [1, 2], endless, no_version, two_blobs, one_page, short, uncovered].map(|bytes| Stamp.write(bytes, "15.0"))
	actual == [Err(NotAProgram), Err(NotAProgram), Err(NotAProgram), Err(NoSdkVersion)].concat(List.repeat(Err(UnknownSignature), 4))
}

expect encoded(Stamp.sdk).len() == 4
