app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

grants = Grants.none

main : Engine.Program(_)
main = Engine.program_store({}, |_| store, |_| Ui.vstack({}, [Ui.text("Grant probe", {}), Ui.file_button("Choose…", { on_files: Engine.handle(|_| []) })]))

store = Engine.store(Probe, { a: Engine.cell(0.U64), b: Engine.cell(0.U64) }.Engine.Cells)
