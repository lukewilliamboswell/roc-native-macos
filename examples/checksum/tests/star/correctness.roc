app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import logic.Digest
import logic.Sums
import logic.Tree
import logic.Verdict
import star.Star
import star.Fuzz

## Check the pure operations used when files arrive and a digest is pasted.
target = Star.suite([pasted_text, valid_hex, parse_sums, round_trip, compare, visible_tree])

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

## A chunk can end anywhere, also inside a character or between CR and LF,
## and the answer is that of the whole list.
parse_sums = Fuzz.target_with({
	name: "sum-file",
	generator: Fuzz.bytes,
	test: |bytes| {
		whole = look_up(["file"], [bytes])
		# A long input in small pieces takes too long.
		sizes = if (bytes.len() > 512) [500, 1_200] else [1, 2, 7]
		if (sizes.all(|size| look_up(["file"], pieces(bytes, size)) == whole)) Fuzz.keep else crash "The answer depends on the size of the chunks."
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "gnu", revision: "2", make: || "${Str.repeat("a", 64)} *file\r\n".to_utf8() }),
		Fuzz.example({ name: "bsd", revision: "2", make: || "SHA256 (dir/file) = ${Str.repeat("a", 64)}".to_utf8() }),
		Fuzz.example({ name: "other", revision: "1", make: || "${Str.repeat("a", 64)}  雪\n${Str.repeat("b", 64)}  file\n\nbad".to_utf8() }),
		Fuzz.example({ name: "long-line", revision: "1", make: || "${Str.repeat("a", 64)}  ${Str.repeat("n", 3_000)}\n${Str.repeat("b", 64)}  file\n".to_utf8() }),
		Fuzz.example({ name: "invalid-utf8", revision: "1", make: || [255] }),
	],
})

look_up : List(Str), List(List(U8)) -> Try(Sums.Found, Sums.Error)
look_up = |names, chunks| {
	var $search = Sums.Search.of(names)
	for chunk in chunks {
		$search = $search.read(chunk)?
	}
	$search.finish()
}

pieces : List(U8), U64 -> List(List(U8))
pieces = |bytes, size| {
	var $rest = bytes
	var $pieces = []
	while !$rest.is_empty() {
		$pieces = $pieces.append($rest.take_first(size))
		$rest = $rest.drop_first(size)
	}
	$pieces
}

## A filename can begin with a star and include parentheses, whitespace,
## escaped newlines and Unicode. A macOS file name cannot contain NUL.
round_trip = Fuzz.target_with({
	name: "sum-round-trip",
	generator: Fuzz.list(Fuzz.str, 12),
	test: |words| {
		names = (if (words.is_empty()) [""] else words).map_with_index(
			|text, i| "* ${text.replace_each("\u(0000)", "").replace_each("/", "")} (${i.to_str()})\\\n.txt",
		)
		found = names.map_with_index(
			|_, i| (i, Digest.from_bytes(List.repeat(i.to_u8_wrap(), 32)) ?? crash "Invalid sample."),
		)
		entries = List.map2(names, found, |name, (i, digest)| Sums.SumEntry.{ name, mode: if (i % 2 == 0) Text else Binary, digest })
		if (look_up(names, [Sums.render(entries).to_utf8()]) == Ok({ digests: found, ambiguous: [] })) Fuzz.keep else crash "Names or digests changed."
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "names", revision: "2", make: || ["*one", "two (2)", "雪.txt"] })],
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
		source = Listed(Verdict.learn(Dict.empty(), ["file", "missing"], { digests: [(0, zero)], ambiguous: [] }))
		row = { name: "file", size: 10, outcome: Hashed(zero) }
		rows = [row, { ..row, outcome: Hashed(different) }, { ..row, name: "missing" }, { ..row, outcome: Pending }, { ..row, outcome: ReadError("Read error") }]
		states = rows.map(|entry| Verdict.evaluate(entry, source))
		counts = rows.fold(Verdict.no_files, |all, entry| Verdict.count(all, entry, source))
		if Verdict.files(counts) != rows.len() {
			crash "The summary lost a file."
		}
		if (states == [Matches, Mismatch({ actual: different, expected: zero, diff_at: index }), NotInList, WaitingForExpected, Unreadable("Read error")]) Fuzz.keep else crash "Wrong verdict or first differing digit."
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "last", revision: "1", make: || 63 }), Fuzz.example({ name: "wide-index", revision: "1", make: || 65_217 })],
})

