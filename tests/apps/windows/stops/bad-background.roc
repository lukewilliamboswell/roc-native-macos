app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants

grants = Grants.none

## A raw ui-window must reject an unknown background word.
main : Engine.Program(_)
main = Engine.program(|| Engine.element("ui-window", [Engine.attr("background", "blur")], []))
