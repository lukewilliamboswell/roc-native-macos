import pf.Engine
import pf.ProgramCore
import pf.Ui
import star.Star
import time.ClockTime
import time.GregorianDate
import "../../../platform/Ui.roc" as ui_source : Str

## What one more view of each builder costs to mount, beside what it may cost.
##
## A page is mounted with some copies of a view, with 4 times and with 16 times
## as many. The difference over the copies added is the cost of one, so what a
## page costs once is left out. A later copy must cost what an earlier one does.
## The engine holds the parts of a view in its own gate `mount-cost`, so this one
## holds what a builder makes of them.
##
## Each builder is here with every default, and then with one prop set. One that
## takes its props as a signal has only the first: an expect in `Ui.roc` holds
## that it sends what the other form does. What a sheet, an alert or a popover
## shows is here shown too. The name of a case starts with that of its builder,
## and `missing` finds a builder of `Ui.roc` that has none. A build of general functions, which is how an app
## ships, costs the same as a dev build.
BuilderCost := [].{

	Cost : { allocs : U64, bytes : U64, commands : U64 }

	Builder(ctx) : { name : Str, most : Cost, view : (() -> Engine.Elem(ctx)) }

	builders : List(Builder(Engine.StoreRoot(_)))
	builders = [
		case("window", (33, 5847, 463), || Ui.window({}, Ui.empty())),
		case("window frame", (35, 7524, 493), || Ui.window({ frame: Remember("a") }, Ui.empty())),
		case("windows", (2, 489, 33), || Ui.windows([])),
		case("vstack", (19, 3066, 252), || Ui.vstack({}, [])),
		case("vstack spacing", (19, 3066, 253), || Ui.vstack({ spacing: 12 }, [])),
		case("vstack_s", (21, 3394, 252), || Ui.vstack_s(Engine.const({}), [])),
		case("hstack", (19, 3066, 251), || Ui.hstack({}, [])),
		case("hstack spacing", (19, 3066, 252), || Ui.hstack({ spacing: 12 }, [])),
		case("hstack_s", (21, 3394, 251), || Ui.hstack_s(Engine.const({}), [])),
		case("wrap", (15, 2314, 180), || Ui.wrap({}, [])),
		case("wrap spacing_x", (15, 2314, 181), || Ui.wrap({ spacing_x: 12 }, [])),
		case("grid", (15, 2678, 188), || Ui.grid({}, [])),
		case("grid spacing_x", (15, 2678, 189), || Ui.grid({ spacing_x: 12 }, [])),
		case("form", (24, 4177, 274), || Ui.form({ on_submit: Engine.handle(|_| []) }, [])),
		case("form spacing", (24, 4177, 275), || Ui.form({ on_submit: Engine.handle(|_| []), spacing: 12 }, [])),
		case("form_grid", (15, 2616, 211), || Ui.form_grid({}, [])),
		case("form_grid row_spacing", (15, 2616, 212), || Ui.form_grid({ row_spacing: 12 }, [])),
		case("form_row", (2, 489, 34), || Ui.form_row([])),
		case("box", (21, 3314, 270), || Ui.box({}, Ui.empty())),
		case("box radius", (21, 3314, 270), || Ui.box({ radius: 4 }, Ui.empty())),
		case("box_s", (23, 3642, 270), || Ui.box_s(Engine.const({}), Ui.empty())),
		case("group_box", (17, 2926, 209), || Ui.group_box({ title: "Group" }, Ui.empty())),
		case("group_box padding", (17, 2926, 205), || Ui.group_box({ title: "Group", padding: Zero }, Ui.empty())),
		case("split", (24, 4275, 362), || Ui.split({}, { primary: Ui.empty(), secondary: Ui.empty() })),
		case("split opening_primary", (24, 4275, 362), || Ui.split({ opening_primary: 200 }, { primary: Ui.empty(), secondary: Ui.empty() })),
		case("scroll", (23, 4109, 309), || Ui.scroll({}, Ui.empty())),
		case("scroll spacing", (23, 4109, 310), || Ui.scroll({ spacing: 12 }, Ui.empty())),
		case("list", (21, 3973, 306), || Ui.list({ label: "List" }, Ui.empty())),
		case("list opening_height", (21, 3973, 306), || Ui.list({ label: "List", opening_height: 200 }, Ui.empty())),
		case("table_list", (204, 31148, 703), || Ui.table_list({ label: "Table" }, SelectOne({ table: rows }), { query: Engine.const({}), plan }, |_, _| Ui.table_row({}, []))),
		case("table_list opening_height", (204, 31148, 703), || Ui.table_list({ label: "Table", opening_height: 200 }, SelectOne({ table: rows }), { query: Engine.const({}), plan }, |_, _| Ui.table_row({}, []))),
		case("table_row spacing", (204, 31150, 704), || Ui.table_list({ label: "Table" }, SelectOne({ table: rows }), { query: Engine.const({}), plan }, |_, _| Ui.table_row({ spacing: 12 }, []))),
		case("paged_list", (109, 21096, 719), || Ui.paged_list({ label: "Pages" }, { page: Engine.const(no_page), on_window: Engine.handle(|_| []) }, page_row)),
		case("paged_list opening_height", (109, 21096, 719), || Ui.paged_list({ label: "Pages", opening_height: 200 }, { page: Engine.const(no_page), on_window: Engine.handle(|_| []) }, page_row)),
		case("row", (31, 4791, 331), || Ui.row({ selected: Engine.const(Unselected), on_select: Engine.handle(|_| []) }, [])),
		case("row spacing", (31, 4791, 332), || Ui.row({ selected: Engine.const(Unselected), on_select: Engine.handle(|_| []), spacing: 12 }, [])),
		case("outline_row", (41, 5791, 396), || Ui.outline_row({ depth: Engine.const(0), disclosure: Engine.const(Leaf), on_disclose: Engine.handle(|_| []), selected: Engine.const(Unselected), on_select: Engine.handle(|_| []) }, [])),
		case("outline_row on_activate", (46, 7144, 422), || Ui.outline_row({ depth: Engine.const(0), disclosure: Engine.const(Leaf), on_disclose: Engine.handle(|_| []), selected: Engine.const(Unselected), on_select: Engine.handle(|_| []), on_activate: Handled(Engine.handle(|_| [])) }, [])),
		case("outline", (17, 3594, 262), || Ui.outline({ label: "Outline" }, Ui.empty())),
		case("outline opening_height", (17, 3594, 262), || Ui.outline({ label: "Outline", opening_height: 200 }, Ui.empty())),
		case("tile", (10, 1627, 86), || Ui.tile({ selected: Engine.const(Unselected), on_select: Engine.handle(|_| []) }, [])),
		case("tile on_activate", (17, 2507, 112), || Ui.tile({ selected: Engine.const(Unselected), on_select: Engine.handle(|_| []), on_activate: Handled(Engine.handle(|_| [])) }, [])),
		case("tiles", (25, 4267, 350), || Ui.tiles({ label: "Tiles", tile_size: { width: 90, height: 90 } }, Ui.empty())),
		case("tiles opening_height", (25, 4267, 350), || Ui.tiles({ label: "Tiles", tile_size: { width: 90, height: 90 }, opening_height: 200 }, Ui.empty())),
		case("table_tiles", (140, 18034, 509), || Ui.table_tiles({ label: "Tiles", tile_size: { width: 90, height: 90 } }, { table: rows.rows, view: { query: Engine.const({}), plan }, tile: |_, _| Ui.tile({ selected: Engine.const(Unselected), on_select: Engine.handle(|_| []) }, []) })),
		case("table_tiles opening_height", (140, 18034, 509), || Ui.table_tiles({ label: "Tiles", tile_size: { width: 90, height: 90 }, opening_height: 200 }, { table: rows.rows, view: { query: Engine.const({}), plan }, tile: |_, _| Ui.tile({ selected: Engine.const(Unselected), on_select: Engine.handle(|_| []) }, []) })),
		case("text", (11, 1930, 153), || Ui.text("Text", {})),
		case("text weight", (13, 2178, 182), || Ui.text("Text", { weight: Bold })),
		case("text_s", (27, 4835, 386), || Ui.text_s("Text", Engine.const({}))),
		case("editable_text", (20, 3247, 255), || Ui.editable_text("Text", { on_commit: Engine.handle(|_| []) })),
		case("editable_text align", (22, 4041, 290), || Ui.editable_text("Text", { on_commit: Engine.handle(|_| []), align: Center })),
		case("status_text", (13, 2542, 204), || Ui.status_text("Saved", {})),
		case("status_text announcement", (13, 2542, 207), || Ui.status_text("Saved", { announcement: Assertive })),
		case("announce", (12, 1679, 115), || Ui.announce(Engine.const({ seq: 0, text: "" }))),
		case("alert", (30, 4871, 34), || Ui.alert("Alert", { presentation: Engine.const(Dismissed), buttons: [{ title: "Close", on_press: Engine.handle(|_| []) }] })),
		case("alert shown", (39, 6730, 244), || Ui.alert("Alert", { presentation: Engine.const(Presented), buttons: [{ title: "Close", on_press: Engine.handle(|_| []) }] })),
		case("alert style", (30, 4871, 34), || Ui.alert("Alert", { presentation: Engine.const(Dismissed), buttons: [{ title: "Close", on_press: Engine.handle(|_| []) }], style: Critical })),
		case("sheet", (23, 3814, 34), || Ui.sheet({ presentation: Engine.const(Dismissed), on_cancel: Engine.handle(|_| []) }, Ui.empty())),
		case("sheet shown", (27, 4712, 113), || Ui.sheet({ presentation: Engine.const(Presented), on_cancel: Engine.handle(|_| []) }, Ui.empty())),
		case("sheet label", (23, 3814, 34), || Ui.sheet({ presentation: Engine.const(Dismissed), on_cancel: Engine.handle(|_| []), label: "Sheet" }, Ui.empty())),
		case("button", (28, 4808, 352), || Ui.button("Button", { on_press: Engine.handle(|_| []) })),
		case("button size", (28, 4808, 350), || Ui.button("Button", { on_press: Engine.handle(|_| []), size: Small })),
		case("link", (20, 3432, 225), || Ui.link("Link", { on_press: Engine.handle(|_| []) })),
		case("link size", (20, 3432, 223), || Ui.link("Link", { on_press: Engine.handle(|_| []), size: Small })),
		case("submit_button", (25, 4307, 353), || Ui.submit_button("Save", {})),
		case("submit_button size", (25, 4307, 351), || Ui.submit_button("Save", { size: Small })),
		case("text_field", (35, 6604, 331), || Ui.text_field("", { label: "Field", on_input: Engine.handle(|_| []) })),
		case("text_field placeholder", (35, 6604, 335), || Ui.text_field("", { label: "Field", on_input: Engine.handle(|_| []), placeholder: "Name" })),
		case("token_field", (27, 4713, 310), || Ui.token_field(Engine.const([]), { label: "Tokens", on_change: Engine.handle(|_| []) })),
		case("token_field placeholder", (27, 4713, 314), || Ui.token_field(Engine.const([]), { label: "Tokens", on_change: Engine.handle(|_| []), placeholder: "Name" })),
		case("caret_field", (51, 8165, 385), || Ui.caret_field(Engine.const({ text: "", selection: { start: 0, end: 0 } }), { label: "Field", on_edit: Engine.handle(|_| []), on_select: Engine.handle(|_| []) })),
		case("caret_field placeholder", (51, 8165, 389), || Ui.caret_field(Engine.const({ text: "", selection: { start: 0, end: 0 } }), { label: "Field", on_edit: Engine.handle(|_| []), on_select: Engine.handle(|_| []), placeholder: "Name" })),
		case("secure_field", (33, 6518, 304), || Ui.secure_field("", { label: "Secret", on_input: Engine.handle(|_| []) })),
		case("secure_field placeholder", (33, 6518, 308), || Ui.secure_field("", { label: "Secret", on_input: Engine.handle(|_| []), placeholder: "Name" })),
		case("search_field", (33, 6518, 304), || Ui.search_field("", { label: "Search", on_input: Engine.handle(|_| []) })),
		case("search_field placeholder", (33, 6518, 308), || Ui.search_field("", { label: "Search", on_input: Engine.handle(|_| []), placeholder: "Name" })),
		case("combo_box", (35, 6604, 330), || Ui.combo_box("", { label: "Combo", suggestions: Engine.const([]), on_input: Engine.handle(|_| []) })),
		case("combo_box placeholder", (35, 6604, 334), || Ui.combo_box("", { label: "Combo", suggestions: Engine.const([]), on_input: Engine.handle(|_| []), placeholder: "Name" })),
		case("text_area", (29, 5260, 258), || Ui.text_area("", { label: "Area", on_input: Engine.handle(|_| []) })),
		case("text_area design", (29, 5260, 256), || Ui.text_area("", { label: "Area", on_input: Engine.handle(|_| []), design: Monospaced })),
		case("checkbox", (24, 4289, 308), || Ui.checkbox("Check", { checked: Engine.const(Bool.False), on_change: Engine.handle(|_| []) })),
		case("checkbox size", (24, 4289, 306), || Ui.checkbox("Check", { checked: Engine.const(Bool.False), on_change: Engine.handle(|_| []), size: Small })),
		case("toggle_switch", (16, 2782, 177), || Ui.toggle_switch("Switch", { checked: Engine.const(Bool.False), on_change: Engine.handle(|_| []) })),
		case("toggle_switch size", (16, 2782, 175), || Ui.toggle_switch("Switch", { checked: Engine.const(Bool.False), on_change: Engine.handle(|_| []), size: Small })),
		case("aggregate_checkbox", (16, 2494, 176), || Ui.aggregate_checkbox("All", { state: Engine.const(Mixed), on_change: Engine.handle(|_| []) })),
		case("aggregate_checkbox size", (16, 2494, 174), || Ui.aggregate_checkbox("All", { state: Engine.const(Mixed), on_change: Engine.handle(|_| []), size: Small })),
		case("disclosure", (77, 13461, 869), || Ui.disclosure({ title: "More", expanded: Engine.const(Bool.False), on_toggle: Engine.handle(|_| []) }, || Ui.empty())),
		case("disclosure spacing", (77, 13461, 871), || Ui.disclosure({ title: "More", expanded: Engine.const(Bool.False), on_toggle: Engine.handle(|_| []), spacing: 12 }, || Ui.empty())),
		case("slider", (30, 4873, 315), || Ui.slider(Engine.const(0), { label: "Slider", range: { min: 0, max: 9 }, on_input: Engine.handle(|_| []) })),
		case("slider size", (30, 4873, 313), || Ui.slider(Engine.const(0), { label: "Slider", range: { min: 0, max: 9 }, on_input: Engine.handle(|_| []), size: Small })),
		case("stepper", (28, 4295, 271), || Ui.stepper(Engine.const(0), { label: "Stepper", range: { min: 0, max: 9 }, on_change: Engine.handle(|_| []) })),
		case("stepper step", (28, 4295, 271), || Ui.stepper(Engine.const(0), { label: "Stepper", range: { min: 0, max: 9 }, on_change: Engine.handle(|_| []), step: 2 })),
		case("level_indicator", (28, 4827, 377), || Ui.level_indicator(Engine.const(0), { label: "Level", range: { min: 0, max: 9 } })),
		case("level_indicator size", (28, 4827, 375), || Ui.level_indicator(Engine.const(0), { label: "Level", range: { min: 0, max: 9 }, size: Small })),
		case("color_well", (21, 3603, 211), || Ui.color_well(Engine.const(0), { label: "Color", on_change: Engine.handle(|_| []) })),
		case("color_well size", (21, 3603, 209), || Ui.color_well(Engine.const(0), { label: "Color", on_change: Engine.handle(|_| []), size: Small })),
		case("date_picker", (40, 5723, 276), || Ui.date_picker(Engine.const(GregorianDate.parse("2026-01-01") ?? crash "Not a date"), { label: "Date", on_change: Engine.handle(|_| []) })),
		case("date_picker size", (40, 5723, 274), || Ui.date_picker(Engine.const(GregorianDate.parse("2026-01-01") ?? crash "Not a date"), { label: "Date", on_change: Engine.handle(|_| []), size: Small })),
		case("time_picker", (30, 4119, 257), || Ui.time_picker(Engine.const(ClockTime.parse("09:00:00") ?? crash "Not a time"), { label: "Time", on_change: Engine.handle(|_| []) })),
		case("time_picker precision", (30, 4119, 257), || Ui.time_picker(Engine.const(ClockTime.parse("09:00:00") ?? crash "Not a time"), { label: "Time", on_change: Engine.handle(|_| []), precision: Seconds })),
		case("dropdown", (34, 5105, 291), || Ui.dropdown("A", { label: "Choice", choices: Ui.choices(["A"]), on_change: Engine.handle(|_| []) })),
		case("dropdown size", (34, 5105, 289), || Ui.dropdown("A", { label: "Choice", choices: Ui.choices(["A"]), on_change: Engine.handle(|_| []), size: Small })),
		case("segmented", (34, 5105, 292), || Ui.segmented("A", { label: "Choice", choices: Ui.choices(["A"]), on_change: Engine.handle(|_| []) })),
		case("segmented size", (34, 5105, 290), || Ui.segmented("A", { label: "Choice", choices: Ui.choices(["A"]), on_change: Engine.handle(|_| []), size: Small })),
		case("radio_group", (36, 5119, 330), || Ui.radio_group("A", { label: "Choice", choices: Ui.choices(["A"]), on_change: Engine.handle(|_| []) })),
		case("radio_group size", (36, 5119, 328), || Ui.radio_group("A", { label: "Choice", choices: Ui.choices(["A"]), on_change: Engine.handle(|_| []), size: Small })),
		case("tabs", (89, 14741, 889), || Ui.tabs("A", { label: "Tabs", choices: Ui.choices(["A"]), on_change: Engine.handle(|_| []), page: |_| Ui.empty() })),
		case("tabs spacing", (89, 14741, 889), || Ui.tabs("A", { label: "Tabs", choices: Ui.choices(["A"]), on_change: Engine.handle(|_| []), page: |_| Ui.empty(), spacing: 12 })),
		case("image", (19, 3178, 272), || Ui.image("star.fill", {})),
		case("image color", (19, 3178, 273), || Ui.image("star.fill", { color: Orange })),
		case("image_s", (22, 4098, 272), || Ui.image_s("star.fill", Engine.const({}))),
		case("asset_image", (15, 2790, 210), || Ui.asset_image("a.png", { description: Decorative })),
		case("asset_image scaling", (15, 2790, 214), || Ui.asset_image("a.png", { description: Decorative, scaling: Stretch })),
		case("asset_image_s", (18, 3502, 210), || Ui.asset_image_s("a.png", Engine.const({ description: Decorative }))),
		case("dock_tile", (8, 1367, 94), || Ui.dock_tile({})),
		case("dock_tile badge", (9, 1359, 96), || Ui.dock_tile({ badge: Engine.const(Badge("1")) })),
		case("progress_bar", (15, 2754, 226), || Ui.progress_bar(Engine.const(Idle), { label: "Bar" })),
		case("progress_bar size", (15, 2754, 224), || Ui.progress_bar(Engine.const(Idle), { label: "Bar", size: Small })),
		case("progress_spinner", (9, 2042, 134), || Ui.progress_spinner(Engine.const(Indeterminate), { label: "Spinner" })),
		case("progress_spinner size", (9, 2042, 132), || Ui.progress_spinner(Engine.const(Indeterminate), { label: "Spinner", size: Small })),
		case("shortcut", (22, 3411, 79), || Ui.shortcut([Ui.plain_key("a")], { on_key: Engine.handle(|_| []) })),
		case("menu_action", (14, 2318, 144), || Ui.menu_action({ title: "Open", on_run: Engine.handle(|_| []) })),
		case("menu_action key", (34, 5680, 189), || Ui.menu_action({ title: "Open", on_run: Engine.handle(|_| []), key: Key(Ui.command_key("o")) })),
		case("menu_toggle", (17, 2454, 148), || Ui.menu_toggle("Show", { checked: Engine.const(Bool.False), on_toggle: Engine.handle(|_| []) })),
		case("menu_toggle key", (37, 6408, 193), || Ui.menu_toggle("Show", { checked: Engine.const(Bool.False), on_toggle: Engine.handle(|_| []), key: Key(Ui.command_key("s")) })),
		case("menu", (5, 933, 58), || Ui.menu("Menu", [])),
		case("menu_separator", (2, 561, 40), || Ui.menu_separator()),
		case("menu_bar", (33, 4640, 377), || Ui.menu_bar({}, [])),
		case("menu_bar view", (36, 5687, 417), || Ui.menu_bar({ view: [Ui.menu_separator()] }, [])),
		case("toolbar", (7, 1263, 100), || Ui.toolbar({}, [])),
		case("toolbar style", (7, 1263, 98), || Ui.toolbar({ style: Unified }, [])),
		case("toolbar_button", (16, 2494, 173), || Ui.toolbar_button({ title: "Open", on_run: Engine.handle(|_| []) }, { key: "open" })),
		case("toolbar_button icon", (16, 2494, 180), || Ui.toolbar_button({ title: "Open", on_run: Engine.handle(|_| []), icon: Symbol("plus") }, { key: "open" })),
		case("toolbar_menu", (17, 2822, 207), || Ui.toolbar_menu("More", { key: "more", items: [] })),
		case("toolbar_menu icon", (17, 2822, 214), || Ui.toolbar_menu("More", { key: "more", items: [], icon: Symbol("plus") })),
		case("toolbar_space", (2, 561, 39), || Ui.toolbar_space()),
		case("toolbar_flexible_space", (2, 561, 48), || Ui.toolbar_flexible_space()),
		case("file_button", (30, 4928, 356), || Ui.file_button("File", { on_files: Engine.handle(|_| []) })),
		case("file_button size", (30, 4928, 354), || Ui.file_button("File", { on_files: Engine.handle(|_| []), size: Small })),
		case("drop_zone", (24, 3688, 229), || Ui.drop_zone({ on_drop: Engine.handle(|_| []) }, Ui.empty())),
		case("drop_zone radius", (24, 3688, 228), || Ui.drop_zone({ on_drop: Engine.handle(|_| []), radius: 4 }, Ui.empty())),
		case("hover", (13, 1858, 71), || Ui.hover({ on_hover: Engine.handle(|_| []) }, Ui.empty())),
		case("tooltip", (7, 1149, 77), || Ui.tooltip("Help", Ui.empty())),
		case("popover", (37, 6482, 248), || Ui.popover({ presentation: Engine.const(Dismissed), on_dismiss: Engine.handle(|_| []), label: "Popover", content: || Ui.text("Shown", {}) }, Ui.empty())),
		case("popover shown", (43, 7730, 385), || Ui.popover({ presentation: Engine.const(Presented), on_dismiss: Engine.handle(|_| []), label: "Popover", content: || Ui.text("Shown", {}) }, Ui.empty())),
		case("popover edge", (37, 6482, 248), || Ui.popover({ presentation: Engine.const(Dismissed), on_dismiss: Engine.handle(|_| []), label: "Popover", content: || Ui.text("Shown", {}), edge: Above }, Ui.empty())),
		case("surface", (34, 7855, 451), || Ui.surface(Engine.const([]), { description: Decorative })),
		case("surface squeeze", (34, 7855, 449), || Ui.surface(Engine.const([]), { description: Decorative, squeeze: Resist })),
		case("overlay", (20, 3282, 261), || Ui.overlay({}, Ui.empty(), Ui.empty())),
		case("overlay vertical", (20, 3282, 258), || Ui.overlay({ vertical: Top }, Ui.empty(), Ui.empty())),
		case("divider", (2, 489, 33), || Ui.divider()),
		case("spacer", (2, 489, 32), || Ui.spacer()),
		case("empty", (1, 446, 17), || Ui.empty()),
	]

	## What a view costs when one of its props changes: a builder that takes them
	## as one signal, on a page with a state that all of its copies read. The
	## name of a case starts with that of its builder, and ends with the prop.
	Change(ctx) : { name : Str, most : Cost, view : (Engine.Signal(ctx, U64) -> Engine.Elem(ctx)) }

	changes : List(Change(Engine.In(Engine.StoreRoot(_), U64)))
	changes = [
		change("vstack_s spacing", (5, 3166, 28), |n| Ui.vstack_s(n.map(|k| { spacing: k.to_u32_wrap() }), [])),
		change("hstack_s spacing", (5, 3166, 28), |n| Ui.hstack_s(n.map(|k| { spacing: k.to_u32_wrap() }), [])),
		change("box_s radius", (5, 3166, 27), |n| Ui.box_s(n.map(|k| { radius: k.to_u32_wrap() }), Ui.empty())),
		change("text_s size", (3, 5142, 30), |n| Ui.text_s("Text", n.map(|k| { size: Fixed(k.to_u32_wrap()) }))),
		change("image_s width", (3, 3009, 32), |n| Ui.image_s("star.fill", n.map(|k| { width: Fixed(k.to_u32_wrap()) }))),
		change("asset_image_s width", (3, 2593, 32), |n| Ui.asset_image_s("a.png", n.map(|k| { description: Decorative, width: Fixed(k.to_u32_wrap()) }))),
	]

	## The builders of `Ui.roc` that no case mounts, and those with `_s` forms
	## that no case changes.
	missing : List(Builder(_)), List(Change(_)) -> List(Str)
	missing = |judged, changed| {
		first_word = |name| name.split_on(" ").first() ?? name
		mounts = judged.map(|{ name, .. }| first_word(name))
		turns = changed.map(|{ name, .. }| first_word(name))
		ui_source.split_on("\n").keep_oks(builder_name).drop_if(|name| mounts.contains(name) and (turns.contains(name) or !name.ends_with("_s")))
	}

	## The changes that cost more than they may, each with its cost.
	over_changed! : List(Change(Engine.In(Engine.StoreRoot(_), U64))) => List(Str)
	over_changed! = |judged| {
		var $over = []
		for { name, most, view } in judged {
			few = changed!("${name} few", 16, view)
			some = changed!("${name} some", 64, view)
			many = changed!("${name} many", 256, view)
			cost = each(many, some, 192)
			if cost.allocs > most.allocs or cost.bytes > most.bytes or cost.commands != most.commands {
				$over = $over.append("a change of ${name}: ${show(cost)}, of at most ${show(most)}")
			}
			if steeper(few, some, many) {
				$over = $over.append("a change of ${name}: a later copy costs ${show(cost)}, and an earlier one ${show(each(some, few, 48))}")
			}
		}
		$over
	}

	## The builders that cost more than they may, and those whose later copies
	## cost more than the earlier ones, each with its cost.
	over! : List(Builder(Engine.StoreRoot(_))) => List(Str)
	over! = |judged| {
		var $over = []
		for { name, view, most } in judged {
			few = mounted!("${name} few", 16, view)
			some = mounted!("${name} some", 64, view)
			many = mounted!("${name} many", 256, view)
			earlier = each(some, few, 48)
			cost = each(many, some, 192)
			if cost.allocs > most.allocs or cost.bytes > most.bytes or cost.commands > most.commands {
				$over = $over.append("${name}: ${show(cost)}, of at most ${show(most)}")
			}
			if steeper(few, some, many) {
				$over = $over.append("${name}: a later copy costs ${show(cost)}, and an earlier one ${show(earlier)}")
			}
		}
		$over
	}
}

