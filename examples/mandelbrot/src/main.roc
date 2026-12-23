app [grants, main] {
	logic: "../logic/main.roc",
	pf: platform "../../../platform/main.roc",
}

import logic.Bands
import logic.Palette
import logic.Runs
import logic.View
import pf.Engine exposing [Elem, Signal, Table]
import pf.Grants
import pf.System
import pf.Ui
import pf.Worker
import pf.Wire

## The page asks workers to draw bands. See render_site for cancellation
## and drawn for the checks that keep an older view off the screen.
grants = Grants.use([Grants.workers])

# tag::band-task[]
## A band job returns same-colour rectangles coalesced from pixel runs.
## The page draws them. To draw another fractal, replace Bands.render.
BandInput : { slice : Bands.Band, serial : U64, pass : Pass }

## The page builds native marks from these bytes. Keeping the palette on
## the page lets workers return only coordinates and colour indices.
BandAnswer : { patches : Wire.Bytes, index : U32, serial : U64, pass : Pass, took_ms : U64 }

## The preview samples every other row and column before the full pass.
Pass : [Coarse, Full]

## A request describes one strip. The worker can finish it without any
## shared state or UI calls, so several strips can run at once. Its loops never
## call the host or wait, and a cancel stops them all the same.
band : Worker.Task(BandInput, BandAnswer, Worker.Never)
band = Worker.task({
	name: "roc-native-macos.example/mandelbrot/band",
	run!: |{ slice, serial, pass }| {
		drawn = timed!(|| Wire.Bytes.from_list(Runs.pack(Runs.patches(Bands.render(slice)))))
		Ok({ patches: drawn.value, index: slice.index, serial, pass, took_ms: drawn.took_ms })
	},
	on_cancel: Stop,
})

## Run one piece of a job's work and say how long it took. The job takes the
## marks itself, so the time that it waited for a worker, and that its answer
## took to reach the page, are not in it.
timed! : (() => a) => { value : a, took_ms : U64 }
timed! = |work!| {
	start = System.mark_time!()
	value = work!()
	took_ms = match (start, System.mark_time!()) {
		(Ok(before), Ok(after)) => after.elapsed_ms_since(before) ?? 0
		_ => crash "a band is drawn by a worker task, which may read the clock"
	}
	{ value, took_ms }
}

# end::band-task[]

# tag::band-register[]
## Register the task once in the program. Every job uses that same
## registration, with different rows and view coordinates as its input.
main : Engine.Program(_)
main =
	Engine.program_store(
		{ storage_keys: [storage_key] },
		start,
		|_boot| Ui.window(
			{
				title: Engine.const(Title("Mandelbrot")),
				# tag::picture-appearance[]
				# A dark surround keeps the plot's contrast steady. Leave out
				# scheme to follow the system. Only the picture goes under the title.
				appearance: Engine.const({ scheme: Dark, title_bar: OverContent }),
				# end::picture-appearance[]
				on_state_change: Handle(Engine.handle(|reported| [cells.presented.set(reported)])),
			},
			page(),
		),
	)
		.with_workers([band.registration()])

# end::band-register[]

## The serial identifies the view even if a user pans away and back.
RenderJob : { view : View, serial : U64, pass : Pass }

## An idle page has no outstanding work to ask for.
Job : [Idle, Render(RenderJob)]

## At full size each job covers ten rows of 320 pixels.
band_count : U32
band_count = 20

## Save the view, so relaunching never depends on old worker replies.
storage_key = "mandelbrot-view"

## Each row stores a completed band by index. Arrival order is irrelevant.
## The done count tracks progress within the current pass.
store = Engine.store(
	Mandelbrot,
	{
		view: Engine.cell(View.home),
		place: Engine.cell("Home"),
		serial: Engine.cell(0.U64),
		job: Engine.cell(Idle),
		bands: Engine.table(blank),
		done: Engine.cell(0.U32),
		spent: Engine.cell(0.U64),
		band_failed: Engine.cell(Bool.False),
		presented: Engine.cell(Normal),
	}.Engine.Cells,
)

