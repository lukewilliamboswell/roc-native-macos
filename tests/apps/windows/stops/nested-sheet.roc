app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

grants = Grants.none

## The host rejects a presented sheet inside another sheet's content.
main : Engine.Program(_)
main = Engine.program_boot(
	{},
	|_| Ui.sheet(
		{ presentation: Engine.const(Presented), on_cancel: Engine.handle(|_| []), label: "Outer" },
		Ui.vstack(
			{},
			[
				Ui.text("Outer content", {}),
				Ui.sheet(
					{ presentation: Engine.const(Presented), on_cancel: Engine.handle(|_| []), label: "Inner" },
					Ui.text("Inner content", {}),
				),
			],
		),
	),
)
