app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

grants = Grants.none

## A view-bearing element needs its own window.
main : Engine.Program(_)
main = Engine.program(
	|| Ui.windows([
		Ui.window({ close: Handle(Engine.handle(|_| [])) }, Ui.text("First", {})),
		Ui.text("Outside a window", {}),
	]),
)
