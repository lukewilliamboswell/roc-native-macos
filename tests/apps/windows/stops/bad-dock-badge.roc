app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants

grants = Grants.none

## A raw element cannot bypass the badge word grammar.
main : Engine.Program(_)
main = Engine.program(|| Engine.element("ui-dock-tile", [Engine.attr("badge", "no-prefix")], []))
