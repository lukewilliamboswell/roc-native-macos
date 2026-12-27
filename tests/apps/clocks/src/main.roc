app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine exposing [Signal]
import pf.Grants
import pf.System
import pf.Ui
import pf.Worker

grants = Grants.use([Grants.workers])

## The clocks and random bytes that a worker job reads.
main : Engine.Program(_)
main =
	Engine.program_store({}, |_boot| store, |_boot| view())
		.with_workers([
			read.registration(),
			since.registration(),
			until.registration(),
			lead.registration(),
			follow.registration(),
			stamps.registration(),
			limits.registration(),
			prepared.registration([ask_prepared.registration()]),
		])

## The wall clock, how long a sleep of 10 ms took and two draws of random
## bytes, with the mark after them.
Reading : { lines : List(Str), mark : System.Mark }

read : Worker.Task({}, Reading, Worker.Never)
read = Worker.task({
	name: "roc-native-macos.fixture/clocks/read",
	run!: |_| {
		wall = Str.inspect(System.read_wall_clock!())
		before = System.mark_time!()
		_ = System.sleep!(10)
		after = System.mark_time!()
		first = Str.inspect(System.draw_random_bytes!(4))
		second = Str.inspect(System.draw_random_bytes!(4))
		match (before, after) {
			(Ok(start), Ok(mark)) => Ok({ lines: ["wall ${wall}", "slept ${Str.inspect(mark.elapsed_ms_since(start))} ms", first, second], mark })
			_ => crash "a task may read the clock"
		}
	},
})

## How long ago an earlier job took its mark.
since : Worker.Task(System.Mark, List(Str), Worker.Never)
since = Worker.task({
	name: "roc-native-macos.fixture/clocks/since",
	run!: |earlier| Ok(
		match System.mark_time!() {
			Ok(now) => ["since then ${Str.inspect(now.elapsed_ms_since(earlier))}"]
			Err(problem) => [Str.inspect(problem)]
		},
	),
})

## A job whose answer asks for another.
lead : Worker.Task({}, {}, Worker.Never)
lead = Worker.task({ name: "roc-native-macos.fixture/clocks/lead", run!: |_| Ok({}) })

## The other: its random bytes follow from the answer that asked for it.
follow : Worker.Task({}, List(Str), Worker.Never)
follow = Worker.task({
	name: "roc-native-macos.fixture/clocks/follow",
	run!: |_| Ok([Str.inspect(System.draw_random_bytes!(4))]),
})

## A stream that sends a mark from 5 ms after its start, and then sleeps.
stamps : Worker.StreamTask({}, System.Mark, Worker.Never)
stamps = Worker.stream({
	name: "roc-native-macos.fixture/clocks/stamps",
	run!: |{}| Ok(
		Stream.custom(
			Bool.False,
			Ok(1),
			|sent| if sent {
				_ = System.sleep!(10)
				Err(NoMore)
			} else {
				start = System.mark_time!() ?? crash "a task may read the clock"
				var $mark = start
				while $mark.elapsed_ms_since(start) ?? 0 < 5 {
					$mark = System.mark_time!() ?? crash "a task may read the clock"
				}
				Ok((Ok($mark), Bool.True))
			},
		),
	),
})

## Read the clock until 5 ms have passed, as a retry loop does.
until : Worker.Task({}, List(Str), Worker.Never)
until = Worker.task({
	name: "roc-native-macos.fixture/clocks/until",
	run!: |_| {
		start = System.mark_time!() ?? crash "a task may read the clock"
		var $reads = 1.U64
		while (System.mark_time!() ?? crash "a task may read the clock").elapsed_ms_since(start) ?? 0 < 5 {
			$reads = $reads + 1
		}
		Ok(["5 ms passed after ${$reads.to_str()} reads"])
	},
})

## The smallest and largest draws, and one byte more.
limits : Worker.Task({}, List(Str), Worker.Never)
limits = Worker.task({
	name: "roc-native-macos.fixture/clocks/limits",
	run!: |_| Ok([
		Str.inspect(System.draw_random_bytes!(0)),
		Str.inspect(System.draw_random_bytes!(65_536).map_ok(List.len)),
		Str.inspect(System.draw_random_bytes!(65_537).map_ok(List.len)),
	]),
})

## A preparation reads nothing: what it keeps depends on its input alone.
prepared : Worker.Preparation({}, List(Str), Worker.Never)
prepared = Worker.preparation({
	name: "roc-native-macos.fixture/clocks/prepared",
	prepare!: |_| Ok([
		Str.inspect(System.read_wall_clock!()),
		Str.inspect(System.mark_time!()),
		Str.inspect(System.draw_random_bytes!(65_537)),
	]),
})

