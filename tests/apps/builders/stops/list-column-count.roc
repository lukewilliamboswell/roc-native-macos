app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

grants = Grants.none

# TODO(omitted-signals)
main : Engine.Program(_)
main = Engine.program(
	||
		Ui.list(
			{ sort: Engine.const(Unsorted), label: "Column count check", columns: Columns([{ key: "one", heading: "One" }, { key: "two", heading: "Two" }]) },
			Ui.row({ selected: Engine.const(Unselected), on_select: Engine.does([]) }, [Ui.text("Too few cells", {})]),
		),
)
