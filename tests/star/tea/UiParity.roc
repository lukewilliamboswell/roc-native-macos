import pf.Files
import pf.Program
import pf.ProgramCore
import pf.RowSet
import pf.Signals
import pf.SignalsUi as SigUi
import pf.Tea
import pf.TeaUi
import time.ClockTime
import time.GregorianDate
import "../../../platform/SignalsUi.roc" as sig_ui_source : Str
import "../../../platform/TeaUi.roc" as tea_ui_source : Str

## Differential Protocol 28 mount-parity oracle comparing `TeaUi` against
## `SignalsUi`.
##
## Every shared view builder is mounted in both runtimes from a default-props
## case and a customized non-default case (plus presented/expanded states where
## relevant). Both raw Protocol 28 mount batches are decoded into canonical
## preorder node summaries and compared strictly, applying only the four
## verified intentional runtime normalizations:
##
## 1. Ignore `ATTR` `expanded_name` namespace/prefix hints; compare `local`.
## 2. Sort `attrs`, `props`, and `listeners` on each node.
## 3. Map opcode `26` (`COMMENT`) to `Text("")`.
## 4. Mask only bit 6 (`64`) on `LISTEN` `policies`.
## 5. Normalize unit-action listener payload kind `0` (`TeaRuntime.Tap`) and `1`
##    (`Signals.on`) for payload-free events (`activate`, `submit`, `select`,
##    `click`, `cancel`, `dismiss`) only; keep typed kinds strictly compared.
## 6. On `ui-menu-item` carrying `prop(4)`, ignore the extra `on:keydown/4/0`
##    bundled by `Signals.on_keymap` (`Menus.swift` reads only `prop(4)`).
## 7. On conditional/dynamic wrappers (`alert`, `sheet`, `disclosure`, `tabs`,
##    `popover`, `paged_list`), drop the exact trailing `Text("")` anchor
##    marker(s) emitted by `Signals.when` / keyed row regions.
## 8. Parse and skip `TEMPLATE` (opcode `7`) and `INST` (opcode `1`) definitions
##    so `paged_list` compares its outer `ui-list` element cleanly.
UiParity := [].{

	Msg : [Noop, Next]

	Attr : { name : Str, value : Str }

	Prop : { prop : U8, value : Str }

	Listener : { event : Str, kind : U8, policies : U32 }

	NodeKind : [Elem(Str), Text(Str)]

	NodeSummary : {
		parent : U32,
		kind : NodeKind,
		attrs : List(Attr),
		props : List(Prop),
		listeners : List(Listener),
		refs : List(U8),
	}

	DecodeError : [
		BadBatchFlags(U8),
		Truncated(U64),
		BadUtf8(U64),
		BadPresenceTag(U8),
		UnknownOpcode(U8),
		UnknownTemplate(U32),
		UnknownTemplateNode(U8),
		UnknownHoleKind(U8),
		TemplateLengthMismatch,
		MissingNode(U32),
	]

	Case : {
		name : Str,
		tea : () -> List(U8),
		signals : () -> List(U8),
	}

	## All shared builder parity cases (default + customized for every shared
	## builder in `TeaUi.roc` and `SignalsUi.roc`).
	cases : List(Case)
	cases = [
		case("empty default", || TeaUi.empty(), || SigUi.empty()),
		case("empty customized", || TeaUi.empty(), || SigUi.empty()),
		case("window default", || TeaUi.window({}, TeaUi.empty()), || SigUi.window({}, SigUi.empty())),
		case(
			"window customized",
			|| TeaUi.window(
				{
					title: Title("Inspector"),
					subtitle: "Draft",
					startup: { position: Centered, size: Size({ width: 900, height: 640 }), state: Normal },
					frame: Remember("inspector"),
					appearance: { scheme: Dark, background: Solid(WindowBackground), title_bar: Transparent },
					min_size: Constrained({ width: Points(480), height: Points(320) }),
					max_size: Constrained({ width: Points(1600), height: Points(1200) }),
					resizing: FixedSize,
					visibility: Hidden,
					close: Handle(|_| Noop),
					on_state_change: Handle(|_| Noop),
					on_activate: Handle(Noop),
					focus_name: Named("main-win"),
					edited: Bool.True,
					commands: [Shortcut([TeaUi.command_key("k")], { on_key: Noop })],
				},
				TeaUi.empty(),
			),
			|| SigUi.window(
				{
					title: Signals.const(Title("Inspector")),
					subtitle: Signals.const("Draft"),
					startup: { position: Centered, size: Size({ width: 900, height: 640 }), state: Normal },
					frame: Remember("inspector"),
					appearance: Signals.const({ scheme: Dark, background: Solid(WindowBackground), title_bar: Transparent }),
					min_size: Signals.const(Constrained({ width: Points(480), height: Points(320) })),
					max_size: Signals.const(Constrained({ width: Points(1600), height: Points(1200) })),
					resizing: FixedSize,
					visibility: Signals.const(Hidden),
					close: Handle(Signals.handle(|_| [])),
					on_state_change: Handle(Signals.handle(|_| [])),
					on_activate: Handle(Signals.handle(|_| [])),
					focus_name: Named(Signals.const("main-win")),
					edited: Signals.const(Bool.True),
					commands: [Shortcut([SigUi.command_key("k")], { on_key: Signals.handle(|_| []) })],
				},
				SigUi.empty(),
			),
		),
		case("windows default", || TeaUi.windows([]), || SigUi.windows([])),
		case("windows customized", || TeaUi.windows([TeaUi.window({}, TeaUi.empty())]), || SigUi.windows([SigUi.window({}, SigUi.empty())])),
		case("windows_with default", || TeaUi.windows_with({}, []), || SigUi.windows_with({}, [])),
		case("windows_with customized", || TeaUi.windows_with({ quit_on_last_close: Bool.False }, [TeaUi.window({}, TeaUi.empty())]), || SigUi.windows_with({ quit_on_last_close: Bool.False }, [SigUi.window({}, SigUi.empty())])),
		case("vstack default", || TeaUi.vstack({}, []), || SigUi.vstack({}, [])),
		case(
			"vstack customized",
			|| TeaUi.vstack({ spacing: 12, padding: All(8), align: Center, distribution: EqualSpacing, width: Fill, height: Fixed(240), squeeze: Resist }, [TeaUi.empty()]),
			|| SigUi.vstack({ spacing: 12, padding: All(8), align: Center, distribution: EqualSpacing, width: Fill, height: Fixed(240), squeeze: Resist }, [SigUi.empty()]),
		),
		case("hstack default", || TeaUi.hstack({}, []), || SigUi.hstack({}, [])),
		case(
			"hstack customized",
			|| TeaUi.hstack({ spacing: 10, padding: Each({ top: 4, trailing: 8, bottom: 4, leading: 8 }), align: Top, distribution: EqualCentering, width: FillAtLeast(100), height: Auto, squeeze: Yield }, [TeaUi.empty()]),
			|| SigUi.hstack({ spacing: 10, padding: Each({ top: 4, trailing: 8, bottom: 4, leading: 8 }), align: Top, distribution: EqualCentering, width: FillAtLeast(100), height: Auto, squeeze: Yield }, [SigUi.empty()]),
		),
		case("wrap default", || TeaUi.wrap({}, []), || SigUi.wrap({}, [])),
		case(
			"wrap customized",
			|| TeaUi.wrap({ spacing_x: 6, spacing_y: 8, padding: All(4), width: Fill }, [TeaUi.empty()]),
			|| SigUi.wrap({ spacing_x: 6, spacing_y: 8, padding: All(4), width: Fill }, [SigUi.empty()]),
		),
		case("grid default", || TeaUi.grid({}, []), || SigUi.grid({}, [])),
		case(
			"grid customized",
			|| TeaUi.grid({ columns: FixedColumns(3), spacing_x: 8, spacing_y: 12, padding: All(10), width: Fill }, [TeaUi.empty()]),
			|| SigUi.grid({ columns: FixedColumns(3), spacing_x: 8, spacing_y: 12, padding: All(10), width: Fill }, [SigUi.empty()]),
		),
		case("form default", || TeaUi.form({ on_submit: Handled(Noop) }, []), || SigUi.form({ on_submit: Signals.handle(|_| []) }, [])),
		case(
			"form customized",
			|| TeaUi.form({ on_submit: Handled(Noop), spacing: 14, padding: All(12), align: Leading, width: Fill, squeeze: Resist }, [TeaUi.empty()]),
			|| SigUi.form({ on_submit: Signals.handle(|_| []), spacing: 14, padding: All(12), align: Leading, width: Fill, squeeze: Resist }, [SigUi.empty()]),
		),
		case("form_grid default", || TeaUi.form_grid({}, []), || SigUi.form_grid({}, [])),
		case(
			"form_grid customized",
			|| TeaUi.form_grid({ columns: [Trailing, Leading], row_spacing: 10, column_spacing: 14, baseline: LastBaseline, width: Fill }, [TeaUi.empty()]),
			|| SigUi.form_grid({ columns: [Trailing, Leading], row_spacing: 10, column_spacing: 14, baseline: LastBaseline, width: Fill }, [SigUi.empty()]),
		),
		case("form_row default", || TeaUi.form_row([]), || SigUi.form_row([])),
		case("form_row customized", || TeaUi.form_row([TeaUi.empty(), TeaUi.empty()]), || SigUi.form_row([SigUi.empty(), SigUi.empty()])),
		case("box default", || TeaUi.box({}, TeaUi.empty()), || SigUi.box({}, SigUi.empty())),
		case(
			"box customized",
			|| TeaUi.box(
				{
					padding: All(12),
					fill: Solid(ControlBackground),
					border: Line({ color: Separator, width: 1 }),
					radius: 8,
					shadow: DropShadow({ blur: 6, down: 2, across: 0, opacity: 0.3 }),
					opacity: 0.8,
					width: Fill,
					height: Fixed(120),
					squeeze: Resist,
				},
				TeaUi.empty(),
			),
			|| SigUi.box(
				{
					padding: All(12),
					fill: Solid(ControlBackground),
					border: Line({ color: Separator, width: 1 }),
					radius: 8,
					shadow: DropShadow({ blur: 6, down: 2, across: 0, opacity: 0.3 }),
					opacity: 0.8,
					width: Fill,
					height: Fixed(120),
					squeeze: Resist,
				},
				SigUi.empty(),
			),
		),
		case("group_box default", || TeaUi.group_box({ title: "Group" }, TeaUi.empty()), || SigUi.group_box({ title: "Group" }, SigUi.empty())),
		case(
			"group_box customized",
			|| TeaUi.group_box({ title: "Settings", padding: Zero, width: Fill, height: Fixed(200), squeeze: Yield }, TeaUi.empty()),
			|| SigUi.group_box({ title: "Settings", padding: Zero, width: Fill, height: Fixed(200), squeeze: Yield }, SigUi.empty()),
		),
		case("panes default", || TeaUi.panes({}, TeaUi.empty()), || SigUi.panes({}, SigUi.empty())),
		case(
			"panes customized",
			|| TeaUi.panes(
				{
					remember: Remember("workspace"),
					sidebar: Pane({ opening: Collapsed, background: Solid(TextBackground) }, TeaUi.empty()),
					inspector: Pane({ opening: Shown, background: Solid(ControlBackground) }, TeaUi.empty()),
				},
				TeaUi.empty(),
			),
			|| SigUi.panes(
				{
					remember: Remember("workspace"),
					sidebar: Pane({ opening: Collapsed, background: Signals.const(Solid(TextBackground)) }, SigUi.empty()),
					inspector: Pane({ opening: Shown, background: Signals.const(Solid(ControlBackground)) }, SigUi.empty()),
				},
				SigUi.empty(),
			),
		),
		case(
			"split default",
			|| TeaUi.split({}, { primary: TeaUi.empty(), secondary: TeaUi.empty() }),
			|| SigUi.split({}, { primary: SigUi.empty(), secondary: SigUi.empty() }),
		),
		case(
			"split customized",
			|| TeaUi.split(
				{
					label: "Editor split",
					axis: Stacked,
					divider: PaneSplitter,
					divider_tint: Tinted(Accent),
					remember: Remember("editor-split"),
					opening_primary: 280,
					min_primary: 120,
					min_secondary: 160,
					collapsed: SecondCollapsed,
					on_collapse: Handled(|_| Noop),
					width: Fill,
					height: Fill,
					focus_name: Named("main-split"),
				},
				{ primary: TeaUi.empty(), secondary: TeaUi.empty() },
			),
			|| SigUi.split(
				{
					label: Signals.const("Editor split"),
					axis: Stacked,
					divider: PaneSplitter,
					divider_tint: Signals.const(Tinted(Accent)),
					remember: Remember("editor-split"),
					opening_primary: 280,
					min_primary: 120,
					min_secondary: 160,
					collapsed: Signals.const(SecondCollapsed),
					on_collapse: Handled(Signals.handle(|_| [])),
					width: Fill,
					height: Fill,
					focus_name: Named(Signals.const("main-split")),
				},
				{ primary: SigUi.empty(), secondary: SigUi.empty() },
			),
		),
		case("scroll default", || TeaUi.scroll({}, TeaUi.empty()), || SigUi.scroll({}, SigUi.empty())),
		case(
			"scroll customized",
			|| TeaUi.scroll({ label: "Content", axis: Both, spacing: 12, padding: All(8), width: Fill, height: Fixed(300) }, TeaUi.empty()),
			|| SigUi.scroll({ label: "Content", axis: Both, spacing: 12, padding: All(8), width: Fill, height: Fixed(300) }, SigUi.empty()),
		),
		case("list default", || TeaUi.list({ label: "List" }, [TeaUi.empty()]), || SigUi.list({ label: "List" }, SigUi.empty())),
		case(
			"list customized",
			|| TeaUi.list(
				{
					label: "Files",
					columns: Columns([{ key: "name", heading: "Name" }, { key: "size", heading: "Size" }]),
					column_order: Reorderable,
					remember: Remember("files-table"),
					style: Plain,
					stripes: Striped,
					grid: { rows: Solid, columns: Solid, tint: Tinted(Separator) },
					min_row_height: 28,
					tint: Tinted(Accent),
					selection_shape: Pill,
					border: NoBorder,
					background: TextBackground,
					sort: Ascending("name"),
					on_sort: Handled(|_| Noop),
					filter: "roc",
					allows_empty_selection: Bool.False,
					opening_height: 240,
					width: Fill,
					height: Fill,
					focus_name: Named("files-list"),
				},
				[TeaUi.empty()],
			),
			|| SigUi.list(
				{
					label: Signals.const("Files"),
					columns: Columns([{ key: "name", heading: "Name" }, { key: "size", heading: "Size" }]),
					column_order: Reorderable,
					remember: Remember("files-table"),
					style: Plain,
					stripes: Striped,
					grid: { rows: Solid, columns: Solid, tint: Tinted(Separator) },
					min_row_height: 28,
					tint: Tinted(Accent),
					selection_shape: Pill,
					border: NoBorder,
					background: TextBackground,
					sort: Signals.const(Ascending("name")),
					on_sort: Handled(Signals.handle(|_| [])),
					filter: Signals.const("roc"),
					allows_empty_selection: Bool.False,
					opening_height: 240,
					width: Fill,
					height: Fill,
					focus_name: Named(Signals.const("files-list")),
				},
				SigUi.empty(),
			),
		),
		case(
			"paged_list default",
			|| TeaUi.paged_list({ label: "Pages" }, { page: no_page, key: U64.to_str, on_window: |_| Noop }, |_| TeaUi.text("", {})),
			|| SigUi.paged_list({ label: "Pages" }, { page: Signals.const(no_page), key: U64.to_str, on_window: Signals.handle(|_| []) }, |_| SigUi.table_row({}, [])),
		),
		case(
			"paged_list customized",
			|| TeaUi.paged_list(
				{ label: "Results", opening_height: 220, style: Plain, stripes: Striped, focus_name: Named("paged") },
				{
					page: no_page,
					key: U64.to_str,
					on_window: |_| Noop,
					selection: SelectMany({ chosen: RowSet.none(), line: |id| Row(id), on_gesture: |_| Noop }),
				},
				|_| TeaUi.text("", {}),
			),
			|| SigUi.paged_list(
				{ label: "Results", opening_height: 220, style: Plain, stripes: Striped, focus_name: Named(Signals.const("paged")) },
				{
					page: Signals.const(no_page),
					key: U64.to_str,
					on_window: Signals.handle(|_| []),
					selection: SelectMany({ chosen: Signals.const(RowSet.none()), line: |id| Row(id), on_gesture: Signals.handle(|_| []) }),
				},
				|_| SigUi.table_row({}, []),
			),
		),
		case(
			"row default",
			|| TeaUi.row({ selected: Unselected, on_select: Handled(Noop) }, []),
			|| SigUi.row({ selected: Signals.const(Unselected), on_select: Signals.handle(|_| []) }, []),
		),
		case(
			"row customized",
			|| TeaUi.row(
				{ selected: Selected, on_select: Handled(Noop), on_activate: Handled(Noop), spacing: 12, padding: All(6), align: Top },
				[TeaUi.empty()],
			),
			|| SigUi.row(
				{ selected: Signals.const(Selected), on_select: Signals.handle(|_| []), on_activate: Handled(Signals.handle(|_| [])), spacing: 12, padding: All(6), align: Top },
				[SigUi.empty()],
			),
		),
		case(
			"outline_row default",
			|| TeaUi.outline_row({ depth: 0, disclosure: Leaf, on_disclose: |_| Noop, selected: Unselected, on_select: Handled(Noop) }, []),
			|| SigUi.outline_row({ depth: Signals.const(0), disclosure: Signals.const(Leaf), on_disclose: Signals.handle(|_| []), selected: Signals.const(Unselected), on_select: Signals.handle(|_| []) }, []),
		),
		case(
			"outline_row customized",
			|| TeaUi.outline_row(
				{ depth: 2, disclosure: Expanded, on_disclose: |_| Noop, selected: Selected, on_select: Handled(Noop), on_activate: Handled(Noop) },
				[TeaUi.empty()],
			),
			|| SigUi.outline_row(
				{ depth: Signals.const(2), disclosure: Signals.const(Expanded), on_disclose: Signals.handle(|_| []), selected: Signals.const(Selected), on_select: Signals.handle(|_| []), on_activate: Handled(Signals.handle(|_| [])) },
				[SigUi.empty()],
			),
		),
		case("outline default", || TeaUi.outline({ label: "Outline" }, [TeaUi.empty()]), || SigUi.outline({ label: "Outline" }, SigUi.empty())),
		case(
			"outline customized",
			|| TeaUi.outline({ label: "Tree", opening_height: 200, style: SourceList, stripes: Striped, border: NoBorder, width: Fill, height: Fill }, [TeaUi.empty()]),
			|| SigUi.outline({ label: "Tree", opening_height: 200, style: SourceList, stripes: Striped, border: NoBorder, width: Fill, height: Fill }, SigUi.empty()),
		),
		case(
			"tile default",
			|| TeaUi.tile({ selected: Unselected, on_select: Handled(Noop) }, []),
			|| SigUi.tile({ selected: Signals.const(Unselected), on_select: Signals.handle(|_| []) }, []),
		),
		case(
			"tile customized",
			|| TeaUi.tile({ selected: Selected, on_select: Handled(Noop), on_activate: Handled(Noop) }, [TeaUi.empty()]),
			|| SigUi.tile({ selected: Signals.const(Selected), on_select: Signals.handle(|_| []), on_activate: Handled(Signals.handle(|_| [])) }, [SigUi.empty()]),
		),
		case(
			"tiles default",
			|| TeaUi.tiles({ label: "Tiles", tile_size: { width: 90, height: 90 } }, [TeaUi.empty()]),
			|| SigUi.tiles({ label: "Tiles", tile_size: { width: 90, height: 90 } }, SigUi.empty()),
		),
		case(
			"tiles customized",
			|| TeaUi.tiles({ label: "Gallery", tile_size: { width: 120, height: 100 }, spacing: 14, line_spacing: 10, padding: All(6), border: NoBorder, opening_height: 260, width: Fill, height: Fill }, [TeaUi.empty()]),
			|| SigUi.tiles({ label: "Gallery", tile_size: { width: 120, height: 100 }, spacing: 14, line_spacing: 10, padding: All(6), border: NoBorder, opening_height: 260, width: Fill, height: Fill }, SigUi.empty()),
		),
		case("font default", || TeaUi.font({}, TeaUi.empty()), || SigUi.font({}, SigUi.empty())),
		case("font customized", || TeaUi.font({ design: Rounded }, TeaUi.empty()), || SigUi.font({ design: Signals.const(Rounded) }, SigUi.empty())),
		case("text default", || TeaUi.text("Text", {}), || SigUi.text("Text", {})),
		case(
			"text customized",
			|| TeaUi.text("Hello", { label: "Greeting", style: Title2, size: Fixed(18), weight: Bold, design: Monospaced, digits: Monospaced, color: SecondaryLabel, align: Center, overflow: TruncateMiddle, width: Fill, squeeze: Resist }),
			|| SigUi.text("Hello", { label: "Greeting", style: Title2, size: Fixed(18), weight: Bold, design: Monospaced, digits: Monospaced, color: SecondaryLabel, align: Center, overflow: TruncateMiddle, width: Fill, squeeze: Resist }),
		),
		case("selectable_text default", || TeaUi.selectable_text("Text", {}), || SigUi.selectable_text("Text", {})),
		case(
			"selectable_text customized",
			|| TeaUi.selectable_text("Hello", { label: "Greeting", style: Title2, size: Fixed(18), weight: Bold, design: Monospaced, digits: Monospaced, color: SecondaryLabel, align: Center, overflow: TruncateMiddle, width: Fill, squeeze: Resist }),
			|| SigUi.selectable_text("Hello", { label: "Greeting", style: Title2, size: Fixed(18), weight: Bold, design: Monospaced, digits: Monospaced, color: SecondaryLabel, align: Center, overflow: TruncateMiddle, width: Fill, squeeze: Resist }),
		),
		case(
			"editable_text default",
			|| TeaUi.editable_text("Text", { on_commit: |_| Noop }),
			|| SigUi.editable_text("Text", { on_commit: Signals.handle(|_| []) }),
		),
		case(
			"editable_text customized",
			|| TeaUi.editable_text("Title", { on_commit: |_| Noop, style: Headline, design: Rounded, color: Label, align: Center, substitutions: Off, width: Fill, squeeze: Resist }),
			|| SigUi.editable_text("Title", { on_commit: Signals.handle(|_| []), style: Headline, design: Rounded, color: Signals.const(Label), align: Center, substitutions: Off, width: Fill, squeeze: Resist }),
		),
		case("status_text default", || TeaUi.status_text("Saved", {}), || SigUi.status_text("Saved", {})),
		case(
			"status_text customized",
			|| TeaUi.status_text("Offline", { label: "Connection", announcement: Assertive, text: { style: Callout, color: Orange, align: Trailing, width: Fill } }),
			|| SigUi.status_text("Offline", { label: "Connection", announcement: Assertive, text: { style: Callout, color: Orange, align: Trailing, width: Fill } }),
		),
		case("announce default", || TeaUi.announce({ seq: 0, text: "" }), || SigUi.announce(Signals.const({ seq: 0, text: "" }))),
		case("announce customized", || TeaUi.announce({ seq: 3, text: "Saved", politeness: Assertive }), || SigUi.announce(Signals.const({ seq: 3, text: "Saved", politeness: Assertive }))),
		case(
			"alert default",
			|| TeaUi.alert("Alert", { presentation: Dismissed, buttons: [{ title: "Close", on_press: Noop }] }),
			|| SigUi.alert("Alert", { presentation: Signals.const(Dismissed), buttons: [{ title: "Close", on_press: Signals.handle(|_| []) }] }),
		),
		case(
			"alert presented",
			|| TeaUi.alert(
				"Delete file?",
				{
					presentation: Presented,
					detail: "This cannot be undone.",
					style: Critical,
					suppression: Label("Don't ask again"),
					suppressed: Bool.True,
					buttons: [
						{ title: "Delete", role: Destructive, on_press: Noop },
						{ title: "Cancel", role: Cancel, on_press: Noop },
					],
				},
			),
			|| SigUi.alert(
				"Delete file?",
				{
					presentation: Signals.const(Presented),
					detail: Signals.const("This cannot be undone."),
					style: Critical,
					suppression: Label("Don't ask again"),
					suppressed: Bool.True,
					buttons: [
						{ title: "Delete", role: Destructive, on_press: Signals.handle(|_| []) },
						{ title: "Cancel", role: Cancel, on_press: Signals.handle(|_| []) },
					],
				},
			),
		),
		case(
			"sheet default",
			|| TeaUi.sheet({ presentation: Dismissed, on_cancel: Handled(Noop) }, TeaUi.empty()),
			|| SigUi.sheet({ presentation: Signals.const(Dismissed), on_cancel: Signals.handle(|_| []) }, SigUi.empty()),
		),
		case(
			"sheet presented",
			|| TeaUi.sheet({ presentation: Presented, on_cancel: Handled(Noop), label: "Rename" }, TeaUi.empty()),
			|| SigUi.sheet({ presentation: Signals.const(Presented), on_cancel: Signals.handle(|_| []), label: "Rename" }, SigUi.empty()),
		),
		case("button default", || TeaUi.button("Button", { on_press: Noop }), || SigUi.button("Button", { on_press: Signals.handle(|_| []) })),
		case(
			"button customized",
			|| TeaUi.button("Save", { on_press: Noop, role: Default, bezel: FlexiblePush, tint: Tinted(Accent), icon: Symbol("square.and.arrow.down"), enabled: Bool.False, size: Small, width: Fixed(120), squeeze: Resist, focus_name: Named("save-btn") }),
			|| SigUi.button("Save", { on_press: Signals.handle(|_| []), role: Default, bezel: FlexiblePush, tint: Tinted(Accent), icon: Symbol("square.and.arrow.down"), enabled: Signals.const(Bool.False), size: Small, width: Fixed(120), squeeze: Resist, focus_name: Named(Signals.const("save-btn")) }),
		),
		case("link default", || TeaUi.link("Link", { on_press: Noop }), || SigUi.link("Link", { on_press: Signals.handle(|_| []) })),
		case(
			"link customized",
			|| TeaUi.link("Docs", { on_press: Noop, size: Small, tint: Tinted(Blue), enabled: Bool.False, focus_name: Named("docs-link") }),
			|| SigUi.link("Docs", { on_press: Signals.handle(|_| []), size: Small, tint: Tinted(Blue), enabled: Signals.const(Bool.False), focus_name: Named(Signals.const("docs-link")) }),
		),
		case("submit_button default", || TeaUi.submit_button("Save", {}), || SigUi.submit_button("Save", {})),
		case(
			"submit_button customized",
			|| TeaUi.submit_button("Create", { bezel: AccessoryBar, tint: Tinted(Green), icon: Symbol("plus"), enabled: Bool.False, size: Large, width: Fill, focus_name: Named("submit-btn") }),
			|| SigUi.submit_button("Create", { bezel: AccessoryBar, tint: Tinted(Green), icon: Symbol("plus"), enabled: Signals.const(Bool.False), size: Large, width: Fill, focus_name: Named(Signals.const("submit-btn")) }),
		),
		case(
			"text_field default",
			|| TeaUi.text_field("", { label: "Field", on_input: |_| Noop }),
			|| SigUi.text_field("", { label: "Field", on_input: Signals.handle(|_| []) }),
		),
		case(
			"text_field customized",
			|| TeaUi.text_field("Alice", { label: "Name", label_placement: Above, on_input: |_| Noop, placeholder: "Full name", bezel: Rounded, tint: Tinted(Purple), substitutions: Off, enabled: Bool.False, size: Small, width: Fixed(220), squeeze: Resist, focus_name: Named("name-field") }),
			|| SigUi.text_field("Alice", { label: "Name", label_placement: Above, on_input: Signals.handle(|_| []), placeholder: "Full name", bezel: Rounded, tint: Tinted(Purple), substitutions: Off, enabled: Signals.const(Bool.False), size: Small, width: Fixed(220), squeeze: Resist, focus_name: Named(Signals.const("name-field")) }),
		),
		case(
			"token_field default",
			|| TeaUi.token_field([], { label: "Tokens", on_change: |_| Noop }),
			|| SigUi.token_field(Signals.const([]), { label: "Tokens", on_change: Signals.handle(|_| []) }),
		),
		case(
			"token_field customized",
			|| TeaUi.token_field(["roc", "macos"], { label: "Tags", label_placement: Leading, on_change: |_| Noop, placeholder: "Add tag", border: NoBorder({ color: Label, background: Clear }), tint: Tinted(Teal), enabled: Bool.False, size: Small, width: Fill, focus_name: Named("tags-field") }),
			|| SigUi.token_field(Signals.const(["roc", "macos"]), { label: "Tags", label_placement: Leading, on_change: Signals.handle(|_| []), placeholder: "Add tag", border: NoBorder({ color: Label, background: Clear }), tint: Tinted(Teal), enabled: Signals.const(Bool.False), size: Small, width: Fill, focus_name: Named(Signals.const("tags-field")) }),
		),
		case(
			"caret_field default",
			|| TeaUi.caret_field({ text: "", selection: { start: 0, end: 0 } }, { label: "Field", on_edit: |_| Noop, on_select: |_| Noop }),
			|| SigUi.caret_field(Signals.const({ text: "", selection: { start: 0, end: 0 } }), { label: "Field", on_edit: Signals.handle(|_| []), on_select: Signals.handle(|_| []) }),
		),
		case(
			"caret_field customized",
			|| TeaUi.caret_field({ text: "hello", selection: { start: 1, end: 4 } }, { label: "Query", label_placement: Above, on_edit: |_| Noop, on_select: |_| Noop, placeholder: "Type...", bezel: Rounded, tint: Tinted(Blue), substitutions: Off, enabled: Bool.False, size: Large, width: Fixed(260), focus_name: Named("caret-field") }),
			|| SigUi.caret_field(Signals.const({ text: "hello", selection: { start: 1, end: 4 } }), { label: "Query", label_placement: Above, on_edit: Signals.handle(|_| []), on_select: Signals.handle(|_| []), placeholder: "Type...", bezel: Rounded, tint: Tinted(Blue), substitutions: Off, enabled: Signals.const(Bool.False), size: Large, width: Fixed(260), focus_name: Named(Signals.const("caret-field")) }),
		),
		case(
			"secure_field default",
			|| TeaUi.secure_field("", { label: "Secret", on_input: |_| Noop }),
			|| SigUi.secure_field("", { label: "Secret", on_input: Signals.handle(|_| []) }),
		),
		case(
			"secure_field customized",
			|| TeaUi.secure_field("pw", { label: "Password", label_placement: Leading, on_input: |_| Noop, placeholder: "Required", border: NoBorder({ color: Label, background: Clear }), tint: Tinted(Red), enabled: Bool.False, size: Small, width: Fixed(200), focus_name: Named("pw-field") }),
			|| SigUi.secure_field("pw", { label: "Password", label_placement: Leading, on_input: Signals.handle(|_| []), placeholder: "Required", border: NoBorder({ color: Label, background: Clear }), tint: Tinted(Red), enabled: Signals.const(Bool.False), size: Small, width: Fixed(200), focus_name: Named(Signals.const("pw-field")) }),
		),
		case(
			"search_field default",
			|| TeaUi.search_field("", { label: "Search", on_input: |_| Noop }),
			|| SigUi.search_field("", { label: "Search", on_input: Signals.handle(|_| []) }),
		),
		case(
			"search_field customized",
			|| TeaUi.search_field("roc", { label: "Filter", label_placement: Above, on_input: |_| Noop, placeholder: "Find", tint: Tinted(Blue), substitutions: Off, enabled: Bool.False, size: Small, width: Fill, focus_name: Named("search-field") }),
			|| SigUi.search_field("roc", { label: "Filter", label_placement: Above, on_input: Signals.handle(|_| []), placeholder: "Find", tint: Tinted(Blue), substitutions: Off, enabled: Signals.const(Bool.False), size: Small, width: Fill, focus_name: Named(Signals.const("search-field")) }),
		),
		case(
			"combo_box default",
			|| TeaUi.combo_box("", { label: "Combo", suggestions: [], on_input: |_| Noop }),
			|| SigUi.combo_box("", { label: "Combo", suggestions: Signals.const([]), on_input: Signals.handle(|_| []) }),
		),
		case(
			"combo_box customized",
			|| TeaUi.combo_box("One", { label: "Pick", label_placement: Leading, suggestions: ["One", "Two"], on_input: |_| Noop, placeholder: "Choose", tint: Tinted(Orange), substitutions: Off, enabled: Bool.False, size: Small, width: Fixed(180), focus_name: Named("combo-field") }),
			|| SigUi.combo_box("One", { label: "Pick", label_placement: Leading, suggestions: Signals.const(["One", "Two"]), on_input: Signals.handle(|_| []), placeholder: "Choose", tint: Tinted(Orange), substitutions: Off, enabled: Signals.const(Bool.False), size: Small, width: Fixed(180), focus_name: Named(Signals.const("combo-field")) }),
		),
		case(
			"text_area default",
			|| TeaUi.text_area("", { label: "Area", on_input: |_| Noop }),
			|| SigUi.text_area("", { label: "Area", on_input: Signals.handle(|_| []) }),
		),
		case(
			"text_area customized",
			|| TeaUi.text_area("Body", { label: "Notes", label_placement: Above, on_input: |_| Noop, design: Monospaced, substitutions: Off, enabled: Bool.False, border: NoBorder, size: Small, width: Fill, height: Fixed(160), tint: Tinted(Blue), focus_name: Named("notes-area") }),
			|| SigUi.text_area("Body", { label: "Notes", label_placement: Above, on_input: Signals.handle(|_| []), design: Monospaced, substitutions: Off, enabled: Signals.const(Bool.False), border: NoBorder, size: Small, width: Fill, height: Fixed(160), tint: Tinted(Blue), focus_name: Named(Signals.const("notes-area")) }),
		),
		case(
			"checkbox default",
			|| TeaUi.checkbox("Check", { checked: Bool.False, on_change: |_| Noop }),
			|| SigUi.checkbox("Check", { checked: Signals.const(Bool.False), on_change: Signals.handle(|_| []) }),
		),
		case(
			"checkbox customized",
			|| TeaUi.checkbox("Enable", { checked: Bool.True, on_change: |_| Noop, enabled: Bool.False, size: Small, tint: Tinted(Green), width: Fill, focus_name: Named("chk") }),
			|| SigUi.checkbox("Enable", { checked: Signals.const(Bool.True), on_change: Signals.handle(|_| []), enabled: Signals.const(Bool.False), size: Small, tint: Tinted(Green), width: Fill, focus_name: Named(Signals.const("chk")) }),
		),
		case(
			"toggle_switch default",
			|| TeaUi.toggle_switch("Switch", { checked: Bool.False, on_change: |_| Noop }),
			|| SigUi.toggle_switch("Switch", { checked: Signals.const(Bool.False), on_change: Signals.handle(|_| []) }),
		),
		case(
			"toggle_switch customized",
			|| TeaUi.toggle_switch("Sync", { checked: Bool.True, on_change: |_| Noop, label_placement: Leading, enabled: Bool.False, size: Large, focus_name: Named("sw") }),
			|| SigUi.toggle_switch("Sync", { checked: Signals.const(Bool.True), on_change: Signals.handle(|_| []), label_placement: Leading, enabled: Signals.const(Bool.False), size: Large, focus_name: Named(Signals.const("sw")) }),
		),
		case(
			"aggregate_checkbox default",
			|| TeaUi.aggregate_checkbox("All", { state: Mixed, on_change: |_| Noop }),
			|| SigUi.aggregate_checkbox("All", { state: Signals.const(Mixed), on_change: Signals.handle(|_| []) }),
		),
		case(
			"aggregate_checkbox customized",
			|| TeaUi.aggregate_checkbox("Select All", { state: Checked, on_change: |_| Noop, enabled: Bool.False, size: Mini, tint: Tinted(Purple), focus_name: Named("agg") }),
			|| SigUi.aggregate_checkbox("Select All", { state: Signals.const(Checked), on_change: Signals.handle(|_| []), enabled: Signals.const(Bool.False), size: Mini, tint: Tinted(Purple), focus_name: Named(Signals.const("agg")) }),
		),
		case(
			"disclosure default",
			|| TeaUi.disclosure({ title: "More", expanded: Bool.False, on_toggle: |_| Noop }, || TeaUi.empty()),
			|| SigUi.disclosure({ title: "More", expanded: Signals.const(Bool.False), on_toggle: Signals.handle(|_| []) }, || SigUi.empty()),
		),
		case(
			"disclosure expanded",
			|| TeaUi.disclosure({ title: "Details", expanded: Bool.True, on_toggle: |_| Noop, enabled: Bool.False, spacing: 12, size: Small, tint: Tinted(Blue), width: Fill, focus_name: Named("disc") }, || TeaUi.empty()),
			|| SigUi.disclosure({ title: "Details", expanded: Signals.const(Bool.True), on_toggle: Signals.handle(|_| []), enabled: Signals.const(Bool.False), spacing: 12, size: Small, tint: Tinted(Blue), width: Fill, focus_name: Named(Signals.const("disc")) }, || SigUi.empty()),
		),
		case(
			"slider default",
			|| TeaUi.slider(0, { label: "Slider", range: { min: 0, max: 9 }, on_input: |_| Noop }),
			|| SigUi.slider(Signals.const(0), { label: "Slider", range: Signals.const({ min: 0, max: 9 }), on_input: Signals.handle(|_| []) }),
		),
		case(
			"slider customized",
			|| TeaUi.slider(5, { label: "Volume", label_placement: Above, range: { min: 0, max: 10 }, on_input: |_| Noop, enabled: Bool.False, size: Small, tint: Tinted(Orange), width: Fixed(200), focus_name: Named("vol") }),
			|| SigUi.slider(Signals.const(5), { label: "Volume", label_placement: Above, range: Signals.const({ min: 0, max: 10 }), on_input: Signals.handle(|_| []), enabled: Signals.const(Bool.False), size: Small, tint: Tinted(Orange), width: Fixed(200), focus_name: Named(Signals.const("vol")) }),
		),
		case(
			"stepper default",
			|| TeaUi.stepper(0, { label: "Stepper", range: { min: 0, max: 9 }, on_change: |_| Noop }),
			|| SigUi.stepper(Signals.const(0), { label: "Stepper", range: Signals.const({ min: 0, max: 9 }), on_change: Signals.handle(|_| []) }),
		),
		case(
			"stepper customized",
			|| TeaUi.stepper(4, { label: "Copies", label_placement: Leading, range: { min: 1, max: 20 }, step: 2, on_change: |_| Noop, enabled: Bool.False, size: Small, focus_name: Named("copies") }),
			|| SigUi.stepper(Signals.const(4), { label: "Copies", label_placement: Leading, range: Signals.const({ min: 1, max: 20 }), step: Signals.const(2), on_change: Signals.handle(|_| []), enabled: Signals.const(Bool.False), size: Small, focus_name: Named(Signals.const("copies")) }),
		),
		case(
			"level_indicator default",
			|| TeaUi.level_indicator(0, { label: "Level", range: { min: 0, max: 9 } }),
			|| SigUi.level_indicator(Signals.const(0), { label: "Level", range: Signals.const({ min: 0, max: 9 }) }),
		),
		case(
			"level_indicator customized",
			|| TeaUi.level_indicator(7, { label: "Battery", label_placement: Above, range: { min: 0, max: 10 }, size: Small, tint: Tinted(Green), width: Fixed(140) }),
			|| SigUi.level_indicator(Signals.const(7), { label: "Battery", label_placement: Above, range: Signals.const({ min: 0, max: 10 }), size: Small, tint: Tinted(Green), width: Fixed(140) }),
		),
		case(
			"color_well default",
			|| TeaUi.color_well(0, { label: "Color", on_change: |_| Noop }),
			|| SigUi.color_well(Signals.const(0), { label: "Color", on_change: Signals.handle(|_| []) }),
		),
		case(
			"color_well customized",
			|| TeaUi.color_well(0x336699, { label: "Ink", label_placement: Leading, style: Minimal, on_change: |_| Noop, enabled: Bool.False, size: Small, focus_name: Named("ink") }),
			|| SigUi.color_well(Signals.const(0x336699), { label: "Ink", label_placement: Leading, style: Minimal, on_change: Signals.handle(|_| []), enabled: Signals.const(Bool.False), size: Small, focus_name: Named(Signals.const("ink")) }),
		),
		case(
			"date_picker default",
			|| TeaUi.date_picker(sample_date, { label: "Date", on_change: |_| Noop }),
			|| SigUi.date_picker(Signals.const(sample_date), { label: "Date", on_change: Signals.handle(|_| []) }),
		),
		case(
			"date_picker customized",
			|| TeaUi.date_picker(sample_date, { label: "Due", label_placement: Above, style: Calendar, on_change: |_| Noop, enabled: Bool.False, size: Small, focus_name: Named("due") }),
			|| SigUi.date_picker(Signals.const(sample_date), { label: "Due", label_placement: Above, style: Calendar, on_change: Signals.handle(|_| []), enabled: Signals.const(Bool.False), size: Small, focus_name: Named(Signals.const("due")) }),
		),
		case(
			"time_picker default",
			|| TeaUi.time_picker(sample_time, { label: "Time", on_change: |_| Noop }),
			|| SigUi.time_picker(Signals.const(sample_time), { label: "Time", on_change: Signals.handle(|_| []) }),
		),
		case(
			"time_picker customized",
			|| TeaUi.time_picker(sample_time, { label: "Alarm", label_placement: Leading, style: Clock, precision: Seconds, on_change: |_| Noop, enabled: Bool.False, size: Small, focus_name: Named("alarm") }),
			|| SigUi.time_picker(Signals.const(sample_time), { label: "Alarm", label_placement: Leading, style: Clock, precision: Seconds, on_change: Signals.handle(|_| []), enabled: Signals.const(Bool.False), size: Small, focus_name: Named(Signals.const("alarm")) }),
		),
		case(
			"dropdown default",
			|| TeaUi.dropdown("A", { label: "Choice", choices: TeaUi.choices(["A"]), on_change: |_| Noop }),
			|| SigUi.dropdown("A", { label: "Choice", choices: Signals.const(SigUi.choices(["A"])), on_change: Signals.handle(|_| []) }),
		),
		case(
			"dropdown customized",
			|| TeaUi.dropdown("B", { label: "Mode", label_placement: Above, choices: TeaUi.choices(["A", "B"]), on_change: |_| Noop, enabled: Bool.False, size: Small, tint: Tinted(Blue), width: Fixed(160), focus_name: Named("mode") }),
			|| SigUi.dropdown("B", { label: "Mode", label_placement: Above, choices: Signals.const(SigUi.choices(["A", "B"])), on_change: Signals.handle(|_| []), enabled: Signals.const(Bool.False), size: Small, tint: Tinted(Blue), width: Fixed(160), focus_name: Named(Signals.const("mode")) }),
		),
		case(
			"segmented default",
			|| TeaUi.segmented("A", { label: "Choice", choices: TeaUi.choices(["A"]), on_change: |_| Noop }),
			|| SigUi.segmented("A", { label: "Choice", choices: Signals.const(SigUi.choices(["A"])), on_change: Signals.handle(|_| []) }),
		),
		case(
			"segmented customized",
			|| TeaUi.segmented("B", { label: "View", label_placement: Leading, choices: TeaUi.choices(["A", "B"]), on_change: |_| Noop, enabled: Bool.False, size: Small, tint: Tinted(Purple), width: Fixed(200), focus_name: Named("view-seg") }),
			|| SigUi.segmented("B", { label: "View", label_placement: Leading, choices: Signals.const(SigUi.choices(["A", "B"])), on_change: Signals.handle(|_| []), enabled: Signals.const(Bool.False), size: Small, tint: Tinted(Purple), width: Fixed(200), focus_name: Named(Signals.const("view-seg")) }),
		),
		case(
			"radio_group default",
			|| TeaUi.radio_group("A", { label: "Choice", choices: TeaUi.choices(["A"]), on_change: |_| Noop }),
			|| SigUi.radio_group("A", { label: "Choice", choices: Signals.const(SigUi.choices(["A"])), on_change: Signals.handle(|_| []) }),
		),
		case(
			"radio_group customized",
			|| TeaUi.radio_group("B", { label: "Kind", label_placement: Above, direction: Horizontal, choices: TeaUi.choices(["A", "B"]), on_change: |_| Noop, enabled: Bool.False, size: Small, tint: Tinted(Teal), focus_name: Named("kind") }),
			|| SigUi.radio_group("B", { label: "Kind", label_placement: Above, direction: Horizontal, choices: Signals.const(SigUi.choices(["A", "B"])), on_change: Signals.handle(|_| []), enabled: Signals.const(Bool.False), size: Small, tint: Tinted(Teal), focus_name: Named(Signals.const("kind")) }),
		),
		case(
			"tabs default",
			|| TeaUi.tabs("A", { label: "Tabs", choices: TeaUi.choices(["A"]), on_change: |_| Noop, page: |_| TeaUi.empty() }),
			|| SigUi.tabs("A", { label: "Tabs", choices: SigUi.choices(["A"]), on_change: Signals.handle(|_| []), page: |_| SigUi.empty() }),
		),
		case(
			"tabs customized",
			|| TeaUi.tabs("B", { label: "Sections", choices: TeaUi.choices(["A", "B"]), on_change: |_| Noop, page: |_| TeaUi.empty(), spacing: 12, size: Small, tint: Tinted(Blue) }),
			|| SigUi.tabs("B", { label: "Sections", choices: SigUi.choices(["A", "B"]), on_change: Signals.handle(|_| []), page: |_| SigUi.empty(), spacing: 12, size: Small, tint: Tinted(Blue) }),
		),
		case("image default", || TeaUi.image("star.fill", {}), || SigUi.image("star.fill", {})),
		case(
			"image customized",
			|| TeaUi.image("star.fill", { color: Orange, weight: Bold, rendering: Hierarchical, style: Title1, width: Fixed(32), height: Fixed(32) }),
			|| SigUi.image("star.fill", { color: Orange, weight: Bold, rendering: Hierarchical, style: Title1, width: Fixed(32), height: Fixed(32) }),
		),
		case("asset_image default", || TeaUi.asset_image("a.png", { description: Decorative }), || SigUi.asset_image("a.png", { description: Decorative })),
		case(
			"asset_image customized",
			|| TeaUi.asset_image("cover.png", { description: Described("Album cover"), scaling: Stretch, width: Fixed(80), height: Fixed(80) }),
			|| SigUi.asset_image("cover.png", { description: Described("Album cover"), scaling: Stretch, width: Fixed(80), height: Fixed(80) }),
		),
		case(
			"file_image default",
			|| TeaUi.file_image(NoFile, { description: Decorative }),
			|| SigUi.file_image(Signals.const(NoFile), { description: Signals.const(Decorative) }),
		),
		case(
			"file_image customized",
			|| TeaUi.file_image(NoFile, { description: Described("Preview"), scaling: Stretch, width: Fixed(100), height: Fixed(100), on_fail: Handled(|_| Noop) }),
			|| SigUi.file_image(Signals.const(NoFile), { description: Signals.const(Described("Preview")), scaling: Stretch, width: Fixed(100), height: Fixed(100), on_fail: Handled(Signals.handle(|_| [])) }),
		),
		case("dock_tile default", || TeaUi.dock_tile({}), || SigUi.dock_tile({})),
		case(
			"dock_tile customized",
			|| TeaUi.dock_tile({ badge: Badge("3"), progress: Determinate({ completed: 50, total: 100 }) }),
			|| SigUi.dock_tile({ badge: Signals.const(Badge("3")), progress: Signals.const(Determinate({ completed: 50, total: 100 })) }),
		),
		case(
			"progress_bar default",
			|| TeaUi.progress_bar(Idle, { label: "Bar" }),
			|| SigUi.progress_bar(Signals.const(Idle), { label: "Bar" }),
		),
		case(
			"progress_bar customized",
			|| TeaUi.progress_bar(Determinate({ completed: 40, total: 100 }), { label: "Upload", label_placement: Above, size: Small, tint: Tinted(Blue), width: Fixed(200) }),
			|| SigUi.progress_bar(Signals.const(Determinate({ completed: 40, total: 100 })), { label: "Upload", label_placement: Above, size: Small, tint: Tinted(Blue), width: Fixed(200) }),
		),
		case(
			"progress_spinner default",
			|| TeaUi.progress_spinner(Indeterminate, { label: "Spinner" }),
			|| SigUi.progress_spinner(Signals.const(Indeterminate), { label: "Spinner" }),
		),
		case(
			"progress_spinner customized",
			|| TeaUi.progress_spinner(Determinate({ completed: 65, total: 100 }), { label: "Loading", label_placement: Leading, size: Small }),
			|| SigUi.progress_spinner(Signals.const(Determinate({ completed: 65, total: 100 })), { label: "Loading", label_placement: Leading, size: Small }),
		),
		case(
			"shortcut default",
			|| TeaUi.shortcut([TeaUi.plain_key("a")], { on_key: Noop }),
			|| SigUi.shortcut([SigUi.plain_key("a")], { on_key: Signals.handle(|_| []) }),
		),
		case(
			"shortcut customized",
			|| TeaUi.shortcut([TeaUi.with_shift(TeaUi.command_key("k"))], { on_key: Noop }),
			|| SigUi.shortcut([SigUi.with_shift(SigUi.command_key("k"))], { on_key: Signals.handle(|_| []) }),
		),
		case(
			"edit_command default",
			|| TeaUi.edit_command(Undo, { on_run: Noop }),
			|| SigUi.edit_command(Undo, { on_run: Signals.handle(|_| []) }),
		),
		case(
			"edit_command customized",
			|| TeaUi.edit_command(Undo, { on_run: Noop, enabled: Bool.False, title: Titled("Undo Move") }),
			|| SigUi.edit_command(Undo, { on_run: Signals.handle(|_| []), enabled: Signals.const(Bool.False), title: Titled(Signals.const("Undo Move")) }),
		),
		case(
			"paste_files default",
			|| TeaUi.paste_files({ on_files: |_| Noop }),
			|| SigUi.paste_files({ on_files: Signals.handle(|_| []) }),
		),
		case(
			"paste_files customized",
			|| TeaUi.paste_files({ on_files: |_| Noop, pictures: Take, folders: Take }),
			|| SigUi.paste_files({ on_files: Signals.handle(|_| []), pictures: Take, folders: Take }),
		),
		case(
			"paste_text default",
			|| TeaUi.paste_text({ on_text: |_| Noop }),
			|| SigUi.paste_text({ on_text: Signals.handle(|_| []) }),
		),
		case(
			"paste_text customized",
			|| TeaUi.paste_text({ on_text: |_| Noop }),
			|| SigUi.paste_text({ on_text: Signals.handle(|_| []) }),
		),
		case(
			"menu_action default",
			|| TeaUi.menu_action({ title: "Open", on_run: Noop }),
			|| SigUi.menu_action({ title: "Open", on_run: Signals.handle(|_| []) }),
		),
		case(
			"menu_action customized",
			|| TeaUi.menu_action({ title: "Export", on_run: Noop, key: Key(TeaUi.command_key("e")), icon: Symbol("square.and.arrow.up"), enabled: Bool.False, always_enabled: Bool.True }),
			|| SigUi.menu_action({ title: "Export", on_run: Signals.handle(|_| []), key: Key(SigUi.command_key("e")), icon: Symbol("square.and.arrow.up"), enabled: Signals.const(Bool.False), always_enabled: Bool.True }),
		),
		case(
			"menu_toggle default",
			|| TeaUi.menu_toggle("Show", { checked: Bool.False, on_toggle: |_| Noop }),
			|| SigUi.menu_toggle("Show", { checked: Signals.const(Bool.False), on_toggle: Signals.handle(|_| []) }),
		),
		case(
			"menu_toggle customized",
			|| TeaUi.menu_toggle("Wrap Lines", { checked: Bool.True, on_toggle: |_| Noop, key: Key(TeaUi.command_key("l")), enabled: Bool.False, always_enabled: Bool.True }),
			|| SigUi.menu_toggle("Wrap Lines", { checked: Signals.const(Bool.True), on_toggle: Signals.handle(|_| []), key: Key(SigUi.command_key("l")), enabled: Signals.const(Bool.False), always_enabled: Bool.True }),
		),
		case("menu default", || TeaUi.menu("Menu", []), || SigUi.menu("Menu", [])),
		case("menu customized", || TeaUi.menu("File", [TeaUi.menu_separator()]), || SigUi.menu("File", [SigUi.menu_separator()])),
		case("menu_separator default", || TeaUi.menu_separator(), || SigUi.menu_separator()),
		case("menu_separator customized", || TeaUi.menu_separator(), || SigUi.menu_separator()),
		case("menu_bar default", || TeaUi.menu_bar({}, []), || SigUi.menu_bar({}, [])),
		case(
			"menu_bar customized",
			|| TeaUi.menu_bar({ settings: [TeaUi.menu_separator()], view: [TeaUi.menu_separator()] }, [TeaUi.menu("Tools", [])]),
			|| SigUi.menu_bar({ settings: [SigUi.menu_separator()], view: [SigUi.menu_separator()] }, [SigUi.menu("Tools", [])]),
		),
		case("context_menu default", || TeaUi.context_menu([], TeaUi.empty()), || SigUi.context_menu([], SigUi.empty())),
		case("context_menu customized", || TeaUi.context_menu([TeaUi.menu_separator()], TeaUi.empty()), || SigUi.context_menu([SigUi.menu_separator()], SigUi.empty())),
		case("menu_button default", || TeaUi.menu_button("Menu", { items: [] }), || SigUi.menu_button("Menu", { items: [] })),
		case(
			"menu_button customized",
			|| TeaUi.menu_button("Actions", { items: [TeaUi.menu_separator()], icon: Symbol("ellipsis.circle"), bezel: SmallSquare, tint: Tinted(Blue), enabled: Bool.False, size: Small, width: Fixed(120), focus_name: Named("actions-btn") }),
			|| SigUi.menu_button("Actions", { items: [SigUi.menu_separator()], icon: Symbol("ellipsis.circle"), bezel: SmallSquare, tint: Tinted(Blue), enabled: Signals.const(Bool.False), size: Small, width: Fixed(120), focus_name: Named(Signals.const("actions-btn")) }),
		),
		case(
			"status_item default",
			|| TeaUi.status_item("Item", { icon: Symbol("star") }, Menu([])),
			|| SigUi.status_item("Item", { icon: Signals.const(Symbol("star")) }, Menu([])),
		),
		case(
			"status_item customized",
			|| TeaUi.status_item("Quick", { icon: Symbol("bolt"), key: "quick", title: "Run", enabled: Bool.False }, Press(Noop)),
			|| SigUi.status_item("Quick", { icon: Signals.const(Symbol("bolt")), key: "quick", title: Signals.const("Run"), enabled: Signals.const(Bool.False) }, Press(Signals.handle(|_| []))),
		),
		case("toolbar default", || TeaUi.toolbar({}, []), || SigUi.toolbar({}, [])),
		case(
			"toolbar customized",
			|| TeaUi.toolbar({ style: Unified, display: IconAndLabel, id: "main-tb", customizable: Bool.True }, [TeaUi.toolbar_flexible_space()]),
			|| SigUi.toolbar({ style: Unified, display: IconAndLabel, id: "main-tb", customizable: Bool.True }, [SigUi.toolbar_flexible_space()]),
		),
		case(
			"toolbar_button default",
			|| TeaUi.toolbar_button({ title: "Open", on_run: Noop }, { key: "open" }),
			|| SigUi.toolbar_button({ title: "Open", on_run: Signals.handle(|_| []) }, { key: "open" }),
		),
		case(
			"toolbar_button customized",
			|| TeaUi.toolbar_button({ title: "Sync", on_run: Noop, icon: Symbol("arrow.clockwise"), enabled: Bool.False }, { key: "sync" }),
			|| SigUi.toolbar_button({ title: "Sync", on_run: Signals.handle(|_| []), icon: Symbol("arrow.clockwise"), enabled: Signals.const(Bool.False) }, { key: "sync" }),
		),
		case("toolbar_menu default", || TeaUi.toolbar_menu("More", { key: "more", items: [] }), || SigUi.toolbar_menu("More", { key: "more", items: [] })),
		case(
			"toolbar_menu customized",
			|| TeaUi.toolbar_menu("Export", { key: "export", items: [TeaUi.menu_separator()], icon: Symbol("square.and.arrow.up"), enabled: Bool.False }),
			|| SigUi.toolbar_menu("Export", { key: "export", items: [SigUi.menu_separator()], icon: Symbol("square.and.arrow.up"), enabled: Signals.const(Bool.False) }),
		),
		case(
			"toolbar_search default",
			|| TeaUi.toolbar_search("", { label: "Notes", on_input: |_| Noop }),
			|| SigUi.toolbar_search("", { label: "Notes", on_input: Signals.handle(|_| []) }),
		),
		case(
			"toolbar_search customized",
			|| TeaUi.toolbar_search("query", { label: "Find", on_input: |_| Noop, on_submit: Handled(Noop), placeholder: "Search notes" }),
			|| SigUi.toolbar_search("query", { label: "Find", on_input: Signals.handle(|_| []), on_submit: Handled(Signals.handle(|_| [])), placeholder: "Search notes" }),
		),
		case("toolbar_space default", || TeaUi.toolbar_space(), || SigUi.toolbar_space()),
		case("toolbar_space customized", || TeaUi.toolbar_space(), || SigUi.toolbar_space()),
		case("toolbar_flexible_space default", || TeaUi.toolbar_flexible_space(), || SigUi.toolbar_flexible_space()),
		case("toolbar_flexible_space customized", || TeaUi.toolbar_flexible_space(), || SigUi.toolbar_flexible_space()),
		case("toolbar_toggle_sidebar default", || TeaUi.toolbar_toggle_sidebar(), || SigUi.toolbar_toggle_sidebar()),
		case("toolbar_toggle_sidebar customized", || TeaUi.toolbar_toggle_sidebar(), || SigUi.toolbar_toggle_sidebar()),
		case("toolbar_sidebar_separator default", || TeaUi.toolbar_sidebar_separator(), || SigUi.toolbar_sidebar_separator()),
		case("toolbar_sidebar_separator customized", || TeaUi.toolbar_sidebar_separator(), || SigUi.toolbar_sidebar_separator()),
		case("toolbar_toggle_inspector default", || TeaUi.toolbar_toggle_inspector(), || SigUi.toolbar_toggle_inspector()),
		case("toolbar_toggle_inspector customized", || TeaUi.toolbar_toggle_inspector(), || SigUi.toolbar_toggle_inspector()),
		case("toolbar_inspector_separator default", || TeaUi.toolbar_inspector_separator(), || SigUi.toolbar_inspector_separator()),
		case("toolbar_inspector_separator customized", || TeaUi.toolbar_inspector_separator(), || SigUi.toolbar_inspector_separator()),
		case(
			"file_button default",
			|| TeaUi.file_button("File", { on_files: |_| Noop }),
			|| SigUi.file_button("File", { on_files: Signals.handle(|_| []) }),
		),
		case(
			"file_button customized",
			|| TeaUi.file_button("Import", { on_files: |_| Noop, bezel: FlexiblePush, tint: Tinted(Orange), icon: Symbol("folder"), size: Small, width: Fixed(130), focus_name: Named("import-btn") }),
			|| SigUi.file_button("Import", { on_files: Signals.handle(|_| []), bezel: FlexiblePush, tint: Tinted(Orange), icon: Symbol("folder"), size: Small, width: Fixed(130), focus_name: Named(Signals.const("import-btn")) }),
		),
		case(
			"drop_zone default",
			|| TeaUi.drop_zone({ on_drop: |_| Noop }, TeaUi.empty()),
			|| SigUi.drop_zone({ on_drop: Signals.handle(|_| []) }, SigUi.empty()),
		),
		case(
			"drop_zone customized",
			|| TeaUi.drop_zone({ label: "Drop files", on_drop: |_| Noop, folders: Take, padding: All(24), radius: 6, outline: WhileDragging, width: Fill, height: Fixed(120) }, TeaUi.empty()),
			|| SigUi.drop_zone({ label: "Drop files", on_drop: Signals.handle(|_| []), folders: Take, padding: All(24), radius: 6, outline: WhileDragging, width: Fill, height: Fixed(120) }, SigUi.empty()),
		),
		case(
			"drag_source default",
			|| TeaUi.drag_source({ name: "Out.txt", on_drop: |_| Noop }, TeaUi.empty()),
			|| SigUi.drag_source({ name: Signals.const("Out.txt"), on_drop: Signals.handle(|_| []) }, SigUi.empty()),
		),
		case(
			"drag_source customized",
			|| TeaUi.drag_source({ name: "Report.pdf", on_drop: |_| Noop, width: Fixed(120), height: Fixed(40) }, TeaUi.empty()),
			|| SigUi.drag_source({ name: Signals.const("Report.pdf"), on_drop: Signals.handle(|_| []), width: Fixed(120), height: Fixed(40) }, SigUi.empty()),
		),
		case(
			"hover default",
			|| TeaUi.hover({ on_hover: |_| Noop }, TeaUi.empty()),
			|| SigUi.hover({ on_hover: Signals.handle(|_| []) }, SigUi.empty()),
		),
		case(
			"hover customized",
			|| TeaUi.hover({ on_hover: |_| Noop }, TeaUi.text("Over", {})),
			|| SigUi.hover({ on_hover: Signals.handle(|_| []) }, SigUi.text("Over", {})),
		),
		case("tooltip default", || TeaUi.tooltip("Help", TeaUi.empty()), || SigUi.tooltip("Help", SigUi.empty())),
		case(
			"tooltip customized",
			|| TeaUi.tooltip("Keyboard shortcut: Cmd+K", TeaUi.text("Hint", {})),
			|| SigUi.tooltip("Keyboard shortcut: Cmd+K", SigUi.text("Hint", {})),
		),
		case(
			"popover default",
			|| TeaUi.popover({ presentation: Dismissed, on_dismiss: Handled(Noop), label: "Popover", content: || TeaUi.text("Shown", {}) }, TeaUi.empty()),
			|| SigUi.popover({ presentation: Signals.const(Dismissed), on_dismiss: Signals.handle(|_| []), label: "Popover", content: || SigUi.text("Shown", {}) }, SigUi.empty()),
		),
		case(
			"popover presented",
			|| TeaUi.popover({ presentation: Presented, on_dismiss: Handled(Noop), label: "Filters", edge: Above, content: || TeaUi.text("Shown", {}) }, TeaUi.empty()),
			|| SigUi.popover({ presentation: Signals.const(Presented), on_dismiss: Signals.handle(|_| []), label: "Filters", edge: Above, content: || SigUi.text("Shown", {}) }, SigUi.empty()),
		),
		case(
			"surface default",
			|| TeaUi.surface([], { description: Decorative }),
			|| SigUi.surface(Signals.const([]), { description: Decorative }),
		),
		case(
			"surface customized",
			|| TeaUi.surface([], { description: Described({ label: "Canvas" }), on_pointer: Handled(|_| Noop), on_size: Handled(|_| Noop), on_hover: Handled(|_| Noop), squeeze: Resist, width: Fill, height: Fixed(200) }),
			|| SigUi.surface(Signals.const([]), { description: Described({ label: "Canvas" }), on_pointer: Handled(Signals.handle(|_| [])), on_size: Handled(Signals.handle(|_| [])), on_hover: Handled(Signals.handle(|_| [])), squeeze: Resist, width: Fill, height: Fixed(200) }),
		),
		case("overlay default", || TeaUi.overlay({}, TeaUi.empty(), TeaUi.empty()), || SigUi.overlay({}, SigUi.empty(), SigUi.empty())),
		case(
			"overlay customized",
			|| TeaUi.overlay({ horizontal: Trailing, vertical: Top, sized_by: Foreground, padding: All(8), width: Fill, height: Fixed(100) }, TeaUi.empty(), TeaUi.empty()),
			|| SigUi.overlay({ horizontal: Trailing, vertical: Top, sized_by: Foreground, padding: All(8), width: Fill, height: Fixed(100) }, SigUi.empty(), SigUi.empty()),
		),
		case("divider default", || TeaUi.divider(), || SigUi.divider()),
		case("divider customized", || TeaUi.divider(), || SigUi.divider()),
		case("spacer default", || TeaUi.spacer(), || SigUi.spacer()),
		case("spacer customized", || TeaUi.spacer(), || SigUi.spacer()),
	]

	## Shared builder names declared in both `TeaUi.roc` and `SignalsUi.roc`.
	shared_builders : () -> List(Str)
	shared_builders = || {
		tea_names = tea_ui_source.split_on("\n").keep_oks(|line| builder_name(line, "-> View(msg)"))
		sig_names = sig_ui_source.split_on("\n").keep_oks(|line| builder_name(line, "-> Elem(ctx)"))
		tea_names.keep_if(|name| sig_names.contains(name))
	}

	## Shared builders missing from `cases`.
	missing : List(Case) -> List(Str)
	missing = |judged| {
		first_word = |name| name.split_on(" ").first() ?? name
		covered = judged.map(|{ name, .. }| first_word(name))
		shared_builders().drop_if(|name| covered.contains(name))
	}

	## Shared builders lacking at least two distinct cases (default + customized).
	single_case : List(Case) -> List(Str)
	single_case = |judged| {
		first_word = |name| name.split_on(" ").first() ?? name
		covered = judged.map(|{ name, .. }| first_word(name))
		shared_builders().keep_if(|name| covered.keep_if(|found| found == name).len() < 2)
	}

	## Run every parity case and return one formatted diff report per mismatch.
	mismatches : List(Case) -> List(Str)
	mismatches = |judged| {
		var $out = []
		for { name, tea, signals } in judged {
			tea_bytes = tea()
			sig_bytes = signals()
			match (decode_mount(tea_bytes), decode_mount(sig_bytes)) {
				(Ok(tea_nodes), Ok(sig_nodes)) => {
					trimmed_sig = drop_when_anchor(name, sig_nodes)
					if tea_nodes != trimmed_sig {
						$out = $out.append(format_diff(name, tea_nodes, trimmed_sig))
					}
				}
				(Err(err), _) => {
					$out = $out.append("${name}: failed to decode TEA mount batch: ${Str.inspect(err)}")
				}
				(_, Err(err)) => {
					$out = $out.append("${name}: failed to decode Signals mount batch: ${Str.inspect(err)}")
				}
			}
		}
		$out
	}

	## Decode a raw Protocol 28 mount command batch into canonical preorder nodes.
	decode_mount : List(U8) -> Try(List(NodeSummary), DecodeError)
	decode_mount = |batch| {
		if batch.is_empty() {
			return Ok([])
		}
		flags = read_u8(batch, 0)?
		if flags > 1 {
			return Err(BadBatchFlags(flags))
		}
		var $at = 1.U64
		var $nodes = Dict.empty()
		var $children = Dict.empty()
		var $parents = Dict.empty()
		var $templates = Dict.empty()

		# Match `Host.swift`'s `insert(_:parent:before:)`: when `before != 0`,
		# insert under the sibling's parent rather than the raw `parent` field.
		insert_child = |kids, parents, parent, before, node_id| {
			effective_parent = if (before == 0) parent else (parents.get(before) ?? parent)
			existing = kids.get(effective_parent) ?? []
			next = if before == 0 {
				existing.append(node_id)
			} else {
				insert_before(existing, before, node_id)
			}
			(kids.insert(effective_parent, next), parents.insert(node_id, effective_parent))
		}

		while $at < batch.len() {
			op = read_u8(batch, $at)?
			$at = $at + 1
			match op {
				1 => {
					# INST node parent before tpl holes... (skip row template instance payloads)
					raw_tpl = read_u32(batch, $at + 12)?
					$at = $at + 16
					holes = $templates.get(raw_tpl) ? |_| UnknownTemplate(raw_tpl)
					for hole_kind in holes {
						match hole_kind {
							1 | 6 => {
								(next_at, _s) = read_str(batch, $at)?
								$at = next_at
							}
							2 => {
								$at = skip_presence(batch, $at)?
							}
							3 => {}
							4 | 5 => {
								$at = $at + 4
							}
							_ => return Err(UnknownHoleKind(hole_kind))
						}
					}
				}
				7 => {
					# TEMPLATE tpl len bytes (parse hole kinds for any later INST, per StreamRemap.roc)
					raw_tpl = read_u32(batch, $at)?
					len = read_u32(batch, $at + 4)?.to_u64()
					payload_start = $at + 8
					if payload_start > batch.len() or len > batch.len() - payload_start {
						return Err(Truncated($at))
					}
					payload = batch.sublist({ start: payload_start, len })
					holes = parse_template_holes(payload)?
					$templates = $templates.insert(raw_tpl, holes)
					$at = payload_start + len
				}
				8 => {
					# ELEM node parent before expanded_name container:u8
					node_id = read_u32(batch, $at)?
					parent = read_u32(batch, $at + 4)?
					before = read_u32(batch, $at + 8)?
					(after_name, tag) = read_expanded_name(batch, $at + 12)?
					_container = read_u8(batch, after_name)?
					$at = after_name + 1
					$nodes = $nodes.insert(node_id, { kind: Elem(tag), attrs: [], props: [], listeners: [], refs: [] })
					(next_kids, next_parents) = insert_child($children, $parents, parent, before, node_id)
					$children = next_kids
					$parents = next_parents
				}
				9 => {
					# ATTR node expanded_name presence:u8 [val:str if presence==1]
					node_id = read_u32(batch, $at)?
					(after_name, local) = read_expanded_name(batch, $at + 4)?
					presence = read_u8(batch, after_name)?
					match presence {
						0 => {
							$at = after_name + 1
							$nodes = update_node($nodes, node_id, |n| { ..n, attrs: remove_attr(n.attrs, local) })?
						}
						1 => {
							(after_val, value) = read_str(batch, after_name + 1)?
							$at = after_val
							$nodes = update_node($nodes, node_id, |n| { ..n, attrs: set_attr(n.attrs, local, value) })?
						}
						_ => return Err(BadPresenceTag(presence))
					}
				}
				10 => {
					# TEXTNODE node parent before content:str
					node_id = read_u32(batch, $at)?
					parent = read_u32(batch, $at + 4)?
					before = read_u32(batch, $at + 8)?
					(after_text, text) = read_str(batch, $at + 12)?
					$at = after_text
					$nodes = $nodes.insert(node_id, { kind: Text(text), attrs: [], props: [], listeners: [], refs: [] })
					(next_kids, next_parents) = insert_child($children, $parents, parent, before, node_id)
					$children = next_kids
					$parents = next_parents
				}
				11 => {
					# LISTEN node handler:u32 event:str kind:u8 policies:u32
					node_id = read_u32(batch, $at)?
					_handler = read_u32(batch, $at + 4)?
					(after_event, event) = read_str(batch, $at + 8)?
					raw_kind = read_u8(batch, after_event)?
					raw_policies = read_u32(batch, after_event + 1)?
					# Normalize payload kind 1 -> 0 for unit-action events only.
					kind = if (raw_kind == 1 and is_unit_action_event(event)) 0 else raw_kind
					# Mask only bit 6 (64), which `Signals.attr_edited` sets on edited fields.
					policies = raw_policies.bitwise_and(U32.bitwise_not(64))
					$at = after_event + 5
					$nodes = update_node($nodes, node_id, |n| { ..n, listeners: n.listeners.append({ event, kind, policies }) })?
				}
				18 => {
					# REF op:u8 id:u32 [extra]
					ref_op = read_u8(batch, $at)?
					node_id = read_u32(batch, $at + 1)?
					var $next_at = $at + 5
					match ref_op {
						6 => {
							$next_at = $next_at + 3
						}
						7 => {
							var $edge = 0.U8
							while $edge < 2 {
								tag = read_u8(batch, $next_at)?
								$next_at = $next_at + 1
								if tag == 3 {
									$next_at = $next_at + 4
								}
								$edge = $edge + 1
							}
							$next_at = $next_at + 1
						}
						_ => {}
					}
					$at = $next_at
					$nodes = update_node($nodes, node_id, |n| { ..n, refs: n.refs.append(ref_op) })?
				}
				21 => {
					# PROP node prop:u8 value:str
					node_id = read_u32(batch, $at)?
					prop = read_u8(batch, $at + 4)?
					(after_val, value) = read_str(batch, $at + 5)?
					$at = after_val
					$nodes = update_node($nodes, node_id, |n| { ..n, props: n.props.append({ prop, value }) })?
				}
				26 => {
					# COMMENT node parent before data:str (normalized to Text(""))
					node_id = read_u32(batch, $at)?
					parent = read_u32(batch, $at + 4)?
					before = read_u32(batch, $at + 8)?
					(after_data, _data) = read_str(batch, $at + 12)?
					$at = after_data
					$nodes = $nodes.insert(node_id, { kind: Text(""), attrs: [], props: [], listeners: [], refs: [] })
					(next_kids, next_parents) = insert_child($children, $parents, parent, before, node_id)
					$children = next_kids
					$parents = next_parents
				}
				_ => return Err(UnknownOpcode(op))
			}
		}

		canonicalize($nodes, $children, 0)
	}
}

