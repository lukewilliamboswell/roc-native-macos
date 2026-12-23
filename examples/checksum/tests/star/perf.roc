app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import logic.Digest
import logic.Sums
import logic.Tree
import logic.Verdict
import star.Star
import star.Bench

## Separately measure reading a sum file and looking up downloaded files.
## Measure lookups against a full index, then scale both collections together.
## Only the latter reveals a linear scan per file as quadratic growth.
target = Star.suite([
	Bench.workload({
		name: "find one name in SHA256SUMS",
		cases: sizes,
		setup: |count| Sums.render(entries(count)).to_utf8(),
		run: |list| look_up(["archive-100000.zip"], list),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "find every name in SHA256SUMS",
		cases: sizes,
		setup: |count| {
			all = entries(count)
			{ list: Sums.render(all).to_utf8(), names: all.map(|entry| entry.name) }
		},
		run: |{ list, names }| look_up(names, list),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "match against 16,000 entries",
		cases: sizes,
		setup: inputs,
		run: match_rows,
		max_growth: NLogN,
	}),
	Bench.workload({
		name: "grow the sum list and downloads together",
		cases: sizes,
		setup: |count| batch(count, count),
		run: match_rows,
		max_growth: NLogN,
	}),
	Bench.workload({
		name: "finish one more download",
		cases: sizes,
		setup: |count| {
			{ files, source } = batch(count, count)
			{ row: files.last() ?? crash "No download.", source, counts: { ..Verdict.no_files, matches: count - 1, reading: 1 } }
		},
		run: |{ row, source, counts }| Verdict.settled(counts, row, source),
		max_growth: Logarithmic,
	}),
	Bench.workload({
		name: "rows in sight",
		cases: tree_sizes,
		setup: tree_input,
		run: |input| Tree.rows_in_sight(input.tree, input.open),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "toggle one folder",
		cases: tree_sizes,
		setup: tree_input,
		run: |input| Tree.toggle_folder(input.tree, input.open, common_folder, Collapse),
		max_growth: Logarithmic,
	}),
	Bench.workload({
		name: "toggle a deep folder",
		cases: tree_sizes,
		setup: deep_toggle_input,
		run: |input| Tree.toggle_folder(input.tree, input.open, deep_folder, Collapse),
		max_growth: Logarithmic,
	}),
])

sizes : List(U64)
sizes = [250, 500, 1000, 2000, 4000, 8000, 16000]

## Different names exercise the index even when their files are identical.
entries : U64 -> List(Sums.SumEntry)
entries = |count| {
	digest = Digest.from_str(Str.repeat("0123456789abcdef", 4)) ?? crash "Invalid sample digest."
	(0.U64).until(count).map(|i| Sums.SumEntry.{ name: "archive-${(100000 + i).to_str()}.zip", digest, mode: Binary }).collect()
}

## Read the list in the chunks that a job gets.
look_up : List(Str), List(U8) -> Try(Sums.Found, Sums.Error)
look_up = |names, list| {
	var $search = Sums.Search.of(names)
	var $rest = list
	while !$rest.is_empty() {
		$search = $search.read($rest.take_first(65_536))?
		$rest = $rest.drop_first(65_536)
	}
	$search.finish()
}

## Construct the index outside the measured comparison.
Inputs : { files : List(Verdict.Row), source : Verdict.Expected }

inputs : U64 -> Inputs
inputs = |count| batch(16000, count)

batch : U64, U64 -> Inputs
batch = |index_size, count| {
	all = entries(index_size)
	source = Listed(all.fold(Dict.with_capacity(index_size), |index, entry| index.insert(entry.name, Published(entry.digest))))
	files = all.take_last(count).map(|entry| { name: entry.name, size: 1337, outcome: Hashed(entry.digest) })
	{ files, source }
}

## Include the decisions in the measured output.
match_rows : Inputs -> Verdict.Counts
match_rows = |{ files, source }|
	files.fold(Verdict.no_files, |counts, row| Verdict.count(counts, row, source))

## Both lookup workloads must find every download at either end of the range.
expect [250, 16000].all(
	|count| {
		items = entries(count)
		found = look_up(items.map(|item| item.name), Sums.render(items).to_utf8()) ?? { digests: [], ambiguous: [] }
		values = inputs(count)
		found.digests.len() == count and values.files.len() == count and match_rows(values).matches == count and match_rows(batch(count, count)).matches == count
	},
)

tree_sizes : List(U64)
tree_sizes = [1000, 2000, 4000, 8000, 16000, 32000, 64000]

TreeInput : { tree : Tree, open : Tree.Expansion, last_folder : U64 }

## A four-way tree exercises both breadth and depth. Open each folder in
## setup so traversal sees the whole tree and toggling has a full index.
tree_input : U64 -> TreeInput
tree_input = |count| {
	nodes = (0.U64).until(count).map(
		|id| {
			start = id * 4 + 1
			kind = if (start < count) Folder(start.until((start + 4).min(count)).collect()) else File
			{ name: "Entry", kind }
		},
	).collect()
	tree = Tree.{ roots: [0], entries: nodes }
	last_folder = (count - 2) // 4
	open = (0.U64).until(last_folder + 1).fold(
		Tree.Expansion.closed,
		|state, id| Tree.toggle_folder(tree, state, id, Expand),
	)
	{ tree, open, last_folder }
}

## Keep the ID fixed to measure scaling in the number of entries and open
## folders separately from the number of bits in the ID. The first workload
## uses a folder present at all tree sizes. The second holds a longer ID path
## while increasing the number of other open folders.
common_folder : U64
common_folder = 249

deep_folder : U64
deep_folder = 65535

deep_toggle_input : U64 -> TreeInput
deep_toggle_input = |count| {
	input = tree_input(count)
	file = { name: "File", kind: File }
	padding = List.repeat(file, deep_folder - count)
	folder = { name: "Deep folder", kind: Folder([deep_folder + 1]) }
	tree = Tree.{
		roots: input.tree.roots.append(deep_folder),
		entries: input.tree.entries.concat(padding).append(folder).append(file),
	}
	{ tree, open: Tree.toggle_folder(tree, input.open, deep_folder, Expand), last_folder: deep_folder }
}

expect [1000, 64000].all(
	|count| {
		{ tree, open, last_folder } = tree_input(count)
		rows = Tree.rows_in_sight(tree, open)
		collapsed = Tree.toggle_folder(tree, open, last_folder, Collapse)
		children = (count - 2) % 4 + 1
		rows.len() == count and Tree.rows_in_sight(tree, collapsed).len() == count - children
	},
)

expect {
	{ tree, open, .. } = deep_toggle_input(1000)
	rows = Tree.rows_in_sight(tree, open)
	closed = Tree.toggle_folder(tree, open, deep_folder, Collapse)
	rows.last().map_ok(|row| row.id) == Ok(deep_folder + 1) and
		Tree.rows_in_sight(tree, closed).last().map_ok(|row| (row.id, row.disclosure)) == Ok((deep_folder, Collapsed))
}
