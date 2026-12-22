app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui
import pf.Audio

grants = Grants.none

main : Engine.Program(_)
main = Engine.program_store({}, |_| store, |_| view())

store = Engine.store(Probe, { outbox: Engine.cell(Engine.outbox({})), n: Engine.cell(0.U64) }.Engine.Cells)

# TODO(open-top-level)
cells : {
	outbox : Engine.Cell(_, Engine.Outbox(List(Audio.Command))),
	n : Engine.Cell(_, U64),
}
cells = store.cells()

post : List(Audio.Command) -> List(Engine.Write(_))
post = |commands| [cells.outbox.update(|box| box.post(commands))]

# TODO(omitted-signals)
view = ||
	Ui.vstack(
		{},
		[
			Ui.button("Stop", { enabled: Engine.const(Bool.True), on_press: Engine.handle(|_| post([Stop])) }),
			Engine.on_post(cells.outbox.signal(), |commands| commands.map(Audio.send), Engine.ignore({})),
		],
	)