RawNode : {
	kind : UiParity.NodeKind,
	attrs : List(UiParity.Attr),
	props : List(UiParity.Prop),
	listeners : List(UiParity.Listener),
	refs : List(U8),
}

case = |name, tea, signals| {
	name,
	tea: || mount_tea(tea),
	signals: || mount_signals(signals),
}

builder_name : Str, Str -> Try(Str, [NotABuilder])
builder_name = |line, ret| match line.split_first(" : ") {
	Ok({ before, after }) if before.starts_with("\t") and !before.starts_with("\t\t") and after.contains("-> ") and after.ends_with(ret) => Ok(before.drop_prefix("\t"))
	_ => Err(NotABuilder)
}

empty_table : Signals.Table(U64, U64)
empty_table = Signals.Table.empty({})

store = Signals.store(
	Parity,
	{
		rows: Signals.selectable_table({ rows: empty_table, selectable: |_, _| Bool.True }),
		steps: Signals.selectable_table({ rows: empty_table, selectable: |_, _| Bool.True }),
	}.Signals.Cells,
)

sample_date : GregorianDate
sample_date = GregorianDate.parse("2026-01-01") ?? crash "Not a date"

sample_time : ClockTime
sample_time = ClockTime.parse("09:00:00") ?? crash "Not a time"

