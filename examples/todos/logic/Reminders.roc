import Link
import Todos
import time.ClockTime
import time.GregorianDate

## The notifications that remind the user of tasks. The saved tasks are the truth.
## After each save, the page reads what macOS holds, a job compares that with the
## tasks, and the page asks for what differs. See `src/main.roc` for the requests and
## `src/Shelf.roc` for the job.
Reminders := [].{
	# tag::reminder-plan[]
	Moment : { day : GregorianDate, time : ClockTime }

	## What macOS holds, as `Notifications.posted` gives it.
	Held : { now : Moment, notifications : List({ tag : Str, title : Str, body : Str, state : [Shown, Waiting(Moment)] }) }

	## `was_shown`: the user has seen a notification of this task and title. West of
	## there the hour comes again, and so does the reminder. `Missed` says in one
	## notification how many reminders had no place at their time.
	Change : [Withdraw(Str), Remind({ tag : Str, title : Str, at : Moment, was_shown : Bool }), Missed({ count : I64, titles : List(Str) })]

	## How far the user has been told, or macOS has a reminder waiting. They come in the
	## order of the moment and then of the task.
	Last : [HasAll, Until({ at : Moment, id : I64 })]

	## What a job compares with the tasks. Without the permission nothing can be posted.
	## The page knows `told` from its last round, and the table from an earlier launch.
	## `postponed`: the user put these off with a button, so what is shown of them goes
	## with the post of the new time, and not before.
	Question : { held : Held, permission : [Given, Missing], told : [Unknown, Known(Last)], postponed : List(Str) }

	## `last`: what `told` is once macOS has made the changes. `before`: what it is until
	## then, so that a reminder can come twice when To-Do ends in between, and is never
	## lost. `waits`: a reminder is still to come. `wake_ms`: until just after the first.
	Plan : { changes : List(Change), last : Last, before : Last, now : Moment, names_more : Bool, waits : Bool, wake_ms : U32 }

	## What macOS has made. `names`: the notification about missed reminders has those
	## after `from`, and with `names_more` also the ones that it had before.
	Made : { last : Last, names : [Nothing, After({ from : Last, now : Moment, names_more : Bool })] }

	## macOS holds a limited number of notifications, `Notifications.most_waiting`, so
	## the next ones go first.
	most : U64
	most = 64

	Query : { sql : Str, params : List(Todos.Cell) }

	## The index has the reminders in the order in which they come, so that the number
	## of tasks doesn't matter. The tables keep between two launches how far
	## the user was told, and which tasks the notification about missed ones names.
	schema : List(Str)
	schema = [
		"CREATE INDEX IF NOT EXISTS tasks_by_reminder ON tasks (due, reminder, id) WHERE done = 0 AND due <> '' AND reminder <> ''",
		"CREATE TABLE IF NOT EXISTS last_reminder (one INTEGER PRIMARY KEY CHECK (one = 1), due TEXT NOT NULL, reminder TEXT NOT NULL, task INTEGER NOT NULL)",
		"CREATE TABLE IF NOT EXISTS missed_reminders (task INTEGER PRIMARY KEY)",
	]

	last_kept : Query
	last_kept = { sql: "SELECT due, reminder, task FROM last_reminder", params: [] }

	keep_last : Last -> Query
	keep_last = |last| match last {
		HasAll => { sql: "DELETE FROM last_reminder", params: [] }
		Until({ at, id }) => { sql: "INSERT OR REPLACE INTO last_reminder (one, due, reminder, task) VALUES (1, ?1, ?2, ?3)", params: moment_cells(at).append(Int(id)) }
	}

	read_last : List(List(Todos.Cell)) -> Try(Last, [NotATask])
	read_last = |rows| match rows {
		[] => Ok(HasAll)
		[[Text(due), Text(reminder), Int(id)], ..] => Ok(Until({ at: read_moment(due, reminder)?, id }))
		_ => Err(NotATask)
	}

	## The one that comes first.
	earlier : Last, Last -> Last
	earlier = |one, other| match (one, other) {
		(HasAll, _) => other
		(_, HasAll) => one
		(Until(a), Until(b)) => if (later(a.at, b.at) or (a.at == b.at and a.id > b.id)) other else one
	}

	## The next reminders, and one more to see whether there are others.
	next_tasks : Question -> Query
	next_tasks = |{ held: { now, .. }, permission, .. }| {
		sql: "SELECT id, title, due, reminder FROM tasks WHERE done = 0 AND due <> '' AND reminder <> '' AND (due, reminder) > (?1, ?2) ORDER BY due, reminder, id LIMIT ?3",
		params: moment_cells(now).append(Int(if (permission == Given) Reminders.most.to_i64_wrap() + 1 else 1)),
	}

	## The open tasks that macOS shows notifications of.
	shown_tasks : Question -> Query
	shown_tasks = |{ held: { notifications, .. }, .. }| {
		ids = notifications.keep_oks(|one| if (one.state == Shown) Reminders.task(one.tag) else Err(NotATask))
		{
			sql: "SELECT id, title FROM tasks WHERE done = 0 AND id IN (SELECT value FROM json_each(?1))",
			params: [Text("[${Str.join_with(ids.map(|id| id.to_str()), ",")}]")],
		}
	}

	## The reminders whose time came before they had a place: how many, how many of them
	## are new, and the first. While the last notification about such ones is still
	## there, a new one takes its place and names those too.
	missed_tasks : Question, Last -> Query
	missed_tasks = |{ held, permission, .. }, last| match last {
		Until({ at, id }) if permission == Given => {
			sql: "SELECT count(*) OVER (), sum(is_new) OVER (), title FROM (SELECT id, title, due, reminder, 1 AS is_new FROM tasks WHERE ${after_last} UNION ALL SELECT id, title, due, reminder, 0 FROM tasks WHERE ?6 AND done = 0 AND due <> '' AND reminder <> '' AND (due, reminder, id) <= (?1, ?2, ?3) AND id IN (SELECT task FROM missed_reminders)) ORDER BY due, reminder, id LIMIT 3",
			params: moment_cells(at).append(Int(id)).concat(moment_cells(held.now)).append(Int(if (names_missed(held)) 1 else 0)),
		}
		_ => { sql: "SELECT 0, 0, '' WHERE 0", params: [] }
	}

	## Keep what macOS has made.
	keep_made : Made -> List(Query)
	keep_made = |{ last, names }| {
		named = match names {
			After({ from: Until({ at, id }), now, names_more }) => {
				old = if (names_more) [] else [{ sql: "DELETE FROM missed_reminders", params: [] }]
				old.append({ sql: "INSERT OR IGNORE INTO missed_reminders SELECT id FROM tasks WHERE ${after_last}", params: moment_cells(at).append(Int(id)).concat(moment_cells(now)) })
			}
			_ => []
		}
		named.append(Reminders.keep_last(last))
	}

	## Compare the two. What already waits for its time is left alone, so a save that
	## changes no reminder asks macOS for nothing. A notification that was shown stays
	## while its task is open and has the same title, because it is still true.
	plan : Question, { next : List(List(Todos.Cell)), shown : List(List(Todos.Cell)), missed : List(List(Todos.Cell)) }, Last -> Try(Plan, [NotATask])
	plan = |{ held, permission, postponed, .. }, { next, shown, missed }, told| {
		{ now, notifications } = held
		var $open = Dict.empty()
		for cells in shown {
			match cells {
				[Int(id), Text(title)] => {
					$open = $open.insert(tag_of(id), title)
				}
				_ => return Err(NotATask)
			}
		}
		var $wanted = []
		var $by_tag = Dict.empty()
		for cells in next.take_first(if (permission == Given) Reminders.most else 0) {
			match cells {
				[Int(id), Text(title), Text(due), Text(reminder)] => {
					at = read_moment(due, reminder)?
					$wanted = $wanted.append({ id, title, at })
					$by_tag = $by_tag.insert(tag_of(id), { title, at })
				}
				_ => return Err(NotATask)
			}
		}
		var $count = 0
		var $titles = []
		for cells in missed {
			match cells {
				[Int(count), Int(new), Text(title)] => {
					$count = if (new == 0) 0 else count
					$titles = $titles.append(title)
				}
				_ => return Err(NotATask)
			}
		}
		var $gone = Set.empty()
		var $waits = Set.empty()
		var $seen = Set.empty()
		for { tag, title, state, .. } in notifications {
			match state {
				# This one names no task, and stays until the user has seen it.
				Shown if tag == Reminders.missed_name => {}
				Shown => if $open.get(tag) == Ok(title) and !(postponed.contains(tag) and $by_tag.contains(tag)) {
					$seen = $seen.insert(tag)
				} else {
					$gone = $gone.insert(tag)
				}
				Waiting(at) => match $by_tag.get(tag) {
					Ok(wanted) => if wanted == { title, at } {
						$waits = $waits.insert(tag)
					}
					Err(_) => {
						$gone = $gone.insert(tag)
					}
				}
			}
		}
		withdrawn = $gone.to_list().map(|tag| Withdraw(tag))
		late = if ($count == 0) [] else [Missed({ count: $count, titles: $titles })]
		# Withdrawing takes both the shown and the waiting one of a tag.
		reminded = $wanted.map(|{ id, title, at }| { tag: tag_of(id), title, at })
			.keep_if(|{ tag, .. }| !$waits.contains(tag) or $gone.contains(tag))
			.map(|{ tag, title, at }| Remind({ tag, title, at, was_shown: $seen.contains(tag) }))
		Ok({
			changes: withdrawn.concat(late).concat(reminded),
			last: match $wanted.last() {
				_ if permission == Missing => told
				Ok({ id, at, .. }) if next.len() > Reminders.most => Until({ at, id })
				_ => HasAll
			},
			before: Reminders.earlier(told, Until({ at: now, id: I64.highest })),
			now,
			names_more: names_missed(held),
			waits: !next.is_empty(),
			wake_ms: $wanted.first().map_ok(|{ at, .. }| ms_until(now, at)) ?? 0,
		})
	}

	## Whether macOS has anything to post, which it can refuse.
	posts : Plan -> Bool
	posts = |{ changes, .. }| !changes.all(is_withdrawal)

	## The name of the notification about those that were missed.
	missed_name : Str
	missed_name = "missed"

	## The name of the notification that a change made in another one is not saved.
	unsaved_name : Str
	unsaved_name = "unsaved"

	## Leave that one alone while it is true. Otherwise a round withdraws it.
	without_unsaved : Held -> Held
	without_unsaved = |held| { ..held, notifications: held.notifications.keep_if(|{ tag, .. }| tag != Reminders.unsaved_name) }

	missed_text : { count : I64, titles : List(Str) } -> { title : Str, body : Str }
	missed_text = |{ count, titles }| {
		others = count - titles.len().to_i64_wrap()
		body = if others > 0 {
			"${Str.join_with(titles, ", ")} and ${others.to_str()} more"
		} else {
			match titles {
				[.. as before, last] if !before.is_empty() => "${Str.join_with(before, ", ")} and ${last}"
				_ => Str.join_with(titles, "")
			}
		}
		{ title: if (count == 1) "1 more reminder" else "${count.to_str()} more reminders", body }
	}

	## The name of a task's notification, which comes back when the user clicks it.
	name : U64 -> Str
	name = |id| "${beginning}${id.to_str()}"

	task : Str -> Try(U64, [NotATask])
	task = |text| Link.number_after(text, beginning)
	# end::reminder-plan[]

	# tag::reminder-steps[]
	## What the user decided about notifications. `Unknown` is also for a program
	## without a bundle, which has none.
	Permission : [Unknown, NotAsked, Allowed, Denied]

	## The next request. One goes on after the other, and `Rest` waits for the next
	## save. Each round starts with a new `round`, so that an equal request is sent again.
	Step : [Rest, Wake(U32), AskPermission, Look, Compare(Question), Tell(Plan), TellNow({ late : List(Change), made : Made }), Keep(Made)]

	## `again`: something was saved during a round, so another follows. `checked`: the
	## time when macOS was last asked. `waits`, `last` and `wake_ms` are those of the plan.
	## `told` follows `last` when macOS has made the changes.
	Round := { round : U64, step : Step, again : Bool, permission : Permission, checked : [Never, At(Moment)], waits : Bool, last : Last, told : [Unknown, Known(Last)], wake_ms : U32, failed : Bool, postponed : List(Str) }.{
		is_eq : _

		none : Round
		none = { round: 0, step: Rest, again: Bool.False, permission: Unknown, checked: Never, waits: Bool.False, last: HasAll, told: Unknown, wake_ms: 0, failed: Bool.False, postponed: [] }

		## Begin a round, or another one after this one.
		start : Round -> Round
		start = |at| match at.step {
			Rest | Wake(_) => { ..at, round: at.round + 1, step: AskPermission, again: Bool.False }
			_ => { ..at, again: Bool.True }
		}

		## The reminder of this name has a new time, and the old notification may still show.
		postpone : Round, Str -> Round
		postpone = |at, tag| { ..at, postponed: at.postponed.append(tag) }

		permitted : Round, Permission -> Round
		permitted = |at, permission| match permission {
			Unknown => { ..at, permission, waits: Bool.False, last: HasAll, failed: Bool.False }.end()
			_ => { ..at, permission, step: Look }
		}

		looked : Round, Held -> Round
		looked = |at, held| {
			permission = if (at.permission == Allowed) Given else Missing
			{ ..at, checked: At(held.now), step: Compare({ held, permission, told: at.told, postponed: at.postponed }) }
		}

		planned : Round, Plan -> Round
		planned = |at, made| {
			{ changes, last, before, waits, wake_ms, .. } = made
			next = { ..at, last, waits, wake_ms, told: Known(if (Reminders.posts(made)) before else last), failed: Bool.False }
			if (changes.is_empty()) next.end() else { ..next, step: Tell(made) }
		}

		## macOS answers with the tags for which it did not do what was asked. A reminder
		## whose time came on the way there is shown now. One that macOS didn't take is
		## still to be told, and so is everything after it.
		answered : Round, List({ tag : Str, why : [InPast, TooManyWaiting, Unavailable, Invalid, NotRemoved] }) -> Round
		answered = |at, missing| {
			reasons = missing.fold(Dict.empty(), |all, { tag, why }| all.insert(tag, why))
			untold = |sent, { last, names }| sent.fold(
				{ last, names },
				|all, change| match change {
					Remind({ tag, at: when, .. }) => match (reasons.get(tag), Reminders.task(tag)) {
						(Ok(why), Ok(id)) if why != InPast => { ..all, last: Reminders.earlier(all.last, Until({ at: when, id: id.to_i64_wrap() - 1 })) }
						_ => all
					}
					_ => all
				},
			)
			match at.step {
				Tell(asked) => {
					late = asked.changes.keep_if(
						|change| match change {
							Remind({ tag, was_shown, .. }) => !was_shown and reasons.get(tag) == Ok(InPast)
							_ => Bool.False
						},
					)
					has_missed = asked.changes.any(
						|change| match change {
							Missed(_) => Bool.True
							_ => Bool.False
						},
					)
					# One that waited since an earlier round can have lost its place too.
					lost = missing.any(|{ tag, why }| why == TooManyWaiting and !asked.changes.any(|change| reminds_of(change, tag)))
					unnamed = has_missed and reasons.contains(Reminders.missed_name)
					names = if (has_missed and !unnamed) After({ from: asked.before, now: asked.now, names_more: asked.names_more }) else Nothing
					last = if (lost or unnamed) Reminders.earlier(asked.last, asked.before) else asked.last
					made = untold(asked.changes, { last, names })
					failed = lost or missing.any(|{ why, .. }| why != InPast and why != TooManyWaiting)
					gone = |tag| asked.changes.contains(Withdraw(tag)) and !reasons.contains(tag)
					next = { ..at, last: made.last, failed, postponed: at.postponed.keep_if(|tag| !gone(tag)) }
					if !late.is_empty() {
						{ ..next, step: TellNow({ late, made }) }
					} else if Reminders.posts(asked) {
						{ ..next, step: Keep(made) }
					} else {
						next.end()
					}
				}
				TellNow({ late, made }) => {
					all = untold(late, made)
					{ ..at, last: all.last, failed: at.failed or !missing.is_empty(), step: Keep(all) }
				}
				_ => at
			}
		}

		## The database has it, or can't take it. Then the next launch tells some twice.
		kept : Round -> Round
		kept = |at| match at.step {
			Keep({ last, .. }) => { ..at, told: Known(last) }.end()
			_ => at
		}

		## The user took the permission away during a round.
		refused : Round, Permission -> Round
		refused = |at, permission| { ..at, permission, last: HasAll }.end()

		## A request had no answer. The next save tries again.
		stopped : Round -> Round
		stopped = |at| { ..at, failed: Bool.True }.end()

		end : Round -> Round
		end = |at| {
			rest = { ..at, step: if (at.last == HasAll or at.wake_ms == 0) Rest else Wake(at.wake_ms) }
			if (at.again) rest.start() else rest
		}
	}
	# end::reminder-steps[]

	## What the window says about all reminders: that none will come, which are set, or
	## that some differ from the tasks.
	News : [Nothing, NoneYet, AllOff, SomeWrong, SetUntil(GregorianDate)]

	news : Round -> News
	news = |{ permission, waits, last, failed, .. }| match (permission, last) {
		(NotAsked, _) if waits => NoneYet
		(Denied, _) if waits => AllOff
		_ if failed => SomeWrong
		(Allowed, Until({ at, .. })) => SetUntil(at.day)
		_ => Nothing
	}

	## What the panel of a task says about its reminder. `Quiet` for one that will come,
	## and for a task that has none or is done.
	Note : [Quiet, NeedsDate, NotAllowed, Off, Passed]

	note : Todos.Todo, Round -> Note
	note = |{ state, due, reminder, .. }, { permission, checked, .. }| match (state, reminder, due) {
		(Open, Reminder(time), Due(day)) => match (permission, checked) {
			(Denied, _) => Off
			(NotAsked, _) => NotAllowed
			(Allowed, At(now)) if !later({ day, time }, now) => Passed
			_ => Quiet
		}
		(Open, Reminder(_), NoDueDate) => NeedsDate
		_ => Quiet
	}
}