## Generate parent links first. The reference lists the full preorder, then
## filters it by each row's ancestors without consulting Tree's expansion state.
visible_tree = Fuzz.target_with({
	name: "visible-tree",
	generator: Fuzz.list(Fuzz.u8, 32),
	test: |bytes| {
		flags = bytes.take_first(32)
		parents = flags.map_with_index(
			|byte, id| {
				candidate = byte.to_u64() % id.max(1)
				if (id > 0 and byte % 5 != 0 and is_folder(flags.get(candidate) ?? 0)) Parent(candidate) else Root
			},
		)
		entries = flags.map_with_index(
			|byte, id| {
				kind = if (is_folder(byte)) Folder(children_of(parents, Parent(id))) else File
				{ name: id.to_str(), kind }
			},
		)
		roots = children_of(parents, Root)
		tree = Tree.{ roots, entries }
		open_ids = flags.map(|byte| byte >= 128)
		expansion = open_ids.fold_with_index(
			Tree.Expansion.closed,
			|open, wanted, id| if (wanted) Tree.toggle_folder(tree, open, id, Expand) else open,
		)
		full = preorder(roots, parents, [])
		check_rows(tree, entries, open_ids, full, expansion)

		# A collapse leaves other folders and their expansion states intact.
		match full.find_first(|branch| !children_of(parents, Parent(branch.id)).is_empty()) {
			Err(_) => {}
			Ok(folder) => {
				wanted = open_ids.set(folder.id, Bool.True) ?? crash "Missing test folder."
				opened = Tree.toggle_folder(tree, expansion, folder.id, Expand)
				check_rows(tree, entries, wanted, full, opened)
				closed = Tree.toggle_folder(tree, opened, folder.id, Collapse)
				wanted_closed = wanted.set(folder.id, Bool.False) ?? crash "Missing test folder."
				check_rows(tree, entries, wanted_closed, full, closed)
				check_rows(tree, entries, wanted, full, opened)
			}
		}
		Fuzz.keep
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "empty", revision: "1", make: || [] }),
		Fuzz.example({ name: "mixed-folders", revision: "1", make: || [128, 129, 131, 0, 23, 16, 255, 133] }),
	],
})

is_folder : U8 -> Bool
is_folder = |byte| byte % 3 != 1

ParentLink : [Root, Parent(U64)]

children_of : List(ParentLink), ParentLink -> List(U64)
children_of = |parents, link|
	parents.fold_with_index([], |children, parent, id| if (parent == link) children.append(id) else children)

PreorderRow : { id : U64, ancestors : List(U64) }

preorder : List(U64), List(ParentLink), List(U64) -> List(PreorderRow)
preorder = |children, parents, ancestors|
	children.fold(
		[],
		|rows, id| rows.append({ id, ancestors }).concat(preorder(children_of(parents, Parent(id)), parents, ancestors.append(id))),
	)

check_rows : Tree, List(Tree.Entry), List(Bool), List(PreorderRow), Tree.Expansion -> {}
check_rows = |tree, entries, open_ids, full, open| {
	expected = full.keep_if(|row| row.ancestors.all(|id| open_ids.get(id) == Ok(Bool.True)))
	rows = Tree.rows_in_sight(tree, open)
	if rows.map(|row| (row.id, row.depth)) != expected.map(|row| (row.id, row.ancestors.len().to_u32_wrap())) {
		crash "Visible rows lost preorder, ancestor visibility or depth."
	}
	for branch in full {
		entry = entries.get(branch.id) ?? crash "Missing test entry."
		if Tree.disclosure_of(entry, open, branch.id) != expected_disclosure(entry, open_ids.get(branch.id) == Ok(Bool.True)) {
			crash "Folder disclosure disagrees with its children or expansion."
		}
	}
	for row in rows {
		entry = entries.get(row.id) ?? crash "Missing test entry."
		if row.name != entry.name or row.disclosure != expected_disclosure(entry, open_ids.get(row.id) == Ok(Bool.True)) {
			crash "The row shows the wrong name or disclosure."
		}
	}
}

expected_disclosure : Tree.Entry, Bool -> Tree.Disclosure
expected_disclosure = |entry, open| match entry.kind {
	File | Folder([]) => Leaf
	Folder(_) => if (open) Expanded else Collapsed
}
