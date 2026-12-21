app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants

grants = Grants.none

## An embedded NUL is invalid even when the name is not empty.
main : Engine.Program(_)
main = Engine.program(|| Engine.element("ui-window", [Engine.attr("frame-name", "a\u(0000)b")], []))