beginning : Str
beginning = "task-"

tag_of : I64 -> Str
tag_of = |id| Reminders.name(id.to_u64_wrap())

is_withdrawal : Reminders.Change -> Bool
is_withdrawal = |change| match change {
	Withdraw(_) => Bool.True
	_ => Bool.False
}

reminds_of : Reminders.Change, Str -> Bool
reminds_of = |change, name| match change {
	Remind({ tag, .. }) => tag == name
	_ => Bool.False
}

names_missed : Reminders.Held -> Bool
names_missed = |{ notifications, .. }| notifications.any(|one| one.tag == Reminders.missed_name and one.state == Shown)

## The open tasks after a moment and a task whose reminder has come.
after_last : Str
after_last = "done = 0 AND due <> '' AND reminder <> '' AND (due, reminder, id) > (?1, ?2, ?3) AND (due, reminder) <= (?4, ?5)"

later : Reminders.Moment, Reminders.Moment -> Bool
later = |one, other| one.day.is_gt(other.day) or (one.day == other.day and one.time.is_gt(other.time))

moment_cells : Reminders.Moment -> List(Todos.Cell)
moment_cells = |{ day, time }| [Text(day.to_text()), Text(time.to_text())]

read_moment : Str, Str -> Try(Reminders.Moment, [NotATask])
read_moment = |day, time| Ok({ day: GregorianDate.parse(day) ? |_| NotATask, time: ClockTime.parse(time) ? |_| NotATask })

