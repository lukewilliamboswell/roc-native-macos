app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

grants = Grants.none

## A window cannot own another window as its content.
main : Engine.Program(_)
main = Engine.program(
	|| Ui.windows([
		Ui.window(
			{ close: Handle(Engine.handle(|_| [])) },
			Ui.window({ close: Handle(Engine.handle(|_| [])) }, Ui.text("Nested", {})),
		),
	]),
)
