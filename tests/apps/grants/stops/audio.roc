app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui
import pf.Audio

grants = Grants.none

main : Engine.Program(_)
main = Engine.program_store({}, |_| store.sending([sender]), |_| view())

store = Engine.store(Probe, { outbox: Engine.outbox_cell({}), n: Engine.cell(0.U64) }.Engine.Cells)

# TODO(open-top-level)
cells : {
	outbox : Engine.OutboxCell(_, Audio.Command),
	n : Engine.Cell(_, U64),
}
cells = store.cells()

sender : Engine.StoreSender(_)
sender = cells.outbox.sent_by(Engine.on_post(|command| [Audio.send(command)], Engine.ignore({})))

post : List(Audio.Command) -> List(Engine.Write(_))
post = |commands| commands.map(|command| cells.outbox.post(command))

# TODO(omitted-signals)
view = ||
	Ui.vstack(
		{},
		[
			Ui.button("Stop", { enabled: Engine.const(Bool.True), on_press: Engine.handle(|_| post([Stop])) }),
		],
	)