## Until just after a moment, or for a day when it is further away.
ms_until : Reminders.Moment, Reminders.Moment -> U32
ms_until = |now, at| {
	day_ms = 86_400_000.I64
	of_day = |time| time.to_microseconds_since_midnight() // 1_000
	left = of_day(at.time) - of_day(now.time)
	ms = if (at.day == now.day) left else if (now.day.add_days(1) == Ok(at.day)) left + day_ms else day_ms
	(ms.min(day_ms) + 1_000).to_u32_wrap()
}

moment : Str, Str -> Reminders.Moment
moment = |day, time| { day: GregorianDate.parse(day) ?? crash "bad day", time: ClockTime.parse(time) ?? crash "bad time" }

noon : Reminders.Moment
noon = moment("2028-02-28", "12:00:00")

row : I64, Str, Str, Str -> List(Todos.Cell)
row = |id, title, day, time| [Int(id), Text(title), Text(day), Text(time)]

question : List({ tag : Str, title : Str, body : Str, state : [Shown, Waiting(Reminders.Moment)] }) -> Reminders.Question
question = |notifications| { held: { now: noon, notifications }, permission: Given, told: Unknown, postponed: [] }

waits_for : Str, Str, Reminders.Moment -> { tag : Str, title : Str, body : Str, state : [Shown, Waiting(Reminders.Moment)] }
waits_for = |tag, title, when| { tag, title, body: "", state: Waiting(when) }

