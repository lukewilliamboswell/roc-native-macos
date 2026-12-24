app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Charts
import pf.Engine
import pf.Grants
import pf.Ui

grants = Grants.none

## Charts that the examples don't show: two series with numbers below zero, one without
## numbers, one with as many bars as there can be, and one that is refused.
main : Engine.Program(_)
main = Engine.program(
	|| Engine.state(
		"Two years",
		|shown| Ui.vstack(
			{ spacing: 12, align: Fill, width: Fill },
			[
				Ui.segmented(shown.signal(), { label: "Data", choices: Engine.const(Ui.choices(["Two years", "Nothing", "Many", "Refused"])), on_change: shown.set_value(|_, chosen| chosen) }),
				Ui.text(shown.signal().map(|name| Str.inspect(chart(name).map_ok(|_| "a chart"))), {}),
				Charts.view(shown.signal().map(|name| chart(name) ?? nothing), { height: Fixed(220) }),
			],
		),
	),
)

nothing : Charts.Chart
nothing = Charts.bars({ label: "Nothing", categories: [], series: [] }) ?? crash "A chart can be empty."

chart : Str -> Try(Charts.Chart, Charts.ChartError)
chart = |name| match name {
	"Two years" => Charts.bars({
		label: "Balance",
		categories: ["First quarter", "Second quarter", "Third quarter", "Fourth quarter"],
		series: [{ name: "2025", values: [120, -45.5, 80, 0] }, { name: "2026", values: [150, 30, -20, 210] }],
	})
	"Many" => {
		days : List(U64)
		days = (0.U64).until(1024).collect()
		Charts.bars({ label: "Days", categories: days.map(|day| "Day ${(day + 1).to_str()}"), series: [{ name: "Visits", values: days.map(|day| (day * 37 % 101).to_f64()) }] })
	}
	"Refused" => Charts.bars({ label: "Refused", categories: ["a", "b"], series: [{ name: "Visits", values: [1] }] })
	_ => Ok(nothing)
}
