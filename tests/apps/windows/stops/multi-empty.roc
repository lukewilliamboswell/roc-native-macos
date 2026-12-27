app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

grants = Grants.none

## The app starts with at least one mounted document window.
main : Engine.Program(_)
main = Engine.program(|| Ui.windows([]))
