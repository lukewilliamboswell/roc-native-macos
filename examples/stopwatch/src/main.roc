app [grants, main] {
	logic: "../logic/main.roc",
	pf: platform "../../../platform/main.roc",
}

import logic.Clock exposing [LastSample]
import logic.Countdown
import logic.Laps
import pf.App
import pf.Charts
import pf.Engine exposing [Elem, Signal]
import pf.Grants
import pf.Notifications
import pf.Ui
import Backdrop

## The timer posts a notification when its time is up. The clocks themselves need no grant.
grants = Grants.use([Grants.notifications])

## Both clocks use a 47 ms interval only while running. The display has
## hundredths of a second, and ticks need only sample the elapsed wall time.
## Countdown owns its closed set of transitions in logic/Countdown.roc, so
## the view can show a phase without constructing invalid state.
##
## Add a third clock mode to ActiveTab and the tab choices and page.
## Keep state and clock effects outside the tab pages if it must run in the background.
main : Engine.Program(_)
main = Engine.program_store({}, |_boot| store.sending([sender]), |_boot| view())

sender = cells.commands.sent_by(
	Engine.on_post(
		|wanted| match wanted {
			Run(command) => [Engine.command(command)]
			AskToNotify => [Notifications.ask_permission()]
		},
		Engine.ignore({}),
	),
)

WatchState : [Stopped, Running]

ActiveTab : [Stopwatch, Timer]

Watch : { elapsed_ms : U64, last : LastSample }

Duration : { minutes : Str, seconds : Str }

TimerReading : { clock : Countdown, last : LastSample, duration : Duration }

zero : Watch
zero = { elapsed_ms: 0, last: Waiting }

initial_tab : ActiveTab
initial_tab = Stopwatch

initial_watch_state : WatchState
initial_watch_state = Stopped

waiting : LastSample
waiting = Waiting

initial_timer : TimerReading
initial_timer = { clock: Countdown.idle(60_000), last: waiting, duration: { minutes: "1", seconds: "00" } }

store = Engine.store(
	Clocks,
	{
		elapsed: Engine.cell(zero),
		watch_state: Engine.cell(initial_watch_state),
		tab: Engine.cell(initial_tab),
		laps: Engine.cell([]),
		timer: Engine.cell(initial_timer),
		flow: Engine.cell(0),
		visibility: Engine.cell(Visible),
		commands: Engine.outbox_cell({}),
	}.Engine.Cells,
)

# TODO(open-top-level)
## Handlers and views share these cells.
## Give every cell its type here. An empty list, outbox or tag leaves the
## type open, and Roc then builds the whole store again at each reference
## to `cells` instead of once at compile time.
cells : {
	elapsed : Engine.Cell(_, Watch),
	watch_state : Engine.Cell(_, WatchState),
	tab : Engine.Cell(_, ActiveTab),
	laps : Engine.Cell(_, List(U64)),
	timer : Engine.Cell(_, TimerReading),
	flow : Engine.Cell(_, F64),
	visibility : Engine.Cell(_, Ui.WindowVisibility),
	commands : Engine.OutboxCell(_, [Run(Engine.Command), AskToNotify]),
}
cells = store.cells()

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	selected = cells.tab.signal().map(
		|tab| match tab {
			Stopwatch => "Stopwatch"
			Timer => "Timer"
		},
	)
	clocks_window(
		Ui.vstack(
			{ align: Fill, width: AtLeast(430) },
			[
				Ui.tabs(
					selected,
					{
						label: "Clock mode",
						choices: Ui.choices(["Stopwatch", "Timer"]),
						on_change: Engine.handle(|key| [cells.tab.set(if (key == "Timer") Timer else Stopwatch)]),
						page: |key| if (key == "Timer") timer_page() else watch_page(),
					},
				),
				clock_effects(),
				clock_item(),
				event_effect(),
				time_is_up(),
				Engine.watch(Engine.const({}), |_| [Engine.command(Focus("start-stop"))], Engine.ignore({})),
			],
		),
	)
}

# tag::hide-window[]
## The app stays in the menu bar when its window closes. A hidden window keeps its views and
## effects, so the clocks go on.
clocks_window : Elem(Engine.StoreRoot(_)) -> Elem(Engine.StoreRoot(_))
clocks_window = |page| Ui.window(
	{
		visibility: cells.visibility.signal(),
		focus_name: Named("clocks"),
		close: Handle(Engine.handle(|_| [cells.visibility.set(Hidden)])),
		backdrop: Backdrop(Backdrop.view(cells.flow.signal())),
	},
	page,
)

