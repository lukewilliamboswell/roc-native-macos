app [grants, main] { pf: platform "../../../platform/main.roc" }

import pf.Engine exposing [Elem, Signal]
import pf.Grants
import pf.Ui

grants = Grants.none

## Keep time with an interval owned by `watch_latest`. Stop cancels the
## interval, and the lap list shows split times and totals.
main : Engine.Program(_)
main = Engine.program_store({}, |_boot| store, |_boot| view())

store = Engine.store(
	Stopwatch,
	{
		running: Engine.cell(Bool.False),
		watch: Engine.cell(zero),
		laps: Engine.cell([]),
		countdown: Engine.cell(Idle),
	}.Engine.Cells,
)

cells = store.cells()

view : () -> Elem(Engine.StoreRoot(_))
view = || Engine.when(cells.countdown.signal().map(|state| state == Idle), stopwatch, countdown)

stopwatch : () -> Elem(Engine.StoreRoot(_))
stopwatch = || {
	running = cells.running.signal()
	laps = cells.laps.signal()
	Ui.vstack(
		{ spacing: 18, align: Fill, width: AtLeast(380) },
		[
			Ui.box(
				{ fill: ControlBackground, radius: 16, padding: Axes({ horizontal: 18, vertical: 14 }), width: Fill },
				Ui.text(cells.watch.signal().map(|watch| clock(watch.elapsed_ms)), { size: Fixed(60), weight: Medium, design: MonospacedDigits, align: Center, width: Fill }),
			),
			Ui.hstack(
				{ spacing: 12, distribution: FillEqually, width: Fill },
				[
					Ui.button("Reset", { on_press: Engine.handle(|_| [cells.running.set(Bool.False), cells.watch.set(zero), cells.laps.set([])]), size: Large, width: AtLeast(84) }),
					Ui.button("Lap", { on_press: Engine.handle_by(cells.watch.signal(), |watch, _| [cells.laps.update(|held| held.append(watch.elapsed_ms))]), enabled: running, size: Large, width: AtLeast(84) }),

					Ui.button("Count down", { on_press: Engine.handle(|_| [cells.running.set(Bool.False), cells.countdown.set(Waiting)]), size: Large, width: AtLeast(110) }),

					## The prominent button: Return starts and stops the watch.
					Ui.button(running.map(|on| if (on) "Stop" else "Start"), { on_press: Engine.handle_by(running, |on, _| toggled(on)), role: Default, size: Large, width: AtLeast(84) }),
				],
			),
			Ui.hstack(
				{ align: FirstBaseline },
				[
					Ui.text("Laps", { style: Headline }),
					Ui.spacer(),
					Ui.text(laps.map(|held| if (held.is_empty()) "" else "${held.len().to_str()} recorded"), { style: Caption1, color: SecondaryLabel }),
				],
			),
			Ui.box(
				{ padding: Axes({ horizontal: 12, vertical: 8 }), border: Line({ color: Separator, width: 1 }) },
				Ui.vstack(
					{ spacing: 6, align: Fill },
					[
						Engine.when(
							laps.map(|held| held.is_empty()),
							|| Ui.text("Press Lap while the watch runs.", { color: TertiaryLabel }),
							|| Ui.hstack(
								{},
								[
									Ui.text("Lap", { style: Caption1, color: SecondaryLabel, width: Fixed(64) }),
									Ui.text("Split", { style: Caption1, color: SecondaryLabel }),
									Ui.spacer(),
									Ui.text("Total", { style: Caption1, color: SecondaryLabel }),
								],
							),
						),
						# Lap numbers increase by one until reset.
						Engine.each(laps.map(|times| Engine.Rows.distinct(splits(times), |lap| lap.number.to_str())), |row| lap_row(row.item())),
					],
				),
			),
			# While the watch runs, an interval ticks every 47 ms; stopping it
			# cancels the request (watch_latest supersedes it).
			Engine.watch_latest(
				running,
				|on| if (on) [Engine.interval(47)] else [],
				Engine.react(ticked),
			),
		],
	)
}

