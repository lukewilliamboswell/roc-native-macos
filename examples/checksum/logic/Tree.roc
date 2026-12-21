## The folder listing and expansion state are independent of native file handles.
Tree := { roots : List(U64), entries : List(Entry) }.{

	## A node's ID is its position in entries. Roots and child lists give sibling order.
	Entry : { name : Str, kind : [File, Folder(List(U64))] }

	Disclosure : [Leaf, Collapsed, Expanded]

	Row : { id : U64, name : Str, depth : U32, disclosure : Disclosure }

	## An immutable index of open folder IDs. Each update copies just the branch
	## for that ID, even when an earlier expansion state is still in use.
	Expansion := [Closed, Branch(Bool, List(Expansion))].{
		closed : Expansion
		closed = Closed
	}

	disclosure_of : Entry, Expansion, U64 -> Disclosure
	disclosure_of = |entry, open, id| disclosure(entry, is_open(open, id))

	## Set the requested state without discarding a folder's descendants' state.
	toggle_folder : Tree, Expansion, U64, [Expand, Collapse] -> Expansion
	toggle_folder = |tree, open, id, request| match tree.entries.get(id) {
		Ok({ kind: Folder([_, ..]), .. }) => set_open(open, id, request == Expand)
		_ => open
	}

	## Visit parents before children and omit descendants of collapsed folders.
	## Skip malformed links to ancestors, repeated entries and missing IDs.
	rows_in_sight : Tree, Expansion -> List(Row)
	rows_in_sight = |tree, open| {
		var $stack = [{ ids: tree.roots, next: 0.U64, parent: 0.U64 }]
		var $depth = 0.U64
		var $seen = mark_open(open, 0, 1, List.repeat(Shut, tree.entries.len()))
		var $rows = []
		while Bool.True {
			frame = $stack.get($depth) ?? crash "Missing tree frame."
			match frame.ids.get(frame.next) {
				Err(_) => {
					if $depth == 0 {
						break
					}
					$seen = $seen.set(frame.parent, Emitted) ?? crash "Missing tree parent."
					$depth = $depth - 1
				}
				Ok(id) => {
					$stack = $stack.set($depth, { ..frame, next: frame.next + 1 }) ?? crash "Missing tree frame."
					# The current path identifies cycle edges. Closed visits also
					# prevent malformed links from emitting a row twice.
					match $seen.get(id) {
						Ok(Ancestor) | Ok(Emitted) | Err(_) => {}
						Ok(visit) => {
							entry = tree.entries.get(id) ?? crash "Missing tree entry."
							shown = disclosure(entry, visit == Open)
							$rows = $rows.append({ id, name: entry.name, depth: $depth.to_u32_wrap(), disclosure: shown })
							match (shown, entry.kind) {
								(Expanded, Folder(children)) => {
									$seen = $seen.set(id, Ancestor) ?? crash "Missing tree entry."
									$depth = $depth + 1
									child_frame = { ids: children, next: 0, parent: id }
									$stack = if ($depth == $stack.len()) $stack.append(child_frame) else $stack.set($depth, child_frame) ?? crash "Missing tree frame."
								}
								_ => {
									$seen = $seen.set(id, Emitted) ?? crash "Missing tree entry."
								}
							}
						}
					}
				}
			}
		}
		$rows
	}
}

disclosure : Tree.Entry, Bool -> Tree.Disclosure
disclosure = |entry, is_expanded| match entry.kind {
	File | Folder([]) => Leaf
	Folder(_) => if (is_expanded) Expanded else Collapsed
}

Visit : [Shut, Open, Ancestor, Emitted]

## Index expansion once so the row walk uses direct lookups. Each trie
## position represents a distinct ID. Its children add the next bit's
## stride to that ID, so an out-of-range position has no valid descendants.
mark_open : Tree.Expansion, U64, U64, List(Visit) -> List(Visit)
mark_open = |open, id, stride, visits| match open {
	Branch(here, [left, right]) if id < visits.len() => {
		marked = if (here) visits.set(id, Open) ?? crash "Missing tree entry." else visits
		both = stride * 2
		with_left = mark_open(left, id + stride, both, marked)
		mark_open(right, id + both, both, with_left)
	}
	_ => visits
}

## A branch holds the zero ID and two subtrees for the positive IDs. Strip
## one bit per step to bound expansion reads and writes by the ID width.
is_open : Tree.Expansion, U64 -> Bool
is_open = |open, id| match open {
	Closed => Bool.False
	Branch(here, children) => {
		if id == 0 {
			return here
		}
		index = (id - 1) % 2
		is_open(children.get(index) ?? Closed, (id - 1) // 2)
	}
}

set_open : Tree.Expansion, U64, Bool -> Tree.Expansion
set_open = |open, id, value| {
	(here, children) = match open {
		Closed => (Bool.False, [Closed, Closed])
		Branch(at, below) => (at, below)
	}
	if id == 0 {
		return branch(value, children)
	}
	index = (id - 1) % 2
	child = set_open(children.get(index) ?? Closed, (id - 1) // 2, value)
	branch(here, children.set(index, child) ?? crash "Missing expansion branch.")
}

branch : Bool, List(Tree.Expansion) -> Tree.Expansion
branch = |here, children| match (here, children) {
	(Bool.False, [Closed, Closed]) => Closed
	_ => Branch(here, children)
}

# tag::rows-in-sight[]
expect {
	tree = Tree.{
		roots: [0],
		entries: [
			{ name: "Reports", kind: Folder([1]) },
			{ name: "December.txt", kind: File },
		],
	}
	open = Tree.toggle_folder(tree, Tree.Expansion.closed, 0, Expand)
	Tree.rows_in_sight(tree, open) == [
		{ id: 0, name: "Reports", depth: 0, disclosure: Expanded },
		{ id: 1, name: "December.txt", depth: 1, disclosure: Leaf },
	]
}
# end::rows-in-sight[]

## Skip a self link, a return to an ancestor, a repeated link and a missing ID.
expect {
	tree = Tree.{
		roots: [0, 2],
		entries: [
			{ name: "Root", kind: Folder([0, 1, 999, 2]) },
			{ name: "Nested", kind: Folder([0, 1, 2]) },
			{ name: "File", kind: File },
		],
	}
	open = Tree.Expansion.closed
	Tree.rows_in_sight(tree, Tree.toggle_folder(tree, Tree.toggle_folder(tree, open, 0, Expand), 1, Expand)).map(|row| (row.id, row.depth)) == [(0, 0), (1, 1), (2, 2)]
}
