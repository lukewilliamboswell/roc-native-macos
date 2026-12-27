app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine exposing [Elem, Signal]
import pf.Grants
import pf.Audio
import pf.SystemFacts
import pf.Ui
import Presets

grants = Grants.use([Grants.audio, Grants.files])

## Draw at the display's pace using native sources that update without an
## engine turn. Scope shows a waveform, Echo adds a fading trail, and Bands
## reads individual samples. The caption is a native overlay above the trail.
## Shaders demonstrates Metal stages and how a compile error is reported.
## Gallery plays chosen audio through twelve presets, with a separate preset
## for measuring audio and picture sync. Chart exposes its three bars as
## VoiceOver images with a shared summary.
main : Engine.Program(_)
main = Engine.program_store({ media: SystemFacts.queries }, |_boot| store.sending([sender]), |_boot| view())

store = Engine.store(
	Visualizer,
	{
		mode: Engine.cell("Scope"),
		hand: Engine.cell(no_words),
		next_week: Engine.cell(Bool.False),
		room: Engine.cell(""),
		shown: Engine.cell(Bool.True),
		caption: Engine.cell(Bool.False),
		pacing: Engine.cell(displayed),
		resets: Engine.cell(0.U64),
		test: Engine.cell("Warp"),
		status: Engine.cell("Shaders: none"),

		## The gallery: the preset shown, what its shaders are doing, and the
		## playback the commands a press posts (`outbox`) drive.
		preset: Engine.cell("Liquid Drift"),
		shading: Engine.cell(""),
		outbox: Engine.outbox_cell({}),
		track: Engine.cell(0.U64),
		song: Engine.cell(""),
		playback: Engine.cell(idle),
	}.Engine.Cells,
)

# TODO(open-top-level)
cells : {
	mode : Engine.Cell(_, Str),
	hand : Engine.Cell(_, List(Str)),
	next_week : Engine.Cell(_, Bool),
	room : Engine.Cell(_, Str),
	shown : Engine.Cell(_, Bool),
	caption : Engine.Cell(_, Bool),
	pacing : Engine.Cell(_, Ui.Pacing),
	resets : Engine.Cell(_, U64),
	test : Engine.Cell(_, Str),
	status : Engine.Cell(_, Str),
	preset : Engine.Cell(_, Str),
	shading : Engine.Cell(_, Str),
	outbox : Engine.OutboxCell(_, Audio.Command),
	track : Engine.Cell(_, U64),
	song : Engine.Cell(_, Str),
	playback : Engine.Cell(_, Audio.Status),
}
cells = store.cells()

displayed : Ui.Pacing
displayed = Display

view : () -> Elem(Engine.StoreRoot(_))
view = || Engine.when(cells.mode.signal().map(|mode| mode == "Chart"), || chart(), || visualizer())

visualizer : () -> Elem(Engine.StoreRoot(_))
visualizer = || {
	mode = cells.mode.signal()
	shown = cells.shown.signal()
	Engine.when(
		mode.map(|m| m == "Gallery"),
		|| gallery(),
		|| Ui.vstack(
			{ spacing: 12, align: Fill },
			[
				modes(),
				Engine.when(
					mode.map(|m| m == "Shaders"),
					|| Ui.hstack(
						{ spacing: 12 },
						[
							Ui.segmented(cells.test.signal(), { label: "Surface test", choices: Engine.const(Ui.choices(tests)), on_change: Engine.handle(|chosen| [cells.test.set(chosen)]) }),
							Ui.text(cells.status.signal(), { style: Caption1, color: SecondaryLabel, overflow: Wrap, width: Fill }),
						],
					),
					|| Ui.empty(),
				),
				Ui.hstack(
					{ spacing: 12, align: Top, width: Fill },
					[
						Ui.vstack(
							{ spacing: 8, align: Fill, width: Fixed(120) },
							[
								Ui.button(shown.map(|on| if (on) "Hide plot" else "Show plot"), { on_press: Engine.handle_by(shown, |on, _| [cells.shown.set(!on)]) }),
								Ui.button("Clear trail", { on_press: Engine.handle(|_| [cells.resets.update(|n| n + 1)]) }),
								Ui.checkbox("Caption", { checked: cells.caption.signal(), on_change: Engine.handle(|on| [cells.caption.set(on)]) }),
							],
						),
						Engine.when(shown, || plot(mode), || Ui.empty()),
					],
				),
				# Reduce Motion changes the pacing.
				Engine.watch(
					Engine.const({}),
					|_| SystemFacts.changes(),
					Engine.react(
						|_, change| match change {
							Ok(Motion(motion)) => [cells.pacing.set(if (motion == Reduced) OnDemand else Display)]
							_ => []
						},
					),
				),
			],
		),
	)
}

