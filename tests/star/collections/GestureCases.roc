import pf.Engine
import pf.ListWords
import pf.ProgramCore
import pf.RowSet
import pf.ServiceWire
import pf.Ui
import "gesture-cases.tsv" as text : Str

## The fixed cases of what a gesture selects, for the two that decide it: the
## engine, for a `table_list`, and `RowSet`, for a `paged_list`.
GestureCases := [].{

	## What is wrong, a sentence for each case.
	wrong! : () => List(Str)
	wrong! = || {
		var $wrong = []
		for one in cases() {
			if one.runs != InRowSet {
				$wrong = $wrong.concat(in_engine(one))
			}
			if one.runs != InEngine {
				$wrong = $wrong.concat(in_row_set!(one))
			}
		}
		$wrong
	}

	## A session made of numbers. The engine says what each act selects, and
	## `RowSet` must select the same, with the lines of `page` on the page.
	agree! : { events : List({ kind : U8, a : U64, b : U64 }), page : Engine.Window } => List(Str)
	agree! = |{ events, page }| {
		lines = [Row(0), Row(1), Heading, Row(3), Row(4), Row(5), Row(6), Row(7), Heading, Heading, Row(10), Row(11)]
		acts = events.map_with_index(act_from)
		results = engine_run(lines, acts)
		steps = List.map2(acts, results, |act, { chosen, .. }| { act, does: Str.inspect(act), leaves: chosen })
		opens = List.map2(
			acts,
			results,
			|act, { opened, .. }| match act {
				Gesture(Activate(_)) => [{ act: Opens(opened), does: Str.inspect(act), leaves: [] }]
				_ => []
			},
		)
		both = List.map2(steps, opens, |step, more| [step].concat(more.map(|opened| { ..opened, leaves: step.leaves }))).join()
		one = { name: Str.inspect(acts), runs: InBoth, lines, steps: both }
		played!(one, page, Bool.False).concat(played!(one, page, Bool.True))
	}

}

act_from : { kind : U8, a : U64, b : U64 }, U64 -> Act
act_from = |{ kind, a, b }, _| {
	place = a % 12
	by = (b % 5).to_i64_wrap() + 1
	match kind % 18 {
		0 => Gesture(Only(place))
		1 | 2 => Gesture(Toggle(place))
		3 => Gesture(ToggleAlone(place))
		4 => Gesture(ToggleFocus)
		5 | 6 | 7 => Gesture(Extend(place))
		8 => Gesture(Drag({ from: place, to: b % 12 }))
		9 => Gesture(if (b % 4 == 0) Everything else if (b % 4 == 1) Nothing else Activate(if (b % 4 == 2) Focus else At(place)))
		10 | 11 => Gesture(Step({ by: if (a % 2 == 0) 1 else -1, extend: Bool.False }))
		12 | 13 => Gesture(Step({ by: if (a % 2 == 0) 1 else -1, extend: Bool.True }))
		14 => Gesture(Step({ by: if (a % 2 == 0) by else 0 - by, extend: b % 2 == 0 }))
		15 => App([a % 2, 3 + a % 5, 10 + b % 2])
		16 => Take([3 + a % 5])
		_ => {
			lines = [Row(0), Row(1), Heading, Row(3), Row(4), Row(5), Row(6), Row(7), Heading, Heading, Row(10), Row(11)]
			turned = lines.drop_first(place).concat(lines.take_first(place))
			Lines(if (b % 2 == 0) turned else turned.rev())
		}
	}
}

Act : [Gesture(Engine.Gesture), App(List(U64)), Take(List(U64)), Lines(List(RowSet.Line)), Opens(List(U64))]

Case : { name : Str, runs : [InBoth, InEngine, InRowSet], lines : List(RowSet.Line), steps : List({ act : Act, does : Str, leaves : List(U64) }) }

cases : () -> List(Case)
cases = || text.split_on("\n").drop_if(|line| line.is_empty() or line.starts_with("#")).map(
	|line| match line.split_on("\t") {
		[name, list, .. as rest] => {
			runs = if (name.starts_with("engine:")) InEngine else if (name.starts_with("rowset:")) InRowSet else InBoth
			{ name, runs, lines: lines_of(list), steps: steps_of(rest) }
		}
		_ => crash "gesture-cases: ${Str.inspect(line)} has no list"
	},
)

