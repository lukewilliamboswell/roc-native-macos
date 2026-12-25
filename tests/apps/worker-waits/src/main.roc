app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Files
import pf.Grants
import pf.System
import pf.Ui
import pf.Worker

grants = Grants.use([Grants.workers])

## Jobs that wait in the middle of their work, and jobs that never end. With
## one worker in the pool, each spec shows that another job gets the worker.
main : Engine.Program(_)
main =
	Engine.program_store({}, |_boot| store, |_boot| view())
		.with_workers([
			nap.registration(),
			short_nap.registration(),
			long_nap.registration(),
			count.registration(),
			endless.registration(),
			endless_beside.registration(),
			endless_timed.registration(),
			rested.registration([wake.registration()]),
			write_large.registration(),
			read_on.registration(),
			hold.registration(),
			kept.registration([read_kept.registration()]),
			fill.registration(),
			fill_alone.registration(),
			fill_within.registration(),
			filled.registration([read_filled.registration(), size_filled.registration()]),
			ending.registration([use_ending.registration(), use_ending_soon.registration()]),
			falling.registration([sort_falling.registration()]),
		])

Problem : [WrongContext, NotWritten]

## Wait this many milliseconds, then answer with the same number.
nap : Worker.Task(U64, U64, Problem)
nap = Worker.task({ name: "roc-native-macos.fixture/worker-waits/nap", run!: nap! })

nap! : U64 => Try(U64, Problem)
nap! = |ms| {
	System.sleep!(ms)?
	Ok(ms)
}

short_nap : Worker.Task(U64, U64, Problem)
short_nap = Worker.task({ name: "roc-native-macos.fixture/worker-waits/short-nap", run!: nap!, timeout: Ms(50) })

long_nap : Worker.Task(U64, U64, Problem)
long_nap = Worker.task({ name: "roc-native-macos.fixture/worker-waits/long-nap", run!: nap!, timeout: Ms(5000) })

## A job that only computes.
count : Worker.Task(U64, U64, Problem)
count = Worker.task({ name: "roc-native-macos.fixture/worker-waits/count", run!: |n| Ok((0.U64).until(n).fold(0, |sum, i| sum + i)) })

## Jobs that neither allocate nor call the host, so only a stop ends them.
endless : Worker.Task(U64, U64, Problem)
endless = Worker.task({ name: "roc-native-macos.fixture/worker-waits/endless", run!: |n| Ok(turn(n)) })

## Another task, because the jobs of one task never start above the pool's limit.
endless_beside : Worker.Task(U64, U64, Problem)
endless_beside = Worker.task({ name: "roc-native-macos.fixture/worker-waits/endless-beside", run!: |n| Ok(turn(n)) })

endless_timed : Worker.Task(U64, U64, Problem)
endless_timed = Worker.task({ name: "roc-native-macos.fixture/worker-waits/endless-timed", run!: |n| Ok(turn(n)), timeout: Ms(100) })

turn : U64 -> U64
turn = |start| {
	var $n = start
	while $n != 1 {
		$n = if ($n > 1_000) 2 else $n + 1
	}
	$n
}

## A preparation may not wait.
rested : Worker.Preparation(U64, U64, Problem)
rested = Worker.preparation({ name: "roc-native-macos.fixture/worker-waits/rested", prepare!: nap! })

wake = rested.task({ name: "roc-native-macos.fixture/worker-waits/rested/wake", run!: |held, n| Ok(held + n) })

## A file of 64 MiB, which takes long enough to read that a stop finds the job
## in the read.
write_large : Worker.Task(U64, Engine.File, Problem)
write_large = Worker.task({
	name: "roc-native-macos.fixture/worker-waits/write-large",
	run!: |mib| {
		out = Files.build!({ name: "large.bin" })
		part = List.repeat(7.U8, 1_048_576)
		for _ in (0.U64).until(mib) {
			out.append!(part).map_err(|_| NotWritten)?
		}
		Ok(out.finish!())
	},
})

