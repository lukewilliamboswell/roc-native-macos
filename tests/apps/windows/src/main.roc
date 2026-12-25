app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.App
import pf.Engine exposing [Elem, Signal]
import pf.Grants
import pf.Ui
import pf.Worker

grants = Grants.use([Grants.workers])

main : Engine.Program(_)
main = Engine.program_store(
	{ storage_keys: ["window-start", "window-hidden"] },
	|boot| {
		hides = Engine.boot_storage(boot, "window-hidden").is_ok()
		store.with_initial(cells.visibility, if (hides) Hidden else Visible).sending([focus_sender])
	},
	|boot| match Engine.boot_storage(boot, "window-start") {
		Ok("appearance") => appearance_window()
		Ok("multi") => document_windows(Bool.False, Bool.False)
		Ok("focus") => focus_windows()
		Ok("multi-hover") => document_windows(Bool.False, Bool.True)
		Ok("same-title") => document_windows(Bool.True, Bool.False)
		Ok("shortcuts") => shortcut_windows()
		Ok("tabs") => tab_windows()
		Ok("commands") => command_windows()
		Ok("saves") => saving_windows()
		Ok("draft") => draft_window()
		Ok("switch-mode") => switch_mode()
		Ok("remember") => remembered(Normal)
		Ok("remember-full") => remembered(FullScreen)
		Ok("standard-keys") => standard_keys()
		Ok("hiding") => hiding_window()
		Ok("hidden-pair") => hiding_pair()
		Ok("panes") => pane_window()
		Ok("pane-colours") => coloured_panes()
		Ok("backdrop") => backdrop_window(Bool.False)
		Ok("backdrop-panes") => backdrop_window(Bool.True)
		Ok("backdrop-pair") => Ui.windows([shaded_window("Warm", Orange, cells.first_open), shaded_window("Cool", Blue, cells.second_open)])
		Ok("fit") => state_window(Zoomed, Bool.True)
		Ok(word) => state_window(Ui.decode_window_state(word) ?? crash "Unknown window-start setting", Bool.False)
		Err(_) => view()
	},
).with_workers([save.registration(), save_each.registration()])

store = Engine.store(
	Windows,
	{
		look: Engine.cell(0.U64),
		tall: Engine.cell(Bool.False),
		reports: Engine.cell(""),
		show_status_bar: Engine.cell(Bool.False),
		status: Engine.cell("Ready"),
		compact: Engine.cell(Bool.False),
		adding: Engine.cell(Dismissed),
		reviewing: Engine.cell(Dismissed),
		saved: Engine.cell("None"),
		last_action: Engine.cell("No result"),
		timer_done: Engine.cell(Bool.False),
		focus_requests: Engine.outbox_cell({}),
		first_open: Engine.cell(Bool.True),
		second_open: Engine.cell(Bool.True),
		first_count: Engine.cell(0.U64),
		second_count: Engine.cell(0.U64),
		active_title: Engine.cell(""),
		shortcut_title: Engine.cell(""),
		opened: Engine.cell(1.U64),
		visibility: Engine.cell(Visible),
		asks_hidden: Engine.cell(Bool.False),
		listed: Engine.cell(["Ada", "Ben"]),
	}.Engine.Cells,
)

# TODO(open-top-level)
cells : {
	look : Engine.Cell(_, U64),
	tall : Engine.Cell(_, Bool),
	reports : Engine.Cell(_, Str),
	show_status_bar : Engine.Cell(_, Bool),
	status : Engine.Cell(_, Str),
	compact : Engine.Cell(_, Bool),
	adding : Engine.Cell(_, [Dismissed, Presented]),
	reviewing : Engine.Cell(_, [Dismissed, Presented]),
	saved : Engine.Cell(_, Str),
	last_action : Engine.Cell(_, Str),
	timer_done : Engine.Cell(_, Bool),
	focus_requests : Engine.OutboxCell(_, Engine.Command),
	first_open : Engine.Cell(_, Bool),
	second_open : Engine.Cell(_, Bool),
	first_count : Engine.Cell(_, U64),
	second_count : Engine.Cell(_, U64),
	active_title : Engine.Cell(_, Str),
	shortcut_title : Engine.Cell(_, Str),
	opened : Engine.Cell(_, U64),
	visibility : Engine.Cell(_, [Visible, Hidden]),
	asks_hidden : Engine.Cell(_, Bool),
	listed : Engine.Cell(_, List(Str)),
}
cells = store.cells()

## What moves the focus, for as long as the app runs.
focus_sender : Engine.StoreSender(_)
focus_sender = cells.focus_requests.sent_by(Engine.on_post(|request| [Engine.command(request)], Engine.ignore({})))

view : () -> Elem(Engine.StoreRoot(_))
view = || Engine.when(cells.show_status_bar.signal(), status_window, default_window)

## Cycle through every material while the same native window stays open.
appearance_window : () -> Elem(Engine.StoreRoot(_))
appearance_window = ||
	Ui.window(
		{
			title: Engine.const(Title("Appearance")),
			startup: { size: Size({ width: 520, height: 320 }) },
			appearance: cells.look.signal().map(look_at),
			status_bar: StatusBar(Ui.text("Ready", {})),
		},
		Ui.vstack(
			{ padding: Each({ top: 48 }) },
			[Ui.button("Next look", { on_press: Engine.handle(|_| [cells.look.update(|index| (index + 1) % 16)]) })],
		),
	)

