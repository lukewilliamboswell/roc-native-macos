import pf.Engine
import pf.RowSet

## What becomes of the gestures that a `RowSet` leaves to a worker: the answer
## fails, comes late, or finds other lines. The page holds rows 0 to 3 of twelve.
GestureAnswers := [].{

	## The names of the cases that go wrong.
	wrong! : () => List(Str)
	wrong! = || {
		start = RowSet.none()
		eight = asked(start, 1, Only(8))
		all = [
			(
				"a failed answer loses no gesture",
				{
					failed = eight.applied!(|_| Err(Gone))
					next = asked(eight, 2, Toggle(9))
					failed.is_err() and eight.is_waiting() and rows_of(decided!(next, twelve)) == Ok([8, 9])
				},
			),
			(
				"a gesture made meanwhile waits for the next answer",
				{
					during = asked(eight, 2, Toggle(9)).answered(answer!(eight, twelve))
					during.is_waiting() and rows_of(during) == Err(Waiting) and during.count() == 1 and rows_of(decided!(during, twelve)) == Ok([8, 9])
				},
			),
			(
				"a late answer does not undo what the app chose",
				{
					late = answer!(eight, twelve)
					here = eight.only(RowSet.Rows.of([1]))
					rows_of(here) == Ok([1]) and here.contains(1) and rows_of(here.answered(late)) == Ok([1]) and rows_of(decided!(here, twelve)) == Ok([1])
				},
			),
			(
				"a late answer does not bring back a deleted row",
				{
					waits = asked(asked(start, 1, Only(1)), 2, Toggle(8))
					late = answer!(waits, twelve)
					here = waits.without(RowSet.Rows.of([1, 8]))
					here.count() == 0 and rows_of(here) == Err(Waiting) and rows_of(here.answered(late)) == Ok([])
				},
			),
			(
				"an answer counts once",
				{
					late = answer!(eight, twelve)
					here = asked(eight.answered(late), 2, Only(2))
					rows_of(here) == Ok([2]) and rows_of(here.answered(late)) == Ok([2])
				},
			),
			(
				"a double-click that waits still opens its row",
				{
					waits = asked(start, 1, Activate(At(8))).only(RowSet.Rows.of([2]))
					done = decided!(waits, twelve)
					rows_of(done) == Ok([2]) and opened(done) == [8]
				},
			),
			(
				"what a double-click opened stays until the next gesture",
				{
					opens = asked(start, 1, Activate(At(2)))
					kept = opens.only(RowSet.Rows.of([1])).without(RowSet.Rows.of([1]))
					opened(opens) == [2] and kept.opened() == opens.opened() and opened(asked(kept, 2, Toggle(1))) == []
				},
			),
			(
				"two double-clicks on one row are two",
				{
					once = asked(start, 1, Activate(At(2)))
					once.opened() != asked(once, 2, Activate(At(2))).opened()
				},
			),
			(
				"a click on a loaded row means that row wherever it is now",
				{
					# The range has to be read, and its end has moved.
					waits = asked(asked(start, 1, Only(8)), 2, Extend(3))
					rows_of(waits.answered(answer_at!(waits, 8, turned))) == Ok([3, 4, 5, 6, 7, 8]) or changed!(waits, 8, turned)
				},
			),
			(
				"a click on an unknown row selects none once the rows have changed",
				{
					after = eight.answered(answer_at!(eight, 8, turned))
					range = asked(after, 2, Extend(2))
					range_after = range.answered(answer_at!(range, 7, twelve))
					again = asked(range_after, 3, Only(2))
					changed!(eight, 8, turned) and rows_of(after) == Ok([]) and changed!(range, 7, twelve) and rows_of(range_after) == Ok([]) and rows_of(again) == Ok([2])
				},
			),
			(
				"the list hears the number and the place of the last gesture",
				asked(start, 4, Only(2)).answer_word() == "4 2" and eight.answer_word() == "0" and decided!(eight, twelve).answer_word() == "1 8" and asked(start, 5, Nothing).answer_word() == "5",
			),
		]
		all.keep_if(|(_, right)| !right).map(|(name, _)| name)
	}

}

twelve : List(RowSet.Line)
twelve = List.repeat({}, 12).map_with_index(|_, row| Row(row))

## The same rows from last to first.
turned : List(RowSet.Line)
turned = twelve.rev()

asked : RowSet({}), U64, Engine.Gesture -> RowSet({})
asked = |set, number, gesture| set.asked(RowSet.gesture({ number, order: 0, gesture }, { question: {}, version: 7, total: 12, start: 0, lines: twelve.take_first(4) }))

rows_of : RowSet({}) -> Try(List(U64), [Waiting])
rows_of = |set| set.rows().map_ok(|rows| rows.runs().map(|{ first, count }| List.repeat({}, count).map_with_index(|_, index| first + index)).join())

opened : RowSet({}) -> List(U64)
opened = |set| set.opened().map(|{ row, .. }| row)

read! : RowSet({}), U64, List(RowSet.Line) => Try(RowSet.Applied({}), [])
read! = |set, version, lines| set.applied!(|{ start, count, .. }| Ok({ version, total: lines.len(), lines: lines.sublist({ start, len: count }) }))

answer_at! : RowSet({}), U64, List(RowSet.Line) => RowSet({})
answer_at! = |set, version, lines| match read!(set, version, lines) {
	Ok(Applied(done)) => done
	Ok(RowsChanged(done)) => done
}

answer! : RowSet({}), List(RowSet.Line) => RowSet({})
answer! = |set, lines| answer_at!(set, 7, lines)

changed! : RowSet({}), U64, List(RowSet.Line) => Bool
changed! = |set, version, lines| match read!(set, version, lines) {
	Ok(RowsChanged(_)) => Bool.True
	Ok(Applied(_)) => Bool.False
}

decided! : RowSet({}), List(RowSet.Line) => RowSet({})
decided! = |set, lines| set.answered(answer!(set, lines))
