app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

grants = Grants.none

## The host must stop before showing a page with two Dock declarations.
main : Engine.Program(_)
main = Engine.program(|| Ui.vstack({}, [tile(), Ui.vstack({}, [tile()])]))

# The explicit default signals are a workaround.
# See TODO(omitted-signals) in platform/Ui.roc.
tile : () -> Engine.Elem(ctx)
tile = || Ui.dock_tile({ badge: Engine.const(NoBadge), progress: Engine.const(Idle) })
