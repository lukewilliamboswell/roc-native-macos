app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

grants = Grants.none

## A pane keeps its place, so it needs an element that stays.
main : Engine.Program(_)
main = Engine.program_boot({}, |_| Ui.panes({ sidebar: Pane({}, Ui.empty()) }, Ui.text("Page", {})))