# TODO(open-top-level)
## Both the controls and worker reactions use these same cells.
## Give every cell its type here. An empty list, outbox or tag leaves the
## type open, and Roc then builds the whole store again at each reference
## to `cells` instead of once at compile time.
cells : {
	view : Engine.Cell(_, View),
	place : Engine.Cell(_, Str),
	serial : Engine.Cell(_, U64),
	job : Engine.Cell(_, Job),
	bands : Engine.Cell(_, Table(U32, Drawing)),
	done : Engine.Cell(_, U32),
	spent : Engine.Cell(_, U64),
	band_failed : Engine.Cell(_, Bool),
	presented : Engine.Cell(_, Ui.WindowState),
}
cells = store.cells()

## The serial and pass identify a band's scene. Unchanged layers can skip
## serializing and applying their marks when another band arrives.
Drawing := { version : [Blank, Painted(U64, Pass)], marks : List(Ui.Mark) }.{
	is_eq : Drawing, Drawing -> Bool
	is_eq = |a, b| a.version == b.version
}

## An unanswered band contributes no marks.
blank_drawing : Drawing
blank_drawing = { version: Blank, marks: [] }

## Give every strip its permanent row before asking for work.
blank : Table(U32, Drawing)
blank = Table.from_list((0.U32).until(band_count).map(|index| { key: index, row: blank_drawing }).collect()) ?? crash "Duplicate plot stripe."

## Reset the rows in place so the views stay mounted when the view changes.
clear_bands : Table(U32, Drawing) -> Table(U32, Drawing)
clear_bands = |bands| {
	var $cleared = bands
	for index in (0.U32).until(band_count) {
		$cleared = $cleared.update(index, |_| blank_drawing)
	}
	$cleared
}

## A saved view has the same plot dimensions as Home. Its place is
## recovered from the coordinates, so a custom zoom can still be saved.
start : Engine.Boot -> Engine.Store(_, _)
start = |boot| {
	saved = View.decode(Engine.boot_storage(boot, storage_key) ?? "") ?? View.home
	view = if (saved.width == View.home.width and saved.height == View.home.height) saved else View.home
	store
		.with_initial(cells.view, view)
		.with_initial(cells.place, place_of(view))
		.with_initial(cells.job, Render({ view, serial: 0, pass: Coarse }))
}

# tag::band-watch[]
## The render signal describes one pass. A new view replaces the pass and
## watch_latest cancels every outstanding request from the previous plan.
render_site : () -> Elem(Engine.StoreRoot(_))
render_site = ||
	Engine.watch_latest(
		cells.job.signal(),
		plan_bands,
		Engine.react_by({ current: cells.job.signal(), done: cells.done.signal() }.Signal, drawn),
	)

# end::band-watch[]

# tag::band-plan[]
## Ask once per band. Both passes cover the same rectangle of the plane.
plan_bands : Job -> List(Engine.Ask(BandAnswer, Worker.Error(Worker.Never)))
plan_bands = |job|
	match job {
		Idle => []
		Render({ view, serial, pass }) => {
			sized = if (pass == Coarse) { ..view, width: 160, height: 100 } else view
			Bands.split({ height: sized.height, bands: band_count, view: sized })
				.map(|slice| band.ask({ slice, serial, pass }))
		}
	}

# end::band-plan[]

# tag::band-answer[]
## Check the serial and pass before painting, even if a reply raced with
## cancellation. Replace one stripe at a time so Full sharpens Coarse.
drawn : { current : Job, done : U32 }, Job, Try(BandAnswer, Worker.Error(Worker.Never)) -> List(Engine.Write(_))
drawn = |{ current, done }, issued, result|
	match (current, issued, result) {
		(Render(active), Render(_), Ok(answer)) if same_pass(active, answer.serial, answer.pass) => {
			[
				cells.bands.update(|bands| bands.update(answer.index, |_| { version: Painted(answer.serial, answer.pass), marks: marks(answer) })),
				cells.done.set(if (done + 1 == band_count and active.pass == Coarse) 0 else done + 1),
				cells.spent.update(|ms| ms + answer.took_ms),
			].concat(if (done + 1 == band_count) next_pass(active) else [])
		}
		(Render(active), Render(asked), Err(_)) if same_pass(active, asked.serial, asked.pass) =>
			[cells.job.set(Idle), cells.band_failed.set(Bool.True)]
		_ => []
	}

