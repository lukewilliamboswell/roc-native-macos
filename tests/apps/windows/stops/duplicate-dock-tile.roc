app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

grants = Grants.none

## The host must stop before showing a page with two Dock declarations.
main : Engine.Program(_)
main = Engine.program(|| Ui.vstack({}, [tile(), Ui.vstack({}, [tile()])]))

## Supply the defaults explicitly for Roc 0.1.0 specialization.
tile : () -> Engine.Elem(ctx)
tile = || Ui.dock_tile({ badge: Engine.const(NoBadge), progress: Engine.const(Idle) })
