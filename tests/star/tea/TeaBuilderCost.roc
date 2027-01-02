import pf.Charts
import pf.Program
import pf.RowSet
import pf.Tea
import pf.TeaUi as Ui
import star.Star
import time.ClockTime
import time.GregorianDate
import "../../../platform/TeaUi.roc" as ui_source : Str

## What one more view of each `TeaUi` builder costs to mount and to diff, beside what it may cost.
##
## A page is mounted with some copies of a view, with 4 times and with 16 times
## as many. The difference over the copies added is the cost of one, so what a
## page costs once is left out. A later copy must cost what an earlier one does.
##
## Each builder is here with every default, and then with one prop set. What a
## sheet, an alert or a popover shows is here shown too. The name of a case
## starts with that of its builder, and `missing` finds a builder of `TeaUi.roc`
## that has none. `diffs` checks unchanged diffing (must emit 0 command bytes)
## and single-prop diffing (must emit only the changed attribute or text bytes).
TeaBuilderCost := [].{

	Msg : [Noop, Next]

	Cost : { allocs : U64, bytes : U64, commands : U64 }

	Builder : { name : Str, most : Cost, view : (() -> Ui.View(Msg)) }

	builders : List(Builder)
	builders = [
		case("window", (7, 4127, 499), || Ui.window({}, Ui.empty())),
		case("window frame", (7, 5542, 529), || Ui.window({ frame: Remember("a") }, Ui.empty())),
		case("window commands", (22, 6255, 578), || Ui.window({ commands: [Shortcut([Ui.command_key("k")], { on_key: Noop })] }, Ui.empty())),
		case("windows", (4, 1086, 33), || Ui.windows([])),
		case("windows_with", (4, 1086, 33), || Ui.windows_with({}, [])),
		case("windows_with quit_on_last_close", (5, 1359, 75), || Ui.windows_with({ quit_on_last_close: Bool.False }, [])),
		case("vstack", (4, 1086, 32), || Ui.vstack({}, [])),
		case("vstack spacing", (5, 1359, 60), || Ui.vstack({ spacing: 12 }, [])),
		case("hstack", (4, 1086, 32), || Ui.hstack({}, [])),
		case("hstack spacing", (5, 1359, 60), || Ui.hstack({ spacing: 12 }, [])),
		case("wrap", (5, 1359, 58), || Ui.wrap({}, [])),
		case("wrap spacing_x", (5, 1630, 88), || Ui.wrap({ spacing_x: 12 }, [])),
		case("grid", (5, 1359, 58), || Ui.grid({}, [])),
		case("grid spacing_x", (5, 1630, 88), || Ui.grid({ spacing_x: 12 }, [])),
		case("form", (9, 1901, 54), || Ui.form({ on_submit: Handled(Noop) }, [])),
		case("form spacing", (11, 2118, 82), || Ui.form({ on_submit: Handled(Noop), spacing: 12 }, [])),
		case("form_grid", (6, 1169, 35), || Ui.form_grid({}, [])),
		case("form_grid row_spacing", (7, 1406, 67), || Ui.form_grid({ row_spacing: 12 }, [])),
		case("form_row", (4, 1086, 34), || Ui.form_row([])),
		case("box", (7, 1767, 46), || Ui.box({}, Ui.empty())),
		case("box radius", (8, 1924, 72), || Ui.box({ radius: 4 }, Ui.empty())),
		case("group_box", (8, 2105, 81), || Ui.group_box({ title: "Group" }, Ui.empty())),
		case("group_box padding", (7, 2051, 114), || Ui.group_box({ title: "Group", padding: Zero }, Ui.empty())),
		case("split", (7, 2762, 122), || Ui.split({}, { primary: Ui.empty(), secondary: Ui.empty() })),
		case("split opening_primary", (7, 2915, 159), || Ui.split({ opening_primary: 200 }, { primary: Ui.empty(), secondary: Ui.empty() })),
		case("panes", (12, 2578, 78), || Ui.panes({}, Ui.empty())),
		case("panes sidebar", (18, 4492, 155), || Ui.panes({ sidebar: Pane({}, Ui.empty()) }, Ui.empty())),
		case("panes background", (18, 5025, 205), || Ui.panes({ sidebar: Pane({ background: Solid(TextBackground) }, Ui.empty()) }, Ui.empty())),
		case("scroll", (7, 2051, 113), || Ui.scroll({}, Ui.empty())),
		case("scroll spacing", (7, 2556, 141), || Ui.scroll({ spacing: 12 }, Ui.empty())),
		case("list", (5, 1929, 167), || Ui.list({ label: "List" }, [])),
		case("list opening_height", (5, 2785, 203), || Ui.list({ label: "List", opening_height: 200 }, [])),
		case("paged_list", (17, 4813, 293), || Ui.paged_list({ label: "Pages" }, { page: no_page, key: U64.to_str, on_window: |_| Noop }, |_| Ui.text("", {}))),
		case("paged_list selection", (21, 5980, 352), || Ui.paged_list({ label: "Pages" }, { page: no_page, key: U64.to_str, on_window: |_| Noop, selection: SelectMany({ chosen: RowSet.none(), line: |id| Row(id), on_gesture: |_| Noop }) }, |_| Ui.text("", {}))),
		case("row", (11, 2190, 113), || Ui.row({ selected: Unselected, on_select: Handled(Noop) }, [])),
		case("row spacing", (11, 2695, 141), || Ui.row({ selected: Unselected, on_select: Handled(Noop), spacing: 12 }, [])),
		case("outline_row", (12, 3842, 205), || Ui.outline_row({ depth: 0, disclosure: Leaf, on_disclose: |_| Noop, selected: Unselected, on_select: Handled(Noop) }, [])),
		case("outline_row on_activate", (12, 4164, 231), || Ui.outline_row({ depth: 0, disclosure: Leaf, on_disclose: |_| Noop, selected: Unselected, on_select: Handled(Noop), on_activate: Handled(Noop) }, [])),
		case("outline", (5, 2001, 175), || Ui.outline({ label: "Outline" }, [])),
		case("outline opening_height", (5, 2857, 211), || Ui.outline({ label: "Outline", opening_height: 200 }, [])),
		case("tile", (11, 2118, 86), || Ui.tile({ selected: Unselected, on_select: Handled(Noop) }, [])),
		case("tile on_activate", (11, 2650, 112), || Ui.tile({ selected: Unselected, on_select: Handled(Noop), on_activate: Handled(Noop) }, [])),
		case("tiles", (5, 2001, 171), || Ui.tiles({ label: "Tiles", tile_size: { width: 90, height: 90 } }, [])),
		case("tiles opening_height", (5, 2857, 207), || Ui.tiles({ label: "Tiles", tile_size: { width: 90, height: 90 }, opening_height: 200 }, [])),
		case("font", (6, 1641, 47), || Ui.font({}, Ui.empty())),
		case("font design", (7, 1798, 79), || Ui.font({ design: Rounded }, Ui.empty())),
		case("text", (6, 1641, 51), || Ui.text("Text", {})),
		case("selectable_text", (2, 1367, 84), || Ui.selectable_text("Text", {})),
		case("text weight", (7, 1798, 80), || Ui.text("Text", { weight: Bold })),
		case("editable_text", (11, 2190, 119), || Ui.editable_text("Text", { on_commit: |_| Noop })),
		case("editable_text align", (11, 2615, 154), || Ui.editable_text("Text", { on_commit: |_| Noop, align: Center })),
		case("status_text", (5, 1323, 65), || Ui.status_text("Saved", {})),
		case("status_text announcement", (5, 1576, 105), || Ui.status_text("Saved", { announcement: Assertive })),
		case("announce", (5, 1558, 115), || Ui.announce({ seq: 0, text: "" })),
		case("alert", (3, 743, 17), || Ui.alert("Alert", { presentation: Dismissed, buttons: [{ title: "Close", on_press: Noop }] })),
		case("alert shown", (21, 4560, 136), || Ui.alert("Alert", { presentation: Presented, buttons: [{ title: "Close", on_press: Noop }] })),
		case("alert style", (3, 743, 17), || Ui.alert("Alert", { presentation: Dismissed, buttons: [{ title: "Close", on_press: Noop }], style: Critical })),
		case("sheet", (0, 679, 17), || Ui.sheet({ presentation: Dismissed, on_cancel: Handled(Noop) }, Ui.empty())),
		case("sheet shown", (13, 2540, 96), || Ui.sheet({ presentation: Presented, on_cancel: Handled(Noop) }, Ui.empty())),
		case("sheet label", (0, 679, 17), || Ui.sheet({ presentation: Dismissed, on_cancel: Handled(Noop), label: "Sheet" }, Ui.empty())),
		case("button", (12, 2340, 78), || Ui.button("Button", { on_press: Noop })),
		case("button size", (13, 2540, 106), || Ui.button("Button", { on_press: Noop, size: Small })),
		case("link", (12, 2340, 74), || Ui.link("Link", { on_press: Noop })),
		case("link size", (13, 2540, 102), || Ui.link("Link", { on_press: Noop, size: Small })),
		case("submit_button", (7, 1980, 108), || Ui.submit_button("Save", {})),
		case("submit_button size", (7, 2485, 136), || Ui.submit_button("Save", { size: Small })),
		case("text_field", (11, 2417, 148), || Ui.text_field("", { label: "Field", on_input: |_| Noop })),
		case("text_field placeholder", (11, 2417, 182), || Ui.text_field("", { label: "Field", on_input: |_| Noop, placeholder: "Name" })),
		case("token_field", (12, 2489, 157), || Ui.token_field([], { label: "Tokens", on_change: |_| Noop })),
		case("token_field placeholder", (12, 2898, 191), || Ui.token_field([], { label: "Tokens", on_change: |_| Noop, placeholder: "Name" })),
		case("caret_field", (13, 3537, 202), || Ui.caret_field({ text: "", selection: { start: 0, end: 0 } }, { label: "Field", on_edit: |_| Noop, on_select: |_| Noop })),
		case("caret_field placeholder", (13, 3417, 236), || Ui.caret_field({ text: "", selection: { start: 0, end: 0 } }, { label: "Field", on_edit: |_| Noop, on_select: |_| Noop, placeholder: "Name" })),
		case("secure_field", (11, 2417, 151), || Ui.secure_field("", { label: "Secret", on_input: |_| Noop })),
		case("secure_field placeholder", (11, 2826, 185), || Ui.secure_field("", { label: "Secret", on_input: |_| Noop, placeholder: "Name" })),
		case("search_field", (11, 2417, 151), || Ui.search_field("", { label: "Search", on_input: |_| Noop })),
		case("search_field placeholder", (11, 2826, 185), || Ui.search_field("", { label: "Search", on_input: |_| Noop, placeholder: "Name" })),
		case("combo_box", (11, 2417, 177), || Ui.combo_box("", { label: "Combo", suggestions: [], on_input: |_| Noop })),
		case("combo_box placeholder", (11, 3274, 211), || Ui.combo_box("", { label: "Combo", suggestions: [], on_input: |_| Noop, placeholder: "Name" })),
		case("text_area", (11, 2826, 187), || Ui.text_area("", { label: "Area", on_input: |_| Noop })),
		case("text_area design", (11, 3153, 257), || Ui.text_area("", { label: "Area", on_input: |_| Noop, design: Monospaced })),
		case("text_area substitutions", (11, 3153, 222), || Ui.text_area("", { label: "Area", on_input: |_| Noop, substitutions: Off })),
		case("checkbox", (11, 2118, 118), || Ui.checkbox("Check", { checked: Bool.False, on_change: |_| Noop })),
		case("checkbox size", (11, 2543, 146), || Ui.checkbox("Check", { checked: Bool.False, on_change: |_| Noop, size: Small })),
		case("toggle_switch", (11, 2226, 117), || Ui.toggle_switch("Switch", { checked: Bool.False, on_change: |_| Noop })),
		case("toggle_switch size", (11, 2417, 145), || Ui.toggle_switch("Switch", { checked: Bool.False, on_change: |_| Noop, size: Small })),
		case("aggregate_checkbox", (11, 2118, 116), || Ui.aggregate_checkbox("All", { state: Mixed, on_change: |_| Noop })),
		case("aggregate_checkbox size", (11, 2543, 144), || Ui.aggregate_checkbox("All", { state: Mixed, on_change: |_| Noop, size: Small })),
		case("disclosure", (27, 6029, 251), || Ui.disclosure({ title: "More", expanded: Bool.False, on_toggle: |_| Noop }, || Ui.empty())),
		case("disclosure spacing", (30, 6784, 307), || Ui.disclosure({ title: "More", expanded: Bool.False, on_toggle: |_| Noop, spacing: 12 }, || Ui.empty())),
		case("slider", (12, 2543, 173), || Ui.slider(0, { label: "Slider", range: { min: 0, max: 9 }, on_input: |_| Noop })),
		case("slider size", (12, 2952, 201), || Ui.slider(0, { label: "Slider", range: { min: 0, max: 9 }, on_input: |_| Noop, size: Small })),
		case("stepper", (12, 2624, 140), || Ui.stepper(0, { label: "Stepper", range: { min: 0, max: 9 }, on_change: |_| Noop })),
		case("stepper step", (12, 2543, 164), || Ui.stepper(0, { label: "Stepper", range: { min: 0, max: 9 }, on_change: |_| Noop, step: 2 })),
		case("level_indicator", (5, 1666, 112), || Ui.level_indicator(0, { label: "Level", range: { min: 0, max: 9 } })),
		case("level_indicator size", (5, 1938, 140), || Ui.level_indicator(0, { label: "Level", range: { min: 0, max: 9 }, size: Small })),
		case("color_well", (12, 2298, 119), || Ui.color_well(0, { label: "Color", on_change: |_| Noop })),
		case("color_well size", (12, 2489, 147), || Ui.color_well(0, { label: "Color", on_change: |_| Noop, size: Small })),
		case("date_picker", (27, 3878, 123), || Ui.date_picker(sample_date, { label: "Date", on_change: |_| Noop })),
		case("date_picker size", (27, 3797, 151), || Ui.date_picker(sample_date, { label: "Date", on_change: |_| Noop, size: Small })),
		case("time_picker", (12, 2298, 121), || Ui.time_picker(sample_time, { label: "Time", on_change: |_| Noop })),
		case("time_picker precision", (12, 2489, 156), || Ui.time_picker(sample_time, { label: "Time", on_change: |_| Noop, precision: Seconds })),
		case("dropdown", (20, 2937, 142), || Ui.dropdown("A", { label: "Choice", choices: Ui.choices(["A"]), on_change: |_| Noop })),
		case("dropdown size", (20, 2857, 170), || Ui.dropdown("A", { label: "Choice", choices: Ui.choices(["A"]), on_change: |_| Noop, size: Small })),
		case("segmented", (20, 2937, 143), || Ui.segmented("A", { label: "Choice", choices: Ui.choices(["A"]), on_change: |_| Noop })),
		case("segmented size", (20, 2857, 171), || Ui.segmented("A", { label: "Choice", choices: Ui.choices(["A"]), on_change: |_| Noop, size: Small })),
		case("radio_group", (20, 2857, 145), || Ui.radio_group("A", { label: "Choice", choices: Ui.choices(["A"]), on_change: |_| Noop })),
		case("radio_group size", (20, 2857, 173), || Ui.radio_group("A", { label: "Choice", choices: Ui.choices(["A"]), on_change: |_| Noop, size: Small })),
		case("tabs", (40, 7615, 397), || Ui.tabs("A", { label: "Tabs", choices: Ui.choices(["A"]), on_change: |_| Noop, page: |_| Ui.empty() })),
		case("tabs spacing", (40, 7615, 397), || Ui.tabs("A", { label: "Tabs", choices: Ui.choices(["A"]), on_change: |_| Noop, page: |_| Ui.empty(), spacing: 12 })),
		case("image", (5, 1323, 65), || Ui.image("star.fill", {})),
		case("image color", (5, 1630, 95), || Ui.image("star.fill", { color: Orange })),
		case("image weight", (5, 1576, 100), || Ui.image("star.fill", { weight: Bold })),
		case("image rendering", (5, 1576, 107), || Ui.image("star.fill", { rendering: Hierarchical })),
		case("asset_image", (5, 1323, 66), || Ui.asset_image("a.png", { description: Decorative })),
		case("asset_image scaling", (5, 1576, 99), || Ui.asset_image("a.png", { description: Decorative, scaling: Stretch })),
		case("file_image", (5, 1359, 59), || Ui.file_image(NoFile, { description: Decorative })),
		case("file_image scaling", (5, 1630, 92), || Ui.file_image(NoFile, { description: Decorative, scaling: Stretch })),
		case("dock_tile", (5, 1558, 94), || Ui.dock_tile({})),
		case("dock_tile badge", (6, 1549, 96), || Ui.dock_tile({ badge: Badge("1") })),
		case("progress_bar", (5, 1884, 133), || Ui.progress_bar(Idle, { label: "Bar" })),
		case("progress_bar size", (5, 1804, 161), || Ui.progress_bar(Idle, { label: "Bar", size: Small })),
		case("progress_spinner", (5, 1612, 104), || Ui.progress_spinner(Indeterminate, { label: "Spinner" })),
		case("progress_spinner size", (5, 1884, 132), || Ui.progress_spinner(Indeterminate, { label: "Spinner", size: Small })),
		case("shortcut", (13, 2018, 79), || Ui.shortcut([Ui.plain_key("a")], { on_key: Noop })),
		case("shortcut_key", (13, 2018, 79), || Ui.shortcut_key([Ui.plain_key("a")], { on_key: |_| Noop })),
		case("edit_command", (11, 2118, 92), || Ui.edit_command(Undo, { on_run: Noop })),
		case("edit_command title", (11, 2462, 125), || Ui.edit_command(Undo, { on_run: Noop, title: Titled("Undo Move") })),
		case("menu_action", (11, 2118, 87), || Ui.menu_action({ title: "Open", on_run: Noop })),
		case("menu_action key", (12, 2154, 107), || Ui.menu_action({ title: "Open", on_run: Noop, key: Key(Ui.command_key("o")) })),
		case("menu_toggle", (12, 2190, 118), || Ui.menu_toggle("Show", { checked: Bool.False, on_toggle: |_| Noop })),
		case("menu_toggle key", (13, 2552, 138), || Ui.menu_toggle("Show", { checked: Bool.False, on_toggle: |_| Noop, key: Key(Ui.command_key("s")) })),
		case("menu", (5, 1359, 58), || Ui.menu("Menu", [])),
		case("menu_separator", (4, 1166, 40), || Ui.menu_separator()),
		case("context_menu", (9, 2723, 85), || Ui.context_menu([], Ui.empty())),
		case("menu_button", (11, 2356, 95), || Ui.menu_button("Menu", { items: [] })),
		case("menu_button icon", (11, 2700, 129), || Ui.menu_button("Menu", { items: [], icon: Symbol("plus") })),
		case("status_item", (11, 3116, 207), || Ui.status_item("Item", { icon: Symbol("star") }, Menu([]))),
		case("status_item press", (11, 2880, 201), || Ui.status_item("Item", { icon: Symbol("star") }, Press(Noop))),
		case("menu_bar", (33, 7647, 377), || Ui.menu_bar({}, [])),
		case("menu_bar view", (39, 9416, 417), || Ui.menu_bar({ view: [Ui.menu_separator()] }, [])),
		case("toolbar", (4, 1086, 33), || Ui.toolbar({}, [])),
		case("toolbar style", (5, 1323, 64), || Ui.toolbar({ style: Unified }, [])),
		case("toolbar_button", (11, 2190, 116), || Ui.toolbar_button({ title: "Open", on_run: Noop }, { key: "open" })),
		case("toolbar_button icon", (11, 2615, 150), || Ui.toolbar_button({ title: "Open", on_run: Noop, icon: Symbol("plus") }, { key: "open" })),
		case("toolbar_menu", (12, 2619, 150), || Ui.toolbar_menu("More", { key: "more", items: [] })),
		case("toolbar_menu icon", (12, 3260, 184), || Ui.toolbar_menu("More", { key: "more", items: [], icon: Symbol("plus") })),
		case("toolbar_search", (11, 2543, 152), || Ui.toolbar_search("", { label: "Notes", on_input: |_| Noop })),
		case("toolbar_search placeholder", (11, 2118, 116), || Ui.toolbar_search("", { label: "Notes", on_input: |_| Noop, placeholder: "" })),
		case("toolbar_space", (4, 1166, 39), || Ui.toolbar_space()),
		case("toolbar_flexible_space", (4, 1166, 48), || Ui.toolbar_flexible_space()),
		case("toolbar_toggle_sidebar", (4, 1166, 48), || Ui.toolbar_toggle_sidebar()),
		case("toolbar_sidebar_separator", (4, 1166, 51), || Ui.toolbar_sidebar_separator()),
		case("toolbar_toggle_inspector", (4, 1166, 50), || Ui.toolbar_toggle_inspector()),
		case("toolbar_inspector_separator", (4, 1166, 53), || Ui.toolbar_inspector_separator()),
		case("file_button", (12, 2522, 82), || Ui.file_button("File", { on_files: |_| Noop })),
		case("file_button size", (13, 2540, 110), || Ui.file_button("File", { on_files: |_| Noop, size: Small })),
		case("drop_zone", (14, 2665, 102), || Ui.drop_zone({ on_drop: |_| Noop }, Ui.empty())),
		case("drop_zone radius", (14, 3063, 128), || Ui.drop_zone({ on_drop: |_| Noop, radius: 4 }, Ui.empty())),
		case("drop_zone outline", (14, 3063, 142), || Ui.drop_zone({ on_drop: |_| Noop, outline: WhileDragging }, Ui.empty())),
		case("drag_source", (16, 2645, 114), || Ui.drag_source({ name: "Out.txt", on_drop: |_| Noop }, Ui.empty())),
		case("paste_files", (9, 1901, 60), || Ui.paste_files({ on_files: |_| Noop })),
		case("paste_files pictures", (11, 2118, 91), || Ui.paste_files({ on_files: |_| Noop, pictures: Take })),
		case("paste_text", (12, 2704, 89), || Ui.paste_text({ on_text: |_| Noop })),
		case("hover", (13, 2412, 71), || Ui.hover({ on_hover: |_| Noop }, Ui.empty())),
		case("tooltip", (7, 1798, 77), || Ui.tooltip("Help", Ui.empty())),
		case("popover", (18, 4484, 203), || Ui.popover({ presentation: Dismissed, on_dismiss: Handled(Noop), label: "Popover", content: || Ui.text("Shown", {}) }, Ui.empty())),
		case("popover shown", (24, 5214, 238), || Ui.popover({ presentation: Presented, on_dismiss: Handled(Noop), label: "Popover", content: || Ui.text("Shown", {}) }, Ui.empty())),
		case("popover edge", (18, 4596, 231), || Ui.popover({ presentation: Dismissed, on_dismiss: Handled(Noop), label: "Popover", content: || Ui.text("Shown", {}), edge: Above }, Ui.empty())),
		case("surface", (5, 2081, 143), || Ui.surface([], { description: Decorative })),
		case("surface pointer", (12, 2686, 176), || Ui.surface([], { description: Decorative, on_pointer: Handled(|_| Noop) })),
		case("surface size", (11, 2615, 165), || Ui.surface([], { description: Decorative, on_size: Handled(|_| Noop) })),
		case("surface hover", (12, 2686, 174), || Ui.surface([], { description: Decorative, on_hover: Handled(|_| Noop) })),
		case("surface squeeze", (5, 2449, 175), || Ui.surface([], { description: Decorative, squeeze: Resist })),
		case("surface_scene", (5, 2081, 143), || Ui.surface_scene(empty_scene, { description: Decorative })),
		case("surface_scene reset", (5, 2449, 168), || Ui.surface_scene(empty_scene, { description: Decorative, reset: 1 })),
		case("charts view", (20, 6285, 403), || Charts.tea_view(empty_chart, { size: { width: 0, height: 0 }, hover: Outside, on_size: |_| Noop, on_hover: |_| Noop })),
		case("overlay", (8, 2544, 95), || Ui.overlay({}, Ui.empty(), Ui.empty())),
		case("overlay vertical", (8, 2888, 125), || Ui.overlay({ vertical: Top }, Ui.empty(), Ui.empty())),
		case("divider", (4, 1086, 33), || Ui.divider()),
		case("spacer", (4, 1086, 32), || Ui.spacer()),
		case("empty", (0, 679, 17), || Ui.empty()),
		case("lazy", (2, 921, 17), || Ui.lazy("k", || Ui.empty())),
	]

	## What a view costs to diff when nothing changed, and when one prop changed.
	Diff : { name : Str, unchanged : Cost, changed : Cost, view : (U64 -> Ui.View(Msg)) }

	diffs : List(Diff)
	diffs = [
		diff("text", (3, 1273, 0), (3, 1310, 13), |m| Ui.text(if (m % 2 == 0) "Text" else "Next", {})),
		diff("selectable_text value", (2, 1136, 0), (2, 1169, 13), |m| Ui.selectable_text(if (m % 2 == 0) "Text" else "Next", {})),
		diff("vstack spacing", (2, 870, 0), (4, 1235, 28), |m| Ui.vstack({ spacing: if (m % 2 == 0) 12 else 16 }, [])),
		diff("button size", (5, 1443, 0), (7, 1808, 28), |m| Ui.button("Button", { on_press: Noop, size: if (m % 2 == 0) Small else Large })),
		diff("text_field value", (3, 1129, 0), (5, 1495, 25), |m| Ui.text_field(if (m % 2 == 0) "a" else "b", { label: "Field", on_input: |_| Noop })),
		diff("checkbox checked", (3, 1022, 0), (5, 1387, 30), |m| Ui.checkbox("Check", { checked: m % 2 == 0, on_change: |_| Noop })),
		diff("slider value", (4, 1255, 0), (6, 1620, 25), |m| Ui.slider(if (m % 2 == 0) 0 else 1, { label: "Slider", range: { min: 0, max: 9 }, on_input: |_| Noop })),
		diff("box radius", (5, 1470, 0), (7, 1835, 27), |m| Ui.box({ radius: if (m % 2 == 0) 12 else 16 }, Ui.empty())),
		diff("row selected", (3, 1094, 0), (5, 1435, 32), |m| Ui.row({ selected: if (m % 2 == 0) Unselected else Selected, on_select: Handled(Noop) }, [])),
		diff("paged_list total", (7, 2465, 0), (9, 2830, 30), |m| Ui.paged_list({ label: "Pages" }, { page: { question: {}, version: 0, total: if (m % 2 == 0) 10 else 20, start: 0, rows: [] }, key: U64.to_str, on_window: |_| Noop }, |_| Ui.text("", {}))),
		diff("surface_scene reset", (2, 1228, 0), (4, 2041, 25), |m| Ui.surface_scene(empty_scene, { description: Decorative, reset: m })),
	]

	## The builders of `TeaUi.roc` that no case mounts.
	missing : List(Builder) -> List(Str)
	missing = |judged| {
		first_word = |name| name.split_on(" ").first() ?? name
		mounts = judged.map(|{ name, .. }| first_word(name))
		ui_source.split_on("\n").keep_oks(builder_name).drop_if(|name| mounts.contains(name))
	}

	## The builders that cost more than they may, and those whose later copies
	## cost more than the earlier ones, each with its cost.
	over! : List(Builder) => List(Str)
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

	## The diff cases that emit unexpected command bytes, cost more than they
	## may, or grow steeper than linear with the number of copies.
	over_diff! : List(Diff) => List(Str)
	over_diff! = |judged| {
		var $over = []
		for { name, unchanged, changed, view } in judged {
			u_few = diff_unchanged!("${name} unchanged few", 16, view)
			u_some = diff_unchanged!("${name} unchanged some", 64, view)
			u_many = diff_unchanged!("${name} unchanged many", 256, view)
			u_cost = each(u_many, u_some, 192)
			u_earlier = each(u_some, u_few, 48)
			if u_many.commands != 0 or u_cost.allocs > unchanged.allocs or u_cost.bytes > unchanged.bytes or u_cost.commands != unchanged.commands {
				$over = $over.append("unchanged diff of ${name}: ${show(u_cost)} (total cmds ${u_many.commands.to_str()}), of at most ${show(unchanged)}")
			}
			if steeper(u_few, u_some, u_many) {
				$over = $over.append("unchanged diff of ${name}: a later copy costs ${show(u_cost)}, and an earlier one ${show(u_earlier)}")
			}

			c_few = diff_changed!("${name} changed few", 16, view)
			c_some = diff_changed!("${name} changed some", 64, view)
			c_many = diff_changed!("${name} changed many", 256, view)
			c_cost = each(c_many, c_some, 192)
			c_earlier = each(c_some, c_few, 48)
			if c_cost.allocs > changed.allocs or c_cost.bytes > changed.bytes or c_cost.commands != changed.commands {
				$over = $over.append("changed diff of ${name}: ${show(c_cost)}, of at most ${show(changed)}")
			}
			if steeper(c_few, c_some, c_many) {
				$over = $over.append("changed diff of ${name}: a later copy costs ${show(c_cost)}, and an earlier one ${show(c_earlier)}")
			}
		}
		$over
	}
}