steps_of : List(Str) -> List({ act : Act, does : Str, leaves : List(U64) })
steps_of = |fields| {
	var $left = fields
	var $steps = []
	while !$left.is_empty() {
		match $left {
			[does, leaves, .. as rest] => {
				$steps = $steps.append({ act: act_of(does), does, leaves: numbers(leaves) })
				$left = rest
			}
			_ => crash "gesture-cases: ${Str.inspect($left)} doesn't say what it leaves"
		}
	}
	$steps
}

numbers : Str -> List(U64)
numbers = |list| if (list.is_empty()) [] else list.split_on(" ").map(number)

number : Str -> U64
number = |word| U64.from_str(word) ?? crash "gesture-cases: ${Str.inspect(word)} is not a number"

lines_of : Str -> List(RowSet.Line)
lines_of = |list| match U64.from_str(list) {
	Ok(count) => List.repeat({}, count).map_with_index(|_, row| Row(row))
	Err(_) => list.split_on(" ").map(|word| if (word == "H") Heading else Row(number(word)))
}

act_of : Str -> Act
act_of = |does| match does.split_on(" ") {
	["click", place] => Gesture(Only(number(place)))
	["command-click", place] => Gesture(Toggle(number(place)))
	["shift-click", place] => Gesture(Extend(number(place)))
	["toggle-alone", place] => Gesture(ToggleAlone(number(place)))
	["toggle-focus"] => Gesture(ToggleFocus)
	["double-click", place] => Gesture(Activate(At(number(place))))
	["return"] => Gesture(Activate(Focus))
	["drag", from, to] => Gesture(Drag({ from: number(from), to: number(to) }))
	["down"] => Gesture(Step({ by: 1, extend: Bool.False }))
	["up"] => Gesture(Step({ by: -1, extend: Bool.False }))
	["shift-down"] => Gesture(Step({ by: 1, extend: Bool.True }))
	["shift-up"] => Gesture(Step({ by: -1, extend: Bool.True }))
	["shift-option-down"] => Gesture(Step({ by: I64.highest, extend: Bool.True }))
	["shift-option-up"] => Gesture(Step({ by: 0 - I64.highest, extend: Bool.True }))
	["steps", by] => Gesture(Step({ by: steps_in(by), extend: Bool.False }))
	["shift-steps", by] => Gesture(Step({ by: steps_in(by), extend: Bool.True }))
	["select-all"] => Gesture(Everything)
	["nothing"] => Gesture(Nothing)
	["app", .. as rows] => App(rows.map(number))
	["take", .. as rows] => Take(rows.map(number))
	["opens", .. as rows] => Opens(rows.map(number))
	["lines", .. as rows] => Lines(rows.map(|word| if (word == "H") Heading else Row(number(word))))
	_ => crash "gesture-cases: no act is called ${Str.inspect(does)}"
}

steps_in : Str -> I64
steps_in = |word| I64.from_str(word) ?? crash "gesture-cases: ${Str.inspect(word)} is not a number of steps"

sorted : List(U64) -> List(U64)
sorted = |rows| rows.sort_with(|a, b| a.order_relative_to(b))

said : Case, Str, Str, List(U64), List(U64) -> Str
said = |{ name, .. }, who, does, wanted, got| "${name}: after `${does}` ${who} has ${Str.inspect(got)} and not ${Str.inspect(wanted)}"

# --- RowSet ---

Question : U64

## With all the lines on the page, with none, and with some at the top and in the
## middle, and once more with all gestures decided only at the end.
in_row_set! : Case => List(Str)
in_row_set! = |one| {
	total = one.lines.len()
	pages = [{ start: 0, count: total }, { start: 0, count: 0 }, { start: 0, count: 4 }, { start: 4, count: 3 }]
	var $wrong = []
	for page in pages {
		for late in [Bool.False, Bool.True] {
			if $wrong.is_empty() {
				$wrong = played!(one, page, late)
			}
		}
	}
	$wrong
}

played! : Case, Engine.Window, Bool => List(Str)
played! = |one, page, late| {
	who = "RowSet, with ${page.count.to_str()} lines from ${page.start.to_str()}${if (late) " and one answer for all" else ""},"
	var $set = RowSet.none()
	var $questions = [one.lines]
	var $number = 0.U64
	var $opened = []
	for { act, does, leaves } in one.steps {
		match act {
			Gesture(gesture) => {
				$number = $number + 1
				question = $questions.len() - 1
				lines = $questions.last() ?? []
				held = lines.sublist({ start: page.start, len: page.count })
				$set = $set.asked(RowSet.gesture({ asked: { number: $number, order: 0, gesture }, row: NoRow }, { question, version: 7, total: lines.len(), start: page.start, lines: held }))
				if !late {
					$set = decided!($set, $questions)
				}
				$opened = $set.opened().map(|{ row, .. }| row)
			}
			App(rows) => {
				$set = $set.only(RowSet.Rows.of(rows))
			}
			Take(rows) => {
				$set = $set.without(RowSet.Rows.of(rows))
			}
			Lines(lines) => {
				$questions = $questions.append(lines)
			}
			Opens(rows) => if !late and $opened != rows {
				return [said(one, "${who} which opens rows,", does, rows, $opened)]
			}
		}
		if !late {
			match judged(one, who, does, leaves, $set) {
				Ok({}) => {}
				Err(problem) => return [problem]
			}
		}
	}
	match one.steps.last() {
		Ok({ does, leaves, .. }) if late => match judged(one, who, does, leaves, decided!($set, $questions)) {
			Ok({}) => []
			Err(problem) => [problem]
		}
		_ => []
	}
}

