app [grants, main] {
	logic: "../logic/main.roc",
	pf: platform "../../../platform/main.roc",
}

import logic.Bands
import logic.Palette
import logic.Runs
import logic.View
import pf.Engine exposing [Elem, Signal]
import pf.Grants
import pf.System
import pf.Ui
import pf.Worker
import pf.Wire

## The page asks workers to draw. See render_site for what stops an old view, and
## paint for what keeps a sharp band from a coarser one.
grants = Grants.use([Grants.workers])

# tag::band-task[]
## What one stream draws: every `every`th band from `first` on, once for each of
## `cells`. A cell is the side of a sample: 5 draws one point for each 5 by 5 points
## of the picture, and 1 draws every point. The worker works out the bands, so the
## page sends a few numbers and its turn stays short.
Share : { view : View.Data, first : U32, every : U32, cells : List(U32) }

## The page builds native marks from these bytes. Keeping the palette on
## the page lets workers return only coordinates and colour indices.
Drawn : { index : U32, cell : U32, patches : Wire.Bytes, took_ms : U64 }

## Send each band as soon as it is drawn, coarse ones first. To draw another
## fractal, replace Bands.render. The loops never call the host or wait, and a new
## view stops them all the same.
draw : Worker.StreamTask(Share, Drawn, Worker.Never)
draw = Worker.stream({
	name: "roc-native-macos.example/mandelbrot/draw",
	run!: |share| Ok(
		Stream.from_iter(pieces_of(share).iter()).map!(
			|{ band, cell }| {
				drawn = timed!(|| Wire.Bytes.from_list(Runs.pack(Runs.patches(Bands.render(band)))))
				Ok({ index: band.index, cell, patches: drawn.value, took_ms: drawn.took_ms })
			},
		),
	),
})