## A builder is declared as a member of `TeaUi` whose result is a view of `msg`.
builder_name : Str -> Try(Str, [NotABuilder])
builder_name = |line| match line.split_first(" : ") {
	Ok({ before, after }) if before.starts_with("\t") and !before.starts_with("\t\t") and after.contains("-> ") and after.ends_with("-> View(msg)") => Ok(before.drop_prefix("\t"))
	_ => Err(NotABuilder)
}

expect builder_name("\tbox : BoxProps, View(msg) -> View(msg)") == Ok("box")
expect builder_name("\tempty : () -> View(msg)") == Ok("empty")
expect builder_name("\tvalidate_alert_buttons : List(AlertButton(msg)) -> Try(List(AlertButton(msg)), [EmptyButtons, TooManyButtons(U64), MultipleCancelButtons])") == Err(NotABuilder)
expect builder_name("\tWindowClose(msg) : [UseDefaultClose, Handle(CloseReason -> msg)]") == Err(NotABuilder)
expect builder_name("\t\tpage : Str -> View(msg),") == Err(NotABuilder)

## The last step adds 4 times as many copies as the one before. A tenth more
## than 4 times the work is what a growth step of a spec allows too. The bytes
## may be half more, because lists grow in steps, so a copy's share of them
## differs by a fifth from page to page. Work that grows with the page would make
## it 4 times as much.
steeper : TeaBuilderCost.Cost, TeaBuilderCost.Cost, TeaBuilderCost.Cost -> Bool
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

