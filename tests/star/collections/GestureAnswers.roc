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
				"the row that Return opens says where it is, and nothing else changes",
				{
					known = asked(decided!(eight, twelve), 2, Show)
					# Only the worker's lines tell where a row is that the app chose.
					chosen = asked(start.only(RowSet.Rows.of([9])), 1, Show)
					found = decided!(chosen, twelve)
					none = decided!(asked(start, 1, Show), twelve)
					known.answer_word() == "2 8"
						and rows_of(known) == Ok([8])
						and opened(known) == []
						and chosen.is_waiting()
						and found.answer_word() == "1 9"
						and rows_of(found) == Ok([9])
						and opened(found) == []
						and none.answer_word() == "1"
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
				"a drag behind a click that waits has the rows of one that is decided at once",
				{
					# The page holds the pressed row, and not row 8.
					dragged_with = |held| {
						var $set = start
						for (number, gesture, row) in [(1, Only(8), NoRow), (2, Toggle(2), Row(2)), (3, Lift(2), Row(2))] {
							$set = $set.asked(RowSet.gesture({ asked: { number, order: 0, gesture }, row }, { question: {}, version: 7, total: 12, start: 0, lines: twelve.take_first(held) }))
						}
						$set
					}
					lines = |set| set.dragged(3).map_ok(|{ rows, .. }| rows.runs())
					(waits, known) = (dragged_with(4), dragged_with(12))
					lines(waits) == Err(Waiting)
						and lines(known) == Ok([{ first: 2, count: 1 }, { first: 8, count: 1 }])
						and lines(decided!(waits, twelve)) == lines(known)
						and known.dragged(2).is_err()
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
					changed!(eight, 8, turned) and rows_of(after) == Err(RowsChanged) and changed!(range, 7, twelve) and rows_of(range_after) == Err(RowsChanged) and rows_of(again) == Ok([2])
				},
			),
			(
				"a click that came to nothing leaves no row of before to act on",
				{
					before = asked(asked(start, 1, Only(0)), 2, Extend(3))
					waits = asked(before, 3, Only(8))
					lost = waits.answered(answer_at!(waits, 8, turned))
					# Each of these starts from the last row that the user went to.
					var $onward = []
					for gesture in [Step({ by: 1, extend: Bool.False }), Step({ by: 1, extend: Bool.True }), ToggleFocus, Activate(Focus), Show] {
						next = asked(lost, 4, gesture)
						$onward = $onward.append(next.answered(answer!(next, twelve)))
					}
					rows_of(before) == Ok([0, 1, 2, 3])
						and rows_of(lost) == Err(RowsChanged)
						and lost.count() == 0
						and $onward.all(|after| rows_of(after) == Err(RowsChanged) and after.count() == 0 and opened(after) == [])
						and rows_of(lost.without(RowSet.Rows.of([1]))) == Err(RowsChanged)
						and rows_of(lost.only(RowSet.Rows.of([1]))) == Ok([1])
						and rows_of(asked(lost, 4, Nothing)) == Ok([])
						and rows_of(asked(lost, 4, Toggle(2))) == Ok([2])
						and rows_of(asked(lost, 4, Drag({ from: 1, to: 2 }))) == Ok([1, 2])
				},
			),
			(
				"a click on a row that left the page means that row",
				{
					# The click waited while a page of version 8 came. The page starts at 8.
					clicked = |page, row| start.asked(RowSet.gesture({ asked: { number: 1, order: 1, gesture: Only(3) }, row }, page))
					away = { question: {}, version: 8, total: 12, start: 8, lines: turned.drop_first(8) }
					there = clicked(away, Row(1))
					far = clicked(away, Row(9))
					gone = clicked(away, Row(99))
					rows_of(there) == Ok([1])
						and rows_of(far) == Err(Waiting)
						and rows_of(far.answered(answer_at!(far, 8, turned))) == Ok([9])
						and changed!(gone, 8, turned)
						and rows_of(gone.answered(answer_at!(gone, 8, turned))) == Err(RowsChanged)
						and rows_of(clicked({ ..away, start: 0, lines: turned }, Row(3))) == Ok([3])
				},
			),
			(
				"a click on an unknown row and an arrow key wait together, and both come to nothing",
				{
					waits = asked(asked(asked(start, 1, Only(2)), 2, Only(8)), 3, Step({ by: 1, extend: Bool.False }))
					rows_of(waits.answered(answer_at!(waits, 8, turned))) == Err(RowsChanged)
				},
			),
			(
				"all lines are asked for by their number, also when there are more by now",
				{
					every = asked(start, 1, Everything)
					more = twelve.concat([Row(12), Row(13)])
					answer = every.applied!(
						|{ version, start: first, count, .. }| {
							known = if (version == 7) 12 else 14
							if (first != 0 or count != known) Err(NotAsked(count)) else Ok({ version: 8, total: 14, lines: more.sublist({ start: first, len: count }) })
						},
					)
					match answer {
						Ok(Applied(done)) => every.answered(done).count() == 14
						_ => Bool.False
					}
				},
			),
			(
				"a range starts at its row when the rows changed between two lost jobs",
				{
					# The version that the page has is gone each time, and the worker makes another.
					clicked = eight.answered(answer!(eight, twelve))
					once = asked(clicked, 2, Extend(3))
					found = once.answered(answer_at!(once, 21, twelve))
					again = asked(found, 3, Extend(2))
					rows_of(found) == Ok([3, 4, 5, 6, 7, 8]) and again.is_waiting() and rows_of(again.answered(answer_at!(again, 22, turned))) == Ok([2, 3, 4, 5, 6, 7, 8])
				},
			),
			(
				"clicks that wait for rows that are gone ask for all lines once",
				{
					many = List.repeat({}, 1000).map_with_index(|_, row| Row(row))
					far = |set, number, gesture| set.asked(RowSet.gesture({ asked: { number, order: 0, gesture }, row: NoRow }, { question: {}, version: 7, total: 1000, start: 0, lines: [] }))
					waits = far(far(far(start, 1, Only(100)), 2, Only(500)), 3, Only(900))
					# Each question about version 7 would make its lines again.
					done = waits.applied!(
						|{ version, start: first, count, .. }| if (version == 7 and first == 36) or (version == 21 and count == 1000) {
							Ok({ version: 21, total: 1000, lines: many.sublist({ start: first, len: count }) })
						} else {
							Err(AskedAgain)
						},
					)
					done.is_ok()
				},
			),
			(
				"a longer range reads only the lines around its end",
				{
					# The lines are read in a list of a thousand, with none on the page.
					many = List.repeat({}, 1000).map_with_index(|_, row| Row(row))
					var $set = start
					var $reads_little = Bool.True
					for number in 1.U64..<8 {
						gesture = match number {
							1 => Only(100)
							2 => Extend(800)
							_ => Step({ by: 1, extend: Bool.True })
						}
						most = if (number > 2) 130 else 1000
						$set = $set.asked(RowSet.gesture({ asked: { number, order: 0, gesture }, row: NoRow }, { question: {}, version: 7, total: 1000, start: 0, lines: [] }))
						done = $set.applied!(|{ start: first, count, .. }| if (count > most) Err(NotAsked(count)) else Ok({ version: 7, total: 1000, lines: many.sublist({ start: first, len: count }) }))
						match done {
							Ok(Applied(now)) => {
								$set = $set.answered(now)
							}
							_ => {
								$reads_little = Bool.False
							}
						}
					}
					$set.count() == 706 and $reads_little
				},
			),
			(
				"a menu that waits reads no line",
				{
					match menu_of_gone_row(start, 1).applied!(|_| Err(NotAsked)) {
						Ok(Applied(done)) => !done.is_waiting() and done.answer_word() == "1"
						_ => Bool.False
					}
				},
			),
			(
				"a menu for a row that is gone leaves the selection alone",
				{
					chosen = asked(asked(start, 1, Only(1)), 2, Toggle(2))
					waits = menu_of_gone_row(chosen, 3)
					waits.is_waiting() and !changed!(waits, 8, twelve) and rows_of(waits.answered(answer_at!(waits, 8, twelve))) == Ok([1, 2])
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
asked = |set, number, gesture| set.asked(RowSet.gesture({ asked: { number, order: 0, gesture }, row: NoRow }, { question: {}, version: 7, total: 12, start: 0, lines: twelve.take_first(4) }))

## The row that was clicked had another line when the list was drawn, and has none now.
menu_of_gone_row : RowSet({}), U64 -> RowSet({})
menu_of_gone_row = |set, number| set.asked(RowSet.gesture({ asked: { number, order: 1, gesture: Menu(3) }, row: Row(99) }, { question: {}, version: 7, total: 12, start: 0, lines: twelve.take_first(4) }))

rows_of : RowSet({}) -> Try(List(U64), [Waiting, RowsChanged])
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
