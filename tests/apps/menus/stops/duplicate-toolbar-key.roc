app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

grants = Grants.none

# TODO(omitted-signals)
## The host must reject this invalid toolbar declaration.
main : Engine.Program(_)
main = Engine.program(|| Ui.toolbar({}, [Ui.toolbar_button({ title: "New", enabled: Engine.const(Bool.True), on_run: Engine.handle(|_| []) }, { key: "new" }), Ui.toolbar_menu("Add", { key: "new", enabled: Engine.const(Bool.True), items: [] })]))