each : TeaBuilderCost.Cost, TeaBuilderCost.Cost, U64 -> TeaBuilderCost.Cost
each = |more, less, added| {
	one = |a, b| (a - b + added - 1) // added
	{ allocs: one(more.allocs, less.allocs), bytes: one(more.bytes, less.bytes), commands: one(more.commands, less.commands) }
}

show : TeaBuilderCost.Cost -> Str
show = |cost| "${cost.allocs.to_str()} allocations, ${cost.bytes.to_str()} bytes and ${cost.commands.to_str()} bytes of commands"

sample_date : GregorianDate
sample_date = GregorianDate.parse("2026-01-01") ?? crash "Not a date"

sample_time : ClockTime
sample_time = ClockTime.parse("09:00:00") ?? crash "Not a time"

no_page = { question: {}, version: 0, total: 0, start: 0, rows: [] }

empty_scene : Ui.Scene
empty_scene = Ui.scene([])

empty_chart : Charts.Chart
empty_chart = Charts.bars({ label: "Chart", categories: [], series: [] }) ?? crash "A chart can be empty."

case = |name, (allocs, bytes, commands), view| { name, view, most: { allocs, bytes, commands } }

diff = |name, (ua, ub, uc), (ca, cb, cc), view| { name, view, unchanged: { allocs: ua, bytes: ub, commands: uc }, changed: { allocs: ca, bytes: cb, commands: cc } }