no_page = { question: {}, version: 0, total: 0, start: 0, rows: [] }

mount_tea : (() -> TeaUi.View(UiParity.Msg)) -> List(U8)
mount_tea = |view| {
	prog = Tea.program({
		init: || ({}, Tea.none()),
		update: |model, _| (model, Tea.none()),
		view: |_| view(),
	})
	(_, commands, _) = (Program.driver(prog).init)([])
	commands
}

mount_signals : (() -> Signals.Elem(Signals.StoreRoot(_))) -> List(U8)
mount_signals = |view| {
	prog = ProgramCore.program_store({}, |_| store, |_| view())
	(_, commands, _) = (Program.driver(prog).init)([])
	commands
}

update_node : Dict(U32, RawNode), U32, (RawNode -> RawNode) -> Try(Dict(U32, RawNode), UiParity.DecodeError)
update_node = |nodes, id, fn| match nodes.get(id) {
	Ok(found) => Ok(nodes.insert(id, fn(found)))
	Err(_) => Err(MissingNode(id))
}

insert_before : List(U32), U32, U32 -> List(U32)
insert_before = |existing, before, node_id| {
	var $out = List.with_capacity(existing.len() + 1)
	var $inserted = Bool.False
	for cur in existing {
		if !$inserted and cur == before {
			$out = $out.append(node_id)
			$inserted = Bool.True
		}
		$out = $out.append(cur)
	}
	if ($inserted) $out else $out.append(node_id)
}

