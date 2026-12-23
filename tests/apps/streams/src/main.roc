app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.System
import pf.Ui
import pf.Worker

grants = Grants.use([Grants.workers])

## Streams that end, fail, wait and never end, and what the page was given.
main : Engine.Program(_)
main =
	Engine.program_store({}, |_boot| store, |_boot| view())
		.with_workers([count.registration(), ticks.registration(), endless.registration(), large.registration()])

Problem : [NoStart, Broken(U64), WrongContext]

## The numbers below `wanted`, as fast as the job can. It ends with an error
## after `broken_at` of them.
Counting : { wanted : U64, broken_at : [Never, At(U64)] }

count : Worker.StreamTask(Counting, U64, Problem)
count = Worker.stream({
	name: "roc-native-macos.fixture/streams/count",
	run!: |{ wanted, broken_at }| if (wanted == 0) Err(NoStart) else Ok(numbers(wanted, broken_at)),
})

numbers : U64, [Never, At(U64)] -> Stream(Try(U64, Problem))
numbers = |wanted, broken_at| Stream.custom(
	0.U64,
	Ok(wanted),
	|n| if (At(n) == broken_at) Ok((Err(Broken(n)), n + 1)) else if (n >= wanted) Err(NoMore) else Ok((Ok(n), n + 1)),
)

## A number each minute, so a spec's clock decides when they come.
ticks : Worker.StreamTask(U64, U64, Problem)
ticks = Worker.stream({
	name: "roc-native-macos.fixture/streams/ticks",
	run!: |wanted| Ok(
		Stream.custom(
			0.U64,
			Ok(wanted),
			|n| if (n >= wanted) Err(NoMore) else Ok((System.sleep!(60_000).map_ok(|_| n), n + 1)),
		),
	),
})

endless : Worker.StreamTask({}, U64, Problem)
endless = Worker.stream({ name: "roc-native-macos.fixture/streams/endless", run!: |{}| Ok(numbers(U64.highest, Never)) })

## One update of this many bytes.
large : Worker.StreamTask(U64, Str, Problem)
large = Worker.stream({ name: "roc-native-macos.fixture/streams/large", run!: |size| Ok(Stream.custom(False, Ok(1), |sent| if (sent) Err(NoMore) else Ok((Ok("a".repeat(size)), True)))) })

Scene : [Nothing, Counting(Counting), Ticking, Endless, Sending(U64)]

## `next` is the number that must come next. A lost, repeated or late one
## leaves it behind for good.
Seen : { next : U64, frames : U64 }

store = Engine.store(
	Streams,
	{
		scene: Engine.cell(Nothing),
		seen: Engine.cell({ next: 0, frames: 0 }),
		state: Engine.cell("Idle"),
	}.Engine.Cells,
)

# TODO(open-top-level)
cells : {
	scene : Engine.Cell(_, Scene),
	seen : Engine.Cell(_, Seen),
	state : Engine.Cell(_, Str),
}
cells = store.cells()

view : () -> Engine.Elem(Engine.StoreRoot(_))
view = || Ui.vstack(
	{ padding: All(16), align: Fill },
	[
		Ui.button("Count to 3", { on_press: ask_for(counting(3)) }),
		Ui.button("Count to 256", { on_press: ask_for(counting(256)) }),
		Ui.button("Count to 1024", { on_press: ask_for(counting(1024)) }),
		Ui.button("Count to 4096", { on_press: ask_for(counting(4096)) }),
		Ui.button("Never start", { on_press: ask_for(counting(0)) }),
		Ui.button("Break after 2", { on_press: ask_for(Counting({ wanted: 9, broken_at: At(2) })) }),
		Ui.button("Three ticks", { on_press: ask_for(Ticking) }),
		Ui.button("Never end", { on_press: ask_for(Endless) }),
		Ui.button("Send 64 KiB", { on_press: ask_for(Sending(65_000)) }),
		Ui.button("Send more", { on_press: ask_for(Sending(65_536)) }),
		Ui.button("Stop", { on_press: ask_for(Nothing) }),
		Ui.text(cells.seen.signal().map(|{ next, .. }| "Seen: ${next.to_str()}"), {}),
		Ui.text(cells.state.signal(), {}),
		Engine.watch_latest(cells.scene.signal(), plan, Engine.react(received)),
	],
)

counting = |wanted| Counting({ wanted, broken_at: Never })

ask_for = |scene| Engine.handle(|_| [cells.scene.set(scene), cells.seen.set({ next: 0, frames: 0 }), cells.state.set(if (scene == Nothing) "Idle" else "Open")])

plan : Scene -> List(Engine.Ask(Worker.Frame(U64), Worker.StreamError(Problem)))
plan = |scene| match scene {
	Nothing => []
	Counting(wanted) => [count.ask(wanted)]
	Ticking => [ticks.ask(3)]
	Endless => [endless.ask({})]
	Sending(size) => [large.ask(size).map_ok(sizes)]
}

sizes : Worker.Frame(Str) -> Worker.Frame(U64)
sizes = |frame| match frame {
	Updates(updates) => Updates(updates.map(|text| if (text.count_utf8_bytes() == 65_000) 0 else 1))
	Ended => Ended
}

received : Scene, Try(Worker.Frame(U64), Worker.StreamError(Problem)) -> List(Engine.Write(_))
received = |_, result| match result {
	Ok(Updates(updates)) => [cells.seen.update(|seen| { next: updates.fold(seen.next, |next, n| if (n == next) next + 1 else next), frames: seen.frames + 1 })]
	Ok(Ended) => [cells.state.set("Ended")]
	Err(NotStarted(_)) => [cells.state.set("Not started")]
	Err(Failed(Broken(n))) => [cells.state.set("Broken at ${n.to_str()}")]
	Err(Lost(Contract)) => [cells.state.set("Refused by contract")]
	Err(_) => [cells.state.set("Lost")]
}