## The preview and the full picture have the same serial but different passes.
same_pass : RenderJob, U64, Pass -> Bool
same_pass = |active, serial, pass| active.serial == serial and active.pass == pass

# end::band-answer[]

## Wait for all preview answers before spending worker time on fine detail.
next_pass : RenderJob -> List(Engine.Write(_))
next_pass = |active|
	if active.pass == Coarse {
		[cells.job.set(Render({ ..active, pass: Full }))]
	} else {
		[cells.job.set(Idle)]
	}

## A changed view has no valid bands, even if the old pass was complete.
redraw : View, Str, U64 -> List(Engine.Write(_))
redraw = |view, place, serial| [
	cells.view.set(view),
	cells.place.set(place),
	cells.serial.set(serial + 1),
	cells.job.set(Render({ view, serial: serial + 1, pass: Coarse })),
	cells.bands.update(clear_bands),
	cells.done.set(0),
	cells.spent.set(0),
	cells.band_failed.set(Bool.False),
]

## Each preview pixel is a 2 × 2 tile in the full image. Overdraw a
## quarter cell at each rectangle's trailing edges so Core Graphics cannot
## expose the background at fractional-pixel joins. Sample centres keep
## their assigned colours, and marks stop at the edges of the image.
marks : BandAnswer -> List(Ui.Mark)
marks = |{ patches, pass, .. }| {
	scale = if (pass == Coarse) 2.F64 else 1.F64
	Runs.map_packed(
		patches.to_list(),
		|patch| {
			x = patch.x.to_f64() * scale
			y = patch.y.to_f64() * scale
			right = (x + patch.width.to_f64() * scale + 0.25).min(View.home.width.to_f64())
			bottom = (y + patch.height.to_f64() * scale + 0.25).min(View.home.height.to_f64())
			color = paint_colors.get(patch.palette_index.to_u64()) ?? Clear
			Fill(Rect({ x, y, width: right - x, height: bottom - y }), color)
		},
	)
}

## Both appearances use the same colour for a sampled palette index.
paint_colors : List(Ui.Color)
paint_colors = Palette.colors.map(|color| Adaptive({ light: color, dark: color }))

## Each preset specifies the centre, width and iteration limit of a view.
places : List({ name : Str, view : View })
places = [
	{ name: "Home", view: View.home },
	{ name: "Seahorse Valley", view: { ..View.home, cx: -0.743643887037151, cy: 0.13182590420533, span: 0.003, limit: 600 } },
	{ name: "Elephant Valley", view: { ..View.home, cx: 0.282, cy: 0.01, span: 0.145 } },
	{ name: "Triple Spiral", view: { ..View.home, cx: -0.088, cy: 0.654, span: 0.065, limit: 600 } },
	{ name: "Mini-brot", view: { ..View.home, cx: -1.768778833, cy: 0, span: 0.00155, limit: 600 } },
	{ name: "Antenna", view: { ..View.home, cx: -1.72, cy: 0, span: 0.58 } },
]

## Keep a preset selected across detail changes. A custom view has no label.
place_of : View -> Str
place_of = |view| {
	match places.find_first(|place| { ..place.view, limit: view.limit } == view) {
		Ok(place) => place.name
		Err(_) => ""
	}
}

## The buttons and keys both zoom around the centre of the picture.
zoom : View, F64 -> Try(View, [TooDeep, InvalidInput])
zoom = |view, factor| View.zoom_at(view, { factor, nx: 0, ny: 0 })

## Only a changed, representable view starts another render.
apply : View, U64, Try(View, [TooDeep, InvalidInput]) -> List(Engine.Write(_))
apply = |current, serial, result|
	match result {
		Ok(view) if view != current => redraw(view, place_of(view), serial)
		_ => []
	}

## Pan by an eighth of the view or use the same zoom and Home actions as the controls.
keys : View, U64, Engine.Key -> List(Engine.Write(_))
keys = |view, serial, key| {
	chord = key.heard
	if chord == Ui.command_key("0") {
		apply(view, serial, Ok(View.home))
	} else if chord == Ui.plain_key("-") {
		apply(view, serial, zoom(view, 0.5))
	} else if chord == Ui.plain_key("=") or chord == Ui.plain_key("+") {
		apply(view, serial, zoom(view, 2))
	} else {
		dx_frac = if (chord == Ui.plain_key("ArrowLeft")) -0.125 else if (chord == Ui.plain_key("ArrowRight")) 0.125 else 0
		dy_frac = if (chord == Ui.plain_key("ArrowUp")) -0.125 else if (chord == Ui.plain_key("ArrowDown")) 0.125 else 0
		apply(view, serial, Ok(View.pan_by(view, { dx_frac, dy_frac })))
	}
}