## Include a standard title bar with material behind the page, too.
look_at : U64 -> Ui.WindowAppearance
look_at = |index| match index {
	1 => Ui.WindowAppearance.{ scheme: Dark, background: Material(UnderWindowBackground), title_bar: Transparent }
	2 => Ui.WindowAppearance.{ scheme: Light, background: Material(WindowBackground), title_bar: OverContent }
	3 => Ui.WindowAppearance.{ scheme: Dark, background: Material(ContentBackground), title_bar: Standard }
	4 => Ui.WindowAppearance.{ scheme: Light, background: Material(UnderPageBackground), title_bar: Transparent }
	5 => Ui.WindowAppearance.{ scheme: Dark, background: Material(Sidebar), title_bar: OverContent }
	6 => Ui.WindowAppearance.{ scheme: Light, background: Material(HeaderView), title_bar: Standard }
	7 => Ui.WindowAppearance.{ scheme: Dark, background: Material(Titlebar), title_bar: Transparent }
	8 => Ui.WindowAppearance.{ scheme: Light, background: Material(Menu), title_bar: OverContent }
	9 => Ui.WindowAppearance.{ scheme: Dark, background: Material(Popover), title_bar: Standard }
	10 => Ui.WindowAppearance.{ scheme: Light, background: Material(Sheet), title_bar: Transparent }
	11 => Ui.WindowAppearance.{ scheme: Dark, background: Material(HudWindow), title_bar: OverContent }
	12 => Ui.WindowAppearance.{ scheme: Light, background: Material(FullScreenUi), title_bar: Standard }
	13 => Ui.WindowAppearance.{ scheme: Dark, background: Material(ToolTip), title_bar: Transparent }
	14 => Ui.WindowAppearance.{ scheme: Light, background: Material(Selection), title_bar: OverContent }
	15 => Ui.WindowAppearance.{ background: Solid(Adaptive({ light: 0xfaf3e3, dark: 0x2a2118 })) }
	_ => Ui.WindowAppearance.{}
}

## A library in the sidebar beside the page that the person reads.
pane_window : () -> Elem(Engine.StoreRoot(_))
pane_window = || Ui.window({ title: Engine.const(Title("Library")), frame: Remember("library"), status_bar: StatusBar(Ui.text(cells.status.signal(), {})), commands: [Shortcut([Ui.command_key("k")], { on_key: Engine.handle(|_| [cells.status.set("Shortcut heard")]) })] }, library())

# tag::window-panes[]
library : () -> Elem(Engine.StoreRoot(_))
library = || Ui.panes(
	{
		sidebar: Pane(
			{ width: Between({ min: 180, max: 320 }) },
			Ui.vstack(
				{ padding: All(12) },
				[
					Ui.text_field(cells.saved.signal(), { label: "Search", on_input: Engine.handle(|text| [cells.saved.set(text)]), width: Fill }),
					Ui.button("Archive", { on_press: Engine.handle(|_| [cells.status.set("Archive opened")]) }),
				],
			),
		),
		inspector: Pane({}, Ui.vstack({ padding: All(12) }, [Ui.checkbox("Starred", { checked: cells.compact.signal(), on_change: Engine.handle(|on| [cells.compact.set(on)]) })])),
		remember: Remember("library"),
	},
	Ui.vstack(
		{ width: AtLeast(420), padding: All(20) },
		[
			Ui.toolbar(
				{},
				[
					Ui.toolbar_toggle_sidebar(),
					Ui.toolbar_sidebar_separator(),
					Ui.toolbar_flexible_space(),
					Ui.toolbar_inspector_separator(),
					Ui.toolbar_toggle_inspector(),
				],
			),
			Ui.button("Read", { on_press: Engine.handle(|_| [cells.status.set("Page read")]) }),
		],
	),
)

# end::window-panes[]

## The page, the sidebar and the inspector take a colour each, and give it back.
coloured_panes : () -> Elem(Engine.StoreRoot(_))
coloured_panes = || {
	coloured = cells.compact.signal()
	pane = |light, dark| coloured.map(|on| if (on) Solid(Adaptive({ light, dark })) else Standard)
	Ui.window(
		{
			title: Engine.const(Title("Paper")),
			startup: { size: Size({ width: 760, height: 320 }) },
			appearance: coloured.map(|on| if (on) { background: Solid(Adaptive({ light: 0xfaf3e3, dark: 0x2a2118 })) } else {}),
		},
		Ui.panes(
			{
				sidebar: Pane({ background: pane(0xf1e7d0, 0x211a13) }, Ui.vstack({ padding: All(12) }, [Ui.text("Chapters", {}), Ui.text("Notes", { color: SecondaryLabel })])),
				inspector: Pane({ background: pane(0xe9dcc0, 0x33291e) }, Ui.vstack({ padding: All(12) }, [Ui.text("About", {})])),
			},
			Ui.vstack(
				{ padding: All(20) },
				[
					Ui.toolbar({}, [Ui.toolbar_toggle_sidebar(), Ui.toolbar_sidebar_separator(), Ui.toolbar_flexible_space(), Ui.toolbar_inspector_separator(), Ui.toolbar_toggle_inspector()]),
					Ui.checkbox("Paper", { checked: coloured, on_change: Engine.handle(|on| [cells.compact.set(on)]) }),
				],
			),
		),
	)
}

