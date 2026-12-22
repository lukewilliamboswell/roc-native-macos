app [grants, main] { pf: platform "../../../platform/main.roc" }

import pf.Engine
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
		.with_workers([wait.registration(), nap.registration(), last.registration(), endless.registration(), hold.registration()])

size_of = |boot| U64.from_str(Engine.boot_storage(boot, size_key) ?? "") ?? 16

Problem : [WrongContext, NotWritten]

## A minute is longer than any spec runs, so only a stop ends this wait.
wait : Worker.Task(U64, U64, Problem)
wait = Worker.task({
	name: "bench/waits/wait",
	run!: |n| {
		System.sleep!(60_000)?
		Ok(n)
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

## It is asked for last and gets a place only once every job before it has
## started, so its answer says that they all run. Its own wait gives those that
## compute the time to get going.
last : Worker.Task(U64, U64, Problem)
last = Worker.task({
	name: "bench/waits/last",
	run!: |n| {
		System.sleep!(20)?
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
	run!: |n| {
		out = Files.build!({ name: "half.txt" })
		out.append!("The first half".to_utf8()).map_err(|_| NotWritten)?
		System.sleep!(60_000)?
		Ok(n + out.finish!().size())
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

Scene : [Nothing, Waiting, Mixed, Holding, Napping]

Answer : [Napped, AllRun, Ended]

store = Engine.store(Bench, { scene: Engine.cell(Nothing), naps: Engine.cell(0.U64), told: Engine.cell("Ready") }.Engine.Cells)

# TODO(open-top-level)
cells : {
	scene : Engine.Cell(_, Scene),
	naps : Engine.Cell(_, U64),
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
			Ui.text(cells.naps.signal().map(|n| "Naps: ${n.to_str()}"), {}),
			Ui.text(cells.told.signal(), {}),
			Engine.watch_latest(cells.scene.signal(), |scene| plan(scene, size), Engine.react(answered)),
		],
	)

ask_for = |scene| Engine.handle(|_| [cells.scene.set(scene), cells.naps.set(0)])

## With `size // 8 + 1` places, one stays free for `last`.
plan : Scene, U64 -> List(Engine.Ask(Answer, Worker.Error(Problem)))
plan = |scene, size| match scene {
	Nothing => []
	Waiting => List.repeat(asked(wait, Ended), size).append(asked(last, AllRun))
	Mixed => {
		computing = size // 8
		List.repeat(asked(wait, Ended), size - computing).concat(List.repeat(asked(endless, Ended), computing)).append(asked(last, AllRun))
	}
	Holding => List.repeat(asked(hold, Ended), size).append(asked(last, AllRun))
	Napping => List.repeat(asked(nap, Napped), size)
}

asked : Worker.Task(U64, U64, Problem), Answer -> Engine.Ask(Answer, Worker.Error(Problem))
asked = |task, answer| task.ask(2).map_ok(|_| answer)

answered : Scene, Try(Answer, Worker.Error(Problem)) -> List(Engine.Write(_))
answered = |_, result| match result {
	Ok(Napped) => [cells.naps.update(|n| n + 1)]
	# The other jobs still run. Leaving the scene stops them.
	Ok(AllRun) => [cells.scene.set(Nothing), cells.told.set("All ran at once")]
	Ok(Ended) => [cells.told.set("A job ended by itself")]
	Err(_) => [cells.told.set("A job was lost")]
}