## The app has no Dock icon, because `macos.json` has `"dock_icon": false`. When the person
## opens it again from Finder while the window is hidden, that arrives as `Reopened`. A click
## on the notification of the timer shows the timer.
event_effect : () -> Elem(Engine.StoreRoot(_))
event_effect = || Engine.watch(
	Engine.const({}),
	|_| [App.events()],
	Engine.react(
		|_, event| match event {
			Ok(Reopened) => show_window()
			Ok(NotificationClicked(_)) => [cells.tab.set(Timer)].concat(show_window())
			_ => []
		},
	),
)

## `Focus` also brings back a window that is in the Dock or behind another.
show_window = || [cells.visibility.set(Visible), cells.commands.post(Run(Focus("clocks")))]

quit = || [cells.commands.post(Run(App.quit()))]

# end::hide-window[]

# tag::clock-effects[]
## Take a starting timestamp, then sample the clock at the display cadence.
## The first interval sample also works as a baseline if the snapshot fails.
clock_requests = |running|
	if running {
		[Engine.timer(0), Engine.interval(47)]
	} else {
		[]
	}

## Mount the watchers above the tab pages so changing tabs leaves both
## clocks running. Each watcher cancels its interval as soon as its clock stops.
clock_effects : () -> Elem(Engine.StoreRoot(_))
clock_effects = || {
	watch_running = cells.watch_state.signal().map(|state| state == Running)
	timer_running = cells.timer.signal().map(|reading| reading.clock.phase() == Running)
	Ui.vstack(
		{},
		[
			Engine.watch_latest(watch_running, clock_requests, Engine.react_by(cells.elapsed.signal(), watch_tick)),
			Engine.watch_latest(timer_running, clock_requests, Engine.react_by(cells.timer.signal(), timer_tick)),
		],
	)
}

# end::clock-effects[]

# tag::time-is-up[]
## Tell the person that the time is up, because the window can be closed by then. *Repeat*,
## *Reset* and a new duration take the notification back. Without the permission, the window
## and the menu bar still say it.
time_is_up : () -> Elem(Engine.StoreRoot(_))
time_is_up = || Engine.watch(
	cells.timer.signal().map(ended),
	|state| [
		Notifications.change(
			match state {
				Ended(length) => [Put({ tag: "timer", title: "Time's up", body: "The timer of ${length} has ended." })]
				NotEnded => [Remove("timer")]
			},
		),
	],
	Engine.ignore({}),
)

ended : TimerReading -> [Ended(Str), NotEnded]
ended = |{ clock, .. }| if (clock.phase() == Finished) Ended(Clock.short(clock.target_ms())) else NotEnded

# end::time-is-up[]

# tag::watch-item[]
## The clocks in the menu bar, whichever tab the window shows and also while it is hidden.
## The clock that runs shows, and "Time's up" before a stopwatch that is stopped. Leave out
## `title` for an icon alone.
##
## The menu has the commands of the stopwatch's buttons, with the same handlers and
## dimmed by the same signals. Without a Dock icon, only this menu shows how to quit. A full
## menu bar can hide the item, so opening the app again shows the window too.
clock_item : () -> Elem(Engine.StoreRoot(_))
clock_item = || {
	watch = cells.elapsed.signal()
	running = cells.watch_state.signal().map(|state| state == Running)
	Ui.status_item(
		"Stopwatch",
		{
			icon: Engine.const(Symbol("stopwatch")),
			# The clock ticks 21 times a second, and the menu bar hears of it when this text changes.
			title: watch.map2(running, |reading, on| { elapsed_ms: reading.elapsed_ms, on }).map2(cells.timer.signal(), |stopwatch, reading| clock_title(stopwatch, reading.clock)),
		},
		Menu([
			Ui.menu_action({ title: running.map(start_or_stop), on_run: Engine.handle_by(running, |on, _| toggle_watch(on)) }),
			Ui.menu_action({ title: "Lap", on_run: Engine.handle_by(watch, |reading, _| record_lap(reading.elapsed_ms)), enabled: running }),
			Ui.menu_separator(),
			Ui.menu_action({ title: "Reset", on_run: Engine.handle(|_| reset_watch()) }),
			Ui.menu_separator(),
			Ui.menu_action({ title: "Show Stopwatch", on_run: Engine.handle(|_| show_window()) }),
			Ui.menu_action({ title: "Quit Stopwatch", on_run: Engine.handle(|_| quit()) }),
		]),
	)
}