remove_attr : List(UiParity.Attr), Str -> List(UiParity.Attr)
remove_attr = |attrs, name| attrs.drop_if(|attr| attr.name == name)

set_attr : List(UiParity.Attr), Str, Str -> List(UiParity.Attr)
set_attr = |attrs, name, value| remove_attr(attrs, name).append({ name, value })

reverse_u32 : List(U32) -> List(U32)
reverse_u32 = |items| {
	var $out = List.with_capacity(items.len())
	var $i = items.len()
	while $i > 0 {
		$i = $i - 1
		match items.get($i) {
			Ok(item) => {
				$out = $out.append(item)
			}
			Err(_) => {}
		}
	}
	$out
}

canonicalize : Dict(U32, RawNode), Dict(U32, List(U32)), U32 -> Try(List(UiParity.NodeSummary), UiParity.DecodeError)
canonicalize = |nodes, children, root| {
	var $out = []
	root_kids : List(U32)
	root_kids = children.get(root) ?? []
	var $stack = reverse_u32(root_kids).map(|id| { id, parent: 0.U32 })
	while !$stack.is_empty() {
		top = $stack.last() ? |_| MissingNode(0)
		$stack = $stack.drop_last(1)
		raw = nodes.get(top.id) ? |_| MissingNode(top.id)
		my_index = ($out.len() + 1).to_u32_wrap()
		# On `ui-menu-item` carrying `prop(4)`, ignore the extra `on:keydown/4/0`
		# bundled by `Signals.on_keymap` because `Menus.swift` reads only `prop(4)`.
		is_menu_keymap = raw.kind == Elem("ui-menu-item") and raw.props.any(|p| p.prop == 4)
		listeners = if is_menu_keymap {
			raw.listeners.drop_if(|l| l.event == "keydown" and l.kind == 4 and l.policies == 0)
		} else {
			raw.listeners
		}
		$out = $out.append({
			parent: top.parent,
			kind: raw.kind,
			attrs: raw.attrs.sort_with(compare_attr),
			props: raw.props.sort_with(compare_prop),
			listeners: listeners.sort_with(compare_listener),
			refs: raw.refs,
		})
		node_kids : List(U32)
		node_kids = children.get(top.id) ?? []
		kids = reverse_u32(node_kids).map(|id| { id, parent: my_index })
		$stack = $stack.concat(kids)
	}
	Ok($out)
}