shows : Str, Str -> { tag : Str, title : Str, body : Str, state : [Shown, Waiting(Reminders.Moment)] }
shows = |tag, title| { tag, title, body: "", state: Shown }

## A reminder that waits is left alone. Others are posted, replaced or withdrawn, with
## what is withdrawn first.
expect {
	at = moment("2028-02-28", "13:00:00")
	held = [waits_for("task-1", "Milk", at), waits_for("task-2", "Tee", at), waits_for("task-4", "Gone", at), shows("task-5", "Jam"), shows("task-6", "Old"), waits_for("task-6", "Now", at), waits_for("other", "", at), shows("task-3", "Bread"), shows("missed", "2 more reminders")]
	rows = {
		next: [row(1, "Milk", "2028-02-28", "13:00:00"), row(2, "Tea", "2028-02-28", "13:00:00"), row(6, "Now", "2028-02-28", "13:00:00"), row(3, "Bread", "2028-03-01", "09:00:00")],
		shown: [[Int(5), Text("Jam")], [Int(3), Text("Bread")]],
		missed: [],
	}
	{ changes, last, waits, wake_ms, .. } = Reminders.plan(question(held), rows, HasAll)?
	gone = changes.take_first(3)
	gone.all(is_withdrawal)
		and Set.from_list(gone) == Set.from_list([Withdraw("task-4"), Withdraw("task-6"), Withdraw("other")])
		and changes.drop_first(3) == [
			Remind({ tag: "task-2", title: "Tea", at, was_shown: Bool.False }),
			Remind({ tag: "task-6", title: "Now", at, was_shown: Bool.False }),
			Remind({ tag: "task-3", title: "Bread", at: moment("2028-03-01", "09:00:00"), was_shown: Bool.True }),
		]
		and last == HasAll
		and waits
		and wake_ms == 3_601_000
}

