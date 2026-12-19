app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

grants = {
	{ data, register! } = Grants.audio
	Grants.use([{ data, register! }])
}

main : Engine.Program(_)
main = Engine.program_store({}, |_| store, |_| Ui.text("Grant probe", {}))

store = Engine.store(Probe, { a: Engine.cell(0.U64), b: Engine.cell(0.U64) }.Engine.Cells)