compare_str : Str, Str -> [Before, Same, After]
compare_str = |a, b| {
	a_bytes = a.to_utf8()
	b_bytes = b.to_utf8()
	limit = if (a_bytes.len() < b_bytes.len()) a_bytes.len() else b_bytes.len()
	var $i = 0.U64
	while $i < limit {
		ab = a_bytes.get($i) ?? 0
		bb = b_bytes.get($i) ?? 0
		if ab < bb {
			return Before
		}
		if ab > bb {
			return After
		}
		$i = $i + 1
	}
	if a_bytes.len() < b_bytes.len() {
		Before
	} else if a_bytes.len() > b_bytes.len() {
		After
	} else {
		Same
	}
}

compare_attr : UiParity.Attr, UiParity.Attr -> [Before, Same, After]
compare_attr = |a, b| match compare_str(a.name, b.name) {
	Same => compare_str(a.value, b.value)
	other => other
}

compare_prop : UiParity.Prop, UiParity.Prop -> [Before, Same, After]
compare_prop = |a, b|
	if a.prop < b.prop {
		Before
	} else if a.prop > b.prop {
		After
	} else {
		compare_str(a.value, b.value)
	}

compare_listener : UiParity.Listener, UiParity.Listener -> [Before, Same, After]
compare_listener = |a, b| match compare_str(a.event, b.event) {
	Same =>
		if a.kind < b.kind {
			Before
		} else if a.kind > b.kind {
			After
		} else if a.policies < b.policies {
			Before
		} else if a.policies > b.policies {
			After
		} else {
			Same
		}
	other => other
}