## A gradient behind a long page, its toolbar and its status bar, with a sheet of the window's own colour.
backdrop_window : Bool -> Elem(Engine.StoreRoot(_))
backdrop_window = |beside_panes| {
	page = Ui.scroll(
		{ width: Fill, height: Fill },
		Ui.vstack(
			{ padding: All(20), width: Fill },
			[
				Ui.toolbar({}, [Ui.toolbar_flexible_space(), Ui.toolbar_button({ title: "Share", enabled: Engine.const(Bool.True), on_run: Engine.handle(|_| [cells.last_action.set("Shared")]) }, { key: "share" })]),
				Ui.button("Open", { on_press: Engine.handle(|_| [cells.adding.set(Presented)]) }),
				Ui.vstack({}, List.repeat({}, 30).map(|_| Ui.text("A line of the page", {})).append(Ui.text("The end", {}))),
				Ui.sheet(
					{ presentation: cells.adding.signal(), label: "Sheet", on_cancel: Engine.handle(|_| [cells.adding.set(Dismissed)]) },
					Ui.vstack({ padding: All(20) }, [Ui.text("In front of the backdrop", {}), Ui.button("Done", { on_press: Engine.handle(|_| [cells.adding.set(Dismissed)]) })]),
				),
			],
		),
	)
	Ui.window(
		{
			title: Engine.const(Title("Backdrop")),
			startup: { size: Size({ width: 640, height: 320 }) },
			appearance: Engine.const({ background: Solid(Adaptive({ light: 0xfaf3e3, dark: 0x2a2118 })) }),
			# It has no size of its own, and fills the window.
			backdrop: Backdrop(Ui.box({ radius: 0, fill: Gradient({ colors: [Orange, Clear, Purple], direction: ToBottomTrailing }) }, Ui.empty())),
			status_bar: StatusBar(Ui.text(cells.last_action.signal(), {})),
		},
		if (beside_panes) Ui.panes({ sidebar: Pane({}, Ui.text("Chapters", {})), inspector: Pane({}, Ui.text("About", {})) }, page) else page,
	)
}

## A window with a shader behind it, and a popover over that.
shaded_window : Str, Ui.Color, Engine.Cell(_, Bool) -> Elem(Engine.StoreRoot(_))
shaded_window = |title, tint, open| Engine.when(
	open.signal(),
	|| Ui.window(
		{
			title: Engine.const(Title(title)),
			startup: { size: Size({ width: 420, height: 260 }) },
			close: Handle(Engine.handle(|_| [open.set(Bool.False)])),
			backdrop: Backdrop(
				Ui.surface(
					Engine.const([]),
					{
						description: Decorative,
						pacing: Engine.const(Ambient),
						shader: Engine.const(Shaders({ composite: Stage("float4 composite(Frame f, Params p) { return opaque_light(f, mix(p.tint.rgb, float3(1.0), f.uv.y * (0.6 + 0.2 * sin(f.time)))); }"), colors: [("tint", tint)] })),
					},
				),
			),
		},
		Engine.state(
			Bool.False,
			|shown| Ui.popover(
				{
					label: Engine.const("Details"),
					edge: Below,
					presentation: shown.signal().map(|on| if (on) Presented else Dismissed),
					on_dismiss: shown.update(|_| Bool.False),
					content: || Ui.text(Engine.const("Over the backdrop of ${title}"), {}),
				},
				Ui.button("Show details", { on_press: shown.update(|_| Bool.True) }),
			),
		),
	),
	Ui.empty,
)

## A saved frame wins over At and the natural size. The limits still apply.
remembered : Ui.WindowState -> Elem(Engine.StoreRoot(_))
remembered = |state|
	Ui.window(
		{
			title: Engine.const(Title("Remembered")),
			frame: Remember("main"),
			startup: { position: At({ x: 20, y: 32 }), state },
			min_size: Engine.const(Constrained({ width: Points(360), height: Points(220) })),
			max_size: Engine.const(Constrained({ width: Points(660), height: Points(510) })),
		},
		Ui.text("Page", {}),
	)

## Append the reports so a repeated notification fails the next assertion.
reported : Str -> Engine.Write(_)
reported = |word| cells.reports.update(|seen| if (seen.is_empty()) word else "${seen} ${word}")

state_window : Ui.WindowState, Bool -> Elem(Engine.StoreRoot(_))
state_window = |state, fit|
	Ui.window(
		{
			startup: { state, size: if (fit) FitContent else Size({ width: 420, height: 260 }) },
			on_state_change: Handle(Engine.handle(|next| [reported(Ui.encode_window_state(next))])),
		},
		Ui.vstack(
			{ align: Fill },
			[
				Ui.text(cells.reports.signal(), {}),
				Ui.button("Grow", { on_press: Engine.handle(|_| [cells.tall.set(Bool.True)]) }),
				Engine.watch(
					Engine.const({}),
					|_| [App.events()],
					Engine.react(
						|_, asked| match asked {
							Ok(UrlOpened(link)) => [reported(link)]
							_ => []
						},
					),
				),
				Engine.when(cells.tall.signal(), || Ui.text("More room", { style: LargeTitle }), || Ui.empty()),
			],
		),
	)

