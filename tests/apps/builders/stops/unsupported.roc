app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

grants = Grants.none

## The host must name the unsupported query before the first render.
main : Engine.Program(_)
main = Engine.program_boot(
	{ media: ["(min-width: 600px)"] },
	|_| Ui.text("Unsupported", {}),
)