judged : Case, Str, Str, List(U64), RowSet(Question) -> Try({}, Str)
judged = |one, who, does, leaves, set| match set.rows() {
	Err(Waiting) => Err("${one.name}: after `${does}` ${who} still waits")
	Err(RowsChanged) => Err("${one.name}: after `${does}` ${who} does not know the rows")
	Ok(rows) => {
		got = rows.runs().map(|{ first, count }| List.repeat({}, count).map_with_index(|_, index| first + index)).join()
		if (got == leaves and set.count() == leaves.len() and leaves.all(|row| set.contains(row))) Ok({}) else Err(said(one, who, does, leaves, got))
	}
}

decided! : RowSet(Question), List(List(RowSet.Line)) => RowSet(Question)
decided! = |set, questions| if !set.is_waiting() {
	set
} else {
	answer : Try(RowSet.Applied(Question), [])
	answer = set.applied!(
		|{ question, start, count, .. }| {
			lines = questions.get(question) ?? []
			Ok({ version: 7, total: lines.len(), lines: lines.sublist({ start, len: count }) })
		},
	)
	match answer {
		Ok(Applied(done)) => set.answered(done)
		Ok(RowsChanged(done)) => set.answered(done)
	}
}

# --- The engine ---

Line : { place : U64, heading : Bool }

store = Engine.store(
	GestureCases,
	{ rows: Engine.selectable_table({ rows: Engine.Table.empty({}), selectable: |_, row| !row.heading }), said: Engine.cell(""), opened: Engine.cell({ times: 0.U64, row: 0.U64 }) }.Engine.Cells,
)

# TODO(open-top-level)
cells : { rows : Engine.SelectableTable(_, U64, Line), said : Engine.Cell(_, Str), opened : Engine.Cell(_, { times : U64, row : U64 }) }
cells = store.cells()

plan : {} -> Engine.QueryPlan(U64, Line, U64)
plan = |_| { keep: |_, _| Bool.True, sort: |_, { place, .. }| place }

view : () -> Engine.Elem(Engine.StoreRoot(_))
view = || Engine.element(
	"main",
	[
		Engine.on("read", Engine.handle_shown(cells.rows, { query: Engine.const({}), plan }, |keys, _| [cells.said.set("says ${Str.join_with(sorted(List.from_iter(keys)).map(U64.to_str), " ")}.")])),
		Engine.on("app", Engine.handle(|words| [cells.rows.selection.select(numbers(words))])),
		Engine.on("take", Engine.handle(|words| [cells.rows.selection.remove(numbers(words))])),
		Engine.on("lines", Engine.handle(|words| [cells.rows.rows.set(table_of(lines_of(words)))])),
	],
	[
		Ui.table_list(
			{ label: "Rows" },
			SelectMany({ table: cells.rows, on_activate: Handled(Engine.handle(|row| [cells.opened.update(|{ times, .. }| { times: times + 1, row })])) }),
			{ query: Engine.const({}), plan },
			|_, _| Ui.table_row({}, []),
		),
		Ui.text(cells.said.signal(), {}),
		# Counted, so that a row that opens twice shows it.
		Ui.text(cells.opened.signal().map(|{ times, row }| "${times.to_str()} opens ${row.to_str()}."), {}),
	],
)

## A heading has a key that no row of a case has.
table_of : List(RowSet.Line) -> Engine.Table(U64, Line)
table_of = |lines| Engine.Table.from_list(
	lines.map_with_index(
		|line, place| match line {
			Row(row) => { key: row, row: { place, heading: Bool.False } }
			Heading => { key: 1000 + place, row: { place, heading: Bool.True } }
		},
	),
) ?? crash "gesture-cases: a row is in the list twice"