## The window has no full screen and the sheet does not close, so the app can
## use the keys of both commands there.
standard_keys : () -> Elem(Engine.StoreRoot(_))
standard_keys = ||
	Ui.window(
		{ resizing: FixedSize },
		Ui.vstack(
			{},
			[
				Ui.text(cells.last_action.signal(), {}),
				Ui.button("Open", { on_press: Engine.handle(|_| [cells.adding.set(Presented)]) }),
				Ui.shortcut([Ui.control("f").primary()], { on_key: Engine.handle(|_| [cells.last_action.set("Full-screen key")]) }),
				Ui.sheet(
					{ presentation: cells.adding.signal(), label: "Keys", on_cancel: Engine.handle(|_| [cells.adding.set(Dismissed)]) },
					Ui.vstack(
						{},
						[
							Ui.text("Press Command-W", {}),
							Ui.shortcut([Ui.command_key("w")], { on_key: Engine.handle(|_| [cells.last_action.set("Close key"), cells.adding.set(Dismissed)]) }),
						],
					),
				),
			],
		),
	)

default_window : () -> Elem(Engine.StoreRoot(_))
default_window = ||
	Ui.window(
		{
			title: Engine.const(Title("Windows")),
			subtitle: cells.tall.signal().map(|tall| if (tall) "Tall content shown" else ""),
			startup: { position: At({ x: 80, y: 36 }), size: Size({ width: 400, height: 360 }) },
			min_size: Engine.const(Constrained({ width: Points(360) })),
			max_size: cells.compact.signal().map(|compact| Constrained({ width: Points(330), height: Points(if (compact) 260 else 340) })),
			resizing: FixedSize,
		},
		body(),
	)

# TODO(omitted-signals)
body : () -> Elem(Engine.StoreRoot(_))
body = ||
	Ui.vstack(
		{ align: Fill },
		[
			Ui.button(
				"New Contact…",
				{
					enabled: Engine.const(Bool.True),
					on_press: Engine.handle(
						|_| [
							cells.adding.set(Presented),
							cells.timer_done.set(Bool.False),
							cells.focus_requests.post(Focus("new-name")),
						],
					),
				},
			),
			Ui.text("Contact: ${cells.saved.signal()}", {}),
			toggle_status_bar(),
			Ui.text(cells.last_action.signal(), {}),
			Ui.shortcut([Ui.command_key("k")], { on_key: Engine.handle(|_| [cells.last_action.set("Owner shortcut")]) }),
			Engine.watch_latest(
				cells.adding.signal(),
				|presentation| if (presentation == Presented) [Engine.timer(50)] else [],
				Engine.react(|_, result| if (result.is_ok()) [cells.timer_done.set(Bool.True), cells.last_action.set("Timer completed")] else []),
			),
			Ui.dock_tile({
				badge: Engine.const(NoBadge),
				progress: { adding: cells.adding.signal(), done: cells.timer_done.signal() }.Signal.map(
					|{ adding, done }| {
						if adding == Dismissed {
							Idle
						} else if done {
							Determinate({ completed: 1, total: 1 })
						} else {
							Indeterminate
						}
					},
				),
			}),
			Ui.button(
				"Show tall content",
				{
					enabled: Engine.const(Bool.True),
					on_press: Engine.handle_by(
						cells.tall.signal(),
						|tall, _| if (tall) [cells.compact.set(Bool.True)] else [cells.tall.set(Bool.True)],
					),
				},
			),
			Engine.when(cells.tall.signal(), || Ui.vstack({ height: Fixed(520) }, [Ui.text("Tall content", {}), Ui.spacer(), Ui.text("End of the content", {})]), Ui.empty),
			contact_sheet(),
			Ui.sheet(
				{
					presentation: cells.reviewing.signal(),
					on_cancel: Engine.handle(|_| [cells.reviewing.set(Dismissed)]),
					label: "Review",
				},
				Ui.vstack(
					{ width: Fixed(150) },
					[
						Ui.text("Review ready", {}),
						Ui.button("Queue Review", { enabled: Engine.const(Bool.True), on_press: Engine.handle(|_| []) }),
					],
				),
			),
		],
	)

toggle_status_bar : () -> Elem(Engine.StoreRoot(_))
toggle_status_bar = ||
	Ui.shortcut(
		[Ui.command_key("8")],
		{
			on_key: Engine.handle(|_| [cells.show_status_bar.update(Bool.not)]),
		},
	)

status_window : () -> Elem(Engine.StoreRoot(_))
status_window = || {
	# tag::window-status-bar[]
	Ui.window(
		{
			title: Engine.const(Title("Status")),
			status_bar: StatusBar(
				Ui.hstack(
					{ spacing: 12, width: AtLeast(424) },
					[
						Ui.text("12 of 204", { style: Footnote, color: SecondaryLabel }),
						Ui.spacer(),
						Ui.text(cells.status.signal(), { style: Footnote, color: SecondaryLabel }),
						Ui.button(
							"Sync",
							{
								enabled: Engine.const(Bool.True),
								on_press: Engine.handle(|_| [cells.status.set("Synced")]),
							},
						),
					],
				),
			),
		},
		long_page(),
	)
	# end::window-status-bar[]
}

long_page : () -> Elem(Engine.StoreRoot(_))
long_page = ||
	Ui.vstack(
		{},
		[
			toggle_status_bar(),
			Ui.text("Page", { height: Fixed(480) }),
			Ui.button("Last item", { enabled: Engine.const(Bool.True), on_press: Engine.handle(|_| []) }),
		],
	)

