app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants

grants = Grants.none

## A raw element cannot bypass the determinate bounds enforced by Ui.dock_tile.
main : Engine.Program(_)
main = Engine.program(|| Engine.element("ui-dock-tile", [Engine.attr("progress", "determinate 3 1")], []))