## Read all of the file again and again until a stop.
read_on : Worker.Task(Engine.File, U64, Problem)
read_on = Worker.task({
	name: "roc-native-macos.fixture/worker-waits/read-on",
	run!: |file| {
		var $short = Bool.False
		while !$short {
			bytes = file.contents!({ max_bytes: file.size() }).map_err(|_| NotWritten)?
			$short = bytes.len() != file.size()
		}
		Err(NotWritten)
	},
})

## Wait with a file half written, so that a stop finds it open.
hold : Worker.Task(U64, U64, Problem)
hold = Worker.task({
	name: "roc-native-macos.fixture/worker-waits/hold",
	run!: |ms| {
		out = Files.build!({ name: "half.txt" })
		out.append!("The first half".to_utf8()).map_err(|_| NotWritten)?
		System.sleep!(ms)?
		out.append!(" and the second".to_utf8()).map_err(|_| NotWritten)?
		Ok(out.finish!().size())
	},
})

## The instance keeps this file between its jobs, so it stays open while none runs.
kept : Worker.Preparation(U64, Engine.File, Problem)
kept = Worker.preparation({
	name: "roc-native-macos.fixture/worker-waits/kept",
	prepare!: |_| {
		out = Files.build!({ name: "kept.txt" })
		out.append!("Kept".to_utf8()).map_err(|_| NotWritten)?
		Ok(out.finish!())
	},
})

read_kept = kept.task({
	name: "roc-native-macos.fixture/worker-waits/kept/read",
	run!: |file, ms| {
		System.sleep!(ms)?
		Ok(file.size())
	},
})

## A preparation that stops in the middle, with a file half written.
ending : Worker.Preparation([Crashes, NeverEnds, Prepares], Engine.File, Problem)
ending = Worker.preparation({
	name: "roc-native-macos.fixture/worker-waits/ending",
	prepare!: |end| {
		out = Files.build!({ name: "ending.txt" })
		out.append!("Half".to_utf8()).map_err(|_| NotWritten)?
		match end {
			Crashes => crash "a preparation that crashes"
			NeverEnds => out.append!(turn(2).to_str().to_utf8()).map_err(|_| NotWritten)?
			Prepares => {}
		}
		Ok(out.finish!())
	},
})

use_ending = ending.task({ name: "roc-native-macos.fixture/worker-waits/ending/use", run!: |file, _| Ok(file.size()) })

use_ending_soon = ending.task({ name: "roc-native-macos.fixture/worker-waits/ending/use-soon", run!: |file, _| Ok(file.size()), timeout: Ms(100) })

## The numbers from this one down to 1.
falling : Worker.Preparation(U64, List(U64), Problem)
falling = Worker.preparation({ name: "roc-native-macos.fixture/worker-waits/falling", prepare!: |most| Ok((0.U64).until(most).fold(List.with_capacity(most), |all, n| all.append(most - n))) })

## The first number of the state, and the first after a sort. The sort may not
## change the state that the worker keeps for the next job.
sort_falling = falling.task({
	name: "roc-native-macos.fixture/worker-waits/falling/sort",
	run!: |numbers, _| {
		first = numbers.first() ?? 0
		sorted = numbers.sort_with(|a, b| if (a < b) Before else After)
		Ok([first, sorted.first() ?? 0])
	},
})

## A list of this many MiB.
bytes_of : U64 -> List(U8)
bytes_of = |mib| List.repeat(1.U8, mib * 1_048_576)

## Hold a file and wait, so that another job starts, then pass the limit.
fill : Worker.Task(U64, U64, Problem)
fill = Worker.task({
	name: "roc-native-macos.fixture/worker-waits/fill",
	memory_limit: Mib(8),
	run!: |mib| {
		out = Files.build!({ name: "beside.txt" })
		out.append!("Beside the list".to_utf8()).map_err(|_| NotWritten)?
		System.sleep!(1)?
		Ok(bytes_of(mib).len() + out.finish!().size())
	},
})