format_diff : Str, List(UiParity.NodeSummary), List(UiParity.NodeSummary) -> Str
format_diff = |name, tea, sig| {
	tea_lines = Str.join_with(tea.map(format_node), "\n  ")
	sig_lines = Str.join_with(sig.map(format_node), "\n  ")
	"${name}:\n  TEA (${tea.len().to_str()}):\n  ${tea_lines}\n  SIG (${sig.len().to_str()}):\n  ${sig_lines}"
}

format_node : UiParity.NodeSummary -> Str
format_node = |n| {
	kind_str = match n.kind {
		Elem(tag) => "<${tag}>"
		Text(txt) => "text(${Str.inspect(txt)})"
	}
	attrs_str = Str.join_with(n.attrs.map(|a| "${a.name}=${Str.inspect(a.value)}"), " ")
	props_str = Str.join_with(n.props.map(|p| "prop(${p.prop.to_str()})=${Str.inspect(p.value)}"), " ")
	listeners_str = Str.join_with(n.listeners.map(|l| "on:${l.event}/${l.kind.to_str()}/${l.policies.to_str()}"), " ")
	refs_str = if (n.refs.is_empty()) "" else "refs=${Str.inspect(n.refs)}"
	parts = Str.join_with([attrs_str, props_str, listeners_str, refs_str].drop_if(Str.is_empty), " ")
	if parts.is_empty() {
		"[p=${n.parent.to_str()}] ${kind_str}"
	} else {
		"[p=${n.parent.to_str()}] ${kind_str} ${parts}"
	}
}