## Mount a page of `count` views as the host does. It counts in a `while`,
## because a loop over a range can allocate for each number.
mounted! = |region, count, view| {
	prog = Tea.program({
		init: || ({}, Tea.none()),
		update: |model, msg| match msg {
			Next | Noop => (model, Tea.none())
		},
		view: |_| {
			var $views = List.with_capacity(count)
			while $views.len() < count {
				$views = $views.append(view())
			}
			Ui.vstack({}, $views)
		},
	})
	driver = Program.driver(prog)
	measurement = Star.start_measure!(region)
	(_, commands, _) = (driver.init)([])
	stats = measurement.finish!()
	{ allocs: stats.allocs, bytes: stats.requested_bytes, commands: commands.len() }
}

diff_step! = |region, count, view, next_model| {
	prog = Tea.program({
		init: || (0.U64, Tea.none()),
		update: |model, msg| match msg {
			Next => (next_model(model), Tea.none())
			Noop => (model, Tea.none())
		},
		view: |model| {
			var $views = List.with_capacity(count)
			while $views.len() < count {
				$views = $views.append(view(model))
			}
			Ui.form({ on_submit: Handled(Next) }, $views)
		},
	})
	driver = Program.driver(prog)
	(mounted, _, _) = (driver.init)([])
	(before, _, _) = (driver.event)(mounted, [], [], 1, 1, [])
	measurement = Star.start_measure!(region)
	(_, commands, _) = (driver.event)(before, [], [], 1, 1, [])
	stats = measurement.finish!()
	{ allocs: stats.allocs, bytes: stats.requested_bytes, commands: commands.len() }
}

diff_unchanged! = |region, count, view| diff_step!(region, count, view, |m| m)

diff_changed! = |region, count, view| diff_step!(region, count, view, |m| m + 1)
