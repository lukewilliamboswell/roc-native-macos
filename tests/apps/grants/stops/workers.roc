app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui
import pf.Worker

grants = Grants.none

main : Engine.Program(_)
main = Engine.program_store({}, |_| store, |_| Ui.text("Grant probe", {})).with_workers([task.registration()])

task : Worker.Task(U64, U64, Worker.Never)
task = Worker.task({ name: "roc-native-macos.tests/grant-probe", run!: |value| Ok(value) })

store = Engine.store(Probe, { a: Engine.cell(0.U64), b: Engine.cell(0.U64) }.Engine.Cells)
