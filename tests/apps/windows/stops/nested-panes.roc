app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

grants = Grants.none

## Panes are the whole of a window, and not a part of its page.
main : Engine.Program(_)
main = Engine.program_boot(
	{},
	|_| Ui.window({}, Ui.vstack({}, [Ui.panes({}, Ui.text("Nested", {}))])),
)