# tag::contact-sheet[]
contact_sheet : () -> Elem(Engine.StoreRoot(_))
contact_sheet = ||
	Ui.sheet(
		{
			presentation: cells.adding.signal(),
			label: "New Contact",
			on_cancel: Engine.handle(|_| [cells.adding.set(Dismissed), cells.last_action.set("Cancel handler")]),
		},
		Engine.state(
			"",
			|draft| Ui.form(
				{
					align: Fill,
					padding: All(16),
					width: Fixed(240),
					on_submit: Engine.handle_by(draft.signal(), |name, _| [cells.saved.set(name), cells.adding.set(Dismissed)]),
				},
				[
					Ui.text_field(
						draft.signal(),
						{
							label: "Name",
							placeholder: "Name",
							focus_name: Named("new-name"),
							enabled: Engine.const(Bool.True),
							on_input: draft.set_value(|_, name| name),
						},
					),
					Ui.button("Cancel", { enabled: Engine.const(Bool.True), role: Cancel, on_press: Engine.handle(|_| [cells.adding.set(Dismissed), cells.last_action.set("Cancel button")]) }),
					Ui.submit_button("Add", { enabled: Engine.const(Bool.True) }),
					Ui.button("Queue Review", { enabled: Engine.const(Bool.True), on_press: Engine.handle(|_| [cells.reviewing.set(Presented)]) }),
					Ui.shortcut([Ui.command_key("k")], { on_key: Engine.handle(|_| [cells.last_action.set("Sheet shortcut")]) }),
				],
			),
		),
	)
# end::contact-sheet[]

## AppKit sees a literal title even when it spells the app-name token.
expect Ui.encode_window_title(Title("app")) == "text:app"
	and Ui.decode_window_title("text:app") == Ok(Title("app"))

## The opening frame words keep signed coordinates and exact content sizes.
expect Ui.encode_window_startup_pos(At({ x: -80, y: 36 })) == "-80,36"
	and Ui.decode_window_startup_pos("-80,36") == Ok(At({ x: -80, y: 36 }))
	and Ui.encode_window_startup_size(Size({ width: 400, height: 360 })) == "400,360"
	and Ui.decode_window_startup_size("400,360") == Ok(Size({ width: 400, height: 360 }))

## A constrained width leaves height open.
expect Ui.encode_window_bounds(Constrained({ width: Points(360) })) == "360,unconstrained"
	and Ui.decode_window_bounds("360,unconstrained") == Ok(Constrained({ width: Points(360) }))

## This fixture ships all four faces. The font word keeps the requested
## traits separate from the font family and the asset's path.
expect {
	font = Ui.PackagedFontProps.{ asset: "fonts/IBMPlexMono-BoldItalic.otf", family: "IBM Plex Mono", face: BoldItalic }
	word = "bold-italic\nfonts/IBMPlexMono-BoldItalic.otf\nIBM Plex Mono"
	Ui.encode_packaged_font(font) == Ok(word) and Ui.decode_packaged_font(word) == Ok(font)
}

## A saved frame is keyed by its exact name.
expect Ui.encode_frame_name(Remember("main")) == Ok(Name("main"))
	and Ui.encode_frame_name(Remember("main\u(0000)other")) == Err(InvalidFrameNameCharacter)

## The three appearance settings can change independently.
expect Ui.encode_window_scheme(Dark) == "dark"
	and Ui.decode_window_scheme("dark") == Ok(Dark)
	and Ui.encode_window_background(Material(Sidebar)) == "sidebar"
	and Ui.decode_window_background("sidebar") == Ok(Material(Sidebar))
	and Ui.encode_window_title_bar(OverContent) == "over-content"
	and Ui.decode_window_title_bar("over-content") == Ok(OverContent)

## Both windows keep their own counter and share the reported active title.
document_windows : Bool, Bool -> Elem(Engine.StoreRoot(_))
document_windows = |same_title, tracks_hover|
	Ui.windows([
		Engine.when(cells.first_open.signal(), || document_window(Bool.True, same_title, tracks_hover), Ui.empty),
		Engine.when(cells.second_open.signal(), || document_window(Bool.False, same_title, tracks_hover), Ui.empty),
	])

document_window : Bool, Bool, Bool -> Elem(Engine.StoreRoot(_))
document_window = |first, same_title, tracks_hover| {
	title = if (first or same_title) "First" else "Second"
	count = if (first) cells.first_count else cells.second_count
	open = if (first) cells.first_open else cells.second_open
	add = Ui.button("Add", { on_press: Engine.handle(|_| [count.update(|n| n + 1)]) })
	button = if tracks_hover {
		Ui.hover(
			{
				on_hover: Engine.handle(
					|inside| {
						word = if (inside) "enter" else "leave"
						[cells.status.update(|status| "${status} ${title} ${word}")]
					},
				),
			},
			add,
		)
	} else add
	Ui.window(
		{
			title: Engine.const(Title(title)),
			close: Handle(Engine.handle(|_| [open.set(Bool.False)])),
			on_activate: Handle(Engine.handle(|_| [cells.active_title.set(title)])),
		},
		Ui.vstack(
			{},
			[
				button,
				Ui.text(count.signal().map(|n| "Count: ${n.to_str()}"), {}),
				Ui.text(cells.active_title.signal().map(|name| "Active: ${name}"), {}),
				Ui.text(cells.shortcut_title.signal().map(|name| "Shortcut: ${name}"), {}),
				Ui.shortcut([Ui.command_key("k")], { on_key: Engine.handle(|_| [cells.shortcut_title.set(title)]) }),
				if (tracks_hover) Ui.text(cells.status.signal(), {}) else Ui.empty(),
			],
		),
	)
}

