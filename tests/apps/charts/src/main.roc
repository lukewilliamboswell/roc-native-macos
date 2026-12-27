app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Charts
import pf.Engine
import pf.Grants
import pf.Ui

grants = Grants.none

## Charts that the examples don't show: two series with numbers below zero, one without
## numbers, one with as many bars as there can be, one that is refused, lines with titles,
## a line with too many samples to step through with VoiceOver, and two whose size depends
## on their place.
main : Engine.Program(_)
main = Engine.program(
	|| Engine.state(
		"Two years",
		|shown| Ui.vstack(
			{ spacing: 12, align: Fill, width: Fill, height: Fill },
			[
				Ui.segmented(shown.signal(), { label: "Data", choices: Engine.const(Ui.choices(["Two years", "Nothing", "Many", "Refused", "Lines", "Long", "Sizes"])), on_change: shown.set_value(|_, chosen| chosen) }),
				Ui.text(shown.signal().map(|name| Str.inspect(chart(name).map_ok(|_| "a chart"))), {}),
				Engine.when(
					shown.signal().map(|name| name == "Sizes"),
					sizes,
					|| Charts.view(shown.signal().map(|name| chart(name) ?? nothing), { height: Fixed(220) }),
				),
			],
		),
	),
)

## One chart leaves the row to its neighbour, and the other takes the height that is left.
sizes = || Ui.vstack(
	{ spacing: 12, align: Fill, width: Fill, height: Fill },
	[
		Ui.hstack({ spacing: 12 }, [Charts.view(Engine.const(nothing), { width: Fixed(200), height: Fixed(100) }), Ui.text("Beside the chart", {})]),
		Charts.view(Engine.const(nothing), { height: Fill }),
	],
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
	"Lines" => Charts.lines({
		label: "Water",
		series: [
			{ name: "Inside", samples: [{ x: 0, y: 21 }, { x: 6, y: 20.5 }, { x: 12, y: 23 }, { x: 18, y: 24 }, { x: 24, y: 21.5 }] },
			{ name: "Outside", samples: [{ x: 0, y: 12 }, { x: 12, y: 19 }, { x: 24, y: 11 }] },
			{ name: "Tank", samples: [{ x: 15, y: 15 }] },
		],
		x_title: "Hour of the day",
		y_title: "Temperature (°C)",
	})
	"Long" => Charts.lines({
		label: "Load",
		series: [{ name: "Requests", samples: (0.U64).until(400).map(|n| { x: n.to_f64(), y: (n * 7919 % 1009 // 4 + n).to_f64() }).collect() }],
	})
	_ => Ok(nothing)
}