clock_title : { elapsed_ms : U64, on : Bool }, Countdown -> Str
clock_title = |stopwatch, countdown| match countdown.phase() {
	_ if stopwatch.on => Clock.short(stopwatch.elapsed_ms)
	Running => Clock.short(countdown.remaining_ms())
	Finished => "Time's up"
	_ if stopwatch.elapsed_ms > 0 => Clock.short(stopwatch.elapsed_ms)
	Paused => Clock.short(countdown.remaining_ms())
	Idle => ""
}

start_or_stop = |running| if (running) "Stop" else "Start"

# end::watch-item[]

# tag::clock-font[]
# Fixed-pitch digits keep the readout and laps steady as time changes.
# To change the face, ship its file in assets/ and use its declared family here.
clock_font : Ui.TextFont
clock_font = PackagedFont({ asset: "fonts/IBMPlexMono-Medium.ttf", family: "IBM Plex Mono" })

readout = |value| Ui.text(value, { size: Fixed(64), font: clock_font, color: Backdrop.label, align: Center, width: Fill })

# end::clock-font[]

watch_page : () -> Elem(Engine.StoreRoot(_))
watch_page = || {
	watch = cells.elapsed.signal()
	running = cells.watch_state.signal().map(|state| state == Running)
	laps = cells.laps.signal()
	Ui.vstack(
		{ spacing: 14, align: Fill },
		[
			readout(watch.map(|reading| Clock.format(reading.elapsed_ms))),
			Ui.hstack(
				{ spacing: 12, distribution: FillEqually, width: Fill },
				[
					Ui.button("Reset", { on_press: Engine.handle(|_| reset_watch()), size: Large }),
					Ui.button("Lap", { on_press: Engine.handle_by(watch, |reading, _| record_lap(reading.elapsed_ms)), enabled: running, size: Large }),
					Ui.button(running.map(start_or_stop), { on_press: Engine.handle_by(running, |on, _| toggle_watch(on)), focus_name: Named("start-stop"), role: Default, size: Large }),
				],
			),
			Ui.hstack(
				{ align: FirstBaseline },
				[
					Ui.text("Laps", { style: Headline, color: Backdrop.label }),
					Ui.spacer(),
					Ui.text(laps.map(|held| if (held.is_empty()) "" else "${held.len().to_str()} recorded"), { style: Caption1, color: Backdrop.secondary }),
				],
			),
			Engine.when(laps.map(|times| times.len() > 1), || splits_chart(laps), Ui.empty),
			Backdrop.card(
				Ui.vstack(
					{ spacing: 6, align: Fill },
					[
						Engine.when(
							laps.map(List.is_empty),
							|| Ui.text("Press Lap while the watch runs.", { color: Backdrop.secondary }),
							|| Ui.hstack(
								{},
								[
									Ui.text("Lap", { style: Caption1, color: Backdrop.secondary, width: Fixed(64) }),
									Ui.text("Split", { style: Caption1, color: Backdrop.secondary }),
									Ui.spacer(),
									Ui.text("Total", { style: Caption1, color: Backdrop.secondary }),
								],
							),
						),
						Engine.each(laps.map(|times| Engine.Rows.from_list(Laps.splits(times), |lap| lap.number.to_str()) ?? crash "Lap numbers must be unique."), |row| lap_row(row.item())),
					],
				),
			),
			Ui.shortcut(
				[Ui.plain_key(" "), Ui.plain_key("l"), Ui.plain_key("Escape")],
				{
					on_key: Engine.handle_by(
						running.map2(watch, |on, reading| (on, reading.elapsed_ms)),
						|(on, elapsed), key| {
							if key.heard == Ui.plain_key(" ") {
								toggle_watch(on)
							} else if key.heard == Ui.plain_key("l") and on {
								record_lap(elapsed)
							} else if key.heard == Ui.plain_key("Escape") and !on {
								reset_watch()
							} else {
								[]
							}
						},
					),
				},
			),
		],
	)
}

# tag::laps-chart[]
## Above the list, where it stays in sight while the list grows.
splits_chart : Signal(ctx, List(U64)) -> Elem(ctx)
splits_chart = |laps| Charts.view(
	laps.map(latest_laps),
	{
		numbers: Written(|seconds| Clock.format((seconds * 1000).round_to_u64_try() ?? 0)),
		height: Fixed(150),
		text_color: Backdrop.secondary,
	},
)