fill_alone : Worker.Task(U64, U64, Problem)
fill_alone = Worker.task({ name: "roc-native-macos.fixture/worker-waits/fill-alone", run!: |mib| Ok(bytes_of(mib).len()), memory_limit: Mib(8) })

fill_within : Worker.Task(U64, U64, Problem)
fill_within = Worker.task({ name: "roc-native-macos.fixture/worker-waits/fill-within", run!: |mib| Ok(bytes_of(mib).len()), memory_limit: Mib(32) })

## The state counts toward the limit of each job that uses it. Its file is open
## for as long as a worker holds the state.
filled : Worker.Preparation(U64, { bytes : List(U8), file : Engine.File }, Problem)
filled = Worker.preparation({
	name: "roc-native-macos.fixture/worker-waits/filled",
	prepare!: |mib| Ok({ bytes: bytes_of(mib), file: Files.build!({ name: "filled.txt" }).finish!() }),
})

read_filled = filled.task({ name: "roc-native-macos.fixture/worker-waits/filled/read", run!: |held, mib| Ok(held.bytes.len() + bytes_of(mib).len()), memory_limit: Mib(8) })

## The state alone is above this limit.
size_filled = filled.task({ name: "roc-native-macos.fixture/worker-waits/filled/size", run!: |held, _| Ok(held.bytes.len()), memory_limit: Mib(4) })

## What the page asks for.
Scene : [Nothing, Naps, CountBesideNaps, OneNap, Timed, Later, Overdue, Preparing, Endless, Behind, BehindOneTask, EveryCore, EndlessTimed, TimedBehind, Writing, Reading(Engine.File), Holding, Keeping, LettingGo, Filling, FillingAlone, FillingWithin, PreparingBytes({ init : U64, input : U64 }), SizingBytes, Ending([Crashes, NeverEnds, Prepares]), EndingSoon]

Answer : [Napped, Counted, Woken, Written(Engine.File)]

store = Engine.store(
	Waits,
	{
		scene: Engine.cell(Nothing),
		naps: Engine.cell(0.U64),
		presses: Engine.cell(0.U64),
		told: Engine.cell(""),
	}.Engine.Cells,
)

# TODO(open-top-level)
cells : {
	scene : Engine.Cell(_, Scene),
	naps : Engine.Cell(_, U64),
	presses : Engine.Cell(_, U64),
	told : Engine.Cell(_, Str),
}
cells = store.cells()