## Every pass covers the same rectangle of the plane, with fewer points if coarse.
pieces_of : Share -> List({ band : Bands.Band, cell : U32 })
pieces_of = |{ view, first, every, cells: sizes }|
	sizes.fold(
		[],
		|pieces, cell| {
			height = view.height // cell
			bands = Bands.split({ height, bands: band_count, view: View.{ ..view, width: view.width // cell, height } })
			pieces.concat(bands.keep_if(|band| band.index % every == first).map(|band| { band, cell }))
		},
	)

# end::band-task[]

## Run one piece of a job's work and say how long it took. The job takes the
## marks itself, so the time that it waited for a worker, and that its update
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

# tag::band-register[]
## Register the task once in the program. Every stream uses that same
## registration, with its own share of the picture as input.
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
		.with_workers([draw.registration()])

# end::band-register[]

## At full size each band has ten rows of 320 pixels.
band_count : U32
band_count = 20

## The sides of a sample in each pass. Each divides the rows of a band evenly.
preview : U32
preview = 5

sharper : List(U32)
sharper = [2, 1]

## Every band is drawn once in each pass.
piece_count : U32
piece_count = band_count * (1 + sharper.len().to_u32_wrap())

## How many times as wide as the view the backdrop is, and the side of its samples. At
## twice the width, a click anywhere and one step out stay inside it. Its marks come in
## one turn, so its samples are large.
backdrop_reach : F64
backdrop_reach = 2

backdrop_cell : U32
backdrop_cell = 4

## Save the view, so relaunching never depends on old worker replies.
storage_key = "mandelbrot-view"

## Every choice of the page is here. The picture stores its bands by index, so the
## order in which they arrive is irrelevant.
store = Engine.store(
	Mandelbrot,
	{
		view: Engine.cell(View.home),
		asked: Engine.cell(View.home),
		place: Engine.cell("Home"),
		serial: Engine.cell(0.U64),
		picture: Engine.cell(first_picture(View.home)),
		backdrop: Engine.cell(first_picture(around(View.home))),
		progress: Engine.cell(just_asked),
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

	## What the workers draw. A gesture moves `view` ahead of it.
	asked : Engine.Cell(_, View),
	place : Engine.Cell(_, Str),
	serial : Engine.Cell(_, U64),
	picture : Engine.Cell(_, Picture),
	backdrop : Engine.Cell(_, Picture),
	progress : Engine.Cell(_, Progress),
	presented : Engine.Cell(_, Ui.WindowState),
}
cells = store.cells()

## What a band shows, and the view it is a part of. Two drawings of a band with the same
## view and cell are the same, so unchanged layers skip serializing their marks when
## another band arrives.
Drawing := { view : View, cell : U32, marks : List(Ui.Mark) }.{
	is_eq : Drawing, Drawing -> Bool
	is_eq = |a, b| a.cell == b.cell and a.view == b.view
}

## Coarser than any pass, so the first piece of a band always replaces it.
blank_drawing : Drawing
blank_drawing = { view: View.home, cell: U32.highest, marks: [] }

# tag::picture[]
## The bands on screen, and the view that they were drawn for. A pan or a zoom moves
## them at once. The bands of the new view wait in `coming` until all of the preview
## is there, and then take their place together.
Picture : { view : View, bands : List(Drawing), coming : List(Drawing) }

## The backdrop is a coarse picture of all that is near the view. It lies under the
## picture, so a click, a drag or a zoom has something to show at once at the sides.
around : View -> View
around = |view| { ..view, span: view.span * backdrop_reach }

first_picture : View -> Picture
first_picture = |view| { view, bands: blank, coming: blank }

is_whole : List(Drawing) -> Bool
is_whole = |bands| bands.all(|drawing| drawing.cell != blank_drawing.cell)

## The part of the picture that shows `view`, in the units of its marks.
area : View, View -> Ui.Area
area = |view, picture| {
	units = picture.width.to_f64() / picture.span
	height = |v| v.span * v.height.to_f64() / v.width.to_f64()
	{
		x: ((view.cx - view.span / 2) - (picture.cx - picture.span / 2)) * units,
		y: ((picture.cy + height(picture) / 2) - (view.cy + height(view) / 2)) * units,
		width: view.span * units,
		height: height(view) * units,
	}
}

# end::picture[]

## Every band has its place before anything is drawn.
blank : List(Drawing)
blank = List.repeat(blank_drawing, band_count.to_u64())

## `drawn` counts the pieces on screen and `open` the streams that still send. `spent`
## is the time that workers took for the pieces.
Progress : { drawn : U32, open : U32, spent : U64, failed : Bool }

just_asked : Progress
just_asked = { drawn: 0, open: stream_count, spent: 0, failed: Bool.False }

## A saved view has the same plot dimensions as Home. Its place is
## recovered from the coordinates, so a custom zoom can still be saved.
start : Engine.Boot -> Engine.Store(_, _)
start = |boot| {
	saved = View.decode(Engine.boot_storage(boot, storage_key) ?? "") ?? View.home
	view = if (saved.width == View.home.width and saved.height == View.home.height) saved else View.home
	store
		.with_initial(cells.view, view)
		.with_initial(cells.asked, view)
		.with_initial(cells.picture, first_picture(view))
		.with_initial(cells.backdrop, first_picture(around(view)))
		.with_initial(cells.place, place_of(view))
}

# tag::band-watch[]
## A new view stops the streams of the one before and starts its own. What they
## had sent never reaches `received` then, so nothing has to check for it.
render_site : () -> Elem(Engine.StoreRoot(_))
render_site = || Engine.watch_latest(cells.asked.signal(), plan, Engine.react(received))

## The backdrop has a stream of its own, so the picture never waits for it.
backdrop_site : () -> Elem(Engine.StoreRoot(_))
backdrop_site = || Engine.watch_latest(
	cells.asked.signal(),
	|view| [draw.ask({ view: View.data(around(view)), first: 0, every: 1, cells: [backdrop_cell] })],
	Engine.react(
		|view, answer| match answer {
			Ok(Updates(pieces)) => [cells.backdrop.update(|backdrop| show(backdrop, around(view), pieces))]
			_ => []
		},
	),
)

# end::band-watch[]

# tag::gesture-rest[]
## A gesture moves the view many times a second. Ask for new bands only when the view
## has rested, because each new request stops the drawing that is under way.
rest_site : () -> Elem(Engine.StoreRoot(_))
rest_site = || {
	moved = { view: cells.view.signal(), asked: cells.asked.signal() }.Signal
	Engine.watch_latest(
		moved,
		|now| if (now.view == now.asked) [] else [Engine.timer(150)],
		Engine.react_by(cells.serial.signal(), |serial, now, _| ask(now.view, serial)),
	)
}

# end::gesture-rest[]

# tag::band-plan[]
## The first stream draws the whole preview, which takes a moment. Then each layer
## has a stream that sharpens its bands: all of them in one pass, then in the next.
plan : View -> List(Engine.Ask(Worker.Frame(Drawn), Worker.StreamError(Worker.Never)))
plan = |view| shares(View.data(view)).map(|share| draw.ask(share))

shares : View.Data -> List(Share)
shares = |view|
	[{ view, first: 0, every: 1, cells: [preview] }].concat(
		(0.U32).until(layer_count).map(|layer| { view, first: layer, every: layer_count, cells: sharper }).collect(),
	)

## One for the preview and one for each layer.
stream_count : U32
stream_count = 1 + layer_count

# end::band-plan[]

# tag::band-answer[]
## An answer has all pieces that came since the last one, so many of them cost one
## turn and one write of the table.
received : View, Try(Worker.Frame(Drawn), Worker.StreamError(Worker.Never)) -> List(Engine.Write(_))
received = |view, answer| {
	progress = cells.progress.update(|before| advance(before, answer))
	match answer {
		Ok(Updates(pieces)) => [cells.picture.update(|picture| show(picture, view, pieces)), progress]
		_ => [progress]
	}
}

## A stream ends once, with `Ended` or an error. The picture is done when all have
## ended. What a stream sent before an error stays on screen.
advance : Progress, Try(Worker.Frame(Drawn), Worker.StreamError(Worker.Never)) -> Progress
advance = |progress, answer|
	match answer {
		Ok(Updates(pieces)) => {
			..progress,
			drawn: progress.drawn + pieces.len().to_u32_wrap(),
			spent: pieces.fold(progress.spent, |sum, piece| sum + piece.took_ms),
		}
		Ok(Ended) => { ..progress, open: progress.open - 1 }
		Err(_) => { ..progress, open: progress.open - 1, failed: Bool.True }
	}

## Pieces of the view on screen sharpen it. Those of a new view replace it once they
## cover all of it, however coarse.
show : Picture, View, List(Drawn) -> Picture
show = |picture, view, pieces|
	if picture.view == view {
		{ ..picture, bands: paint(picture.bands, view, pieces) }
	} else {
		coming = paint(picture.coming, view, pieces)
		if (is_whole(coming)) { view, bands: coming, coming: blank } else { ..picture, coming }
	}

## Streams run side by side, so a layer can be ahead of the preview. Keep the
## sharper piece.
paint : List(Drawing), View, List(Drawn) -> List(Drawing)
paint = |bands, view, pieces|
	pieces.fold(
		bands,
		|drawn, piece| {
			at = piece.index.to_u64()
			if (piece.cell < (drawn.get(at) ?? blank_drawing).cell) drawn.set(at, { view, cell: piece.cell, marks: marks(piece) }) ?? drawn else drawn
		},
	)

# end::band-answer[]

## The picture moves with the view until the first bands of the new view are there.
## What came for another view is of no use.
redraw : View, U64 -> List(Engine.Write(_))
redraw = |view, serial| move(view).concat(ask(view, serial))

## Show another part of the picture that is there.
move : View -> List(Engine.Write(_))
move = |view| [cells.view.set(view), cells.place.set(place_of(view))]

ask : View, U64 -> List(Engine.Write(_))
ask = |view, serial| [
	cells.asked.set(view),
	cells.serial.set(serial + 1),
	cells.picture.update(|picture| { ..picture, coming: blank }),
	cells.backdrop.update(|backdrop| { ..backdrop, coming: blank }),
	cells.progress.set(just_asked),
]

## A sample fills a square of `cell` points in the full image. Overdraw a
## quarter point at each rectangle's trailing edges so Core Graphics cannot
## expose the background at fractional-pixel joins. Sample centres keep
## their assigned colours, and marks stop at the edges of the image.
marks : Drawn -> List(Ui.Mark)
marks = |{ patches, cell, .. }| {
	scale = cell.to_f64()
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
		Ok(view) if view != current => redraw(view, serial)
		_ => []
	}

# tag::gestures[]
## The gestures move the picture that is there. `area` says which part of it the
## person sees, in the units that the surface reports.
Hand : { view : View, area : Ui.Area, serial : U64 }

## A click is one change, so it asks for its bands at once. A drag goes on.
drag : Hand, Ui.SurfacePointer -> List(Engine.Write(_))
drag = |shown, pointer|
	match pointer {
		Drag({ by, .. }) => slide(shown, by)
		Release({ at, after: Click }) => {
			{ nx, ny } = fraction(shown.area, at)
			apply(shown.view, shown.serial, Ok(View.pan_by(shown.view, { dx_frac: nx, dy_frac: ny })))
		}
		_ => []
	}

## Fingers on a trackpad drag the picture. A wheel with notches can't do that well, so it
## zooms.
scroll : Hand, Ui.SurfaceScroll -> List(Engine.Write(_))
scroll = |shown, { by, at, unit }|
	match unit {
		Points => slide(shown, by)
		Lines => magnify(shown, { factor: (1.1.F64).pow(by.y), at })
	}

## The place under the pointer stays there. A pinch outwards stops at the widest view.
magnify : Hand, Ui.SurfaceZoom -> List(Engine.Write(_))
magnify = |{ view, area: seen, .. }, { factor, at }| {
	{ nx, ny } = fraction(seen, at)
	match View.zoom_at(view, { factor: factor.max(view.span / View.max_span), nx, ny }) {
		Ok(next) => move(next)
		Err(_) => []
	}
}

slide : Hand, Ui.Point -> List(Engine.Write(_))
slide = |{ view, area: seen, .. }, by| move(View.pan_by(view, { dx_frac: -by.x / seen.width, dy_frac: -by.y / seen.height }))

## A place as a fraction of what the person sees, from its centre.
fraction : Ui.Area, Ui.Point -> { nx : F64, ny : F64 }
fraction = |seen, at| { nx: (at.x - seen.x) / seen.width - 0.5, ny: (at.y - seen.y) / seen.height - 0.5 }

# end::gestures[]

## Pan by an eighth of the view or zoom as the controls do.
keys : View, U64, Engine.Key -> List(Engine.Write(_))
keys = |view, serial, key| {
	chord = key.heard
	if chord == Ui.plain_key("-") {
		apply(view, serial, zoom(view, 0.5))
	} else if chord == Ui.plain_key("=") or chord == Ui.plain_key("+") {
		apply(view, serial, zoom(view, 2))
	} else {
		dx_frac = if (chord == Ui.plain_key("ArrowLeft")) -0.125 else if (chord == Ui.plain_key("ArrowRight")) 0.125 else 0
		dy_frac = if (chord == Ui.plain_key("ArrowUp")) -0.125 else if (chord == Ui.plain_key("ArrowDown")) 0.125 else 0
		apply(view, serial, Ok(View.pan_by(view, { dx_frac, dy_frac })))
	}
}

# tag::gesture-commands[]
## The menu bar pans and zooms as well, so every view is in reach of the keyboard and VoiceOver.
menus : () -> Elem(Engine.StoreRoot(_))
menus = || {
	at = { view: cells.view.signal(), serial: cells.serial.signal() }.Signal
	command = |title, key, change| Ui.menu_action({
		title,
		key,
		enabled: cells.view.signal().map(|view| change(view).is_ok()),
		on_run: Engine.handle_by(at, |now, _| apply(now.view, now.serial, change(now.view))),
	})
	pan = |title, dx_frac, dy_frac| command(title, NoKey, |view| Ok(View.pan_by(view, { dx_frac, dy_frac })))
	Ui.menu_bar(
		{
			view: [
				command("Zoom In", Key(Ui.command_key("=")), |view| zoom(view, 2)),
				command("Zoom Out", Key(Ui.command_key("-")), |view| zoom(view, 0.5)),
				command("Home", Key(Ui.command_key("0")), |_| Ok(View.home)),
				Ui.menu_separator(),
				pan("Pan Left", -0.125, 0),
				pan("Pan Right", 0.125, 0),
				pan("Pan Up", 0, -0.125),
				pan("Pan Down", 0, 0.125),
			],
		},
		[],
	)
}

# end::gesture-commands[]

# TODO(omitted-signals)
## The controls and progress text remain usable while the pool draws.
page : () -> Elem(Engine.StoreRoot(_))
page = || {
	view = cells.view.signal()
	at = { view, serial: cells.serial.signal() }.Signal
	progress = cells.progress.signal()
	working = progress.map(|now| now.open > 0)
	has_blank = cells.picture.signal().map2(cells.asked.signal(), |picture, asked| picture.view != asked or !is_whole(picture.bands))
	Ui.vstack(
		{ align: Fill, spacing: 10, padding: Each({ bottom: 12 }), width: AtLeast(640), height: Fill },
		[
			menus(),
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
								choices: Engine.const(Ui.choices(View.details.map(|limit| limit.to_str()))),
								on_change: Engine.handle_by(at, |a, choice| apply(a.view, a.serial, Ok({ ..a.view, limit: U32.from_str(choice) ?? a.view.limit }))),
								enabled: Engine.const(Bool.True),
							},
						),
						Ui.text("Places", { color: SecondaryLabel }),
						Ui.dropdown(
							cells.place.signal(),
							{
								label: "Saved location",
								choices: Engine.const(Ui.choices(places.map(|place| place.name))),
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
					Engine.when(working, || Ui.progress_bar(progress.map(|now| Determinate({ completed: now.drawn.to_u64(), total: piece_count.to_u64() })), { label: "Render progress", width: Fixed(96) }), || Ui.empty()),
					# Pieces arrive too often to read progress aloud. Speak once per finished picture.
					Ui.status_text(progress.map2(has_blank, status), { announcement: Quiet, text: { style: Caption1, design: MonospacedDigits } }),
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
				[Ui.plain_key("="), Ui.plain_key("+"), Ui.plain_key("-"), Ui.plain_key("ArrowLeft"), Ui.plain_key("ArrowRight"), Ui.plain_key("ArrowUp"), Ui.plain_key("ArrowDown")],
				{ on_key: Engine.handle_by(at, |a, key| keys(a.view, a.serial, key)) },
			),
			Engine.watch_changes(cells.asked.signal().map(View.encode), |value| [Engine.command(Engine.storage_set(Local, { key: storage_key, value }))], Engine.ignore({})),
			Ui.announce(
				progress.map2(
					cells.serial.signal(),
					|state, serial|
						if (state.open == 0) { seq: serial + 1, text: status(state, Bool.False) } else { seq: serial, text: "" },
				),
			),
			render_site(),
			backdrop_site(),
			rest_site(),
		],
	)
}

## The viewport is shared by all layers. Interleaving the horizontal
## bands spreads a dense part of the picture across multiple surfaces.
plot : () -> Elem(Engine.StoreRoot(_))
plot = || {
	(0.U32).until(layer_count).fold(
		backdrop_view(),
		|under, index| Ui.overlay({ padding: Zero, vertical: Fill, width: Fill, height: FillAtLeast(400) }, under, layer_view(index)),
	)
}

layer_count : U32
layer_count = 5

## A layer owns every fifth band. Four full bands have at most 12,800
## rectangles and 51,200 points.
bands_per_layer : U32
bands_per_layer = 4

## Far from the set all points escape at once and have this colour. It shows only
## where not even the backdrop reaches, as after two quick steps out.
far : Ui.Color
far = paint_colors.get(Palette.index(1, View.home.limit, Palette.size).to_u64()) ?? Clear

backdrop_view : () -> Elem(Engine.StoreRoot(_))
backdrop_view = || Engine.derive(
	cells.backdrop.signal().map(|backdrop| backdrop.bands),
	|scene| Ui.surface(
		scene.map(|bands| bands.map(|drawing| drawing.marks).join()),
		{
			description: Decorative,
			space: cells.backdrop.signal().map2(cells.view.signal(), |backdrop, shown| Fit(area(shown, backdrop.view))),
			background: Engine.const(far),
			width: Fill,
			height: Fill,
		},
	),
)

## A layer is transparent outside the bands it owns, so all of them can lie on the
## backdrop.
layer_view : U32 -> Elem(Engine.StoreRoot(_))
layer_view = |index| {
	# A result redraws only the surface that owns its band, because the
	# signal compares the drawings before any marks are serialized.
	drawings : Signal(_, List(Drawing))
	drawings = cells.picture.signal().map(
		|picture| (0.U32).until(bands_per_layer).map(|row| picture.bands.get((index + row * layer_count).to_u64()) ?? blank_drawing).collect(),
	)
	view = cells.view.signal()
	seen = cells.picture.signal().map2(view, |picture, shown| area(shown, picture.view))
	hand = { view, area: seen, serial: cells.serial.signal() }.Signal
	Engine.derive(
		drawings,
		|scene| Ui.surface(
			scene.map(|bands| bands.map(|drawing| drawing.marks).join()),
			{
				# The layers are one picture, so only the top one has a name.
				description: if (index == layer_count - 1) Described({ label: Engine.const("Mandelbrot set") }) else Decorative,
				# A new rectangle moves the picture. It sends no marks.
				space: seen.map(|part| Fit(part)),
				# The top layer covers the others, so it is the one that the pointer meets.
				on_pointer: if (index == layer_count - 1) Handled(Engine.handle_by(hand, drag)) else Ignored,
				on_scroll: if (index == layer_count - 1) Handled(Engine.handle_by(hand, scroll)) else Ignored,
				on_zoom: if (index == layer_count - 1) Handled(Engine.handle_by(hand, magnify)) else Ignored,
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

## Say what the picture is, and whether part of it is missing. The time that the
## workers took is what a person tuning the detail watches.
status : Progress, Bool -> Str
status = |{ open, spent, failed, .. }, has_blank|
	if failed {
		"Part of the picture could not be drawn."
	} else if open == 0 {
		"Drawn in ${(1 + sharper.len()).to_str()} passes and ${spent.to_str()} ms of work"
	} else if has_blank {
		"Drawing preview…"
	} else {
		"Sharpening…"
	}

## The picture is done when the last stream has ended, also when one failed.
expect {
	piece = { index: 3.U32, cell: preview, patches: Wire.Bytes.from_list([]), took_ms: 84 }
	drawn = advance({ ..just_asked, open: 2 }, Ok(Updates([piece])))
	half = advance(drawn, Ok(Ended))
	half == { drawn: 1, open: 1, spent: 84, failed: Bool.False }
		and status(half, Bool.True) == "Drawing preview…"
		and status(half, Bool.False) == "Sharpening…"
		and status(advance(half, Ok(Ended)), Bool.False) == "Drawn in 3 passes and 84 ms of work"
		and advance(half, Err(Timeout)) == { drawn: 1, open: 0, spent: 84, failed: Bool.True }
}

## The worker task only needs the workers grant.
expect Grants.check(grants) == Ok({})

## A band only gets sharper, in whatever order its pieces come.
expect {
	piece = |cell| { index: 3.U32, cell, patches: Wire.Bytes.from_list([]), took_ms: 0 }
	after = |answers| answers.fold(blank, |bands, pieces| paint(bands, View.home, pieces)).get(3).map_ok(|drawing| drawing.cell)
	after([[piece(preview), piece(1)]]) == Ok(1)
		and after([[piece(preview)], [piece(1)]]) == Ok(1)
		and after([[piece(1)], [piece(preview)]]) == Ok(1)
}

## The streams together draw each band once in each pass.
expect {
	pieces = shares(View.data(View.home)).fold([], |all, share| all.concat(pieces_of(share)))
	pieces.len() == piece_count.to_u64()
		and pieces.all(|piece| pieces.count_if(|other| other.cell == piece.cell and other.band.index == piece.band.index) == 1)
}

## The old picture stays until the preview of the new view is complete.
expect {
	view = View.pan_by(View.home, { dx_frac: 0.125, dy_frac: 0 })
	piece = |index| { index, cell: preview, patches: Wire.Bytes.from_list([]), took_ms: 0 }
	pieces : List(Drawn)
	pieces = (0.U32).until(band_count).map(piece).collect()
	before = first_picture(View.home)
	part = show(before, view, pieces.drop_last(1))
	whole = show(part, view, pieces.take_last(1))
	part.view == View.home and part.bands == blank and whole.view == view and is_whole(whole.bands) and whole.coming == blank
}

## The rectangle of a view in a picture of its own is the whole picture.
expect {
	home = View.home
	right = View.pan_by(home, { dx_frac: 0.125, dy_frac: 0.5 })
	near = |a, b| (a.x - b.x).abs() + (a.y - b.y).abs() + (a.width - b.width).abs() + (a.height - b.height).abs() < 1e-9
	near(area(home, home), { x: 0, y: 0, width: 320, height: 200 })
		and near(area(right, home), { x: 40, y: 100, width: 320, height: 200 })
		and near(area({ ..home, span: home.span / 2 }, home), { x: 80, y: 50, width: 160, height: 100 })
}

## What is under the pointer goes with a drag, stays there in a zoom, and comes to the
## centre with a click.
expect {
	place = |view, at| {
		{ nx, ny } = fraction(area(view, View.home), at)
		View.point(view, { nx, ny })
	}
	near = |a, b| (a.cr - b.cr).abs() + (a.ci - b.ci).abs() < 1e-9
	start_view = View.zoom_at(View.home, { factor: 2, nx: 0.2, ny: -0.1 }) ?? View.home
	seen = area(start_view, View.home)
	at = { x: 100, y: 60 }
	moved = View.pan_by(start_view, { dx_frac: -30 / seen.width, dy_frac: -20 / seen.height })
	{ nx, ny } = fraction(seen, at)
	zoomed = View.zoom_at(start_view, { factor: 3, nx, ny }) ?? View.home
	centred = View.pan_by(start_view, { dx_frac: nx, dy_frac: ny })
	near(place(start_view, at), place(zoomed, at))
		and (fraction(area(zoomed, View.home), at).nx - nx).abs() < 1e-9
		and fraction(area(centred, View.home), at).nx.abs() < 1e-9
		and (fraction(area(moved, View.home), at).nx - nx - 30 / seen.width).abs() < 1e-9
		and (fraction(area(moved, View.home), at).ny - ny - 20 / seen.height).abs() < 1e-9
}