## What is shown of a reminder that was put off goes with the new one, and stays while
## there is none.
expect {
	at = moment("2028-02-28", "13:00:00")
	asked = { ..question([shows("task-1", "Tea")]), postponed: ["task-1"] }
	open = { next: [], shown: [[Int(1), Text("Tea")]], missed: [] }
	moved = Reminders.plan(asked, { ..open, next: [row(1, "Tea", "2028-02-28", "13:00:00")] }, HasAll)?
	round = { ..Reminders.Round.none, step: Tell(moved), postponed: ["task-1"] }
	Reminders.plan(asked, open, HasAll)?.changes == []
		and moved.changes == [Withdraw("task-1"), Remind({ tag: "task-1", title: "Tea", at, was_shown: Bool.False })]
		and round.answered([]).postponed == []
		and round.answered([{ tag: "task-1", why: NotRemoved }]).postponed == ["task-1"]
}

## With more reminders than places, the next ones have them until the first has passed.
expect {
	next = (1.I64).until(66).map(|id| row(id, "Tea", if (id < 60) "2028-02-28" else "2028-03-02", "12:00:30")).collect()
	{ changes, last, before, wake_ms, .. } = Reminders.plan(question([]), { next, shown: [], missed: [[Int(5), Int(2), Text("Jam")], [Int(5), Int(2), Text("Milk")]] }, Until({ at: moment("2028-02-27", "09:00:00"), id: 9 }))?
	changes.len() == 65
		and changes.first() == Ok(Missed({ count: 5, titles: ["Jam", "Milk"] }))
		and last == Until({ at: moment("2028-03-02", "12:00:30"), id: 64 })
		and before == Until({ at: moment("2028-02-27", "09:00:00"), id: 9 })
		and wake_ms == 31_000
}