## Mount the one-shot effect only while the countdown screen is open.
countdown : () -> Elem(Engine.StoreRoot(_))
countdown = || {
	state = cells.countdown.signal()
	Ui.vstack(
		{ spacing: 18, align: Fill, width: AtLeast(380) },
		[
			Ui.text(state.map(|current| if (current == Complete) "Time’s up!" else "0:03.00"), { size: Fixed(60), weight: Medium, design: MonospacedDigits, align: Center, width: Fill }),
			Ui.hstack(
				{ spacing: 12 },
				[
					Ui.button("Reset", { on_press: Engine.handle(|_| [cells.countdown.set(Idle), cells.watch.set(zero), cells.laps.set([])]), size: Large }),
					Ui.button("Count down", { on_press: Engine.handle(|_| [cells.countdown.set(Waiting)]), enabled: state.map(|current| current == Complete), size: Large }),
				],
			),
			Engine.watch_latest(
				state,
				|current| if (current == Waiting) [Engine.timer(3000)] else [],
				Engine.react(
					|_, result| match result {
						Ok(_) => [cells.countdown.set(Complete)]
						Err(_) => []
					},
				),
			),
		],
	)
}

## One lap: its number, its own time (green for the fastest, red for the
## slowest) and the total when it was taken.
lap_row : Signal(r, Lap) -> Elem(r)
lap_row = |lap|
	Ui.hstack(
		{},
		[
			Ui.text(lap.map(|l| "Lap ${l.number.to_str()}"), { color: SecondaryLabel, width: Fixed(64) }),
			Ui.text_s(
				lap.map(|l| clock(l.split)),
				lap.map(
					|l| {
						color = match l.mark {
							Fastest => Green
							Slowest => Red
							Ordinary => Label
						}
						{ design: MonospacedDigits, color }
					},
				),
			),
			Ui.spacer(),
			Ui.text(lap.map(|l| clock(l.at)), { design: MonospacedDigits, color: SecondaryLabel }),
		],
	)

## A lap as the list shows it.
Lap : { number : U64, at : I64, split : I64, mark : [Fastest, Slowest, Ordinary] }

## Show laps newest first, with each split measured from the previous lap
## or the start. Mark the fastest and slowest splits when they differ.
splits : List(I64) -> List(Lap)
splits = |times| {
	timed = times.map_with_index(|at, index| { number: index + 1, at, split: at - (if (index == 0) 0 else times.get(index - 1) ?? 0) })
	fastest = timed.map(|l| l.split).min() ?? 0
	slowest = timed.map(|l| l.split).max() ?? 0
	marked = timed.map(
		|l| {
			mark =
				if timed.len() < 2 or fastest == slowest {
					Ordinary
				} else if l.split == fastest {
					Fastest
				} else if l.split == slowest {
					Slowest
				} else {
					Ordinary
				}
			{ number: l.number, at: l.at, split: l.split, mark }
		},
	)
	marked.sort_with(|a, b| if (a.number > b.number) Before else if (a.number < b.number) After else Same)
}

Watch : { elapsed_ms : I64, last_tick : [Waiting, At(I64)] }

zero : Watch
zero = { elapsed_ms: 0, last_tick: Waiting }

## Starting forgets the last tick so time spent stopped is skipped.
toggled : Bool -> List(Engine.Write(_))
toggled = |on| [cells.running.set(!on), cells.watch.update(|watch| { ..watch, last_tick: Waiting })]

## Update the elapsed and last tick together. The first tick after a start
## records its time without adding to the elapsed time.
ticked : Bool, Try(I64, _) -> List(Engine.Write(_))
ticked = |_, result| match result {
	Ok(at) => [
		cells.watch.update(
			|watch| {
				elapsed_ms = match watch.last_tick {
					Waiting => watch.elapsed_ms
					At(previous) => watch.elapsed_ms + at - previous
				}
				{ elapsed_ms, last_tick: At(at) }
			},
		),
	]
	Err(_) => []
}

## `m:ss.cc`
clock : I64 -> Str
clock = |ms| {
	centis = (ms // 10) % 100
	seconds = (ms // 1000) % 60
	minutes = ms // 60000
	pad = |n| if (n < 10) "0${n.to_str()}" else n.to_str()
	"${minutes.to_str()}:${pad(seconds)}.${pad(centis)}"
}

## Stopwatch time is displayed to hundredths of a second.
expect clock(83_456) == "1:23.45"

## Splits are the gaps between laps, newest first, with the extremes marked.
expect {
	actual = splits([1000, 2500, 3100]).map(|l| "${l.number.to_str()} ${l.split.to_str()} ${Str.inspect(l.mark)}")
	actual == ["3 600 Fastest", "2 1500 Slowest", "1 1000 Ordinary"]
}

## One lap marks nothing.
expect splits([1200]).map(|l| l.mark) == [Ordinary]