list_word : List(RowSet.Line) -> Str
list_word = |lines| {
	words = lines.map(
		|line| match line {
			Row(row) => row.to_str()
			Heading => "H"
		},
	)
	# One word alone would be the number of rows.
	Str.join_with(if (words.len() < 2) words.append("H") else words, " ")
}

in_engine : Case -> List(Str)
in_engine = |one| {
	var $wrong = []
	for ({ act, does, leaves }, { chosen, opened }) in List.map2(one.steps, engine_run(one.lines, one.steps.map(|{ act, .. }| act)), |step, got| (step, got)) {
		match act {
			Opens(rows) if opened != rows => {
				$wrong = $wrong.append(said(one, "the engine, which opens rows,", does, rows, opened))
			}
			_ if chosen != leaves => {
				$wrong = $wrong.append(said(one, "the engine", does, leaves, chosen))
			}
			_ => {}
		}
	}
	$wrong.take_first(1)
}

## What a `table_list` of these lines has selected and opened after each act.
engine_run : List(RowSet.Line), List(Act) -> List({ chosen : List(U64), opened : List(U64) })
engine_run = |lines, acts| {
	driver = ProgramCore.driver(ProgramCore.program_store({}, |_| store, |_| view()))
	(mounted, drawn, _) = (driver.init)([])
	to = |name| handler_of(drawn, name)
	(gestures, choice, take, set, read) = (to("gesture"), to("app"), to("take"), to("lines"), to("read"))
	send = |state, { node, handler }, words| {
		(after, commands, _) = (driver.event)(state, [], [], node, handler, words.to_utf8())
		(after, commands)
	}
	word = |rows| Str.join_with(rows.map(U64.to_str), " ")
	(first, begun) = send(mounted, set, list_word(lines))
	var $state = first
	var $order = order_in(drawn.concat(begun)) ?? "0"
	var $number = 0.U64
	var $opened = []
	var $chosen = []
	var $results = []
	for act in acts {
		(after, commands) = match act {
			Gesture(gesture) => {
				$number = $number + 1
				$opened = []
				send($state, gestures, ListWords.gesture_word({ number: $number, order: number($order), gesture }))
			}
			App(rows) => send($state, choice, word(rows))
			Take(rows) => send($state, take, word(rows))
			Lines(now) => send($state, set, list_word(now))
			Opens(_) => ($state, [])
		}
		$order = order_in(commands) ?? $order
		$opened = numbers_after(commands, "opens ") ?? $opened
		(told, shown) = send(after, read, "")
		$state = told
		$chosen = numbers_after(shown, "says ") ?? $chosen
		$results = $results.append({ chosen: $chosen, opened: $opened })
	}
	$results
}

## What the host reads of the commands: LISTEN is 11, the node, the handler and
## the name of the event.
handler_of : List(U8), Str -> { node : U32, handler : U32 }
handler_of = |commands, name| {
	word = ServiceWire.put_str([], name)
	at = place_after(commands, word, |start| start >= 9 and commands.get(start - 9) == Ok(11)) ?? crash "gesture-cases: nothing listens for ${name}"
	read = |back| ServiceWire.get_u32(commands, at - word.len() - back) ?? crash "gesture-cases: a listener is cut off"
	{ node: read(8), handler: read(4) }
}

order_in : List(U8) -> Try(Str, [Absent])
order_in = |commands| {
	# A byte says that the attribute has a value.
	at = place_after(commands, ServiceWire.put_str([], "view-order").append(1), |_| Bool.True)?
	len = ServiceWire.get_u32(commands, at) ? |_| Absent
	Str.from_utf8(commands.sublist({ start: at + 4, len: len.to_u64() })).map_err(|_| Absent)
}

numbers_after : List(U8), Str -> Try(List(U64), [Absent])
numbers_after = |commands, name| {
	at = place_after(commands, name.to_utf8(), |_| Bool.True)?
	words = commands.drop_first(at)
	end = words.find_first_index(|byte| byte == '.') ? |_| Absent
	Str.from_utf8(words.take_first(end)).map_ok(numbers).map_err(|_| Absent)
}

## Where the last of these words ends that fits.
place_after : List(U8), List(U8), (U64 -> Bool) -> Try(U64, [Absent])
place_after = |bytes, word, fits| {
	var $found = Err(Absent)
	var $at = 0.U64
	while $at + word.len() <= bytes.len() {
		if bytes.get($at) == word.first() and bytes.sublist({ start: $at, len: word.len() }) == word and fits($at) {
			$found = Ok($at + word.len())
		}
		$at = $at + 1
	}
	$found
}