## Without the permission everything that waits is taken back, and nothing is posted.
expect {
	at = moment("2028-02-28", "13:00:00")
	without = { ..question([waits_for("task-1", "Tea", at)]), permission: Missing }
	{ changes, last, waits, wake_ms, .. } = Reminders.plan(without, { next: [row(1, "Tea", "2028-02-28", "13:00:00")], shown: [], missed: [] }, Until({ at, id: 7 }))?
	changes == [Withdraw("task-1")] and last == Until({ at, id: 7 }) and waits and wake_ms == 0
}

expect {
	text = |count, titles| Reminders.missed_text({ count, titles })
	text(1, ["Tea"]) == { title: "1 more reminder", body: "Tea" }
		and text(2, ["Tea", "Jam"]).body == "Tea and Jam"
		and text(3, ["Tea", "Jam", "Milk"]).body == "Tea, Jam and Milk"
		and text(30, ["Tea", "Jam", "Milk"]) == { title: "30 more reminders", body: "Tea, Jam, Milk and 27 more" }
}

## The table gives back what it was given, and the earlier of two counts.
expect {
	of = |id, day| Until({ at: moment(day, "09:00:00"), id })
	(Reminders.read_last([Reminders.keep_last(of(7, "2028-03-01")).params]) == Ok(of(7, "2028-03-01"))
		and Reminders.read_last([]) == Ok(HasAll)
		and Reminders.earlier(HasAll, of(7, "2028-03-01")) == of(7, "2028-03-01")
		and Reminders.earlier(of(7, "2028-03-01"), HasAll) == of(7, "2028-03-01")
		and Reminders.earlier(of(7, "2028-03-01"), of(6, "2028-03-01")) == of(6, "2028-03-01")
		and Reminders.earlier(of(7, "2028-03-01"), of(6, "2028-03-02")) == of(7, "2028-03-01"))
}