# `TeaRuntime.Tap` emits kind 0 while `Signals.on` emits kind 1 for unit-action
# events that carry no payload. Keep all typed event kinds strictly compared.
is_unit_action_event : Str -> Bool
is_unit_action_event = |event| match event {
	"activate" | "submit" | "select" | "click" | "cancel" | "dismiss" => Bool.True
	_ => Bool.False
}

# `Signals.when` and keyed dynamic regions append trailing empty comment/text
# anchor node(s) under their parent container. Drop only those exact anchors.
drop_when_anchor : Str, List(UiParity.NodeSummary) -> List(UiParity.NodeSummary)
drop_when_anchor = |name, nodes| {
	builder = name.split_on(" ").first() ?? name
	(expected_parent, count) = match builder {
		"alert" | "sheet" => (0.U32, 1.U64)
		"disclosure" | "tabs" | "popover" => (1.U32, 1.U64)
		"paged_list" => (1.U32, 2.U64)
		_ => return nodes
	}
	var $out = nodes
	var $dropped = 0.U64
	while $dropped < count {
		match $out.last() {
			Ok(last) if last.parent == expected_parent and last.kind == Text("") and last.attrs.is_empty() and last.props.is_empty() and last.listeners.is_empty() and last.refs.is_empty() => {
				$out = $out.drop_last(1)
				$dropped = $dropped + 1
			}
			_ => return $out
		}
	}
	$out
}

