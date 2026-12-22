## Record ids as runs, in order and apart, so that a selection costs what its
## runs cost and not what its records cost. Every step is one pass.
Runs := [].{

	Run : { first : U64, count : U64 }

	## What one gesture does to the selected ids.
	Change : [Replaced(List(Run)), Changed({ added : List(Run), removed : List(Run) })]

	## Runs of ids that arrive in any order.
	of_ids : List(U64) -> List(Run)
	of_ids = |ids| Runs.merged(ids.map(|first| { first, count: 1 }))

	apply : List(Run), Change -> List(Run)
	apply = |held, change| match change {
		Replaced(ids) => ids
		Changed({ added, removed }) => Runs.merged(Runs.without(held, removed).concat(added))
	}

	one : U64, [Replaced, Added, Removed] -> Change
	one = |id, change| {
		ids = [{ first: id, count: 1 }]
		match change {
			Replaced => Replaced(ids)
			Added => Changed({ added: ids, removed: [] })
			Removed => Changed({ added: [], removed: ids })
		}
	}

	count : List(Run) -> U64
	count = |runs| runs.fold(0, |sum, run| sum + run.count)

	contains : List(Run), U64 -> Bool
	contains = |runs, id| runs.any(|{ first, count: length }| id >= first and id < first + length)

	## The runs that reach any of `ids`, so that each row on a page looks
	## through few.
	near : List(Run), List(U64) -> List(Run)
	near = |runs, ids| {
		lowest = ids.fold(U64.highest, U64.min)
		highest = ids.fold(0, U64.max)
		runs.keep_if(|{ first, count: length }| first <= highest and first + length > lowest)
	}

	merged : List(Run) -> List(Run)
	merged = |runs| {
		var $out = List.with_capacity(runs.len())
		var $open = { first: 0, count: 0 }
		for { first, count: length } in runs.sort_by(|run| run.first) {
			if $open.count > 0 and first <= $open.first + $open.count {
				$open = { first: $open.first, count: U64.max($open.first + $open.count, first + length) - $open.first }
			} else {
				if $open.count > 0 {
					$out = $out.append($open)
				}
				$open = { first, count: length }
			}
		}
		if ($open.count > 0) $out.append($open) else $out
	}

	## Both lists are in order, so each cut is looked at once.
	without : List(Run), List(Run) -> List(Run)
	without = |runs, cuts| {
		var $out = List.with_capacity(runs.len() + cuts.len())
		var $next = 0
		for { first, count: length } in runs {
			end = first + length
			var $from = first
			var $looking = Bool.True
			while $looking {
				match cuts.get($next) {
					Ok(cut) if cut.first < end => {
						cut_end = cut.first + cut.count
						if cut.first > $from {
							$out = $out.append({ first: $from, count: cut.first - $from })
						}
						$from = U64.max($from, U64.min(cut_end, end))
						# A cut that goes on past this run can reach the next.
						if cut_end > end {
							$looking = Bool.False
						} else {
							$next = $next + 1
						}
					}
					_ => {
						$looking = Bool.False
					}
				}
			}
			if $from < end {
				$out = $out.append({ first: $from, count: end - $from })
			}
		}
		$out
	}
}

expect Runs.of_ids([8, 7, 1, 2, 3, 2]) == [{ first: 1, count: 3 }, { first: 7, count: 2 }]
expect Runs.of_ids([]) == []
expect Runs.without([{ first: 1, count: 9 }, { first: 20, count: 5 }], [{ first: 0, count: 2 }, { first: 4, count: 2 }, { first: 8, count: 14 }]) == [{ first: 2, count: 2 }, { first: 6, count: 2 }, { first: 22, count: 3 }]
expect Runs.apply([{ first: 1, count: 2 }], Changed({ added: [{ first: 3, count: 2 }], removed: [] })) == [{ first: 1, count: 4 }]
expect Runs.apply([{ first: 1, count: 4 }], Changed({ added: [{ first: 9, count: 1 }], removed: [{ first: 1, count: 1 }] })) == [{ first: 2, count: 3 }, { first: 9, count: 1 }]
expect Runs.apply([{ first: 1, count: 4 }], Replaced([{ first: 9, count: 1 }])) == [{ first: 9, count: 1 }]
expect Runs.near([{ first: 1, count: 2 }, { first: 9, count: 2 }], [3, 9]) == [{ first: 9, count: 2 }]
expect Runs.near([{ first: 0, count: 2 }], []) == []
expect Runs.count([{ first: 1, count: 2 }, { first: 9, count: 3 }]) == 5 and Runs.contains([{ first: 1, count: 2 }], 2) and !Runs.contains([{ first: 1, count: 2 }], 3)