## A quit lets this job finish, and so does closing the window that asked for it.
save : Worker.Task(U64, U64, Worker.Never)
save = Worker.task({ name: "roc-native-macos.tests/windows/save", run!: |count| Ok(count), on_quit: Finish })

## The same for a job that tells of each step. It sends more than a page leaves
## unread, so it waits for the page to read.
save_each : Worker.StreamTask(U64, U64, Worker.Never)
save_each = Worker.stream({
	name: "roc-native-macos.tests/windows/save-each",
	run!: |wanted| Ok(Stream.custom(1.U64, Ok(wanted), |n| if (n > wanted) Err(NoMore) else Ok((Ok(n), n + 1)))),
	on_quit: Finish,
})

## Each window saves its own count, and both show what was saved last.
saving_windows : () -> Elem(Engine.StoreRoot(_))
saving_windows = ||
	Ui.windows([
		Engine.when(cells.first_open.signal(), || saving_window(Bool.True), Ui.empty),
		Engine.when(cells.second_open.signal(), || saving_window(Bool.False), Ui.empty),
	])

saving_window : Bool -> Elem(Engine.StoreRoot(_))
saving_window = |first| {
	count = if (first) cells.first_count else cells.second_count
	open = if (first) cells.first_open else cells.second_open
	Ui.window(
		{
			title: Engine.const(Title(if (first) "First" else "Second")),
			close: Handle(Engine.handle(|_| [open.set(Bool.False)])),
		},
		Ui.vstack(
			{},
			[
				Ui.button("Save", { on_press: Engine.handle(|_| [count.update(|n| n + 1)]) }),
				Ui.button("Save Each", { on_press: Engine.handle(|_| [count.update(|n| n + 1000)]) }),
				Ui.text(cells.saved.signal().map(|saved| "Saved: ${saved}"), {}),
				Engine.watch_changes(
					count.signal(),
					|n| if (n < 1000) [save.ask(n)] else [],
					Engine.react(
						|_, result| match result {
							Ok(n) => [cells.saved.set(n.to_str())]
							Err(_) => [cells.saved.set("Lost")]
						},
					),
				),
				Engine.watch_changes(
					count.signal(),
					|n| if (n < 1000) [] else [save_each.ask(n)],
					Engine.react(
						|_, result| match result {
							Ok(Updates(steps)) => [cells.saved.set(steps.last().map_ok(U64.to_str) ?? "")]
							Ok(Ended) => [cells.saved.update(|saved| "${saved}, all")]
							Err(_) => [cells.saved.set("Lost")]
						},
					),
				),
			],
		),
	)
}

## A note that a quit asks about. Save sends `App.continue_quit` when a job has the note, and Don't
## Save sends it at once. The note is saved as long as nobody changed its length.
draft_window : () -> Elem(Engine.StoreRoot(_))
draft_window = || {
	edited = cells.status.signal().map2(cells.second_count.signal(), |note, kept| note.count_utf8_bytes() != kept)
	leave = |command| [cells.reviewing.set(Dismissed), cells.focus_requests.post(command)]
	Ui.window(
		{
			title: Engine.const(Title("Draft")),
			edited,
			close: Handle(Engine.handle(|_| [cells.reviewing.set(Presented)])),
		},
		Ui.vstack(
			{},
			[
				Ui.text_field(cells.status.signal(), { label: "Note", on_input: Engine.handle(|text| [cells.status.set(text)]) }),
				Engine.watch_changes(
					cells.first_count.signal(),
					|n| [save.ask(n)],
					Engine.react(
						|_, result| match result {
							Ok(n) => [cells.second_count.set(n), cells.focus_requests.post(App.continue_quit())]
							Err(_) => [cells.focus_requests.post(App.cancel_quit())]
						},
					),
				),
				Ui.alert(
					Engine.const("Save the note?"),
					{
						presentation: cells.reviewing.signal(),
						buttons: [
							Ui.AlertButton.{ title: "Save", on_press: Engine.handle_by(cells.status.signal(), |note, _| [cells.reviewing.set(Dismissed), cells.first_count.set(note.count_utf8_bytes())]) },
							Ui.AlertButton.{ title: "Don’t Save", role: Destructive, on_press: Engine.handle(|_| leave(App.continue_quit())) },
							Ui.AlertButton.{ title: "Cancel", role: Cancel, on_press: Engine.handle(|_| leave(App.cancel_quit())) },
						],
					},
				),
			],
		),
	)
}

## Nine windows with four shortcuts each, opened one after another.
shortcut_windows : () -> Elem(Engine.StoreRoot(_))
shortcut_windows = ||
	Ui.windows(
		[1, 2, 3, 4, 5, 6, 7, 8, 9].map(
			|number| Engine.when(cells.opened.signal().map(|opened| opened >= number), || shortcut_window(number), Ui.empty),
		),
	)