## As many bars as a person can tell apart at the window's width.
readable_laps : U64
readable_laps = 20

## The latest laps from left to right. The list says in words which lap is the fastest and
## which the slowest, so nobody depends on the colours.
latest_laps : List(U64) -> Charts.Chart
latest_laps = |times| {
	laps = Laps.splits(times).take_first(readable_laps).rev()
	Charts.bars({
		label: "Splits of the latest laps",
		categories: laps.map(|lap| "Lap ${lap.number.to_str()}"),
		series: [
			{
				name: "Split",
				values: laps.map(|lap| lap.split_ms.to_f64() / 1000),
				colors: Each(
					laps.map(
						|lap| match lap.mark {
							Fastest => Green
							Slowest => Orange
							Ordinary => Blue
						},
					),
				),
			},
		],
	}) ?? crash "Each lap has a split."
}

# end::laps-chart[]

## A lap keeps its capture number even when the newest row moves ahead of it.
lap_row : Signal(r, Laps.Lap) -> Elem(r)
lap_row = |lap|
	Ui.hstack(
		{},
		[
			Ui.text(lap.map(|item| "Lap ${item.number.to_str()}"), { color: Backdrop.secondary, width: Fixed(64) }),
			Ui.text(lap.map(|item| Clock.format(item.split_ms)), { font: clock_font, color: Backdrop.label }),
			Ui.text(
				lap.map(
					|item| match item.mark {
						Fastest => "Fastest"
						Slowest => "Slowest"
						Ordinary => ""
					},
				),
				{ style: Caption1, color: Backdrop.secondary },
			),
			Ui.spacer(),
			Ui.text(lap.map(|item| Clock.format(item.at_ms)), { font: clock_font, color: Backdrop.secondary }),
		],
	)

reset_watch = || [cells.watch_state.set(Stopped), cells.elapsed.set(zero), cells.laps.set([])]

toggle_watch = |running| [
	cells.watch_state.set(if (running) Stopped else Running),
	cells.elapsed.update(|reading| { ..reading, last: Waiting }),
]

record_lap = |elapsed| [cells.laps.update(|held| held.append(elapsed))]

## The backdrop flows while a clock runs, and no reset takes it back.
flow_on = |delta| cells.flow.update(|seconds| seconds + delta.to_f64() / 1000)

watch_tick = |reading, _, result| match result {
	Ok(at) => match Clock.advance(reading.last, at) {
		Ignored => []
		Sampled(delta) => [cells.elapsed.set({ elapsed_ms: reading.elapsed_ms.plus_saturated(delta), last: At(at) }), flow_on(delta)]
	}
	Err(_) => []
}

timer_tick = |reading, _, result| match result {
	Ok(at) => match Clock.advance(reading.last, at) {
		Ignored => []
		Sampled(delta) => [cells.timer.set({ ..reading, last: At(at), clock: reading.clock.tick({ delta_ms: delta }) }), flow_on(delta)]
	}
	Err(_) => []
}

