import pf.Engine
import pf.Ui

## The bench's configuration, and the pure edits its commands make.
##
## A spec names the scenario, and gives the sizes it runs at:
##
## ```
## (setup (local-storage "bench-scenario" "list") (sizes "bench-size" 1000 8000 64000))
## ```
Bench := [].{
	Scenario : [Rows, TableRows, Heights([InSight, Whole]), Paged, Outline, Tiles, Breadth, Branches, Depth, Readers, Resize, LongText, MixedText, WrappedText, Tags, Combo, Handles, FormFields, Grid, Views, Windows, Sheet, Popover, Images, Surface, Churn, Jobs, Behind, Clocks, Answers, Payloads, Posts, Kept, Streams([OneLong, ManyShort]), Reports([OneBusy, ManyCalm]), Memory([Limited, Free]), Timers, Inserts, Menus, Shortcuts, Keymaps, Files, StoreFile, StoreMany, ReadFile, Database(Grows), DatabaseBook, Tcp(TcpWay), ProgramLines, Wasteful]

	## What a database scenario has more of.
	Grows : [InTable, InAnswer, InResult, InRow, InCell, InSession, InJob, InStream, InWrite, InTurns]

	## What a job with connections does.
	TcpWay : [Reading, Writing, Waiting, Full, Lines({ bytes : U64, part : U64 })]

	Config : { scenario : Scenario, size : U64 }

	## Which rows the views keep, and in which order.
	Query : { reverse : Bool, evens : Bool, search : Str }

	scenario_key : Str
	scenario_key = "bench-scenario"

	size_key : Str
	size_key = "bench-size"

	names : List((Str, Scenario))
	names = [
		("list", Rows),
		("table", TableRows),
		("heights", Heights(InSight)),
		("heights-whole", Heights(Whole)),
		("paged", Paged),
		("outline", Outline),
		("tiles", Tiles),
		("breadth", Breadth),
		("branches", Branches),
		("depth", Depth),
		("readers", Readers),
		("resize", Resize),
		("text", LongText),
		("mixed", MixedText),
		("wrapped", WrappedText),
		("tags", Tags),
		("combo", Combo),
		("handles", Handles),
		("clocks", Clocks),
		("form", FormFields),
		("grid", Grid),
		("views", Views),
		("windows", Windows),
		("sheet", Sheet),
		("popover", Popover),
		("images", Images),
		("surface", Surface),
		("churn", Churn),
		("jobs", Jobs),
		("behind", Behind),
		("answers", Answers),
		("payloads", Payloads),
		("posts", Posts),
		("kept", Kept),
		("stream", Streams(OneLong)),
		("streams", Streams(ManyShort)),
		("reports", Reports(OneBusy)),
		("reporters", Reports(ManyCalm)),
		("memory", Memory(Limited)),
		("memory-free", Memory(Free)),
		("timers", Timers),
		("inserts", Inserts),
		("menus", Menus),
		("shortcuts", Shortcuts),
		("keymaps", Keymaps),
		("files", Files),
		("store", StoreFile),
		("store-many", StoreMany),
		("read-file", ReadFile),
		("database-table", Database(InTable)),
		("database-answer", Database(InAnswer)),
		("database-rows", Database(InResult)),
		("database-columns", Database(InRow)),
		("database-bytes", Database(InCell)),
		("database-statements", Database(InSession)),
		("databases", Database(InJob)),
		("database-stream", Database(InStream)),
		("database-write", Database(InWrite)),
		("database-kept", Database(InTurns)),
		("database-book", DatabaseBook),
		("cmd-lines", ProgramLines),
		("tcp-read", Tcp(Reading)),
		("tcp-write", Tcp(Writing)),
		("tcp-wait", Tcp(Waiting)),
		("tcp-full", Tcp(Full)),
		("tcp-lines", Tcp(Lines({ bytes: 16, part: 65_536 }))),
		("tcp-lines-in-parts", Tcp(Lines({ bytes: 16, part: 100 }))),
		("tcp-long-lines", Tcp(Lines({ bytes: 1_048_576, part: 65_536 }))),
		("tcp-long-lines-in-parts", Tcp(Lines({ bytes: 1_048_576, part: 1_000 }))),
		("wasteful", Wasteful),
	]

	## A misspelt name must not run another scenario and pass.
	from_boot : Engine.Boot -> Config
	from_boot = |boot| {
		wanted = Engine.boot_storage(boot, scenario_key) ?? "list"
		scenario = match names.find_first(|(known, _)| known == wanted) {
			Ok((_, found)) => found
			Err(_) => crash "bench/app has no scenario named ${wanted}"
		}
		{ scenario, size: U64.from_str(Engine.boot_storage(boot, size_key) ?? "") ?? 100 }
	}

	## One row an item, keyed from zero, with a count of its changes. Readers, text,
	## tags, jobs, jobs behind long ones, answers, posts, a kept input, streams, reports, a job's memory, handles, files, stored files, databases and connections are sized directly and need no rows, inserts
	## starts empty, and a paged list makes only the rows it is asked for.
	items : Config -> Engine.Table(U64, U64)
	items = |{ scenario, size }| {
		count = match scenario {
			WrappedText | Views | Shortcuts | Keymaps => 1
			Readers | LongText | MixedText | Tags | Jobs | Behind | Clocks | Answers | Payloads | Posts | Kept | Streams(_) | Reports(_) | Memory(_) | Handles | Files | StoreFile | StoreMany | ReadFile | Inserts | Paged | Database(_) | DatabaseBook | Tcp(_) | ProgramLines => 0
			_ => size
		}
		Engine.Table.from_list((0.U64).until(count).fold(List.with_capacity(count), |rows, key| rows.append({ key, row: 0 }))) ?? Engine.Table.empty({})
	}

	change_one : Engine.Table(U64, U64) -> Engine.Table(U64, U64)
	change_one = |table| table.update(0, |value| value + 1)

	change_three : Engine.Table(U64, U64) -> Engine.Table(U64, U64)
	change_three = |table| [0, 1, 2].fold(table, |rows, key| rows.update(key, |value| value + 1))

	change_tenth : Engine.Table(U64, U64) -> Engine.Table(U64, U64)
	change_tenth = |table| table.update_all(|key, value| if (key % 10 == 0) value + 1 else value)

	change_all : Engine.Table(U64, U64) -> Engine.Table(U64, U64)
	change_all = |table| table.update_all(|_, value| value + 1)

	## A hundred rows after the last one.
	add_page : Engine.Table(U64, U64) -> Engine.Table(U64, U64)
	add_page = |table| {
		start = table.len()
		start.until(start + 100).fold(table, |rows, key| rows.insert(key, 0))
	}

	## A row that changed has several lines, and any other fits on one or two.
	lines : U64, U64 -> Str
	lines = |key, value| if (value == 0) "${Bench.label(key, value)} wraps when its list has not enough room for all of these words on one line, which needs more than a thousand points and so takes two lines in a narrower window" else "${Bench.label(key, value)}\n${Bench.prose(200)}"

	## Rows that arrive one at a time must not copy the table for each.
	inserted : U64 -> Engine.Table(U64, U64)
	inserted = |size| (0.U64).until(size).fold(Engine.Table.empty({}), |table, key| table.insert(key, key))

	## Reversing moves every row, and puts key 1 first so that a spec finds
	## the same row there at every size. A search keeps the keys that contain it.
	plan : Query -> Engine.QueryPlan(U64, U64, U64)
	plan = |query| {
		keep: |key, _| (!query.evens or key % 2 == 0) and (query.search.is_empty() or key.to_str().contains(query.search)),
		sort: |key, _| if (!query.reverse) key else if (key == 1) 0 else U64.highest - key,
	}

	## The items of one page of a list that the page never holds.
	page : Engine.Window, U64 -> Engine.Rows(U64)
	page = |{ start, count }, total| Engine.Rows.distinct(U64.min(start, total).until(U64.min(start + count, total)).fold(List.with_capacity(count), List.append), U64.to_str)

	## Positions chosen, as runs, so a selection of any size stays small.
	in_spans : List(Engine.Window), U64 -> Bool
	in_spans = |spans, id| spans.any(|{ start, count }| id >= start and id < start + count)

	## A range can cover rows already chosen that have left the page, so take
	## them out before adding it.
	with_span : List(Engine.Window), Engine.Window -> List(Engine.Window)
	with_span = |spans, span| Bench.without(spans, span).append(span)

	with_rows : List(Engine.Window), Ui.RangeChange(List(Engine.Window)) -> List(Engine.Window)
	with_rows = |spans, change| match change {
		Replaced(rows) => rows
		Changed({ added, removed }) => added.fold(removed.fold(spans, Bench.without), Bench.with_span)
	}

	## How many of `total` rows are selected. Near all of them it counts those
	## left out, so a spec reads the same at each size.
	chosen_text : U64, U64 -> Str
	chosen_text = |count, total| {
		left = total.minus_saturated(count)
		if left == 0 and count > 0 {
			"All selected"
		} else if left < 10 and count > 10 {
			"All but ${left.to_str()} selected"
		} else {
			"${count.to_str()} selected"
		}
	}

	## How many files the page holds, in words that are the same at each size.
	held_text : U64, U64 -> Str
	held_text = |count, size|
		if count == size {
			"All held"
		} else if count == size + 1 {
			"One more held"
		} else {
			"${count.to_str()} held"
		}

	without : List(Engine.Window), Engine.Window -> List(Engine.Window)
	without = |spans, cut| {
		cut_end = cut.start + cut.count
		spans.fold(
			[],
			|kept, { start, count }| {
				end = start + count
				if end <= cut.start or start >= cut_end {
					kept.append({ start, count })
				} else {
					before = if (start < cut.start) kept.append({ start, count: cut.start - start }) else kept
					if (end > cut_end) before.append({ start: cut_end, count: end - cut_end }) else before
				}
			},
		)
	}

	label : U64, U64 -> Str
	label = |key, value| if (value == 0) "Item ${key.to_str()}" else "Item ${key.to_str()} is ${value.to_str()}"

	## Text of exactly `size` characters in lines of eighty.
	prose : U64 -> Str
	prose = |size| {
		line = "The quick brown fox jumps over the lazy dog while eleven more look on in quiet. "
		whole = Str.join_with(List.repeat(line.drop_suffix(" ").concat("\n"), size // 80 + 1), "")
		Str.from_utf8(whole.to_utf8().take_first(size)) ?? ""
	}

	## Text of about `size` characters in scripts that need other fonts, run
	## the other way or join several characters into one shape.
	mixed_prose : U64 -> Str
	mixed_prose = |size| {
		line = "Hello مرحبا 你好 नमस्ते שלום 👩‍👧 é ไทย\n"
		Str.join_with(List.repeat(line, size // 40 + 1), "")
	}

	## Another key for each of 208 items, and none that a standard menu item
	## has. AppKit can change the key of a digit with Shift, so all are letters.
	menu_key : U64 -> Ui.KeyEquivalent
	menu_key = |index| {
		letter = Str.from_utf8([97 + (index % 26).to_u8_wrap()]) ?? "a"
		plain = Ui.control(letter)
		shifted = Ui.with_shift(plain)
		chords = [plain, shifted, Ui.with_alt(plain), Ui.with_alt(shifted), shifted.primary(), Ui.with_alt(plain).primary(), Ui.with_alt(shifted).primary(), Ui.with_alt(Ui.with_shift(Ui.command_key(letter)))]
		match chords.get(index // 26) {
			Ok(chord) => Key(chord)
			Err(_) => NoKey
		}
	}

	## The first shortcut of a window has a chord of its own. The others share
	## those that are left, so many of them listen for the same one.
	shortcut_chord : U64 -> Engine.Chord
	shortcut_chord = |index| match Bench.menu_key(if (index == 0) 1 else 2 + index % 206) {
		Key(chord) => chord
		NoKey => crash "Every key of a shortcut has a chord."
	}

	tags : U64 -> List(Str)
	tags = |size| (0.U64).until(size).fold([], |all, n| all.append("tag${n.to_str()}"))

	## Two marks an item: its square, and a point on one line through all.
	marks : Engine.Table(U64, U64) -> List(Ui.Mark)
	marks = |table| {
		rows = table.to_list()
		place = |key| { x: (key % 80).to_f64() * 6, y: (key // 80).to_f64() * 6 }
		squares = rows.map(
			|{ key, row }| {
				at = place(key)
				Fill(Rect({ x: at.x, y: at.y, width: 5, height: 5 }), if (row % 2 == 0) Blue else Orange)
			},
		)
		squares.append(Stroke(Polyline(rows.map(|{ key, .. }| place(key))), { color: Green, width: Value(1) }))
	}
}

expect Bench.prose(200).count_utf8_bytes() == 200
expect Bench.add_page(Bench.inserted(3)).len() == 103
expect Bench.inserted(3).to_list() == [{ key: 0, row: 0 }, { key: 1, row: 1 }, { key: 2, row: 2 }]
expect {
	keys = (0.U64).until(208).fold([], |all, index| all.append(Bench.menu_key(index)))
	keys.all(|key| key != NoKey and keys.count_if(|other| other == key) == 1) and Bench.menu_key(208) == NoKey
}
expect Bench.shortcut_chord(0) == Ui.control("b") and (1.U64).until(1024).fold(Bool.True, |alone, index| alone and Bench.shortcut_chord(index) != Ui.control("b"))
expect Bench.tags(3) == ["tag0", "tag1", "tag2"]
expect Bench.marks(Bench.items({ scenario: Surface, size: 4 })).len() == 5
expect Bench.change_tenth(Bench.items({ scenario: Rows, size: 25 })).to_list().keep_if(|entry| entry.row == 1).map(|entry| entry.key) == [0, 10, 20]
expect Bench.label(0, 0) == "Item 0" and Bench.label(7, 2) == "Item 7 is 2"
expect {
	keep = Bench.plan({ reverse: Bool.False, evens: Bool.True, search: "2" }).keep
	keep(12, 0) and !keep(21, 0) and !keep(14, 0)
}
expect [(0, 0), (2000, 2000), (1998, 2000), (1, 2000)].map(|(count, total)| Bench.chosen_text(count, total)) == ["0 selected", "All selected", "All but 2 selected", "1 selected"]
expect [16, 17, 15].map(|count| Bench.held_text(count, 16)) == ["All held", "One more held", "15 held"]
expect Bench.without([{ start: 2, count: 3 }], { start: 3, count: 1 }) == [{ start: 2, count: 1 }, { start: 4, count: 1 }]
expect Bench.with_span([{ start: 1, count: 1 }, { start: 8, count: 4 }], { start: 1, count: 9 }) == [{ start: 10, count: 2 }, { start: 1, count: 9 }]