shortcut_window : U64 -> Elem(Engine.StoreRoot(_))
shortcut_window = |number|
	Ui.window(
		{
			title: Engine.const(Title("Window ${number.to_str()}")),
			close: Handle(Engine.handle(|_| [cells.opened.set(number - 1)])),
		},
		Ui.vstack(
			{},
			[
				Ui.button("Open another", { on_press: Engine.handle(|_| [cells.opened.update(|opened| opened + 1)]) }),
				Ui.text(cells.shortcut_title.signal().map(|heard| "Heard: ${heard}"), {}),
			].concat(
				["1", "2", "3", "4"].map(
					|key| Ui.shortcut([Ui.command_key(key)], { on_key: Engine.handle(|_| [cells.shortcut_title.set("${key} in window ${number.to_str()}")]) }),
				),
			),
		),
	)

## Three windows of one kind, and one that no other can be a tab beside.
tab_windows : () -> Elem(Engine.StoreRoot(_))
tab_windows = ||
	Ui.windows([
		Engine.when(cells.first_open.signal(), || document_window(Bool.True, Bool.True, Bool.False), Ui.empty),
		Engine.each(Engine.const(Engine.Rows.distinct(["Ada", "Ben", "Cleo"], |name| name)), |row| tab_window(row.item())),
	])

tab_window : Signal(ctx, Str) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
tab_window = |name|
	Ui.window(
		{
			title: name.map(|who| Title(who)),
			close: Handle(Engine.handle(|_| [])),
			on_activate: Handle(Engine.handle_by(name, |who, _| [cells.active_title.set(who)])),
		},
		Ui.vstack(
			{},
			[
				Ui.text(cells.second_count.signal().map(|n| "Count: ${n.to_str()}"), {}),
				Ui.text(cells.active_title.signal().map(|who| "Active: ${who}"), {}),
				Ui.text(cells.shortcut_title.signal().map(|who| "Typed: ${who}"), {}),
				Ui.button("Count in all", { on_press: Engine.handle(|_| [cells.second_count.update(|n| n + 1)]) }),
				Ui.button("Add lines to all", { on_press: Engine.handle(|_| [cells.tall.set(Bool.True)]) }),
				Ui.button("Ask in Cleo", { on_press: Engine.handle(|_| [cells.adding.set(Presented)]) }),
				Engine.when(cells.tall.signal(), || Ui.text("One\nTwo\nThree\nFour", {}), || Ui.empty()),
				Ui.text_field(cells.status.signal(), { label: "Note", on_input: Engine.handle_by(name, |who, text| [cells.status.set(text), cells.shortcut_title.set("${text} in ${who}")]) }),
				Ui.alert(
					Engine.const("Keep Cleo?"),
					{
						presentation: cells.adding.signal().map2(name, |asks, who| if (who == "Cleo") asks else Dismissed),
						buttons: [Ui.AlertButton.{ title: "Keep", on_press: Engine.handle(|_| [cells.adding.set(Dismissed), cells.saved.set("Kept")]) }],
					},
				),
				Ui.text(cells.saved.signal().map(|word| "Answer: ${word}"), {}),
			],
		),
	)

names_list : () -> Elem(Engine.StoreRoot(_))
names_list = || Ui.list(
	{ label: "Names", height: Fixed(80) },
	Engine.each(Engine.const(Engine.Rows.distinct(["Ada", "Ben"], |name| name)), |row| name_row(row.item())),
)

name_row : Signal(ctx, Str) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
name_row = |name| Ui.row({ selected: Engine.const(Unselected), on_select: Engine.handle(|_| []) }, [Ui.text(name, {})])

## Two windows that begin with a list and focus a button while they open. The second
## one focuses its other button when it comes to the front.
focus_windows : () -> Elem(Engine.StoreRoot(_))
focus_windows = || {
	button = |title, name| Ui.button(title, { focus_name: Named(name), on_press: Engine.handle(|_| []) })
	opening = |name| Engine.watch(Engine.const({}), |_| [Engine.command(Focus(name))], Engine.ignore({}))
	Ui.windows([
		Ui.window(
			{ title: Engine.const(Title("Opens")), close: Handle(Engine.handle(|_| [])) },
			Ui.vstack({}, [names_list(), button("First", "a1"), opening("a1")]),
		),
		Ui.window(
			{ title: Engine.const(Title("Comes to the front")), close: Handle(Engine.handle(|_| [])), on_activate: Handle(Engine.handle(|_| [cells.focus_requests.post(Focus("b2"))])) },
			Ui.vstack({}, [names_list(), button("First", "b1"), button("Second", "b2"), opening("b1")]),
		),
	])
}

## Windows from a list with the same commands. Each says what it was asked.
command_windows : () -> Elem(Engine.StoreRoot(_))
command_windows = ||
	Ui.windows([
		document_window(Bool.True, Bool.True, Bool.False),
		Engine.each(cells.listed.signal().map(|names| Engine.Rows.distinct(names, |name| name)), |row| command_window(row.item())),
	])

