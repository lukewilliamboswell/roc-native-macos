app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

grants = Grants.none

main : Engine.Program(_)
main = Engine.program(
	||
		Ui.outline(
			{ label: "Invalid depth" },
			Engine.each(
				Engine.const(Engine.Rows.distinct([{ name: "Parent", depth: 0.U32, disclosure: Expanded }, { name: "Skipped depth", depth: 2.U32, disclosure: Leaf }], |row| row.name)),
				|row| Ui.outline_row(
					{
						depth: row.item().map(|item| item.depth),
						disclosure: row.item().map(|item| item.disclosure),
						on_disclose: Engine.handle(|_| []),
						selected: Engine.const(Unselected),
						on_select: Engine.does([]),
					},
					[Ui.text(row.item().map(|item| item.name), {})],
				),
			),
		),
)
