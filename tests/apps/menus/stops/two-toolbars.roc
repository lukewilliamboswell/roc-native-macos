app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

grants = Grants.none

## The host must reject this invalid toolbar declaration.
main : Engine.Program(_)
main = Engine.program(|| Ui.vstack({}, [Ui.toolbar({}, []), Ui.toolbar({}, [])]))