view : () -> Engine.Elem(Engine.StoreRoot(_))
view = ||
	Ui.vstack(
		{ padding: All(16), align: Fill },
		[
			# The answers come first, so that they show in a window that isn't tall
			# enough for every button.
			sorting(),
			Ui.text(cells.naps.signal().map(|n| "Naps: ${n.to_str()}"), {}),
			Ui.text(cells.told.signal(), {}),
			Ui.button("Four naps", { on_press: ask_for(Naps) }),
			Ui.button("Count beside four naps", { on_press: ask_for(CountBesideNaps) }),
			Ui.button("One nap", { on_press: ask_for(OneNap) }),
			Ui.button("Nap past the timeout", { on_press: ask_for(Timed) }),
			Ui.button("Nap five seconds from now", { on_press: ask_for(Later) }),
			Ui.button("Nap in a preparation", { on_press: ask_for(Preparing) }),
			Ui.button("Endless job", { on_press: ask_for(Endless) }),
			Ui.button("Count behind two endless jobs", { on_press: ask_for(Behind) }),
			Ui.button("Count behind two endless jobs of one task", { on_press: ask_for(BehindOneTask) }),
			Ui.button("Endless jobs on every core", { on_press: ask_for(EveryCore) }),
			Ui.button("Press", { on_press: Engine.handle(|_| [cells.presses.update(|n| n + 1)]) }),
			Ui.text(cells.presses.signal().map(|n| "Presses: ${n.to_str()}"), {}),
			Ui.button("Endless job with a timeout", { on_press: ask_for(EndlessTimed) }),
			Ui.button("Timeout behind an endless job", { on_press: ask_for(TimedBehind) }),
			Ui.button("Hold three files", { on_press: ask_for(Holding) }),
			Ui.button("Keep a file", { on_press: ask_for(Keeping) }),
			Ui.button("Stop the job that keeps it", { on_press: ask_for(LettingGo) }),
			Ui.button("Read a large file", { on_press: ask_for(Writing) }),
			Ui.button("Pass the memory limit", { on_press: ask_for(Filling) }),
			Ui.button("Fill 7 MiB", { on_press: ask_for(FillingAlone) }),
			Ui.button("Stay within the memory limit", { on_press: ask_for(FillingWithin) }),
			Ui.button("Prepare more than the limit", { on_press: ask_for(PreparingBytes({ init: 9, input: 0 })) }),
			Ui.button("Prepare 5 MiB", { on_press: ask_for(PreparingBytes({ init: 5, input: 0 })) }),
			Ui.button("Add 4 MiB to the 5", { on_press: ask_for(PreparingBytes({ init: 5, input: 4 })) }),
			Ui.button("Use the 5 with a limit of 4", { on_press: ask_for(SizingBytes) }),
			Ui.button("Crash in a preparation", { on_press: ask_for(Ending(Crashes)) }),
			Ui.button("Endless preparation", { on_press: ask_for(Ending(NeverEnds)) }),
			Ui.button("Endless preparation with a timeout", { on_press: ask_for(EndingSoon) }),
			Ui.button("Prepare the same", { on_press: ask_for(Ending(Prepares)) }),
			Ui.button("Cancel", { on_press: ask_for(Nothing) }),
			Engine.watch_latest(cells.scene.signal(), plan, Engine.react(answered)),
		],
	)

## Ask twice over one kept input, and once over an equal value, which a worker
## prepares afresh. All three answers are the same.
sorting : () -> Engine.Elem(Engine.StoreRoot(_))
sorting = || Engine.state(
	{ held: Nothing, asked: 0.U64, answers: [] },
	|st| {
		over = |init| sort_falling.ask({ init, input: {} })
		Ui.vstack(
			{},
			[
				Ui.button("Keep the numbers", { on_press: st.update(|now| { ..now, asked: 1 }) }),
				Ui.button("Sort the numbers again", { on_press: st.update(|now| { ..now, asked: now.asked + 1 }) }),
				Ui.button("Drop the numbers", { on_press: st.update(|now| { ..now, held: Nothing, asked: 0 }) }),
				Ui.text(st.signal().map(|now| "Sorted: ${Str.inspect(now.answers)}"), {}),
				Engine.watch_latest(
					st.signal().map(|now| now.asked > 0),
					|wanted| if (wanted) [falling.keep(3)] else [],
					st.on_result(
						|now, _, answer| {
							..now,
							held: match answer {
								Ok(input) => Here(input)
								Err(_) => Nothing
							},
						},
					),
				),
				Engine.watch_latest(
					st.signal().map(|now| { held: now.held, asked: now.asked }),
					|{ held, asked }| match held {
						Here(input) => [over(if (asked < 3) Kept(input) else Value(3))]
						Nothing => []
					},
					st.on_result(|now, _, answer| { ..now, answers: now.answers.append(answer ?? []) }),
				),
			],
		)
	},
)

ask_for = |scene| Engine.handle(|_| [cells.scene.set(scene), cells.naps.set(0), cells.told.set("")])

## A minute is longer than any spec runs, so these naps end by a stop.
minute : U64
minute = 60_000