skip_presence : List(U8), U64 -> Try(U64, UiParity.DecodeError)
skip_presence = |bytes, at| {
	tag = read_u8(bytes, at)?
	match tag {
		0 => Ok(at + 1)
		1 => skip_str(bytes, at + 1)
		_ => Err(BadPresenceTag(tag))
	}
}

skip_str : List(U8), U64 -> Try(U64, UiParity.DecodeError)
skip_str = |bytes, at| {
	len = read_u32(bytes, at)?.to_u64()
	start = at + 4
	if start > bytes.len() or len > bytes.len() - start {
		return Err(Truncated(at))
	}
	Ok(start + len)
}

skip_expanded_name : List(U8), U64 -> Try(U64, UiParity.DecodeError)
skip_expanded_name = |bytes, at| {
	ns = read_u8(bytes, at)?
	var $cur = at + 1
	if ns == 4 {
		$cur = skip_str(bytes, $cur)?
	}
	after_prefix = skip_str(bytes, $cur)?
	skip_str(bytes, after_prefix)
}

parse_template_holes : List(U8) -> Try(List(U8), UiParity.DecodeError)
parse_template_holes = |bytes| {
	after_tree = skip_template_node(bytes, 0)?
	hole_count = read_u8(bytes, after_tree)?
	var $at = after_tree + 1
	var $holes = List.with_capacity(hole_count.to_u64())
	var $i = 0.U8
	while $i < hole_count {
		kind = read_u8(bytes, $at)?
		path_len = read_u8(bytes, $at + 1)?
		$at = $at + 2 + path_len.to_u64() * 2
		if $at > bytes.len() {
			return Err(Truncated($at))
		}
		match kind {
			1 | 4 | 5 => {}
			2 => {
				$at = skip_expanded_name(bytes, $at)?
			}
			3 => {
				after_type = skip_str(bytes, $at + 1)?
				if after_type + 5 > bytes.len() {
					return Err(Truncated(after_type))
				}
				$at = after_type + 5
			}
			6 => {
				_ = read_u8(bytes, $at)?
				$at = $at + 1
			}
			_ => return Err(UnknownHoleKind(kind))
		}
		$holes = $holes.append(kind)
		$i = $i + 1
	}
	if $at != bytes.len() {
		return Err(TemplateLengthMismatch)
	}
	Ok($holes)
}

skip_template_node : List(U8), U64 -> Try(U64, UiParity.DecodeError)
skip_template_node = |bytes, at| {
	tag = read_u8(bytes, at)?
	match tag {
		1 => {
			after_name = skip_expanded_name(bytes, at + 1)?
			_ = read_u8(bytes, after_name)?
			attr_count = read_u8(bytes, after_name + 1)?
			var $cur = after_name + 2
			var $a = 0.U8
			while $a < attr_count {
				after_aname = skip_expanded_name(bytes, $cur)?
				$cur = skip_str(bytes, after_aname)?
				$a = $a + 1
			}
			child_count = read_u8(bytes, $cur)?
			$cur = $cur + 1
			var $c = 0.U8
			while $c < child_count {
				$cur = skip_template_node(bytes, $cur)?
				$c = $c + 1
			}
			Ok($cur)
		}
		2 | 3 => skip_str(bytes, at + 1)
		_ => Err(UnknownTemplateNode(tag))
	}
}

read_u8 : List(U8), U64 -> Try(U8, UiParity.DecodeError)
read_u8 = |bytes, at| bytes.get(at).map_err(|_| Truncated(at))

read_u32 : List(U8), U64 -> Try(U32, UiParity.DecodeError)
read_u32 = |bytes, at| {
	b0 = read_u8(bytes, at)?.to_u32()
	b1 = read_u8(bytes, at + 1)?.to_u32()
	b2 = read_u8(bytes, at + 2)?.to_u32()
	b3 = read_u8(bytes, at + 3)?.to_u32()
	Ok(b0 + b1.shl_wrap(8) + b2.shl_wrap(16) + b3.shl_wrap(24))
}

read_str : List(U8), U64 -> Try((U64, Str), UiParity.DecodeError)
read_str = |bytes, at| {
	len = read_u32(bytes, at)?.to_u64()
	start = at + 4
	if start > bytes.len() or len > bytes.len() - start {
		return Err(Truncated(at))
	}
	text = Str.from_utf8(bytes.sublist({ start, len })) ? |_| BadUtf8(at)
	Ok((start + len, text))
}

read_expanded_name : List(U8), U64 -> Try((U64, Str), UiParity.DecodeError)
read_expanded_name = |bytes, at| {
	ns = read_u8(bytes, at)?
	var $cur = at + 1
	if ns == 4 {
		(after_uri, _uri) = read_str(bytes, $cur)?
		$cur = after_uri
	}
	(after_prefix, _prefix) = read_str(bytes, $cur)?
	read_str(bytes, after_prefix)
}

## Decoder normalizes comment nodes to empty text nodes and masks only policy bit 64.
expect {
	put_u32 : List(U8), U32 -> List(U8)
	put_u32 = |bytes, v|
		bytes
			.append(v.to_u8_wrap())
			.append(v.shr_zf_wrap(8).to_u8_wrap())
			.append(v.shr_zf_wrap(16).to_u8_wrap())
			.append(v.shr_zf_wrap(24).to_u8_wrap())
	put_str : List(U8), Str -> List(U8)
	put_str = |bytes, s| {
		utf8 = s.to_utf8()
		put_u32(bytes, utf8.len().to_u32_wrap()).concat(utf8)
	}
	put_name : List(U8), Str -> List(U8)
	put_name = |bytes, local| put_str(bytes.append(0).append(0).append(0).append(0).append(0), local)
	batch = [0.U8]
		.append(8)
		|> put_u32(1)
		|> put_u32(0)
		|> put_u32(0)
		|> put_name("ui-text-field")
		.append(0)
		.append(9)
		|> put_u32(1)
		|> put_name("z")
		.append(1)
		|> put_str("last")
		.append(9)
		|> put_u32(1)
		|> put_name("a")
		.append(1)
		|> put_str("first")
		.append(11)
		|> put_u32(1)
		|> put_u32(1)
		|> put_str("input")
		.append(1)
		|> put_u32(64 + 16)
		.append(26)
		|> put_u32(2)
		|> put_u32(1)
		|> put_u32(0)
		|> put_str("ignored")
	expected : List(UiParity.NodeSummary)
	expected = [
		{
			parent: 0,
			kind: Elem("ui-text-field"),
			attrs: [{ name: "a", value: "first" }, { name: "z", value: "last" }],
			props: [],
			listeners: [{ event: "input", kind: 1, policies: 16 }],
			refs: [],
		},
		{
			parent: 1,
			kind: Text(""),
			attrs: [],
			props: [],
			listeners: [],
			refs: [],
		},
	]
	UiParity.decode_mount(batch) == Ok(expected)
}

## Decoder rejects truncated batches and unknown opcodes instead of crashing.
expect {
	UiParity.decode_mount([0, 9, 1, 0]) == Err(Truncated(4))
		and UiParity.decode_mount([0, 99]) == Err(UnknownOpcode(99))
		and UiParity.decode_mount([2]) == Err(BadBatchFlags(2))
}

## Every shared builder in `TeaUi.roc` and `SignalsUi.roc` has at least two parity cases.
expect {
	UiParity.missing(UiParity.cases) == []
		and UiParity.single_case(UiParity.cases) == []
}

## Every shared builder mounts identically in `TeaUi` and `SignalsUi`.
expect UiParity.mismatches(UiParity.cases) == []