## The modes, as a segmented control.
modes : () -> Elem(Engine.StoreRoot(_))
modes = || Ui.segmented(cells.mode.signal(), { label: "Surface mode", choices: Engine.const(Ui.choices(["Scope", "Echo", "Bands", "Shaders", "Gallery", "Chart"])), on_change: Engine.handle(|chosen| [cells.mode.set(chosen)]) })

no_words : List(Str)
no_words = []

## The chart shows what it heard.
hear : Str -> List(Engine.Write(_))
hear = |words| [cells.hand.update(|before| before.append(words))]

place : Ui.Point -> Str
place = |{ x, y }| "${x.to_str()},${y.to_str()}"

pointer_words : Ui.SurfacePointer -> Str
pointer_words = |pointer|
	match pointer {
		Press({ at }) => "press ${place(at)}"
		Drag({ from, by, at }) => "drag from ${place(from)} by ${place(by)} to ${place(at)}"
		Release({ at, after: Click }) => "click ${place(at)}"
		Release({ at, after: Drag }) => "end of drag ${place(at)}"
		Release({ at, after: Interruption }) => "interruption ${place(at)}"
	}

## Use the same areas for the marks and the parts VoiceOver reads.
chart : () -> Elem(Engine.StoreRoot(_))
chart = || {
	days = cells.next_week.signal().map(week)
	regions = days.map(bars)
	Ui.vstack(
		{ spacing: 12, align: Fill },
		[
			modes(),
			# tag::accessible-bars[]
			Ui.surface(
				regions.map(|parts| parts.map(|part| Fill(Rect(part.area), Blue)).concat(parts.map(day_name))),
				{
					description: Described({
						label: Engine.const("Library visits"),
						details: days.map(
							|rows| {
								total = rows.fold(0.U64, |sum, row| sum + row.visits)
								Details("${total.to_str()} visits in total")
							},
						),
					}),
					regions,
					space: Engine.const(Fit({ x: 0, y: 0, width: 300, height: 100 })),
					on_pointer: Handled(Engine.handle(|pointer| hear(pointer_words(pointer)))),
					on_scroll: Handled(Engine.handle(|{ by, at, unit }| hear("${if (unit == Lines) "lines" else "points"} ${place(by)} at ${place(at)}"))),
					on_zoom: Handled(Engine.handle(|{ factor, at }| hear("zoom ${factor.to_str()} at ${place(at)}"))),
					on_hover: Handled(
						Engine.handle(
							|pointer| match pointer {
								Over(at) => hear("over ${place(at)}")
								Outside => hear("outside")
							},
						),
					),
					on_size: Handled(Engine.handle(|{ width, height }| [cells.room.set("${width.to_str()} by ${height.to_str()} points")])),
				},
			),
			# end::accessible-bars[]
			Ui.text(days.map(|rows| Str.join_with(rows.map(|row| "${row.day} ${row.visits.to_str()}"), " · ")), {}),
			Ui.text(cells.room.signal(), {}),
			Ui.checkbox("Next week", { checked: cells.next_week.signal(), on_change: Engine.handle(|next| [cells.next_week.set(next)].concat(hear("next week"))) }),
			Engine.when(cells.hand.signal().map(|words| !words.is_empty()), || Ui.text(cells.hand.signal().map(|words| Str.join_with(words, "\n")), {}), || Ui.empty()),
			Ui.shortcut([Ui.plain_key("k")], { on_key: Engine.handle(|_| hear("key")) }),
		],
	)
}

## The name of a day, at the foot of its bar.
day_name : Ui.Region -> Ui.Mark
day_name = |{ label, area, .. }| Text({ text: label, at: { x: area.x + area.width / 2, y: area.y + area.height }, color: Adaptive({ light: 0xffffff, dark: 0xffffff }), anchor: Bottom, max_width: AtMost(area.width) })