ask_prepared = prepared.task({ name: "roc-native-macos.fixture/clocks/prepared/ask", run!: |read_there, _| Ok(read_there) })

# ------------------------------------------------------------------ the page

Scene : [Nothing, Reading, Since, Until, Limits, Preparing, Chain, Stamping]

Last : [NoMark, Marked(System.Mark)]

store = Engine.store(
	Clocks,
	{
		scene: Engine.cell(Nothing),
		asked: Engine.cell(0.U64),
		last: Engine.cell(NoMark),
		told: Engine.cell([]),
		leads: Engine.cell(0.U64),
		stamp: Engine.cell(NoMark),
	}.Engine.Cells,
)

# TODO(open-top-level)
cells : {
	scene : Engine.Cell(_, Scene),
	asked : Engine.Cell(_, U64),
	last : Engine.Cell(_, Last),
	told : Engine.Cell(_, List(Str)),
	leads : Engine.Cell(_, U64),
	stamp : Engine.Cell(_, Last),
}
cells = store.cells()

view : () -> Engine.Elem(Engine.StoreRoot(_))
view = ||
	Ui.vstack(
		{ padding: All(16), align: Fill },
		[
			Ui.button("Read", { on_press: ask_for(Reading) }),
			Ui.button("Since", { on_press: ask_for(Since) }),
			Ui.button("Until 5 ms", { on_press: ask_for(Until) }),
			Ui.button("Limits", { on_press: ask_for(Limits) }),
			Ui.button("In a preparation", { on_press: ask_for(Preparing) }),
			Ui.button("Chain", { on_press: ask_for(Chain) }),
			Ui.button("Stamp", { on_press: ask_for(Stamping) }),
			Ui.text(cells.told.signal().map(|lines| Str.join_with(lines, "\n")), { overflow: Wrap }),
			Engine.watch_latest(
				{ scene: cells.scene.signal(), asked: cells.asked.signal() }.Signal,
				|{ scene, .. }| if (scene == Chain) [lead.ask({})] else [],
				Engine.react(|_, _| [cells.leads.update(|n| n + 1)]),
			),
			Engine.watch_latest(
				{ scene: cells.scene.signal(), asked: cells.asked.signal() }.Signal,
				|{ scene, .. }| if (scene == Stamping) [stamps.ask({})] else [],
				Engine.react(
					|_, result| match result {
						Ok(Updates(marks)) => marks.last().map_ok(|mark| [cells.stamp.set(Marked(mark))]) ?? []
						_ => []
					},
				),
			),
			# The job for a mark is asked for while the stream that sent it runs.
			Engine.watch_latest(
				cells.stamp.signal(),
				|stamp| match stamp {
					Marked(mark) => [since.ask(mark)]
					NoMark => []
				},
				Engine.react(
					|_, result| [
						cells.told.set(
							match result {
								Ok(lines) => lines
								Err(problem) => [Str.inspect(problem)]
							},
						),
					],
				),
			),
			Engine.watch_latest(
				cells.leads.signal(),
				|n| if (n == 0) [] else [follow.ask({})],
				Engine.react(
					|_, result| [
						cells.told.set(
							match result {
								Ok(lines) => lines
								Err(problem) => [Str.inspect(problem)]
							},
						),
					],
				),
			),
			Engine.watch_latest(
				{ scene: cells.scene.signal(), asked: cells.asked.signal() }.Signal,
				|{ scene, .. }| if (scene == Reading) [read.ask({})] else [],
				Engine.react(
					|_, result| match result {
						Ok({ lines, mark }) => [cells.told.set(lines), cells.last.set(Marked(mark))]
						Err(problem) => [cells.told.set([Str.inspect(problem)])]
					},
				),
			),
			Engine.watch_latest(
				{ scene: cells.scene.signal(), asked: cells.asked.signal(), last: cells.last.signal() }.Signal,
				|{ scene, last, .. }| match (scene, last) {
					(Since, Marked(mark)) => [since.ask(mark)]
					(Until, _) => [until.ask({})]
					(Limits, _) => [limits.ask({})]
					(Preparing, _) => [ask_prepared.ask({ init: Value({}), input: {} })]
					_ => []
				},
				Engine.react(
					|_, result| [
						cells.told.set(
							match result {
								Ok(lines) => lines
								Err(problem) => [Str.inspect(problem)]
							},
						),
					],
				),
			),
		],
	)

ask_for = |scene| Engine.handle(|_| [cells.scene.set(scene), cells.asked.update(|n| n + 1), cells.told.set([])])