expect ms_until(moment("2028-02-28", "23:00:00"), moment("2028-02-29", "01:00:00")) == 7_201_000
	and ms_until(noon, moment("2028-04-01", "01:00:00")) == 86_401_000

## Tags name tasks, and nothing else does.
expect Reminders.task(Reminders.name(42)) == Ok(42) and ["", "task-", "task-x", "42", Reminders.missed_name].all(|text| Reminders.task(text) == Err(NotATask))

plan_of : List(Reminders.Change), Reminders.Last -> Reminders.Plan
plan_of = |changes, last| { changes, last, before: Until({ at: noon, id: 0 }), now: noon, names_more: Bool.False, waits: Bool.True, wake_ms: 9 }

reminds : U64, Str -> Reminders.Change
reminds = |id, day| Remind({ tag: Reminders.name(id), title: "Tea", at: moment(day, "09:00:00"), was_shown: Bool.False })

## One round runs at a time, and a save during it starts one more. What macOS was asked
## for counts as told only at the end.
expect {
	start = Reminders.Round.none.start()
	plan = plan_of([reminds(1, "2028-02-28"), Withdraw("task-2")], HasAll)
	compared = start.permitted(Allowed).looked({ now: noon, notifications: [] })
	told = compared.start().planned(plan)
	late = told.answered([{ tag: "task-1", why: InPast }])
	made = { last: HasAll, names: Nothing }
	(start.step == AskPermission
		and start.permitted(Unknown).step == Rest
		and start.permitted(NotAsked).looked({ now: noon, notifications: [] }).step == Compare({ ..question([]), permission: Missing })
		and compared.step == Compare(question([]))
		and told.step == Tell(plan)
		and told.told == Known(plan.before)
		and told.stopped().told == Known(plan.before)
		and told.answered([]).step == Keep(made)
		and told.answered([]).told == Known(plan.before)
		and told.answered([]).kept().told == Known(HasAll)
		and told.answered([]).kept().step == AskPermission
		and told.answered([]).kept().round == start.round + 1
		and late.step == TellNow({ late: plan.changes.take_first(1), made })
		and late.answered([]).step == Keep(made)
		and late.answered([{ tag: "task-1", why: Unavailable }]).step == Keep({ ..made, last: Until({ at: moment("2028-02-28", "09:00:00"), id: 0 }) })
		and compared.planned(plan_of([], HasAll)).step == Rest
		and compared.planned(plan_of([Withdraw("task-2")], HasAll)).answered([]).told == Known(HasAll)
		and compared.stopped().failed)
}

