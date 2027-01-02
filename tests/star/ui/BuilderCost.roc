import pf.Charts
import pf.Signals
import pf.Program
import pf.ProgramCore
import pf.RowSet
import pf.SignalsUi as Ui
import star.Star
import time.ClockTime
import time.GregorianDate
import "../../../platform/SignalsUi.roc" as ui_source : Str

## What one more view of each builder costs to mount, beside what it may cost.
##
## A page is mounted with some copies of a view, with 4 times and with 16 times
## as many. The difference over the copies added is the cost of one, so what a
## page costs once is left out. A later copy must cost what an earlier one does.
## The engine holds the parts of a view in its own gate `mount-cost`, so this one
## holds what a builder makes of them.
##
## Each builder is here with every default, and then with one prop set. One that
## takes its props as a signal has only the first: an expect in `SignalsUi.roc` holds
## that it sends what the other form does. What a sheet, an alert or a popover
## shows is here shown too. The name of a case starts with that of its builder,
## and `missing` finds a builder of `SignalsUi.roc` that has none. A build of general functions, which is how an app
## ships, costs the same as a dev build.
BuilderCost := [].{

	Cost : { allocs : U64, bytes : U64, commands : U64 }

	Builder(ctx) : { name : Str, most : Cost, view : (() -> Signals.Elem(ctx)) }

	builders : List(Builder(Signals.StoreRoot(_)))
	builders = [
		case("window", (33, 5847, 499), || Ui.window({}, Ui.empty())),
		case("window frame", (35, 7524, 529), || Ui.window({ frame: Remember("a") }, Ui.empty())),
		case("window commands", (29, 7600, 640), || Ui.window({ commands: [Shortcut([Ui.command_key("k")], { on_key: Signals.handle(|_| []) })] }, Ui.empty())),
		case("windows", (2, 489, 33), || Ui.windows([])),
		case("windows_with", (2, 489, 33), || Ui.windows_with({}, [])),
		case("windows_with quit_on_last_close", (5, 933, 75), || Ui.windows_with({ quit_on_last_close: Bool.False }, [])),
		case("vstack", (2, 489, 32), || Ui.vstack({}, [])),
		case("vstack spacing", (5, 933, 60), || Ui.vstack({ spacing: 12 }, [])),
		case("vstack_s", (2, 489, 32), || Ui.vstack_s(Signals.const({}), [])),
		case("hstack", (2, 489, 32), || Ui.hstack({}, [])),
		case("hstack spacing", (5, 933, 60), || Ui.hstack({ spacing: 12 }, [])),
		case("hstack_s", (2, 489, 32), || Ui.hstack_s(Signals.const({}), [])),
		case("wrap", (5, 933, 58), || Ui.wrap({}, [])),
		case("wrap spacing_x", (7, 1399, 88), || Ui.wrap({ spacing_x: 12 }, [])),
		case("grid", (5, 933, 58), || Ui.grid({}, [])),
		case("grid spacing_x", (7, 1399, 88), || Ui.grid({ spacing_x: 12 }, [])),
		case("form", (8, 1249, 54), || Ui.form({ on_submit: Signals.handle(|_| []) }, [])),
		case("form spacing", (10, 1715, 82), || Ui.form({ on_submit: Signals.handle(|_| []), spacing: 12 }, [])),
		case("form_grid", (4, 563, 35), || Ui.form_grid({}, [])),
		case("form_grid row_spacing", (7, 975, 67), || Ui.form_grid({ row_spacing: 12 }, [])),
		case("form_row", (2, 489, 34), || Ui.form_row([])),
		case("box", (5, 921, 46), || Ui.box({}, Ui.empty())),
		case("box radius", (8, 1261, 72), || Ui.box({ radius: 4 }, Ui.empty())),
		case("box_s", (5, 921, 46), || Ui.box_s(Signals.const({}), Ui.empty())),
		case("group_box", (8, 1423, 81), || Ui.group_box({ title: "Group" }, Ui.empty())),
		case("group_box padding", (9, 1599, 114), || Ui.group_box({ title: "Group", padding: Zero }, Ui.empty())),
		case("split", (10, 2058, 122), || Ui.split({}, { primary: Ui.empty(), secondary: Ui.empty() })),
		case("split opening_primary", (12, 2466, 159), || Ui.split({ opening_primary: 200 }, { primary: Ui.empty(), secondary: Ui.empty() })),
		case("panes", (4, 869, 78), || Ui.panes({}, Ui.empty())),
		case("panes sidebar", (7, 1695, 155), || Ui.panes({ sidebar: Pane({}, Ui.empty()) }, Ui.empty())),
		case("panes background", (7, 2220, 205), || Ui.panes({ sidebar: Pane({ background: Signals.const(Solid(TextBackground)) }, Ui.empty()) }, Ui.empty())),
		case("scroll", (9, 1599, 113), || Ui.scroll({}, Ui.empty())),
		case("scroll spacing", (11, 2322, 141), || Ui.scroll({ spacing: 12 }, Ui.empty())),
		case("list", (13, 2702, 184), || Ui.list({ label: "List" }, Ui.empty())),
		case("list opening_height", (15, 3362, 220), || Ui.list({ label: "List", opening_height: 200 }, Ui.empty())),
		case("table_list", (169, 26723, 405), || Ui.table_list({ label: "Table" }, SelectOne({ table: cells.rows }), { query: Signals.const({}), plan }, |_, _| Ui.table_row({}, []))),
		case("table_list opening_height", (169, 27543, 441), || Ui.table_list({ label: "Table", opening_height: 200 }, SelectOne({ table: cells.rows }), { query: Signals.const({}), plan }, |_, _| Ui.table_row({}, []))),
		case("ordered_list", (176, 27558, 405), || Ui.ordered_list({ label: "Steps" }, SelectOne({ table: cells.steps }), { query: Signals.const({}), keep: |_| |_, _| Bool.True }, |_, _| Ui.table_row({}, []))),
		case("ordered_list opening_height", (176, 28378, 441), || Ui.ordered_list({ label: "Steps", opening_height: 200 }, SelectOne({ table: cells.steps }), { query: Signals.const({}), keep: |_| |_, _| Bool.True }, |_, _| Ui.table_row({}, []))),
		case("table_row spacing", (169, 27795, 427), || Ui.table_list({ label: "Table" }, SelectOne({ table: cells.rows }), { query: Signals.const({}), plan }, |_, _| Ui.table_row({ spacing: 12 }, []))),
		case("paged_list", (45, 10410, 378), || Ui.paged_list({ label: "Pages" }, { page: Signals.const(no_page), key: U64.to_str, on_window: Signals.handle(|_| []) }, |_| Ui.table_row({}, []))),
		case("paged_list selection", (81, 16239, 477), || Ui.paged_list({ label: "Pages" }, { page: Signals.const(no_page), key: U64.to_str, on_window: Signals.handle(|_| []), selection: SelectMany({ chosen: Signals.const(RowSet.none()), line: |id| Row(id), on_gesture: Signals.handle(|_| []) }) }, |_| Ui.table_row({}, []))),
		case("row", (15, 2267, 113), || Ui.row({ selected: Signals.const(Unselected), on_select: Signals.handle(|_| []) }, [])),
		case("row spacing", (17, 2686, 141), || Ui.row({ selected: Signals.const(Unselected), on_select: Signals.handle(|_| []), spacing: 12 }, [])),
		case("outline_row", (27, 4483, 205), || Ui.outline_row({ depth: Signals.const(0), disclosure: Signals.const(Leaf), on_disclose: Signals.handle(|_| []), selected: Signals.const(Unselected), on_select: Signals.handle(|_| []) }, [])),
		case("outline_row on_activate", (32, 4907, 231), || Ui.outline_row({ depth: Signals.const(0), disclosure: Signals.const(Leaf), on_disclose: Signals.handle(|_| []), selected: Signals.const(Unselected), on_select: Signals.handle(|_| []), on_activate: Handled(Signals.handle(|_| [])) }, [])),
		case("outline", (13, 2790, 192), || Ui.outline({ label: "Outline" }, Ui.empty())),
		case("outline opening_height", (15, 3450, 228), || Ui.outline({ label: "Outline", opening_height: 200 }, Ui.empty())),
		case("tile", (10, 1627, 86), || Ui.tile({ selected: Signals.const(Unselected), on_select: Signals.handle(|_| []) }, [])),
		case("tile on_activate", (17, 2507, 112), || Ui.tile({ selected: Signals.const(Unselected), on_select: Signals.handle(|_| []), on_activate: Handled(Signals.handle(|_| [])) }, [])),
		case("tiles", (13, 2614, 188), || Ui.tiles({ label: "Tiles", tile_size: { width: 90, height: 90 } }, Ui.empty())),
		case("tiles opening_height", (15, 2682, 224), || Ui.tiles({ label: "Tiles", tile_size: { width: 90, height: 90 }, opening_height: 200 }, Ui.empty())),
		case("table_tiles", (128, 15833, 347), || Ui.table_tiles({ label: "Tiles", tile_size: { width: 90, height: 90 } }, { table: cells.rows.rows, view: { query: Signals.const({}), plan }, tile: |_, _| Ui.tile({ selected: Signals.const(Unselected), on_select: Signals.handle(|_| []) }, []) })),
		case("table_tiles opening_height", (130, 16009, 383), || Ui.table_tiles({ label: "Tiles", tile_size: { width: 90, height: 90 }, opening_height: 200 }, { table: cells.rows.rows, view: { query: Signals.const({}), plan }, tile: |_, _| Ui.tile({ selected: Signals.const(Unselected), on_select: Signals.handle(|_| []) }, []) })),
		case("font", (3, 689, 47), || Ui.font({}, Ui.empty())),
		case("font design", (4, 853, 79), || Ui.font({ design: Signals.const(Rounded) }, Ui.empty())),
		case("text", (4, 809, 51), || Ui.text("Text", {})),
		case("selectable_text", (3, 959, 84), || Ui.selectable_text("Text", {})),
		case("text weight", (7, 1149, 80), || Ui.text("Text", { weight: Bold })),
		case("text_s", (4, 809, 51), || Ui.text_s("Text", Signals.const({}))),
		case("editable_text", (12, 2059, 119), || Ui.editable_text("Text", { on_commit: Signals.handle(|_| []) })),
		case("editable_text align", (14, 2406, 154), || Ui.editable_text("Text", { on_commit: Signals.handle(|_| []), align: Center })),
		case("status_text", (5, 901, 65), || Ui.status_text("Saved", {})),
		case("status_text announcement", (7, 1351, 105), || Ui.status_text("Saved", { announcement: Assertive })),
		case("announce", (12, 1679, 115), || Ui.announce(Signals.const({ seq: 0, text: "" }))),
		case("alert", (29, 4351, 34), || Ui.alert("Alert", { presentation: Signals.const(Dismissed), buttons: [{ title: "Close", on_press: Signals.handle(|_| []) }] })),
		case("alert shown", (32, 5426, 153), || Ui.alert("Alert", { presentation: Signals.const(Presented), buttons: [{ title: "Close", on_press: Signals.handle(|_| []) }] })),
		case("alert style", (30, 4439, 34), || Ui.alert("Alert", { presentation: Signals.const(Dismissed), buttons: [{ title: "Close", on_press: Signals.handle(|_| []) }], style: Critical })),
		case("sheet", (23, 3526, 34), || Ui.sheet({ presentation: Signals.const(Dismissed), on_cancel: Signals.handle(|_| []) }, Ui.empty())),
		case("sheet shown", (27, 4424, 113), || Ui.sheet({ presentation: Signals.const(Presented), on_cancel: Signals.handle(|_| []) }, Ui.empty())),
		case("sheet label", (23, 3526, 34), || Ui.sheet({ presentation: Signals.const(Dismissed), on_cancel: Signals.handle(|_| []), label: "Sheet" }, Ui.empty())),
		case("button", (10, 1650, 78), || Ui.button("Button", { on_press: Signals.handle(|_| []) })),
		case("button size", (12, 2100, 106), || Ui.button("Button", { on_press: Signals.handle(|_| []), size: Small })),
		case("link", (10, 1650, 74), || Ui.link("Link", { on_press: Signals.handle(|_| []) })),
		case("link size", (12, 2100, 102), || Ui.link("Link", { on_press: Signals.handle(|_| []), size: Small })),
		case("submit_button", (9, 1599, 108), || Ui.submit_button("Save", {})),
		case("submit_button size", (11, 2322, 136), || Ui.submit_button("Save", { size: Small })),
		case("text_field", (23, 4043, 148), || Ui.text_field("", { label: "Field", on_input: Signals.handle(|_| []) })),
		case("text_field placeholder", (25, 4291, 182), || Ui.text_field("", { label: "Field", on_input: Signals.handle(|_| []), placeholder: "Name" })),
		case("token_field", (17, 2526, 157), || Ui.token_field(Signals.const([]), { label: "Tokens", on_change: Signals.handle(|_| []) })),
		case("token_field placeholder", (19, 3067, 191), || Ui.token_field(Signals.const([]), { label: "Tokens", on_change: Signals.handle(|_| []), placeholder: "Name" })),
		case("caret_field", (39, 5968, 202), || Ui.caret_field(Signals.const({ text: "", selection: { start: 0, end: 0 } }), { label: "Field", on_edit: Signals.handle(|_| []), on_select: Signals.handle(|_| []) })),
		case("caret_field placeholder", (41, 6108, 236), || Ui.caret_field(Signals.const({ text: "", selection: { start: 0, end: 0 } }), { label: "Field", on_edit: Signals.handle(|_| []), on_select: Signals.handle(|_| []), placeholder: "Name" })),
		case("secure_field", (23, 4043, 151), || Ui.secure_field("", { label: "Secret", on_input: Signals.handle(|_| []) })),
		case("secure_field placeholder", (25, 4656, 185), || Ui.secure_field("", { label: "Secret", on_input: Signals.handle(|_| []), placeholder: "Name" })),
		case("search_field", (23, 4043, 151), || Ui.search_field("", { label: "Search", on_input: Signals.handle(|_| []) })),
		case("search_field placeholder", (25, 4656, 185), || Ui.search_field("", { label: "Search", on_input: Signals.handle(|_| []), placeholder: "Name" })),
		case("combo_box", (25, 4291, 177), || Ui.combo_box("", { label: "Combo", suggestions: Signals.const([]), on_input: Signals.handle(|_| []) })),
		case("combo_box placeholder", (27, 5496, 211), || Ui.combo_box("", { label: "Combo", suggestions: Signals.const([]), on_input: Signals.handle(|_| []), placeholder: "Name" })),
		case("text_area", (25, 4656, 187), || Ui.text_area("", { label: "Area", on_input: Signals.handle(|_| []) })),
		case("text_area design", (27, 5388, 257), || Ui.text_area("", { label: "Area", on_input: Signals.handle(|_| []), design: Monospaced })),
		case("text_area substitutions", (27, 5388, 222), || Ui.text_area("", { label: "Area", on_input: Signals.handle(|_| []), substitutions: Off })),
		case("checkbox", (12, 1827, 118), || Ui.checkbox("Check", { checked: Signals.const(Bool.False), on_change: Signals.handle(|_| []) })),
		case("checkbox size", (14, 2622, 146), || Ui.checkbox("Check", { checked: Signals.const(Bool.False), on_change: Signals.handle(|_| []), size: Small })),
		case("toggle_switch", (12, 1971, 117), || Ui.toggle_switch("Switch", { checked: Signals.const(Bool.False), on_change: Signals.handle(|_| []) })),
		case("toggle_switch size", (14, 2318, 145), || Ui.toggle_switch("Switch", { checked: Signals.const(Bool.False), on_change: Signals.handle(|_| []), size: Small })),
		case("aggregate_checkbox", (12, 1827, 116), || Ui.aggregate_checkbox("All", { state: Signals.const(Mixed), on_change: Signals.handle(|_| []) })),
		case("aggregate_checkbox size", (14, 2622, 144), || Ui.aggregate_checkbox("All", { state: Signals.const(Mixed), on_change: Signals.handle(|_| []), size: Small })),
		case("disclosure", (32, 5904, 268), || Ui.disclosure({ title: "More", expanded: Signals.const(Bool.False), on_toggle: Signals.handle(|_| []) }, || Ui.empty())),
		case("disclosure spacing", (38, 6816, 324), || Ui.disclosure({ title: "More", expanded: Signals.const(Bool.False), on_toggle: Signals.handle(|_| []), spacing: 12 }, || Ui.empty())),
		case("slider", (22, 3443, 192), || Ui.slider(Signals.const(0), { label: "Slider", range: Signals.const({ min: 0, max: 9 }), on_input: Signals.handle(|_| []) })),
		case("slider size", (24, 3511, 220), || Ui.slider(Signals.const(0), { label: "Slider", range: Signals.const({ min: 0, max: 9 }), on_input: Signals.handle(|_| []), size: Small })),
		case("stepper", (20, 2902, 159), || Ui.stepper(Signals.const(0), { label: "Stepper", range: Signals.const({ min: 0, max: 9 }), on_change: Signals.handle(|_| []) })),
		case("stepper step", (22, 3443, 183), || Ui.stepper(Signals.const(0), { label: "Stepper", range: Signals.const({ min: 0, max: 9 }), on_change: Signals.handle(|_| []), step: Signals.const(2) })),
		case("level_indicator", (12, 2202, 131), || Ui.level_indicator(Signals.const(0), { label: "Level", range: Signals.const({ min: 0, max: 9 }) })),
		case("level_indicator size", (14, 2306, 159), || Ui.level_indicator(Signals.const(0), { label: "Level", range: Signals.const({ min: 0, max: 9 }), size: Small })),
		case("color_well", (15, 2179, 119), || Ui.color_well(Signals.const(0), { label: "Color", on_change: Signals.handle(|_| []) })),
		case("color_well size", (17, 2526, 147), || Ui.color_well(Signals.const(0), { label: "Color", on_change: Signals.handle(|_| []), size: Small })),
		case("date_picker", (30, 3608, 123), || Ui.date_picker(Signals.const(GregorianDate.parse("2026-01-01") ?? crash "Not a date"), { label: "Date", on_change: Signals.handle(|_| []) })),
		case("date_picker size", (32, 3712, 151), || Ui.date_picker(Signals.const(GregorianDate.parse("2026-01-01") ?? crash "Not a date"), { label: "Date", on_change: Signals.handle(|_| []), size: Small })),
		case("time_picker", (22, 2555, 121), || Ui.time_picker(Signals.const(ClockTime.parse("09:00:00") ?? crash "Not a time"), { label: "Time", on_change: Signals.handle(|_| []) })),
		case("time_picker precision", (24, 2902, 156), || Ui.time_picker(Signals.const(ClockTime.parse("09:00:00") ?? crash "Not a time"), { label: "Time", on_change: Signals.handle(|_| []), precision: Seconds })),
		case("dropdown", (14, 2102, 142), || Ui.dropdown("A", { label: "Choice", choices: Signals.const(Ui.choices(["A"])), on_change: Signals.handle(|_| []) })),
		case("dropdown size", (14, 2030, 170), || Ui.dropdown("A", { label: "Choice", choices: Signals.const(Ui.choices(["A"])), on_change: Signals.handle(|_| []), size: Small })),
		case("segmented", (14, 2102, 143), || Ui.segmented("A", { label: "Choice", choices: Signals.const(Ui.choices(["A"])), on_change: Signals.handle(|_| []) })),
		case("segmented size", (14, 2030, 171), || Ui.segmented("A", { label: "Choice", choices: Signals.const(Ui.choices(["A"])), on_change: Signals.handle(|_| []), size: Small })),
		case("radio_group", (14, 2030, 145), || Ui.radio_group("A", { label: "Choice", choices: Signals.const(Ui.choices(["A"])), on_change: Signals.handle(|_| []) })),
		case("radio_group size", (14, 2030, 173), || Ui.radio_group("A", { label: "Choice", choices: Signals.const(Ui.choices(["A"])), on_change: Signals.handle(|_| []), size: Small })),
		case("tabs", (30, 7012, 414), || Ui.tabs("A", { label: "Tabs", choices: Ui.choices(["A"]), on_change: Signals.handle(|_| []), page: |_| Ui.empty() })),
		case("tabs spacing", (30, 7012, 414), || Ui.tabs("A", { label: "Tabs", choices: Ui.choices(["A"]), on_change: Signals.handle(|_| []), page: |_| Ui.empty(), spacing: 12 })),
		case("image", (5, 901, 65), || Ui.image("star.fill", {})),
		case("image color", (7, 1399, 95), || Ui.image("star.fill", { color: Orange })),
		case("image weight", (9, 1615, 101), || Ui.image("star.fill", { weight: Bold })),
		case("image rendering", (9, 1615, 110), || Ui.image("star.fill", { rendering: Hierarchical })),
		case("image_s", (5, 901, 65), || Ui.image_s("star.fill", Signals.const({}))),
		case("asset_image", (5, 901, 66), || Ui.asset_image("a.png", { description: Decorative })),
		case("asset_image scaling", (7, 1351, 99), || Ui.asset_image("a.png", { description: Decorative, scaling: Stretch })),
		case("asset_image_s", (5, 901, 66), || Ui.asset_image_s("a.png", Signals.const({ description: Decorative }))),
		case("file_image", (17, 2794, 59), || Ui.file_image(Signals.const(NoFile), { description: Signals.const(Decorative) })),
		case("file_image scaling", (17, 3084, 92), || Ui.file_image(Signals.const(NoFile), { description: Signals.const(Decorative), scaling: Stretch })),
		case("file_image varying", (12, 3774, 59), || Ui.file_image(cells.rows.rows.signal().map(|_| NoFile), { description: Signals.const(Decorative) })),
		case("dock_tile", (8, 1367, 94), || Ui.dock_tile({})),
		case("dock_tile badge", (9, 1359, 96), || Ui.dock_tile({ badge: Signals.const(Badge("1")) })),
		case("progress_bar", (9, 1826, 133), || Ui.progress_bar(Signals.const(Idle), { label: "Bar" })),
		case("progress_bar size", (11, 1930, 161), || Ui.progress_bar(Signals.const(Idle), { label: "Bar", size: Small })),
		case("progress_spinner", (7, 1407, 104), || Ui.progress_spinner(Signals.const(Indeterminate), { label: "Spinner" })),
		case("progress_spinner size", (9, 1826, 132), || Ui.progress_spinner(Signals.const(Indeterminate), { label: "Spinner", size: Small })),
		case("shortcut", (22, 3411, 79), || Ui.shortcut([Ui.plain_key("a")], { on_key: Signals.handle(|_| []) })),
		case("edit_command", (6, 1275, 92), || Ui.edit_command(Undo, { on_run: Signals.handle(|_| []) })),
		case("edit_command title", (6, 1774, 125), || Ui.edit_command(Undo, { on_run: Signals.handle(|_| []), title: Titled("Undo Move") })),
		case("menu_action", (10, 1699, 87), || Ui.menu_action({ title: "Open", on_run: Signals.handle(|_| []) })),
		case("menu_action key", (30, 4747, 132), || Ui.menu_action({ title: "Open", on_run: Signals.handle(|_| []), key: Key(Ui.command_key("o")) })),
		case("menu_toggle", (15, 2035, 118), || Ui.menu_toggle("Show", { checked: Signals.const(Bool.False), on_toggle: Signals.handle(|_| []) })),
		case("menu_toggle key", (35, 5579, 163), || Ui.menu_toggle("Show", { checked: Signals.const(Bool.False), on_toggle: Signals.handle(|_| []), key: Key(Ui.command_key("s")) })),
		case("menu", (5, 933, 58), || Ui.menu("Menu", [])),
		case("menu_separator", (2, 561, 40), || Ui.menu_separator()),
		case("context_menu", (3, 1015, 85), || Ui.context_menu([], Ui.empty())),
		case("menu_button", (4, 975, 95), || Ui.menu_button("Menu", { items: [] })),
		case("menu_button icon", (4, 1330, 129), || Ui.menu_button("Menu", { items: [], icon: Symbol("plus") })),
		case("status_item", (5, 1806, 207), || Ui.status_item("Item", { icon: Signals.const(Symbol("star")) }, Menu([]))),
		case("status_item press", (7, 2771, 201), || Ui.status_item("Item", { icon: Signals.const(Symbol("star")) }, Press(Signals.handle(|_| [])))),
		case("menu_bar", (33, 4640, 377), || Ui.menu_bar({}, [])),
		case("menu_bar view", (36, 5687, 417), || Ui.menu_bar({ view: [Ui.menu_separator()] }, [])),
		case("toolbar", (2, 489, 33), || Ui.toolbar({}, [])),
		case("toolbar style", (5, 901, 64), || Ui.toolbar({ style: Unified }, [])),
		case("toolbar_button", (12, 1827, 116), || Ui.toolbar_button({ title: "Open", on_run: Signals.handle(|_| []) }, { key: "open" })),
		case("toolbar_button icon", (14, 2622, 150), || Ui.toolbar_button({ title: "Open", on_run: Signals.handle(|_| []), icon: Symbol("plus") }, { key: "open" })),
		case("toolbar_menu", (13, 1962, 150), || Ui.toolbar_menu("More", { key: "more", items: [] })),
		case("toolbar_menu icon", (15, 2806, 184), || Ui.toolbar_menu("More", { key: "more", items: [], icon: Symbol("plus") })),
		case("toolbar_search", (15, 3499, 152), || Ui.toolbar_search("", { label: "Notes", on_input: Signals.handle(|_| []) })),
		case("toolbar_search placeholder", (15, 2952, 116), || Ui.toolbar_search("", { label: "Notes", on_input: Signals.handle(|_| []), placeholder: "" })),
		case("toolbar_space", (2, 561, 39), || Ui.toolbar_space()),
		case("toolbar_flexible_space", (2, 561, 48), || Ui.toolbar_flexible_space()),
		case("toolbar_toggle_sidebar", (1, 473, 48), || Ui.toolbar_toggle_sidebar()),
		case("toolbar_sidebar_separator", (1, 473, 51), || Ui.toolbar_sidebar_separator()),
		case("toolbar_toggle_inspector", (1, 473, 50), || Ui.toolbar_toggle_inspector()),
		case("toolbar_inspector_separator", (1, 473, 53), || Ui.toolbar_inspector_separator()),
		case("file_button", (12, 1932, 82), || Ui.file_button("File", { on_files: Signals.handle(|_| []) })),
		case("file_button size", (14, 2220, 110), || Ui.file_button("File", { on_files: Signals.handle(|_| []), size: Small })),
		case("drop_zone", (15, 2332, 102), || Ui.drop_zone({ on_drop: Signals.handle(|_| []) }, Ui.empty())),
		case("drop_zone radius", (17, 3055, 128), || Ui.drop_zone({ on_drop: Signals.handle(|_| []), radius: 4 }, Ui.empty())),
		case("drop_zone outline", (17, 3055, 142), || Ui.drop_zone({ on_drop: Signals.handle(|_| []), outline: WhileDragging }, Ui.empty())),
		case("drag_source", (15, 1994, 114), || Ui.drag_source({ name: Signals.const("Out.txt"), on_drop: Signals.handle(|_| []) }, Ui.empty())),
		case("paste_files", (9, 1257, 60), || Ui.paste_files({ on_files: Signals.handle(|_| []) })),
		case("paste_files pictures", (9, 1547, 95), || Ui.paste_files({ on_files: Signals.handle(|_| []), pictures: Take })),
		case("paste_text", (15, 2043, 89), || Ui.paste_text({ on_text: Signals.handle(|_| []) })),
		case("hover", (13, 1858, 71), || Ui.hover({ on_hover: Signals.handle(|_| []) }, Ui.empty())),
		case("tooltip", (7, 1149, 77), || Ui.tooltip("Help", Ui.empty())),
		case("popover", (34, 5714, 220), || Ui.popover({ presentation: Signals.const(Dismissed), on_dismiss: Signals.handle(|_| []), label: "Popover", content: || Ui.text("Shown", {}) }, Ui.empty())),
		case("popover shown", (34, 6049, 255), || Ui.popover({ presentation: Signals.const(Presented), on_dismiss: Signals.handle(|_| []), label: "Popover", content: || Ui.text("Shown", {}) }, Ui.empty())),
		case("popover edge", (36, 6338, 248), || Ui.popover({ presentation: Signals.const(Dismissed), on_dismiss: Signals.handle(|_| []), label: "Popover", content: || Ui.text("Shown", {}), edge: Above }, Ui.empty())),
		case("surface", (14, 2418, 143), || Ui.surface(Signals.const([]), { description: Decorative })),
		case("surface pointer", (12, 2758, 176), || Ui.surface(Signals.const([]), { description: Decorative, on_pointer: Handled(Signals.handle(|_| [])) })),
		case("surface size", (12, 2758, 176), || Ui.surface(Signals.const([]), { description: Decorative, on_size: Handled(Signals.handle(|_| [])) })),
		case("surface hover", (12, 2758, 176), || Ui.surface(Signals.const([]), { description: Decorative, on_hover: Handled(Signals.handle(|_| [])) })),
		case("surface squeeze", (16, 3114, 175), || Ui.surface(Signals.const([]), { description: Decorative, squeeze: Resist })),
		case("charts view", (125, 21862, 446), || Charts.signals_view(Signals.const(Charts.bars({ label: "Chart", categories: [], series: [] }) ?? crash "A chart can be empty."), {})),
		case("overlay", (9, 1639, 95), || Ui.overlay({}, Ui.empty(), Ui.empty())),
		case("overlay vertical", (11, 2170, 125), || Ui.overlay({ vertical: Top }, Ui.empty(), Ui.empty())),
		case("divider", (2, 489, 33), || Ui.divider()),
		case("spacer", (2, 489, 32), || Ui.spacer()),
		case("empty", (1, 446, 17), || Ui.empty()),
	]

	## What a view costs when one of its props changes: a builder that takes them
	## as one signal, on a page with a state that all of its copies read. The
	## name of a case starts with that of its builder, and ends with the prop.
	Change(ctx) : { name : Str, most : Cost, view : (Signals.Signal(ctx, U64) -> Signals.Elem(ctx)) }

	changes : List(Change(Signals.In(Signals.StoreRoot(_), U64)))
	changes = [
		change("vstack_s spacing", (3, 3030, 28), |n| Ui.vstack_s(n.map(|k| { spacing: k.to_u32_wrap() }), [])),
		change("hstack_s spacing", (3, 3030, 28), |n| Ui.hstack_s(n.map(|k| { spacing: k.to_u32_wrap() }), [])),
		change("box_s radius", (3, 4878, 27), |n| Ui.box_s(n.map(|k| { radius: k.to_u32_wrap() }), Ui.empty())),
		change("text_s size", (3, 5326, 30), |n| Ui.text_s("Text", n.map(|k| { size: Fixed(k.to_u32_wrap()) }))),
		change("selectable_text value", (1, 625, 13), |n| Ui.selectable_text(n.map(|k| if (k % 2 == 0) "Text" else "Next"), {})),
		change("image_s width", (3, 3009, 32), |n| Ui.image_s("star.fill", n.map(|k| { width: Fixed(k.to_u32_wrap()) }))),
		change("asset_image_s width", (3, 2593, 32), |n| Ui.asset_image_s("a.png", n.map(|k| { description: Decorative, width: Fixed(k.to_u32_wrap()) }))),
	]

	## The builders of `SignalsUi.roc` that no case mounts, and those with `_s` forms
	## that no case changes.
	missing : List(Builder(_)), List(Change(_)) -> List(Str)
	missing = |judged, changed| {
		first_word = |name| name.split_on(" ").first() ?? name
		mounts = judged.map(|{ name, .. }| first_word(name))
		turns = changed.map(|{ name, .. }| first_word(name))
		ui_source.split_on("\n").keep_oks(builder_name).drop_if(|name| mounts.contains(name) and (turns.contains(name) or !name.ends_with("_s")))
	}

	## The changes that cost more than they may, each with its cost.
	over_changed! : List(Change(Signals.In(Signals.StoreRoot(_), U64))) => List(Str)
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
	over! : List(Builder(Signals.StoreRoot(_))) => List(Str)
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

store = Signals.store(
	Costs,
	{
		rows: Signals.selectable_table({ rows: one_row, selectable: |_, _| Bool.True }),
		steps: Signals.selectable_ordered_table({ rows: Signals.OrderedTable.from_list([{ key: 1, row: 1 }]) ?? crash "one step", selectable: |_, _| Bool.True }),
	}.Signals.Cells,
)

## A table draws its template once, so its row is part of what it costs.
one_row : Signals.Table(U64, U64)
one_row = Signals.Table.from_list([{ key: 1, row: 1 }]) ?? Signals.Table.empty({})

# TODO(open-top-level)
cells : { rows : Signals.SelectableTable(_, U64, U64), steps : Signals.SelectableOrderedTable(_, U64, U64) }
cells = store.cells()

plan : {} -> Signals.QueryPlan(U64, U64, U64)
plan = |_| { keep: |_, _| Bool.True, sort: |key, _| key }

no_page = { question: {}, version: 0, total: 0, start: 0, rows: [] }

change = |name, (allocs, bytes, commands), view| { name, view, most: { allocs, bytes, commands } }

case = |name, (allocs, bytes, commands), view| { name, view, most: { allocs, bytes, commands } }

## Change a page of `count` views in one turn, after one that leaves the page as
## a later turn finds it.
changed! = |region, count, view| {
	page = || Signals.state(
		10.U64,
		|look| {
			var $views = List.with_capacity(count)
			while $views.len() < count {
				$views = $views.append(view(look.signal()))
			}
			Signals.element("main", [Signals.on("next", look.update(|n| n + 1))], $views)
		},
	)
	driver = Program.driver(ProgramCore.program_store({}, |_| store, |_| page()))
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
		Signals.element("main", [], $views)
	}
	driver = Program.driver(ProgramCore.program_store({}, |_| store, |_| page()))
	measurement = Star.start_measure!(region)
	(_, commands, _) = (driver.init)([])
	stats = measurement.finish!()
	{ allocs: stats.allocs, bytes: stats.requested_bytes, commands: commands.len() }
}