plan : Scene -> List(Engine.Ask(Answer, Worker.Error(Problem)))
plan = |scene| match scene {
	Nothing => []
	Naps => List.repeat(napping(100), 4)
	CountBesideNaps => List.repeat(napping(minute), 4).append(count.ask(1_000).map_ok(|_| Counted))
	OneNap => [napping(minute)]
	Timed => [short_nap.ask(minute).map_ok(|_| Napped)]
	Later => [Engine.timer(5000).map_ok(|_| Woken).map_err(|_| Failed(NotWritten))]
	Overdue => [long_nap.ask(minute).map_ok(|_| Napped)]
	Endless => [endless.ask(2).map_ok(|_| Counted)]
	# As many as a pool can run at once. They outlast a few presses, and end by
	# themselves when nothing stops them.
	EveryCore => List.repeat(endless.ask(2).map_ok(|_| Counted), 31)
	EndlessTimed => [endless_timed.ask(2).map_ok(|_| Counted)]
	# Both give way after a slice, so that what comes after them answers.
	Behind => [endless.ask(2).map_ok(|_| Counted), endless_beside.ask(2).map_ok(|_| Counted), count.ask(1_000).map_ok(|_| Napped)]
	BehindOneTask => List.repeat(endless.ask(2).map_ok(|_| Counted), 2).append(count.ask(1_000).map_ok(|_| Napped))
	TimedBehind => [endless.ask(2).map_ok(|_| Counted), endless_timed.ask(2).map_ok(|_| Counted)]
	Writing => [write_large.ask(64).map_ok(|file| Written(file))]
	# The nap ends while the other job reads, and its answer is what stops it.
	Reading(file) => [read_on.ask(file).map_ok(|_| Napped), nap.ask(50).map_ok(|_| Counted)]
	Holding => List.repeat(hold.ask(minute).map_ok(|_| Napped), 3).append(count.ask(1_000).map_ok(|_| Counted))
	Keeping => [read_kept.ask({ init: Value(1), input: 0 }).map_ok(|_| Napped)]
	LettingGo => [read_kept.ask({ init: Value(1), input: minute }).map_ok(|_| Napped), count.ask(1_000).map_ok(|_| Counted)]
	FillingAlone => [fill_alone.ask(7).map_ok(|_| Napped)]
	Filling => [fill.ask(16).map_ok(|_| Counted), count.ask(1_000).map_ok(|_| Napped)]
	FillingWithin => [fill_within.ask(16).map_ok(|_| Napped)]
	PreparingBytes({ init, input }) => [read_filled.ask({ init: Value(init), input }).map_ok(|_| Napped)]
	SizingBytes => [size_filled.ask({ init: Value(5), input: 0 }).map_ok(|_| Napped)]
	Ending(end) => [use_ending.ask({ init: Value(end), input: 0.U64 }).map_ok(|_| Napped)]
	EndingSoon => [use_ending_soon.ask({ init: Value(NeverEnds), input: 0.U64 }).map_ok(|_| Napped)]
	Preparing => [wake.ask({ init: Value(1), input: 2 }).map_ok(|_| Napped)]
}

napping : U64 -> Engine.Ask(Answer, Worker.Error(Problem))
napping = |ms| nap.ask(ms).map_ok(|_| Napped)

answered : Scene, Try(Answer, Worker.Error(Problem)) -> List(Engine.Write(_))
answered = |_, result| match result {
	Ok(Napped) => [cells.naps.update(|n| n + 1)]
	# Four jobs still wait. Leaving the scene stops them.
	Ok(Counted) => [cells.scene.set(Nothing), cells.told.set("Counted")]
	Ok(Woken) => [cells.scene.set(Overdue)]
	Ok(Written(file)) => [cells.scene.set(Reading(file))]
	Err(Failed(WrongContext)) => [cells.told.set("Wrong context")]
	Err(Failed(NotWritten)) => [cells.told.set("The file was not written")]
	Err(Timeout) => [cells.told.set("Timed out")]
	Err(Lost(AppCrash)) => [cells.told.set("Crashed")]
	Err(Lost(OutOfMemory)) => [cells.told.set("Out of memory")]
	Err(_) => [cells.told.set("Lost")]
}