## A builder is declared as a member of `Ui` whose result is a view of `ctx`: an
## `Elem`, or a part of one such as a `TableRow`.
builder_name : Str -> Try(Str, [NotABuilder])
builder_name = |line| match line.split_first(" : ") {
	Ok({ before, after }) if before.starts_with("\t") and !before.starts_with("\t\t") and after.contains("-> ") and after.ends_with("(ctx)") => Ok(before.drop_prefix("\t"))
	_ => Err(NotABuilder)
}

expect builder_name("\tbox : BoxProps, Elem(ctx) -> Elem(ctx)") == Ok("box")
expect builder_name("\ttable_row : TableRowProps(ctx), List(Elem(ctx)) -> TableRow(ctx)") == Ok("table_row")
expect builder_name("\tcheck : List(AlertButton(ctx)) -> Try(List(AlertButton(ctx)), [Empty])") == Err(NotABuilder)
expect builder_name("\t\tpage : Str -> Elem(ctx),") == Err(NotABuilder)

## The last step adds 4 times as many copies as the one before. A tenth more
## than 4 times the work is what a growth step of a spec allows too. The bytes
## may be half more, because lists grow in steps, so a copy's share of them
## differs by a fifth from page to page. Work that grows with the page would make
## it 4 times as much.
steeper : BuilderCost.Cost, BuilderCost.Cost, BuilderCost.Cost -> Bool
steeper = |few, some, many| {
	over = |of, tenths| (of(many) - of(some)) * 10 > (of(some) - of(few)) * 4 * tenths
	over(|cost| cost.allocs, 11) or over(|cost| cost.commands, 11) or over(|cost| cost.bytes, 15)
}