Day : { day : Str, visits : U64 }

week : Bool -> List(Day)
week = |next| [
	{ day: "Monday", visits: 40 },
	{ day: "Tuesday", visits: if (next) 30 else 60 },
	{ day: "Wednesday", visits: 80 },
]

bars : List(Day) -> List(Ui.Region)
bars = |days|
	days.map_with_index(
		|row, i| {
			height = row.visits.to_f64()
			{
				key: row.day,
				label: row.day,
				value: Value(row.visits.to_str()),
				area: { x: i.to_f64() * 100 + 12, y: 100 - height, width: 76, height },
			}
		},
	)

## A new week keeps the day keys and changes the height and value together.
expect {
	before = bars(week(Bool.False))
	after = bars(week(Bool.True))
	before.map(|part| part.key) == after.map(|part| part.key)
		and Ui.regions_text(before).split_on("\n").get(1) == Ok("Tuesday\tTuesday\t=60\t112 40 76 60")
		and Ui.regions_text(after).split_on("\n").get(1) == Ok("Tuesday\tTuesday\t=30\t112 70 76 30")
		and after.get(1) == Ok({ key: "Tuesday", label: "Tuesday", value: Value("30"), area: { x: 112, y: 70, width: 76, height: 30 } })
}

# --- The gallery ---

## The initial playback status, before the host reports its own.
idle : Audio.Status
idle = { track: 0, generation: 0, state: Idle, position_ms: 0, duration_ms: 0, volume: 1, latency_ms: 0, visual_offset_ms: 0, output: { name: "", uid: "" }, eq: { processing: Equalized, preamp_db: 0, gains_db: List.repeat(0, 10) } }

## The gallery: a picker of the presets, a file to play through them, and
## the preset filling the window, with what it is and what its shaders are
## doing beneath it.
gallery : () -> Elem(Engine.StoreRoot(_))
gallery = || {
	preset = cells.preset.signal().map(Presets.named)
	playback = cells.playback.signal()
	loaded = playback.map(|s| s.state != Idle and s.state != Loading)
	Ui.vstack(
		{ spacing: 10, align: Fill },
		[
			modes(),
			Ui.hstack(
				{ spacing: 8 },
				[
					Ui.dropdown(cells.preset.signal(), { label: "Shader preset", choices: Engine.const(Ui.choices(Presets.names)), on_change: Engine.handle(|name| [cells.preset.set(name)]) }),
					Ui.file_button("Choose Audio…", { on_files: Engine.handle_by(cells.track.signal(), chose), filters: [Audio], icon: Symbol("music.note") }),
					Ui.button("Play", { on_press: Engine.handle(|_| send([Play])), enabled: loaded, icon: Symbol("play.fill") }),
					Ui.button("Pause", { on_press: Engine.handle(|_| send([Pause])), enabled: loaded, icon: Symbol("pause.fill") }),
					Ui.text({ song: cells.song.signal(), playback }.Signal.map(|{ song, playback: s }| playing(song, s)), { digits: Monospaced, overflow: TruncateTail, width: Fill }),
				],
			),
			Ui.slider(playback.map(|s| s.position_ms.to_i64_wrap()), { label: "Position", range: Engine.const({ min: 0, max: 300_000 }), on_input: Engine.handle(|value| send([Seek(value.max(0).to_u64_wrap())])), enabled: loaded, width: Fill }),
			Ui.text(preset.map(|p| p.about), { overflow: Wrap, width: Fill }),
			Ui.surface(
				preset.map(|p| p.scene),
				{
					description: Described({ label: Engine.const("Gallery") }),
					space: preset.map(|p| p.space),
					background: preset.map(|p| p.background),
					pacing: Engine.const(Display),
					trail: preset.map(|p| p.trail),
					reset: playback.map(|s| s.generation),
					shader: preset.map(Presets.shader),
					on_shader: Handled(Engine.handle(|status| [cells.shading.set(describe(status))])),
					width: Fill,
					height: FillAtLeast(500),
				},
			),
			Ui.text(cells.shading.signal(), note),
			Ui.text(preset.map(Presets.ranges), note),
			# Where playback stands, while the gallery is shown.
			Engine.watch(
				Engine.const({}),
				|_| [Audio.status({ every_ms: 250 })],
				Engine.react(
					|_, result| match result {
						Ok(s) => [cells.playback.set(s)]
						Err(_) => []
					},
				),
			),
		],
	)
}