# TODO(omitted-signals)
## The controls and progress text remain usable while the pool draws.
page : () -> Elem(Engine.StoreRoot(_))
page = || {
	view = cells.view.signal()
	at = { view, serial: cells.serial.signal() }.Signal
	progress = { job: cells.job.signal(), failed: cells.band_failed.signal(), spent: cells.spent.signal() }.Signal
	working = cells.job.signal().map(|job| job != Idle)
	Ui.vstack(
		{ align: Fill, spacing: 10, padding: Each({ bottom: 12 }), width: AtLeast(640), height: Fill },
		[
			plot(),
			# A zoomed window still needs controls. Only a full-screen Space hides the strip.
			Engine.when(
				cells.presented.signal().map(|reported| reported != FullScreen),
				|| Ui.hstack(
					{ spacing: 8, padding: Axes({ horizontal: 12, vertical: 0 }) },
					[
						Ui.button("Zoom In", { enabled: view.map(|v| zoom(v, 2).is_ok()), on_press: Engine.handle_by(at, |a, _| apply(a.view, a.serial, zoom(a.view, 2))) }),
						Ui.button("Zoom Out", { enabled: view.map(|v| zoom(v, 0.5).is_ok()), on_press: Engine.handle_by(at, |a, _| apply(a.view, a.serial, zoom(a.view, 0.5))) }),
						Ui.spacer(),
						Ui.text("Detail", { color: SecondaryLabel }),
						Ui.segmented(
							view.map(|v| v.limit.to_str()),
							{
								label: "Iteration limit",
								choices: Ui.choices(View.details.map(|limit| limit.to_str())),
								on_change: Engine.handle_by(at, |a, choice| apply(a.view, a.serial, Ok({ ..a.view, limit: U32.from_str(choice) ?? a.view.limit }))),
								enabled: Engine.const(Bool.True),
							},
						),
						Ui.text("Places", { color: SecondaryLabel }),
						Ui.dropdown(
							cells.place.signal(),
							{
								label: "Saved location",
								choices: Ui.choices(places.map(|place| place.name)),
								on_change: Engine.handle_by(at, |a, name| apply(a.view, a.serial, places.find_first(|place| place.name == name).map_ok(|place| place.view).map_err(|_| InvalidInput))),
								enabled: Engine.const(Bool.True),
								width: Fixed(144),
							},
						),
					],
				),
				|| Ui.empty(),
			),
			Ui.hstack(
				{ spacing: 12, padding: Axes({ horizontal: 12, vertical: 0 }) },
				[
					Ui.text(view.map(coordinates), { style: Caption1, color: SecondaryLabel, design: MonospacedDigits, squeeze: Yield }),
					Ui.spacer(),
					Engine.when(working, || Ui.progress_bar(cells.done.signal().map(|n| Determinate({ completed: n.to_u64(), total: band_count.to_u64() })), { label: "Render progress", width: Fixed(96) }), || Ui.empty()),
					# Bands arrive too often to read progress aloud. Speak once per finished picture.
					Ui.status_text(progress.map(status), { announcement: Quiet, text: { style: Caption1, design: MonospacedDigits } }),
				],
			),
			Engine.when(
				view.map(
					|v| match zoom(v, 2) {
						Err(TooDeep) => Bool.True
						_ => Bool.False
					},
				),
				|| Ui.text("This is as far as the numbers go", { color: SecondaryLabel }),
				|| Ui.empty(),
			),
			Ui.shortcut(
				[Ui.command_key("0"), Ui.plain_key("="), Ui.plain_key("+"), Ui.plain_key("-"), Ui.plain_key("ArrowLeft"), Ui.plain_key("ArrowRight"), Ui.plain_key("ArrowUp"), Ui.plain_key("ArrowDown")],
				{ on_key: Engine.handle_by(at, |a, key| keys(a.view, a.serial, key)) },
			),
			Engine.watch_changes(view.map(View.encode), |value| [Engine.command(Engine.storage_set(Local, { key: storage_key, value }))], Engine.ignore({})),
			Ui.announce(
				progress.map2(
					cells.serial.signal(),
					|state, serial|
						if (state.job == Idle and !state.failed)
							{ seq: serial + 1, text: status(state) }
						else { seq: serial, text: "" },
				),
			),
			render_site(),
		],
	)
}