## What macOS didn't take is still to be told: the reminder itself, the notification
## about missed ones, and one of an earlier round.
expect {
	begun = |changes| Reminders.Round.none.start().permitted(Allowed).looked({ now: noon, notifications: [] }).planned(plan_of(changes, HasAll))
	three = begun([reminds(1, "2028-03-01"), reminds(2, "2028-03-02"), reminds(3, "2028-03-03")])
	end = three.answered([{ tag: "task-3", why: TooManyWaiting }, { tag: "task-2", why: TooManyWaiting }, { tag: "task-1", why: InPast }]).answered([]).kept()
	missed = begun([Missed({ count: 2, titles: ["Tea", "Jam"] })])
	unnamed = missed.answered([{ tag: "missed", why: Unavailable }])
	first = Until({ at: noon, id: 0 })
	(end.told == Known(Until({ at: moment("2028-03-02", "09:00:00"), id: 1 }))
		and end.step == Wake(9)
		and !end.failed
		and three.answered([{ tag: "task-9", why: TooManyWaiting }]).step == Keep({ last: first, names: Nothing })
		and three.answered([{ tag: "task-9", why: NotRemoved }]).failed
		and missed.answered([]).step == Keep({ last: HasAll, names: After({ from: first, now: noon, names_more: Bool.False }) })
		and unnamed.step == Keep({ last: first, names: Nothing })
		and unnamed.failed)
}

expect {
	round = { ..Reminders.Round.none, waits: Bool.True, last: Until({ at: noon, id: 1 }) }
	(Reminders.news({ ..round, permission: NotAsked }) == NoneYet
		and Reminders.news({ ..round, permission: Denied, failed: Bool.True }) == AllOff
		and Reminders.news({ ..round, permission: Allowed }) == SetUntil(noon.day)
		and Reminders.news({ ..round, permission: Allowed, failed: Bool.True }) == SomeWrong
		and Reminders.news({ ..round, permission: Denied, waits: Bool.False, last: HasAll }) == Nothing)
}

expect {
	task = { ..Todos.new_task("Tea"), due: Due(noon.day), reminder: Reminder(noon.time) }
	round = { ..Reminders.Round.none, permission: Allowed, checked: At(moment("2028-02-28", "11:59:59")) }
	(Reminders.note(task, round) == Quiet
		and Reminders.note(task, { ..round, checked: At(noon) }) == Passed
		and Reminders.note(task, { ..round, permission: Denied }) == Off
		and Reminders.note(task, { ..round, permission: NotAsked }) == NotAllowed
		and Reminders.note({ ..task, due: NoDueDate }, round) == NeedsDate
		and Reminders.note({ ..task, state: Done }, { ..round, permission: Denied }) == Quiet
		and Reminders.note({ ..task, reminder: NoReminder }, { ..round, permission: Denied }) == Quiet)
}