## What sends each command, for as long as the app runs.
sender : Engine.StoreSender(_)
sender = cells.outbox.sent_by(Engine.on_post(|command| [Audio.send(command)], Engine.ignore({})))

## Post commands, which are sent in order.
send : List(Audio.Command) -> List(Engine.Write(_))
send = |commands| commands.map(|command| cells.outbox.post(command))

## A chosen file: loaded as the next track, and played.
chose : U64, Engine.Received -> List(Engine.Write(_))
chose = |track, { files, .. }|
	match files.first() {
		Ok(file) => [cells.track.set(track + 1), cells.song.set(file.name())].concat(send([Load({ track: track + 1, file }), Play]))
		Err(_) => []
	}

## The song and where it stands.
playing : Str, Audio.Status -> Str
playing = |song, s|
	match s.state {
		Idle => "Choose an audio file to play."
		Loading => "Loading ${song}…"
		_ => "${song} · ${clock(s.position_ms)} / ${clock(s.duration_ms)}"
	}

## The gallery's small print.
note : Ui.TextProps
note = { style: Caption1, color: SecondaryLabel, overflow: Wrap, width: Fill }

## `m:ss`
clock : U64 -> Str
clock = |ms| {
	seconds = (ms // 1000) % 60
	"${(ms // 60000).to_str()}:${if (seconds < 10) "0" else ""}${seconds.to_str()}"
}

## The surface, with the caption over it while it is on.
plot : Engine.Signal(Engine.StoreRoot(_), Str) -> Elem(Engine.StoreRoot(_))
plot = |mode| {
	chosen = { mode, test: cells.test.signal() }.Signal
	surface = Ui.surface(
		mode.map(scene),
		{
			description: Described({ label: Engine.const("Visualizer") }),
			space: mode.map(space),
			background: chosen.map(|{ mode: m, test }| if (m == "Shaders" and test == "Invert") black else Clear),
			pacing: cells.pacing.signal(),
			trail: mode.map(trail),
			reset: cells.resets.signal(),
			shader: chosen.map(|{ mode: m, test }| if (m == "Shaders") shader(test) else NoShader),
			on_shader: Handled(Engine.handle(|status| [cells.status.set(describe(status))])),
			width: FillAtLeast(360),
			height: Fixed(160),
		},
	)
	caption = Engine.when(
		cells.caption.signal(),
		|| Ui.box({ fill: Solid(black), radius: 6, padding: Axes({ horizontal: 10, vertical: 4 }) }, Ui.text("Echo, echo, fading slow: the old light under the new.", { color: white, overflow: Wrap, align: Center, width: Fill })),
		|| Ui.empty(),
	)
	Ui.overlay({ vertical: Bottom, padding: All(8) }, surface, caption)
}

## Scope draws a 640 by 160 scene fitted to the surface; the others draw
## in points.
space : Str -> Ui.Space
space = |mode| if (mode == "Scope") Fit({ x: 0, y: 0, width: 640, height: 160 }) else Points

## The marks of a mode, from the surface's top-left corner.
scene : Str -> List(Ui.Mark)
scene = |mode|
	if mode == "Echo" or mode == "Shaders" {
		[
			Fill(Rect({ x: 20, y: 20, width: 20, height: 20 }), red),
			Stroke(Ring({ source: "synthetic.wave", x: 240, y: 80, radius: 36, depth: 16, low: -1, high: 1 }), { color: Orange, width: Value(2) }),
		]
	} else if mode == "Bands" {
		[
			Fill(Bars({ source: "synthetic.wave", area: { x: 0, y: 20, width: 360, height: 120 }, low: -1, high: 1, gap: 4 }), Green),
			Save,
			Translate(Value(100), Element({ source: "synthetic.wave", index: 2, scale: -60, offset: 80 })),
			Fill(Oval({ x: -8, y: -8, width: 16, height: 16 }), amber),
			Restore,
			Save,
			Translate(Value(380), Element({ source: "synthetic.wave", index: 99, scale: -60, offset: 80 })),
			Fill(Rect({ x: -8, y: -8, width: 16, height: 16 }), red),
			Restore,
			Stroke(Polyline([{ x: 0, y: 150 }, { x: 360, y: 150 }]), { color: Orange, width: Source({ source: "synthetic.level", scale: 16, offset: 1 }) }),
		]
	} else {
		[
			Stroke(Wave({ source: "synthetic.wave", area: { x: 0, y: 20, width: 640, height: 120 }, low: -1, high: 1 }), { color: Green, width: Value(3) }),
			Save,
			Translate(Source({ source: "synthetic.level", scale: 640, offset: 0 }), Value(0)),
			Fill(Oval({ x: -12, y: 68, width: 24, height: 24 }), amber),
			Restore,
		]
	}

## Echo's trail: half gone in 100 ms, drifting right at 100 points a second.
## The shader tests keep it, so where shaders do not run (Core Graphics)
## they draw Echo; a warp shader takes its place.
trail : Str -> Ui.Trail
trail = |mode|
	if mode == "Echo" or mode == "Shaders" {
		Trail({ half_life_ms: 100, zoom: 1, turn: 0, shift: { x: 100, y: 0 } })
	} else {
		NoTrail
	}

## The shader tests.
tests : List(Str)
tests = ["Warp", "Invert", "Param", "Broken"]

## Each test's stages. `Warp` drags the previous frame a tenth of the width
## right each frame, with no fade, so a mark smears right; `Invert` maps
## each colour to its opposite on the way to the screen; `Param` paints the
## screen as red as `synthetic.level`, read each frame through a param;
## `Broken` names something that does not exist on its third line.
shader : Str -> Ui.Shader
shader = |test|
	match test {
		"Warp" =>
			Shaders({
				warp: Stage(
					\\// Each pixel takes the colour `shift` of the width to its left.
					\\float4 warp(Frame f, Params p) {
					\\    return sample(f, f.uv - float2(p.shift, 0.0));
					\\}
				),
				params: [("shift", Value(0.1))],
			})

		"Invert" =>
			Shaders({
				composite: Stage(
					\\// The opposite colour: red shows cyan, and black white.
					\\float4 composite(Frame f, Params p) {
					\\    float4 c = sample(f, f.uv);
					\\    return float4(c.a - c.rgb, c.a);
					\\}
				),
			})

		"Param" =>
			Shaders({
				composite: Stage(
					\\// Red as strong as the level param, everywhere.
					\\float4 composite(Frame f, Params p) {
					\\    return opaque(float3(p.level, 0.0, 0.0));
					\\}
				),
				params: [("level", Source({ source: "synthetic.level", scale: 1, offset: 0 }))],
			})

		_ =>
			Shaders({
				warp: Stage(
					\\// A mistake on line 3: there is no `brightness`.
					\\float4 warp(Frame f, Params p) {
					\\    return sample(f, f.uv) * brightness;
					\\}
				),
			})
	}

## What the shaders are doing, as the line beside the tests says it.
describe : Ui.ShaderStatus -> Str
describe = |status|
	match status {
		NoShader => "Shaders: none"
		Running => "Shaders: running"
		Fallback => "Shaders: not on this renderer, so the marks and the trail alone"
		Failed(errors) => Str.join_with(errors.map(|e| "${if (e.stage == Warp) "warp" else "composite"} line ${e.line.to_str()}:${e.column.to_str()}: ${e.message}"), "; ")
	}

red : Ui.Color
red = Adaptive({ light: 0xff0000, dark: 0xff0000 })

amber : Ui.Color
amber = Adaptive({ light: 0xffaa00, dark: 0xffaa00 })

black : Ui.Color
black = Adaptive({ light: 0x000000, dark: 0x000000 })

white : Ui.Color
white = Adaptive({ light: 0xffffff, dark: 0xffffff })

## The scenes encode as the host reads them.
expect scene("Echo").len() == 2 and scene("Scope").len() == 5 and scene("Bands").len() == 10

## A compile error reads with its stage, line and column.
expect describe(Failed([{ stage: Warp, line: 3, column: 30, message: "use of undeclared identifier 'brightness'" }])) == "warp line 3:30: use of undeclared identifier 'brightness'"