## The viewport is shared by all layers. Interleaving the horizontal
## bands spreads a dense part of the picture across multiple surfaces.
plot : () -> Elem(Engine.StoreRoot(_))
plot = || {
	base = layer_view(0)
	(1.U32).until(layer_count).fold(
		base,
		|under, index| Ui.overlay({ padding: Zero, vertical: Fill, width: Fill, height: FillAtLeast(400) }, under, layer_view(index)),
	)
}

layer_count : U32
layer_count = 5

## A layer owns every fifth band. Four full bands have at most 12,800
## rectangles and 51,200 points.
bands_per_layer : U32
bands_per_layer = 4

## The base layer supplies the dark background. The others are transparent
## outside the bands they own, so every surface can share one transform.
layer_view : U32 -> Elem(Engine.StoreRoot(_))
layer_view = |index| {
	# A result redraws only the surface that owns its band, because the
	# signal compares the drawings before any marks are serialized.
	drawings : Signal(_, List(Drawing))
	drawings = cells.bands.signal().map(
		|bands| (0.U32).until(bands_per_layer).map(|row| bands.get(index + row * layer_count) ?? blank_drawing).collect(),
	)
	Engine.derive(
		drawings,
		|scene| Ui.surface(
			scene.map(|bands| bands.map(|drawing| drawing.marks).join()),
			{
				description: Described({ label: Engine.const("Mandelbrot set, layer ${(index + 1).to_str()} of ${layer_count.to_str()}") }),
				space: Engine.const(Fit({ width: View.home.width.to_f64(), height: View.home.height.to_f64() })),
				background: Engine.const(if (index == 0) Adaptive({ light: 0x091321, dark: 0x091321 }) else Clear),
				width: Fill,
				height: Fill,
			},
		),
	)
}

## Keep the centre precise. Round only the magnification shown to the user.
coordinates : View -> Str
coordinates = |view| {
	mag = (View.home.span / view.span).to_str()
	rounded = Dec.from_str(mag).map_ok(|n| ((n * 100).round() / 100).to_str().drop_suffix(".0")) ?? mag
	"Centre ${view.cx.to_str()}, ${view.cy.to_str()}   ·   ${rounded}×"
}

## Count both passes in the final message and distinguish a failed job. The
## time that the jobs took is what a person tuning the detail watches.
status : { job : Job, failed : Bool, spent : U64 } -> Str
status = |{ job, failed, spent }|
	if failed {
		"A band could not be drawn."
	} else {
		match job {
			Render({ pass: Coarse, .. }) => "Drawing preview…"
			Render({ pass: Full, .. }) => "Sharpening…"
			Idle => "Drawn by ${(2 * band_count).to_str()} jobs in ${spent.to_str()} ms of work"
		}
	}

expect status({ job: Idle, failed: Bool.False, spent: 84 }) == "Drawn by 40 jobs in 84 ms of work"

## The worker task only needs the workers grant.
expect Grants.check(grants) == Ok({})

## Older serials and answers from the previous pass cannot paint.
expect {
	active = { view: View.home, serial: 4, pass: Full }
	at = { current: Render(active), done: 0 }
	patches = Wire.Bytes.from_list([])
	old_view = drawn(at, Render({ ..active, serial: 3 }), Ok({ patches, index: 0, pass: Full, serial: 3, took_ms: 0 }))
	old_pass = drawn(at, Render({ ..active, pass: Coarse }), Ok({ patches, index: 0, pass: Coarse, serial: 4, took_ms: 0 }))
	current_band = drawn(at, Render(active), Ok({ patches, index: 0, pass: Full, serial: 4, took_ms: 0 }))
	old_view.is_empty() and old_pass.is_empty() and !current_band.is_empty()
}
