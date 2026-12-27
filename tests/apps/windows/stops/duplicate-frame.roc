app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

grants = Grants.none

## Two window declarations cannot claim the same saved frame.
main : Engine.Program(_)
main = Engine.program(
	|| Engine.each(
		Engine.const(Engine.Rows.by_position(["First", "Second"])),
		|row| Ui.window({ frame: Remember("main") }, Ui.text(row.item(), {})),
	),
)