timer_page : () -> Elem(Engine.StoreRoot(_))
timer_page = || {
	reading_signal = cells.timer.signal()
	timer = reading_signal.map(|reading| reading.clock)
	phase = timer.map(Countdown.phase)
	duration = reading_signal.map(|reading| reading.duration)
	parsed = duration.map(Clock.parse_duration)
	refusal = parsed.map(
		|value| match value {
			Ok(_) => ""
			Err(problem) => Clock.explain(problem)
		},
	)
	editable = phase.map(|state| state == Idle or state == Finished)
	controls = phase.map2(parsed, |state, value| (state, value))
	Ui.vstack(
		{ spacing: 14, align: Fill },
		[
			readout(
				timer.map2(
					parsed,
					|clock, value| match clock.phase() {
						Finished => "Time's up"
						Idle => Clock.format(value ?? 0)
						_ => Clock.format(clock.remaining_ms())
					},
				),
			),
			Ui.progress_bar(
				timer.map(
					|clock| {
						completed = if (clock.phase() == Idle) 0 else (clock.target_ms() - clock.remaining_ms()) * 100 // clock.target_ms()
						Determinate({ completed, total: 100 })
					},
				),
				{ label: "Elapsed timer progress" },
			),
			Ui.hstack(
				{ spacing: 8, distribution: FillEqually, width: Fill },
				[preset("1", editable), preset("5", editable), preset("10", editable), preset("25", editable)],
			),
			Ui.hstack(
				{ spacing: 12, distribution: FillEqually, width: Fill },
				[
					Ui.vstack(
						{ spacing: 4, align: Fill },
						[
							Ui.text("Minutes", { style: Caption1, color: Backdrop.secondary }),
							Ui.hstack(
								{ spacing: 4, width: Fill },
								[
									Ui.text_field(
										duration.map(|draft| draft.minutes),
										{
											label: "Minutes",
											placeholder: "Minutes",
											width: FillAtLeast(86),
											enabled: editable,
											on_input: Engine.handle(set_minutes),
										},
									),
									Ui.stepper(
										duration.map(|draft| I64.from_str(draft.minutes.trim()) ?? 0),
										{
											label: "Adjust minutes",
											range: Engine.const({ min: 0, max: 999 }),
											enabled: editable,
											on_change: Engine.handle(|value| set_minutes(value.to_str())),
										},
									),
								],
							),
						],
					),
					Ui.vstack(
						{ spacing: 4, align: Fill },
						[
							Ui.text("Seconds", { style: Caption1, color: Backdrop.secondary }),
							Ui.text_field(
								duration.map(|draft| draft.seconds),
								{
									label: "Seconds",
									placeholder: "Seconds",
									width: FillAtLeast(86),
									enabled: editable,
									on_input: Engine.handle(
										|value| [
											cells.timer.update(|reading| { ..reading, duration: { ..reading.duration, seconds: value }, clock: reading.clock.reset() }),
										],
									),
								},
							),
						],
					),
				],
			),
			Engine.when(
				parsed.map(Try.is_err),
				|| Ui.vstack(
					{ align: Fill },
					[
						Ui.text(refusal, { color: Red }),
						# VoiceOver says each new sentence once, and not again while the person types on.
						Engine.remount_on(refusal, || Ui.announce(refusal.map(|text| { seq: 1, text }))),
					],
				),
				|| Ui.empty(),
			),
			Ui.hstack(
				{ spacing: 12, distribution: FillEqually, width: Fill },
				[
					Ui.button("Reset", { on_press: Engine.handle(|_| reset_timer()), size: Large }),
					Ui.button(
						phase.map(
							|state| match state {
								Idle => "Start"
								Running => "Pause"
								Paused => "Resume"
								Finished => "Repeat"
							},
						),
						{
							on_press: Engine.handle_by(controls, |(state, value), _| toggle_timer(state, value)),
							enabled: controls.map(|(state, value)| state != Idle or value.is_ok()),
							role: Default,
							size: Large,
						},
					),
				],
			),
			Ui.shortcut(
				[Ui.plain_key(" "), Ui.plain_key("Escape")],
				{
					on_key: Engine.handle_by(
						controls,
						|(state, value), key|
							if key.heard == Ui.plain_key(" ") {
								toggle_timer(state, value)
							} else if state != Running {
								reset_timer()
							} else {
								[]
							},
					),
				},
			),
		],
	)
}

set_minutes : Str -> List(Engine.Write(_))
set_minutes = |value| [
	cells.timer.update(|reading| { ..reading, duration: { ..reading.duration, minutes: value }, clock: reading.clock.reset() }),
]

preset : Str, Signal(Engine.StoreRoot(_), Bool) -> Elem(Engine.StoreRoot(_))
preset = |minutes, enabled|
	Ui.button(
		Engine.const("${minutes} min"),
		{
			enabled,
			on_press: Engine.handle(
				|_| [
					cells.timer.update(|reading| { ..reading, duration: { minutes, seconds: "00" }, clock: reading.clock.reset() }),
				],
			),
		},
	)

reset_timer = || [cells.timer.update(|reading| { ..reading, clock: reading.clock.reset(), last: Waiting })]

## *Start* asks for the permission to post the notification. macOS shows its question once,
## and only repeats the person's answer after that.
toggle_timer = |phase, parsed| match phase {
	Idle => match parsed {
		Ok(target) => [
			cells.timer.update(|reading| { ..reading, clock: reading.clock.set_target(target).start(), last: Waiting }),
			cells.commands.post(AskToNotify),
		]
		Err(_) => []
	}
	Running => [cells.timer.update(|reading| { ..reading, clock: reading.clock.pause() })]
	Paused => [cells.timer.update(|reading| { ..reading, clock: reading.clock.resume(), last: Waiting })]
	Finished => [cells.timer.update(|reading| { ..reading, clock: reading.clock.repeat(), last: Waiting })]
}

## The grants name each service once.
expect Grants.check(grants) == Ok({})
