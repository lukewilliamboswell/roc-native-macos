app [grants, main] { pf: platform "../../../platform/main.roc" }

import pf.Engine exposing [File]
import pf.Files
import pf.Grants
import pf.System
import pf.Ui
import pf.Worker

grants = Grants.use([Grants.workers])

size_key = "waits-jobs"

## Each button starts as many jobs as the boot storage says, all at once, so
## that specs of three sizes show what one more job costs (README.adoc).
main : Engine.Program(_)
main =
	Engine.program_store({ storage_keys: [size_key], max_inflight: 4096 }, |_boot| store, |boot| view(size_of(boot)))
		.with_workers([wait.registration(), nap.registration(), endless.registration(), hold.registration(), make.registration(), read.registration(), keep.registration()])

size_of = |boot| U64.from_str(Engine.boot_storage(boot, size_key) ?? "") ?? 16

Problem : [WrongContext, NotWritten, NotRead]

## A minute is longer than any spec runs, so only a stop ends a wait of one.
minute : U64
minute = 60_000

## The jobs of a task start in the order in which they were asked for. So the last one has
## started only once all before it have, and its answer says that they all run. Its own wait
## gives those that compute the time to get going.
all_run : U64
all_run = 20

## Wait this many milliseconds.
wait : Worker.Task(U64, U64, Problem)
wait = Worker.task({
	name: "bench/waits/wait",
	run!: |ms| {
		System.sleep!(ms)?
		Ok(ms)
	},
})

## Four short waits, so the job lets its thread go four times.
nap : Worker.Task(U64, U64, Problem)
nap = Worker.task({
	name: "bench/waits/nap",
	run!: |n| {
		System.sleep!(1)?
		System.sleep!(1)?
		System.sleep!(1)?
		System.sleep!(1)?
		Ok(n)
	},
})

## It neither allocates nor calls the host.
endless : Worker.Task(U64, U64, Problem)
endless = Worker.task({ name: "bench/waits/endless", run!: |n| Ok(turn(n)) })

## It waits with a file half written, so the stop closes one file for each job.
hold : Worker.Task(U64, U64, Problem)
hold = Worker.task({
	name: "bench/waits/hold",
	run!: |ms| {
		out = Files.build!({ name: "half.txt" })
		out.append!("The first half".to_utf8()).map_err(|_| NotWritten)?
		System.sleep!(ms)?
		Ok(ms + out.finish!().size())
	},
})

file_bytes = 4_194_304

make : Worker.Task(U64, File, Problem)
make = Worker.task({
	name: "bench/waits/make",
	run!: |count| {
		out = Files.build!({ name: "large.bin" })
		out.append!(List.repeat(7.U8, count)).map_err(|_| NotWritten)?
		Ok(out.finish!())
	},
})

## It holds memory for the whole file while it waits for the disk.
read : Worker.Task(File, U64, Problem)
read = Worker.task({
	name: "bench/waits/read",
	run!: |file| Ok(file.contents!({ max_bytes: file_bytes }).map_err(|_| NotRead)?.len()),
})

## It makes a list as large as that file and reads it for as long as it computes, which is
## until a stop. A list that the loop did not read would be gone before it.
keep : Worker.Task(U64, U64, Problem)
keep = Worker.task({
	name: "bench/waits/keep",
	run!: |n| {
		ones = List.repeat(1.U8, file_bytes)
		var $n = n
		while $n != 1 {
			$n = if ($n > 1_000) 2 else $n + (ones.get($n) ?? 1).to_u64()
		}
		Ok($n)
	},
})

turn : U64 -> U64
turn = |start| {
	var $n = start
	while $n != 1 {
		$n = if ($n > 1_000) 2 else $n + 1
	}
	$n
}

Scene : [Nothing, Waiting, Mixed, Holding, Napping, Making, Reading(File), Keeping]

Answer : [Napped, AllRun, Ended, Made(File), Read(U64)]

store = Engine.store(Bench, { scene: Engine.cell(Nothing), naps: Engine.cell(0.U64), reads: Engine.cell(0.U64), told: Engine.cell("Ready") }.Engine.Cells)

# TODO(open-top-level)
cells : {
	scene : Engine.Cell(_, Scene),
	naps : Engine.Cell(_, U64),
	reads : Engine.Cell(_, U64),
	told : Engine.Cell(_, Str),
}
cells = store.cells()

view : U64 -> Engine.Elem(Engine.StoreRoot(_))
view = |size|
	Ui.vstack(
		{ padding: All(16), align: Fill },
		[
			Ui.button("Stop waiting jobs", { on_press: ask_for(Waiting) }),
			Ui.button("Stop waiting and endless jobs", { on_press: ask_for(Mixed) }),
			Ui.button("Stop jobs that hold a file", { on_press: ask_for(Holding) }),
			Ui.button("Nap", { on_press: ask_for(Napping) }),
			Ui.button("Read a file in each job", { on_press: ask_for(Making) }),
			Ui.button("Keep a list in each job", { on_press: ask_for(Keeping) }),
			Ui.button("Stop them", { on_press: ask_for(Nothing) }),
			Ui.text(cells.naps.signal().map(|n| "Naps: ${n.to_str()}"), {}),
			Ui.text(cells.reads.signal().map(|n| "Reads: ${n.to_str()}"), {}),
			Ui.text(cells.told.signal(), {}),
			Engine.watch_latest(cells.scene.signal(), |scene| plan(scene, size), Engine.react(answered)),
		],
	)

ask_for = |scene| Engine.handle(|_| [cells.scene.set(scene), cells.naps.set(0)])

## With `size // 8 + 1` places, one stays free for those that wait.
plan : Scene, U64 -> List(Engine.Ask(Answer, Worker.Error(Problem)))
plan = |scene, size| match scene {
	Nothing => []
	Waiting => List.repeat(asked(wait, minute, Ended), size).append(asked(wait, all_run, AllRun))
	Mixed => {
		computing = size // 8
		List.repeat(asked(wait, minute, Ended), size - computing).concat(List.repeat(asked(endless, 2, Ended), computing)).append(asked(wait, all_run, AllRun))
	}
	Holding => List.repeat(asked(hold, minute, Ended), size).append(asked(hold, all_run, AllRun))
	Napping => List.repeat(asked(nap, 2, Napped), size)
	Making => [make.ask(file_bytes).map_ok(|file| Made(file))]
	Keeping => List.repeat(asked(keep, 2, Ended), size)
	Reading(file) => List.repeat(read.ask(file).map_ok(|count| Read(count)), size)
}

asked : Worker.Task(U64, U64, Problem), U64, Answer -> Engine.Ask(Answer, Worker.Error(Problem))
asked = |task, input, answer| task.ask(input).map_ok(|_| answer)

answered : Scene, Try(Answer, Worker.Error(Problem)) -> List(Engine.Write(_))
answered = |_, result| match result {
	Ok(Napped) => [cells.naps.update(|n| n + 1)]
	Ok(Made(file)) => [cells.scene.set(Reading(file))]
	Ok(Read(count)) => if (count == file_bytes) [cells.reads.update(|n| n + 1)] else [cells.told.set("A read was short")]
	# The other jobs still run. Leaving the scene stops them.
	Ok(AllRun) => [cells.scene.set(Nothing), cells.told.set("All ran at once")]
	Ok(Ended) => [cells.told.set("A job ended by itself")]
	Err(_) => [cells.told.set("A job was lost")]
}
