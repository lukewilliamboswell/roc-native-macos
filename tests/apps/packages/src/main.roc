# tag::shared-date[]
app [grants, main] {
	pf: platform "../../../../platform/main.roc",
	time: "https://github.com/lukewilliamboswell/roc-time/releases/download/0.6.1/roc-time-BXJSgpnY5WHHL3ww6LnqE4M8K3uYU8p9G5bvvn2pdQAb.tar.zst",
}

import pf.Engine exposing [Elem, State, Table]
import pf.Grants
import pf.Ui
import time.GregorianDate
# end::shared-date[]
import "../tests/fixtures/start-date.txt" as start_date : Str

grants = Grants.none

## The app constructs the dates. Ui.table_list receives the dates themselves,
## and each row renders the value it gets back through the platform.
main : Engine.Program(_)
main = Engine.program_store({}, |_boot| store.with_initial(cells.dates, dates()), |_boot| view())

leap_day : GregorianDate
leap_day = GregorianDate.parse(start_date.trim()) ?? crash "Invalid leap day"

dates : () -> Table(U64, GregorianDate)
dates = || {
	next_day = leap_day.add_days(1) ?? crash "Invalid next day"
	Table.empty({}).insert(0, leap_day).insert(1, next_day)
}

store = Engine.store(Calendar, { dates: Engine.table(Table.empty({})), start: Engine.cell(leap_day) }.Engine.Cells)

# TODO: Remove this annotation with the first Roc release after 0.1.0. See
# "A top-level value with an open type" in UPSTREAM_COMPILER_BUGS.md.
cells : {
	dates : Engine.Cell(_, Table(U64, GregorianDate)),
	start : Engine.Cell(_, GregorianDate),
}
cells = store.cells()

view : () -> Elem(Engine.StoreRoot(_))
view = ||
	Ui.table_list(
		{ sort: Engine.const(Unsorted), label: "Dates", width: Fixed(220), opening_height: 120 },
		cells.dates,
		{ query: cells.start.signal(), plan },
		|_, date| row(date),
	)

row : State(ctx, GregorianDate) -> Elem(ctx)
row = |date| Ui.text(date.signal().map(GregorianDate.to_text), {})

## A date is also the query key. The platform compares dates directly.
plan : GregorianDate -> Engine.QueryPlan(U64, GregorianDate, U64)
plan = |start|
	{ keep: |_, date| date.order_relative_to(start) != Before, sort: |key, _| key }
