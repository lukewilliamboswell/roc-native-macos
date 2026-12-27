app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants

grants = Grants.none

## The host also validates frame names sent by raw elements.
main : Engine.Program(_)
main = Engine.program(|| Engine.element("ui-window", [Engine.attr("frame-name", "")], []))
