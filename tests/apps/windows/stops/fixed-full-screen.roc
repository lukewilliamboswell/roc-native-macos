app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

grants = Grants.none

## AppKit cannot give a fixed-size window its own full-screen Space.
main : Engine.Program(_)
main = Engine.program(|| Ui.window({ resizing: FixedSize, startup: { state: FullScreen } }, Ui.text("Fixed", {})))
