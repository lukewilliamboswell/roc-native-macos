app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

grants = Grants.none

## Each window inside Ui.windows must be able to accept or decline close.
main : Engine.Program(_)
main = Engine.program(|| Ui.windows([Ui.window({}, Ui.text("Missing close", {}))]))