command_window : Signal(ctx, Str) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
command_window = |name| {
	told = |what| Engine.handle_by(name, |who, _| [cells.saved.set("${what} in ${who}")])
	Ui.window(
		{
			title: name.map(|who| Title(who)),
			close: Handle(Engine.handle_by(name, |who, _| [cells.listed.update(|names| names.drop_if(|other| other == who))])),
			commands: [
				Shortcut([Ui.command_key("k")], { on_key: told("Shortcut") }),
				Edit(Delete, { on_run: told("Delete"), title: Titled(name.map(|who| "Delete ${who}")) }),
				PasteText({ on_text: Engine.handle_by(name, |who, pasted| [cells.saved.set("${pasted ?? "nothing"} pasted in ${who}")]) }),
			],
		},
		Ui.text(cells.saved.signal(), {}),
	)
}

## The root may choose its window mode at launch only.
switch_mode : () -> Elem(Engine.StoreRoot(_))
switch_mode = ||
	Engine.when(
		cells.tall.signal(),
		|| document_windows(Bool.False, Bool.False),
		|| Ui.button("Switch mode", { on_press: Engine.handle(|_| [cells.tall.set(Bool.True)]) }),
	)

## A window that closing hides, while its clock goes on. A status item, the Dock and
## the question about quitting bring it back.
hiding_window : () -> Elem(Engine.StoreRoot(_))
hiding_window = ||
	Ui.window(
		{
			title: Engine.const(Title("Main")),
			visibility: cells.visibility.signal(),
			focus_name: Named("main"),
			on_state_change: Handle(Engine.handle(|next| [reported(Ui.encode_window_state(next))])),
			close: Handle(
				Engine.handle_by(
					cells.asks_hidden.signal(),
					|stays_hidden, reason| match reason {
						Close => [cells.visibility.set(Hidden)]
						Quit => if (stays_hidden) [cells.reviewing.set(Presented)] else [cells.visibility.set(Visible), cells.reviewing.set(Presented)]
					},
				),
			),
		},
		Ui.vstack(
			{ align: Fill },
			[
				Ui.text(cells.first_count.signal().map(|n| "Ticks: ${n.to_str()}"), {}),
				Ui.text(cells.reports.signal(), {}),
				Ui.text_field(cells.saved.signal(), { label: "Note", on_input: Engine.handle(|text| [cells.saved.set(text)]) }),
				Engine.each(
					cells.first_count.signal().map(|n| Engine.Rows.distinct(List.from_iter((1.U64).to(n)), U64.to_str)),
					|row| Ui.text(row.item().map(|n| "Tick ${n.to_str()}"), {}),
				),
				Engine.guard_leave(cells.saved.signal().map(|text| text != "None")),
				Engine.watch(Engine.const({}), |_| [Engine.interval(100)], Engine.react(|_, _| [cells.first_count.update(|n| n + 1)])),
				Engine.watch(Engine.const({}), |_| [App.events()], Engine.react(|_, asked| if (asked == Ok(Reopened)) show_main() else [])),
				hiding_item(),
				Ui.sheet(
					{ presentation: cells.adding.signal(), label: "Details", on_cancel: Engine.handle(|_| [cells.adding.set(Dismissed)]) },
					Ui.vstack(
						{},
						[
							Ui.button("Hide Window", { on_press: Engine.handle(|_| [cells.visibility.set(Hidden)]) }),
							Ui.button("Done", { on_press: Engine.handle(|_| [cells.adding.set(Dismissed)]) }),
						],
					),
				),
				Ui.alert(
					Engine.const("Quit without saving?"),
					{
						presentation: cells.reviewing.signal(),
						buttons: [
							Ui.AlertButton.{ title: "Stay", role: Cancel, on_press: Engine.handle(|_| [cells.reviewing.set(Dismissed)]) },
							Ui.AlertButton.{ title: "Quit", on_press: Engine.handle(|_| [cells.reviewing.set(Dismissed), cells.focus_requests.post(App.continue_quit())]) },
						],
					},
				),
			],
		),
	)

## Both writes are of one turn, in either order.
show_main = || [cells.focus_requests.post(Focus("main")), cells.visibility.set(Visible)]

hiding_item : () -> Elem(Engine.StoreRoot(_))
hiding_item = || Ui.status_item(
	"Clock",
	{ icon: Engine.const(Symbol("clock")) },
	Menu([
		Ui.menu_action({ title: "Show", on_run: Engine.handle(|_| show_main()) }),
		Ui.menu_action({ title: "Hide", on_run: Engine.handle(|_| [cells.visibility.set(Hidden)]) }),
		Ui.menu_action({ title: "Details", on_run: Engine.handle(|_| [cells.adding.set(Presented)]) }),
		Ui.menu_action({ title: "Ask Where It Is", on_run: Engine.handle(|_| [cells.asks_hidden.set(Bool.True)]) }),
	]),
)

## One of two windows hides. The app ends when both have closed, hidden or not.
hiding_pair : () -> Elem(Engine.StoreRoot(_))
hiding_pair = ||
	Ui.windows([
		Ui.window(
			{ title: Engine.const(Title("Main")), visibility: cells.visibility.signal(), focus_name: Named("main"), close: Handle(Engine.handle(|_| [cells.visibility.set(Hidden)])) },
			Ui.text("Main page", {}),
		),
		Engine.when(
			cells.second_open.signal(),
			|| Ui.window(
				{ title: Engine.const(Title("Second")), close: Handle(Engine.handle(|_| [cells.second_open.set(Bool.False)])) },
				Ui.button("Hide Main", { on_press: Engine.handle(|_| [cells.visibility.set(Hidden)]) }),
			),
			Ui.empty,
		),
		hiding_item(),
	])