expect {
	page = |allocs, bytes| { allocs, bytes, commands: 0 }
	!steeper(page(32, 320), page(128, 1280), page(512, 6080))
		and steeper(page(32, 320), page(128, 1280), page(560, 5120))
		and steeper(page(32, 320), page(128, 1280), page(512, 7100))
}

each : BuilderCost.Cost, BuilderCost.Cost, U64 -> BuilderCost.Cost
each = |more, less, added| {
	one = |a, b| (a - b + added - 1) // added
	{ allocs: one(more.allocs, less.allocs), bytes: one(more.bytes, less.bytes), commands: one(more.commands, less.commands) }
}

show : BuilderCost.Cost -> Str
show = |cost| "${cost.allocs.to_str()} allocations, ${cost.bytes.to_str()} bytes and ${cost.commands.to_str()} bytes of commands"

store = Engine.store(Costs, Engine.selectable_table({ rows: one_row, selectable: |_, _| Bool.True }))

## A table draws its template once, so its row is part of what it costs.
one_row : Engine.Table(U64, U64)
one_row = Engine.Table.from_list([{ key: 1, row: 1 }]) ?? Engine.Table.empty({})

# TODO(open-top-level)
rows : Engine.SelectableTable(_, U64, U64)
rows = store.cells()

plan : {} -> Engine.QueryPlan(U64, U64, U64)
plan = |_| { keep: |_, _| Bool.True, sort: |key, _| key }

no_page = { question: {}, version: 0, total: 0, start: 0, rows: Engine.Rows.distinct([], U64.to_str) }

page_row = |_| Ui.row({ selected: Engine.const(Unselected), on_select: Engine.handle(|_| []) }, [])

change = |name, (allocs, bytes, commands), view| { name, view, most: { allocs, bytes, commands } }

case = |name, (allocs, bytes, commands), view| { name, view, most: { allocs, bytes, commands } }

## Change a page of `count` views in one turn, after one that leaves the page as
## a later turn finds it.
changed! = |region, count, view| {
	page = || Engine.state(
		10.U64,
		|look| {
			var $views = List.with_capacity(count)
			while $views.len() < count {
				$views = $views.append(view(look.signal()))
			}
			Engine.element("main", [Engine.on("next", look.update(|n| n + 1))], $views)
		},
	)
	driver = ProgramCore.driver(ProgramCore.program_store({}, |_| store, |_| page()))
	(mounted, _, _) = (driver.init)([])
	(before, _, _) = (driver.event)(mounted, [], [], 1, 0, [])
	measurement = Star.start_measure!(region)
	(_, commands, _) = (driver.event)(before, [], [], 1, 0, [])
	stats = measurement.finish!()
	{ allocs: stats.allocs, bytes: stats.requested_bytes, commands: commands.len() }
}

## Mount a page of `count` views as the host does. It counts in a `while`,
## because a loop over a range can allocate for each number.
mounted! = |region, count, view| {
	page = || {
		var $views = List.with_capacity(count)
		while $views.len() < count {
			$views = $views.append(view())
		}
		Engine.element("main", [], $views)
	}
	driver = ProgramCore.driver(ProgramCore.program_store({}, |_| store, |_| page()))
	measurement = Star.start_measure!(region)
	(_, commands, _) = (driver.init)([])
	stats = measurement.finish!()
	{ allocs: stats.allocs, bytes: stats.requested_bytes, commands: commands.len() }
}
