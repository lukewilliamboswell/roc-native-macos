import FileInternal
import Files
import Layout
import ListWords
import Look
import RowSet
import TeaRuntime
import UiAttrs
import UiWords
import time.ClockTime
import time.GregorianDate

## Native macOS controls for The Elm Architecture (`Tea`).
##
## Every builder returns a pure `View(msg)` value describing the native AppKit
## element tree. `TeaUi` shares every look type, default value and wire encoder
## with `SignalsUi` through `Look`, `UiWords`, `ListWords` and `UiAttrs`, so
## both frontends emit the exact same Protocol 28 host protocol.
##
## Use `Tea.keyed(key, view)` when dynamic siblings need stable diff identity.
##
## ```roc
## Ui.vstack({ spacing: 12, align: Fill }, [
##     Ui.text("Saved", { style: Caption1, color: SecondaryLabel }),
##     Ui.button("Save", { on_press: SaveClicked, role: Default }),
## ])
## ```
TeaUi := [].{

	## A pure view tree whose events produce messages of type `msg`.
	View(msg) : TeaRuntime.VNode(msg)

	## A name for focus, blur and text selection commands.
	## Nonempty names must be unique among mounted elements.
	FocusName : TeaRuntime.FocusName

	## Memoize a subtree behind `key` so unchanged inputs skip rebuilding it.
	lazy = TeaRuntime.lazy

	## An empty view node that takes no layout space.
	empty : () -> View(msg)
	empty = TeaRuntime.empty

	# --- Shared input & list types ---

	## Facts captured for one click: modifiers and optional link details.
	Click : Look.Click

	## A pointer's state when dispatched.
	Pointer : Look.Pointer

	## A gesture on a selectable list or table.
	Gesture : Look.Gesture

	## A list gesture paired with its sequence number and view order.
	AskedGesture : Look.AskedGesture

	## The visible row range of a windowed list or tile grid.
	Window : Look.Window

	## A native key and the chord the rendered keymap heard.
	Key : Look.Key

	## A key with exact modifiers, shared by TEA and Signals.
	Chord : Look.Chord

	## The chord of Command and `key` (a lower-case letter, or a key name
	## such as `"Enter"`).
	command_key = Look.command_key

	## The chord of `key` with no modifiers, such as `"Escape"`.
	plain_key = Look.plain_key

	## The chord of Control and `key`.
	control = Look.control

	## Add Shift to a chord.
	with_shift = Look.with_shift

	## Add Option (Alt) to a chord.
	with_alt = Look.with_alt

	## A command can have a native menu key equivalent.
	KeyEquivalent : Look.KeyEquivalent

	# --- Windows ---

	## The app's display name or the title text the app supplies.
	WindowTitle : Look.WindowTitle

	## An open dimension or a limit in points of content.
	BoundDim : Look.BoundDim

	## A size limit's width and height. Either side may remain open.
	WindowBoundAxes : Look.WindowBoundAxes

	## An unbounded or axis-specific size limit.
	WindowBounds : Look.WindowBounds

	## Whether the user can drag the edges to resize the window.
	WindowResizing : Look.WindowResizing

	## The semantic role of an AppKit visual effect.
	Material : Look.Material

	## The preferred color scheme.
	WindowScheme : Look.WindowScheme

	## The window fill or semantic material.
	WindowBackground : Look.WindowBackground

	## The title bar style.
	WindowTitleBar : Look.WindowTitleBar

	## The look of the entire window. The defaults follow the system.
	WindowAppearance : Look.WindowAppearance

	## Remember a window's position and size under a name unique among open windows.
	WindowFrame : Look.WindowFrame

	## The window's presentation, including full-screen or minimized.
	WindowState : Look.WindowState

	## Receive the initial presentation and subsequent changes, or leave them unobserved.
	WindowStateChange(msg) : [IgnoreState, Handle(WindowState -> msg)]

	## The opening position, content size and presentation, read once on mount.
	WindowStartup : Look.WindowStartup

	## Whether the page shows the window.
	WindowVisibility : Look.WindowVisibility

	## Why a window hears a request to close: the person closes it, or quits the app.
	CloseReason : Look.CloseReason

	## How the app responds to the close button and Command-W, or a held quit.
	WindowClose(msg) : [UseDefaultClose, Handle(CloseReason -> msg)]

	## Action when a window becomes the app's main window.
	WindowActivate(msg) : [IgnoreActivate, Handle(msg)]

	## Optional bar pinned at the bottom of a window.
	WindowStatusBar(msg) : [NoStatusBar, StatusBar(View(msg))]

	## An element behind the title bar, the toolbar, the page and the status bar.
	WindowBackdrop(msg) : [NoBackdrop, Backdrop(View(msg))]

	## What a window answers while it is in front.
	WindowCommand(msg) : [
		PasteFiles(PasteFilesProps(msg)),
		PasteText(PasteTextProps(msg)),
		Edit(EditCommand, EditCommandProps(msg)),
		Shortcut(List(Chord), ShortcutProps(msg)),
		ShortcutKey(List(Chord), ShortcutKeyProps(msg)),
	]

	## Window properties, with defaults following macOS conventions.
	WindowProps(msg) := {
		title : WindowTitle ?? AppTitle,
		subtitle : Str ?? "",
		represented_url : Str ?? "",
		startup : WindowStartup ?? {},
		frame : WindowFrame ?? Forget,
		appearance : WindowAppearance ?? {},
		min_size : WindowBounds ?? Unbounded,
		max_size : WindowBounds ?? Unbounded,
		resizing : WindowResizing ?? Resizable,
		visibility : WindowVisibility ?? Visible,
		close : WindowClose(msg) ?? UseDefaultClose,
		on_state_change : WindowStateChange(msg) ?? IgnoreState,
		on_activate : WindowActivate(msg) ?? IgnoreActivate,
		focus_name : FocusName ?? Unnamed,
		edited : Bool ?? Bool.False,
		status_bar : WindowStatusBar(msg) ?? NoStatusBar,
		backdrop : WindowBackdrop(msg) ?? NoBackdrop,
		commands : List(WindowCommand(msg)) ?? [],
	}

	## Encode the app name or a literal title for the native host.
	encode_window_title = Look.encode_window_title

	## Parse an encoded title.
	decode_window_title = Look.decode_window_title

	## Encode the two axes of a size limit.
	encode_window_bounds = Look.encode_window_bounds

	## Parse an encoded size limit.
	decode_window_bounds = Look.decode_window_bounds

	## Encode the opening position.
	encode_window_startup_pos = Look.encode_window_startup_pos

	## Parse an encoded opening position.
	decode_window_startup_pos = Look.decode_window_startup_pos

	## Encode the opening content size.
	encode_window_startup_size = Look.encode_window_startup_size

	## Parse an encoded opening content size.
	decode_window_startup_size = Look.decode_window_startup_size

	## Encode the preferred color scheme.
	encode_window_scheme = Look.encode_window_scheme

	## Parse the preferred color scheme.
	decode_window_scheme = Look.decode_window_scheme

	## Encode the window fill or semantic material.
	encode_window_background = Look.encode_window_background

	## Parse the window fill or semantic material.
	decode_window_background = Look.decode_window_background

	## Encode the title bar style.
	encode_window_title_bar = Look.encode_window_title_bar

	## Parse the title bar style.
	decode_window_title_bar = Look.decode_window_title_bar

	## Check a frame name before passing it to AppKit.
	encode_frame_name = Look.encode_frame_name

	## Encode the initial window presentation for the native host.
	encode_window_state = Look.encode_window_state

	## Parse the current presentation of a window.
	decode_window_state = Look.decode_window_state

	## Configure one native window. Use it as the sole root or as a child of `windows`.
	window : WindowProps(msg), View(msg) -> View(msg)
	window = |props, content| {
		var $attrs = [
			attr("window-title", UiWords.encode_window_title(props.title)),
			attr("subtitle", props.subtitle),
			attr("scheme", UiWords.encode_window_scheme(props.appearance.scheme)),
			attr("background", UiWords.encode_window_background(props.appearance.background)),
			attr("title-bar", UiWords.encode_window_title_bar(props.appearance.title_bar)),
			attr("min-size", UiWords.encode_window_bounds(props.min_size)),
			attr("max-size", UiWords.encode_window_bounds(props.max_size)),
		]
			|> UiAttrs.window_startup(attr, props.startup, props.resizing)
			.append(attr("visibility", UiWords.encode_window_visibility(props.visibility)))
			.append(attr("edited", Look.bool_word(props.edited)))
			|> UiAttrs.add_set(attr, "represented-url", props.represented_url, Look.usual.represented_url)
			|> UiAttrs.window_frame(attr, props.frame)
			|> UiAttrs.require
			|> add_focus_attr(props.focus_name)
		match props.backdrop {
			NoBackdrop => {}
			Backdrop(_) => {
				$attrs = $attrs.append(attr("backdrop", "true"))
			}
		}
		var $listeners = []
		match props.close {
			UseDefaultClose => {}
			Handle(on_close) => {
				$listeners = $listeners.append(on_text("close-request", |word| on_close(UiAttrs.require(UiAttrs.decode_close_reason(word)))))
			}
		}
		match props.on_state_change {
			IgnoreState => {}
			Handle(on_state) => {
				$listeners = $listeners.append(on_text("window-state", |word| on_state(UiAttrs.require(UiAttrs.decode_window_state(word)))))
			}
		}
		match props.on_activate {
			IgnoreActivate => {}
			Handle(on_act) => {
				$listeners = $listeners.append(on_tap("activate", on_act))
			}
		}
		children = (
			match props.status_bar {
				NoStatusBar => [content]
				StatusBar(bar) => [content, elem("ui-status-bar", [], [], [], Unnamed, [bar])]
			}
		)
			.concat(
				match props.backdrop {
					NoBackdrop => []
					Backdrop(behind) => [elem("ui-backdrop", [], [], [], Unnamed, [behind])]
				},
			)
			.concat(props.commands.map(window_command))
		elem("ui-window", $attrs, [], $listeners, props.focus_name, children)
	}

	## Mount independent native windows over one model.
	windows : List(View(msg)) -> View(msg)
	windows = |children| elem("ui-windows", [], [], [], Unnamed, children)

	## Configuration for `windows_with`.
	WindowsProps := {
		quit_on_last_close : Bool ?? Bool.True,
	}

	## Mount independent native windows over one model with group options such
	## as `quit_on_last_close: Bool.False`.
	windows_with : WindowsProps, List(View(msg)) -> View(msg)
	windows_with = |props, children|
		elem("ui-windows", UiAttrs.windows_with(attr, props.quit_on_last_close), [], [], Unnamed, children)

	# --- Shared looks ---

	Length : Look.Length
	Squeeze : Look.Squeeze
	Edges : Look.Edges
	Insets : Look.Insets
	HorizontalAlign : Look.HorizontalAlign
	VerticalAlign : Look.VerticalAlign
	Distribution : Look.Distribution
	TextStyle : Look.TextStyle
	FontSize : Look.FontSize
	Weight : Look.Weight
	Design : Look.Design
	Digits : Look.Digits
	FontFace : Look.FontFace
	PackagedFontProps : Look.PackagedFontProps
	TextFont : Look.TextFont
	TextOverflow : Look.TextOverflow
	TextAlign : Look.TextAlign
	Color : Look.Color
	ControlSize : Look.ControlSize
	Bezel : Look.Bezel
	ButtonFace : Look.ButtonFace
	FaceFill : Look.FaceFill
	PressedFace : Look.PressedFace
	Tint : Look.Tint
	Substitutions : Look.Substitutions
	ButtonRole : Look.ButtonRole
	Icon : Look.Icon
	TitleDisplay : Look.TitleDisplay
	Border : Look.Border
	SideColors : Look.SideColors
	SymbolScale : Look.SymbolScale
	SymbolRendering : Look.SymbolRendering

	# --- Containers ---

	## A vertical stack leaves 8 points between children by default.
	VStackProps : Look.VStackProps

	## Children laid out top to bottom.
	vstack : VStackProps, List(View(msg)) -> View(msg)
	vstack = |props, kids|
		elem("ui-vstack", UiAttrs.vstack([], attr, props), [], [], Unnamed, kids)

	## A horizontal stack leaves 8 points between children by default.
	HStackProps : Look.HStackProps

	## Children laid out leading to trailing.
	hstack : HStackProps, List(View(msg)) -> View(msg)
	hstack = |props, kids|
		elem("ui-hstack", UiAttrs.horizontal_attrs([], attr, props), [], [], Unnamed, kids)

	WrapAlign : Look.WrapAlign
	LineAlign : Look.LineAlign

	WrapProps : Look.WrapProps

	## Place children leading to trailing, wrapping onto new lines.
	wrap : WrapProps, List(View(msg)) -> View(msg)
	wrap = |props, kids|
		elem("ui-wrap", UiAttrs.wrap([], attr, props), [], [], Unnamed, kids)

	GridColumns : Look.GridColumns

	GridProps : Look.GridProps

	## Place children in equal-width columns.
	grid : GridProps, List(View(msg)) -> View(msg)
	grid = |props, kids|
		elem("ui-grid", UiAttrs.require(UiAttrs.grid([], attr, props)), [], [], Unnamed, kids)

	## A form: a vertical stack whose `on_submit` runs on Return or `submit_button`.
	FormProps(msg) := {
		on_submit : [Ignored, Handled(msg)] ?? Ignored,
		spacing : U32 ?? 8,
		padding : Insets ?? Zero,
		align : HorizontalAlign ?? Leading,
		width : Length ?? Auto,
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## Lays fields out top to bottom. Pressing Return in a text field or clicking
	## the form's `submit_button` runs `on_submit`.
	form : FormProps(msg), List(View(msg)) -> View(msg)
	form = |props, kids|
		elem(
			"ui-form",
			UiAttrs.form_static([], attr, props),
			[],
			add_tap_listener([], "submit", props.on_submit),
			Unnamed,
			kids,
		)

	ColumnPlacement : Look.ColumnPlacement
	GridBaseline : Look.GridBaseline

	FormGridProps : Look.FormGridProps

	## Aligns form rows in columns.
	form_grid : FormGridProps, List(View(msg)) -> View(msg)
	form_grid = |props, rows|
		elem("ui-form-grid", UiAttrs.require(UiAttrs.form_grid([], attr, props)), [], [], Unnamed, rows)

	## One row of a `form_grid`.
	form_row : List(View(msg)) -> View(msg)
	form_row = |cells| elem("ui-form-row", [], [], [], Unnamed, cells)

	BoxFill : Look.BoxFill
	GradientDirection : Look.GradientDirection
	LinearGradient : Look.LinearGradient
	Shadow : Look.Shadow
	ShadowProps : Look.ShadowProps

	BoxProps : Look.BoxProps

	## Frames one child with a fill, border, shadow and rounded corners.
	box : BoxProps, View(msg) -> View(msg)
	box = |props, content|
		elem("ui-box", UiAttrs.box([], attr, props), [], [], Unnamed, [content])

	GroupBoxProps := {
		title : Str,
		padding : Insets ?? All(12),
		width : Length ?? Auto,
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## Frames one child in a native group box.
	group_box : GroupBoxProps, View(msg) -> View(msg)
	group_box = |props, content|
		elem(
			"ui-group-box",
			UiAttrs.group_box_static([attr("title", props.title)], attr, props),
			[],
			[],
			Unnamed,
			[content],
		)

	SplitAxis : Look.SplitAxis
	SplitDivider : Look.SplitDivider
	SplitCollapse : Look.SplitCollapse
	SplitPanes(msg) : { primary : View(msg), secondary : View(msg) }
	PaneState : Look.PaneState
	PaneWidth : Look.PaneWidth
	PaneBackground : Look.PaneBackground

	SidePaneProps := {
		opening : PaneState ?? Shown,
		width : PaneWidth ?? Standard,
		background : PaneBackground ?? Standard,
	}

	SidePane(msg) : [NoPane, Pane(SidePaneProps, View(msg))]

	PanesProps(msg) := {
		sidebar : SidePane(msg) ?? NoPane,
		inspector : SidePane(msg) ?? NoPane,
		remember : [Forget, Remember(Str)] ?? Forget,
	}

	## Put a sidebar before the window's content and an inspector after it.
	panes : PanesProps(msg), View(msg) -> View(msg)
	panes = |props, content| {
		attrs = UiAttrs.require(UiAttrs.panes_remember([], attr, props.remember))
		children = side_pane("sidebar", props.sidebar)
			.append(elem("ui-pane", [], [], [], Unnamed, [content]))
			.concat(side_pane("inspector", props.inspector))
		elem("ui-panes", attrs, [], [], Unnamed, children)
	}

	SplitProps(msg) := {
		label : Str ?? "",
		focus_name : FocusName ?? Unnamed,
		axis : SplitAxis ?? SideBySide,
		opening_primary : U32 ?? 260,
		min_primary : U32 ?? 140,
		min_secondary : U32 ?? 180,
		divider : SplitDivider ?? Thin,
		divider_tint : Tint ?? Standard,
		remember : [Forget, Remember(Str)] ?? Forget,
		collapsed : SplitCollapse ?? Expanded,
		on_collapse : [Ignored, Handled(SplitCollapse -> msg)] ?? Ignored,
		width : Length ?? Fill,
		height : Length ?? Fill,
	}

	## Put two panes on either side of a draggable divider.
	split : SplitProps(msg), SplitPanes(msg) -> View(msg)
	split = |props, sides| {
		attrs = UiAttrs.add_set([], attr, "label", props.label, "")
			|> UiAttrs.split_static(attr, props)
			|> UiAttrs.add_set(attr, "divider-tint", Look.tint_word(props.divider_tint), Look.usual.tint)
			|> UiAttrs.add_set(attr, "collapsed", ListWords.split_collapse_word(props.collapsed), Look.usual.collapse)
			|> UiAttrs.split_remember(attr, props.remember)
			|> UiAttrs.require
			|> add_focus_attr(props.focus_name)
		listeners = match props.on_collapse {
			Ignored => []
			Handled(handler) => [on_text("collapse", |word| handler(UiAttrs.require(UiAttrs.decode_split_collapse(word))))]
		}
		elem("ui-split", attrs, [], listeners, props.focus_name, [sides.primary, sides.secondary])
	}

	ScrollAxis : Look.ScrollAxis

	ScrollProps : Look.ScrollProps

	## A scroll area holding `content`.
	scroll : ScrollProps, View(msg) -> View(msg)
	scroll = |props, content|
		elem("ui-scroll", UiAttrs.scroll([], attr, props), [], [], Unnamed, [content])

	# --- Lists, outlines & tiles ---

	ColumnWidth : Look.ColumnWidth
	Column : Look.Column
	Columns : Look.Columns
	GridLines : Look.GridLines
	AreaBorder : Look.AreaBorder
	ListStyle : Look.ListStyle
	SelectionShape : Look.SelectionShape
	ColumnSort : Look.ColumnSort
	SectionHeaders : Look.SectionHeaders
	RowKind : Look.RowKind
	RowSelection : Look.RowSelection

	## Drag-reordering, multi-selection gestures, and row context menu support for `list`.
	ListGestures(msg) := {
		selection : [One, Many] ?? One,
		moves : [Fixed, Movable(Str)] ?? Fixed,
		order : U64 ?? 0,
		answer : Str ?? "",
		on_gesture : Look.AskedGesture -> msg,
		asked : U64 ?? 0,
		menu : List(View(msg)) ?? [],
	}

	ListProps(msg) := {
		label : Str,
		columns : Columns ?? OneColumn,
		column_order : [Fixed, Reorderable] ?? Fixed,
		remember : [Forget, Remember(Str)] ?? Forget,
		style : ListStyle ?? Inset,
		stripes : [Plain, Striped] ?? Plain,
		grid : GridLines ?? {},
		min_row_height : U32 ?? 16,
		tint : Tint ?? Standard,
		selection_shape : SelectionShape ?? Automatic,
		border : AreaBorder ?? Bezel,
		background : Color ?? ControlBackground,
		section_headers : SectionHeaders ?? Auto,
		sort : ColumnSort ?? Unsorted,
		on_sort : [Ignored, Handled(ColumnSort -> msg)] ?? Ignored,
		filter : Str ?? "",
		on_deselect : [Ignored, Handled(msg)] ?? Ignored,
		allows_empty_selection : Bool ?? Bool.True,
		gestures : [StandardSelection, Gestures(ListGestures(msg))] ?? StandardSelection,
		focus_name : FocusName ?? Unnamed,
		opening_height : U32 ?? 320,
		height : Length ?? AtLeast(120),
		width : Length ?? FillAtLeast(240),
	}

	## A scrolling table whose rows are `row` elements.
	list : ListProps(msg), List(View(msg)) -> View(msg)
	list = |props, rows|
		match props.gestures {
			StandardSelection =>
				elem(
					"ui-list",
					list_attrs(props, "one"),
					[],
					list_listeners(props),
					props.focus_name,
					rows,
				)
			Gestures(g) => {
				mode = match g.selection {
					One => "one"
					Many => "many"
				}
				base = list_attrs(props, mode)
					.append(attr("view-order", g.order.to_str()))
				with_moves = match g.moves {
					Fixed => base
					Movable(name) => base.append(attr("moves", name))
				}
				all_attrs = if g.answer.is_empty() {
					with_moves
				} else {
					with_moves.append(attr("gesture-answer", g.answer))
				}
				all_listeners = list_listeners(props)
					.append({ event: "gesture", kind: 0, policies: 0, handler: Gesture(g.on_gesture) })
				kids =
					if g.menu.is_empty() {
						rows
					} else {
						menu_node = elem("ui-menu", [attr("asked", g.asked.to_str())], [], [], Unnamed, if (g.asked > 0) g.menu else [])
						[menu_node].concat(rows)
					}
				elem("ui-list", all_attrs, [], all_listeners, props.focus_name, kids)
			}
		}

	## One answer about a long list: the rows from position `start` among all `total` rows.
	ListPage(q, item) : { question : q, version : U64, total : U64, start : U64, rows : List(item) }

	## Selection state and handlers for a `paged_list`.
	PageSelecting(msg, q, item) := {
		chosen : RowSet(q),
		line : (item -> RowSet.Line),
		on_gesture : (RowSet.Gesture(q) -> msg),
		drag_out : [Fixed, DragOut(PageDragOut(msg, q))] ?? Fixed,
		asked : U64 ?? 0,
		on_menu : [Ignored, Handled(U64 -> msg)] ?? Ignored,
		menu : List(View(msg)) ?? [],
	}

	## Lets the user drag the selected rows out of the app as one file. Requires `Grants.files`.
	PageDragOut(msg, q) := {
		name : Str,
		on_drop : { dragged : Try(RowSet.Dragged(q), [Waiting, RowsChanged]), place : Files.DropPlace } -> msg,
	}

	## What a `paged_list` draws and how it asks for more.
	PageSource(msg, q, item) := {
		page : ListPage(q, item),
		key : (item -> Str),
		on_window : (Window -> msg),
		selection : [Unselectable, SelectOne(PageSelecting(msg, q, item)), SelectMany(PageSelecting(msg, q, item))] ?? Unselectable,
	}

	## A list whose rows live outside the page, such as in a database that a worker reads.
	paged_list : ListProps(msg), PageSource(msg, q, item), (item -> View(msg)) -> View(msg)
	paged_list = |props, { page, key, on_window, selection }, template| {
		match props.on_deselect {
			Ignored => {}
			Handled(_) => crash "TeaUi.paged_list: a click beside the rows is a gesture like any other, so use on_gesture in place of on_deselect"
		}
		(mode, extra_attrs, extra_listeners, menus) = match selection {
			Unselectable => ("none", [], [], [])
			SelectOne(selecting) => page_selection("one", selecting, page)
			SelectMany(selecting) => page_selection("many", selecting, page)
		}
		marker_key = Key("${page.version.to_str()}\n${ListWords.sort_word(props.sort)}\n${props.filter}")
		marker = TeaRuntime.elem({ tag: "ui-list-question", key: marker_key, attrs: [], props: [], listeners: [], focus_name: Unnamed, children: [] })
		row_views = page.rows.map(
			|item| {
				item_key = Key(key(item))
				base = template(item)
				match selection {
					Unselectable => TeaRuntime.elem({ tag: "ui-row", key: item_key, attrs: [], props: [], listeners: [], focus_name: Unnamed, children: [base] })
					SelectOne(selecting) | SelectMany(selecting) => {
						line_fn = selecting.line
						line_kind = line_fn(item)
						row_num = match line_kind {
							Row(number) => number.to_str()
							Heading => ""
						}
						selected = match line_kind {
							Row(number) if selecting.chosen.contains(number) => Selected
							_ => Unselected
						}
						TeaRuntime.elem({
							tag: "ui-row",
							key: item_key,
							attrs: [
								attr("row-number", row_num),
								attr("selected", ListWords.selected_word(selected)),
							],
							props: [],
							listeners: [],
							focus_name: Unnamed,
							children: [base],
						})
					}
				}
			},
		)
		attrs = list_attrs(props, mode)
			.append(attr("window-start", page.start.to_str()))
			.append(attr("view-rows", page.total.to_str()))
			.concat(extra_attrs)
		listeners = list_listeners(props)
			.append(on_text("window", |asked| on_window(UiAttrs.require(UiAttrs.decode_window_range(asked)))))
			.concat(extra_listeners)
		elem("ui-list", attrs, [], listeners, props.focus_name, menus.append(marker).concat(row_views))
	}

	## One row of a `list`, with app-owned selection.
	RowProps(msg) := {
		kind : RowKind ?? Item,
		selected : RowSelection ?? Unselected,
		on_select : [Ignored, Handled(msg)] ?? Ignored,
		on_activate : [Ignored, Handled(msg)] ?? Ignored,
		focus_name : FocusName ?? Unnamed,
		spacing : U32 ?? 8,
		padding : Insets ?? Zero,
		align : VerticalAlign ?? Center,
	}

	## Lays out the children side by side in a headerless list or across named columns.
	row : RowProps(msg), List(View(msg)) -> View(msg)
	row = |props, kids|
		elem(
			"ui-row",
			UiAttrs.horizontal_attrs(
				[attr("selected", ListWords.selected_word(props.selected))],
				attr,
				{ spacing: props.spacing, padding: props.padding, align: props.align, distribution: Gravity, width: Fill, height: Auto, squeeze: Standard },
			)
				|> UiAttrs.add_set(attr, "kind", ListWords.row_kind_word(props.kind), Look.usual.row_kind),
			[],
			[]
				|> add_tap_listener("select", props.on_select)
				|> add_tap_listener("activate", props.on_activate),
			props.focus_name,
			kids,
		)

	Disclosure : Look.Disclosure
	DiscloseRequest : Look.DiscloseRequest

	OutlineRowProps(msg) := {
		depth : U32,
		disclosure : Disclosure,
		on_disclose : DiscloseRequest -> msg,
		selected : RowSelection ?? Unselected,
		on_select : [Ignored, Handled(msg)] ?? Ignored,
		on_activate : [Ignored, Handled(msg)] ?? Ignored,
	}

	## One visible row of an `outline`.
	outline_row : OutlineRowProps(msg), List(View(msg)) -> View(msg)
	outline_row = |props, kids|
		elem(
			"ui-outline-row",
			UiAttrs.horizontal_attrs(
				[
					attr("depth", props.depth.to_str()),
					attr("disclosure", ListWords.disclosure_word(props.disclosure)),
					attr("selected", ListWords.selected_word(props.selected)),
				],
				attr,
				{ spacing: 8, padding: Zero, align: Center, distribution: Gravity, width: Fill, height: Auto, squeeze: Standard },
			),
			[],
			[
				on_text(
					"disclose",
					|word| {
						on_disclose = props.on_disclose
						on_disclose(UiAttrs.require(UiAttrs.decode_disclose_request(word)))
					},
				),
			]
				|> add_tap_listener("select", props.on_select)
				|> add_tap_listener("activate", props.on_activate),
			Unnamed,
			kids,
		)

	OutlineSelection : Look.OutlineSelection

	OutlineProps(msg) := {
		label : Str,
		columns : Columns ?? OneColumn,
		column_order : [Fixed, Reorderable] ?? Fixed,
		style : ListStyle ?? Automatic,
		stripes : [Plain, Striped] ?? Plain,
		grid : GridLines ?? {},
		min_row_height : U32 ?? 16,
		tint : Tint ?? Standard,
		selection : OutlineSelection ?? SelectOne,
		allows_empty_selection : Bool ?? Bool.True,
		selection_shape : SelectionShape ?? Automatic,
		border : AreaBorder ?? Bezel,
		background : Color ?? ControlBackground,
		sort : ColumnSort ?? Unsorted,
		on_sort : [Ignored, Handled(ColumnSort -> msg)] ?? Ignored,
		on_deselect : [Ignored, Handled(msg)] ?? Ignored,
		opening_height : U32 ?? 320,
		height : Length ?? AtLeast(120),
		width : Length ?? FillAtLeast(240),
	}

	## A tree or tree table holding visible `outline_row` elements in pre-order.
	outline : OutlineProps(msg), List(View(msg)) -> View(msg)
	outline = |props, rows| {
		sort_listeners = match props.on_sort {
			Ignored => []
			Handled(handler) => [on_text("sort", |word| handler(UiAttrs.require(UiAttrs.decode_sort_request(word))))]
		}
		attrs = [attr("label", Look.label_attr_word(props.label))]
			|> UiAttrs.add_set(attr, "sort", ListWords.sort_word(props.sort), Look.usual.sort)
			|> UiAttrs.outline_static(attr, props)
			|> UiAttrs.require
		elem(
			"ui-outline",
			attrs,
			[],
			add_tap_listener(sort_listeners, "deselect", props.on_deselect),
			Unnamed,
			rows,
		)
	}

	TileSize : Look.TileSize

	TileProps(msg) := {
		selected : RowSelection ?? Unselected,
		on_select : [Ignored, Handled(msg)] ?? Ignored,
		on_activate : [Ignored, Handled(msg)] ?? Ignored,
		focus_name : FocusName ?? Unnamed,
	}

	## Stack children vertically in a fixed-size grid cell.
	tile : TileProps(msg), List(View(msg)) -> View(msg)
	tile = |props, children|
		elem(
			"ui-tile",
			[attr("selected", ListWords.selected_word(props.selected))],
			[],
			[]
				|> add_tap_listener("select", props.on_select)
				|> add_tap_listener("activate", props.on_activate),
			props.focus_name,
			children,
		)

	TilesProps(msg) := {
		label : Str,
		tile_size : TileSize,
		spacing : U32 ?? 8,
		line_spacing : U32 ?? 8,
		padding : Insets ?? Zero,
		border : AreaBorder ?? Bezel,
		background : Color ?? ControlBackground,
		tint : Tint ?? Standard,
		selection_shape : SelectionShape ?? Automatic,
		on_deselect : [Ignored, Handled(msg)] ?? Ignored,
		opening_height : U32 ?? 320,
		height : Length ?? AtLeast(120),
		width : Length ?? FillAtLeast(240),
	}

	## A scrolling grid holding `tile` elements.
	tiles : TilesProps(msg), List(View(msg)) -> View(msg)
	tiles = |props, items|
		elem(
			"ui-tiles",
			UiAttrs.require(UiAttrs.tiles_static([attr("label", Look.label_attr_word(props.label))], attr, props)),
			[],
			add_tap_listener([], "deselect", props.on_deselect),
			Unnamed,
			items,
		)

	# --- Text & feedback ---

	FontProps := { design : Design ?? Inherited }

	## Set the system font design for `content`.
	font : FontProps, View(msg) -> View(msg)
	font = |props, content|
		elem("ui-font", UiAttrs.add_set([], attr, "design", Look.design_word(props.design, Standard), Look.usual.design), [], [], Unnamed, [content])

	TextProps : Look.TextProps

	## Native label text.
	text : Str, TextProps -> View(msg)
	text = |content, props|
		elem("ui-text", UiAttrs.add_text_look([], attr, props), [], [], Unnamed, [TeaRuntime.text(content)])

	EditingMode : Look.EditingMode

	InlineEditExit : Look.InlineEditExit

	EditableTextProps(msg) := {
		on_commit : Str -> msg,
		validation : [Unchecked, Validate({ invalid : Bool, on_exit : InlineEditExit -> msg })] ?? Unchecked,
		label : Str ?? "",
		editing : EditingMode ?? Editable,
		style : TextStyle ?? Body,
		color : Color ?? Label,
		background : Color ?? TextBackground,
		tint : Tint ?? Standard,
		substitutions : Substitutions ?? Automatic,
		design : Design ?? Inherited,
		digits : Digits ?? Standard,
		overflow : TextOverflow ?? TruncateTail,
		align : TextAlign ?? Natural,
		width : Length ?? Fill,
		squeeze : Squeeze ?? Standard,
	}

	## Inline editable label. With `Validate`, every Return calls `on_commit`.
	## A true `invalid` in the resulting view keeps the editor open. Leaving
	## reports `Departed(draft)` and Escape reports `Cancelled` via `on_exit`.
	editable_text : Str, EditableTextProps(msg) -> View(msg)
	editable_text = |value, props| {
		attrs = [attr("value", value)]
		listeners = [on_text("commit", props.on_commit)]
		(checked_attrs, checked_listeners) = match props.validation {
			Unchecked => (attrs, listeners)
			Validate({ invalid, on_exit }) => (
				attrs.append(attr("invalid", Look.bool_word(invalid))),
				listeners
					.append(on_text("edit-departure", |draft| on_exit(Departed(draft))))
					.append(on_text("edit-cancel", |_| on_exit(Cancelled))),
			)
		}
		elem(
			"ui-editable-text",
			checked_attrs
				|> UiAttrs.add_set(attr, "label", props.label, "")
				|> UiAttrs.add_set(attr, "editing", ListWords.editing_mode_word(props.editing), Look.usual.editing)
				|> UiAttrs.add_set(attr, "color", Look.color_word(props.color), Look.usual.color)
				|> UiAttrs.editable_text_static(attr, props),
			[],
			checked_listeners,
			Unnamed,
			[],
		)
	}

	Announcement : Look.Announcement
	Politeness : Look.Politeness
	StatusTextProps : Look.StatusTextProps
	AnnouncementEvent : Look.AnnouncementEvent

	## A visible label that announces text changes without moving focus.
	status_text : Str, StatusTextProps -> View(msg)
	status_text = |content, props|
		elem(
			"ui-status-text",
			UiAttrs.status_text_static([attr("text", content)], attr, props),
			[],
			[],
			Unnamed,
			[],
		)

	## Announces each new event with non-blank text.
	announce : AnnouncementEvent -> View(msg)
	announce = |event|
		elem(
			"ui-announce",
			[
				attr("seq", event.seq.to_str()),
				attr("text", event.text),
				attr("politeness", Look.politeness_word(event.politeness)),
			],
			[],
			[],
			Unnamed,
			[],
		)

	encode_packaged_font = Look.encode_packaged_font
	decode_packaged_font = Look.decode_packaged_font

	# --- Alerts & sheets ---

	AlertStyle : Look.AlertStyle
	AlertButtonRole : Look.AlertButtonRole
	AlertSuppression : Look.AlertSuppression
	AlertPresentation : Look.AlertPresentation

	AlertButton(msg) := {
		title : Str,
		on_press : msg,
		role : AlertButtonRole ?? Normal,
	}

	AlertProps(msg) := {
		presentation : AlertPresentation,
		buttons : List(AlertButton(msg)),
		detail : Str ?? "",
		style : AlertStyle ?? Informational,
		suppression : AlertSuppression ?? NoSuppression,
		suppressed : Bool ?? Bool.False,
		on_suppress : [Ignored, Handled(Bool -> msg)] ?? Ignored,
	}

	## Check a list of alert buttons before passing it to `alert`.
	validate_alert_buttons : List(AlertButton(msg)) -> Try(List(AlertButton(msg)), [EmptyButtons, TooManyButtons(U64), MultipleCancelButtons, MultipleDefaultButtons])
	validate_alert_buttons = |buttons| {
		UiWords.validate_alert_roles(buttons.map(|answer| answer.role))?
		Ok(buttons)
	}

	## Ask a question in a native sheet while `presentation` is `Presented`.
	alert : Str, AlertProps(msg) -> View(msg)
	alert = |message, props| {
		count = props.buttons.len()
		var $i = 0.U64
		var $cancels = 0.U64
		var $defaults = 0.U64
		while $i < count {
			match props.buttons.get($i) {
				Ok(answer) => match answer.role {
					Cancel => {
						$cancels = $cancels + 1
					}
					Default => {
						$defaults = $defaults + 1
					}
					Normal | Destructive => {}
				}
				Err(_) => {}
			}
			$i = $i + 1
		}
		UiAttrs.require(UiAttrs.check_alert_role_counts(count, $cancels, $defaults))
		if props.presentation == Presented {
			suppress_listeners = match props.on_suppress {
				Ignored => []
				Handled(handler) => [{ event: "suppress", kind: 5, policies: 0, handler: Bool(handler) }]
			}
			elem(
				"ui-alert",
				UiAttrs.alert_static([], attr, props)
					|> UiAttrs.add_set(attr, "detail", props.detail, Look.usual.detail),
				[],
				suppress_listeners,
				Unnamed,
				[TeaRuntime.text(message)].concat(
					props.buttons.map(
						|answer| elem(
							"ui-alert-button",
							UiAttrs.alert_button_role([], attr, answer.role),
							[],
							[on_tap("click", answer.on_press)],
							Unnamed,
							[TeaRuntime.text(answer.title)],
						),
					),
				),
			)
		} else {
			empty()
		}
	}

	SheetPresentation : Look.SheetPresentation

	SheetProps(msg) := {
		presentation : SheetPresentation,
		on_cancel : [Ignored, Handled(msg)] ?? Ignored,
		label : Str ?? "",
		resizable : Bool ?? Bool.False,
	}

	## Present content as a window-attached sheet while `presentation` is `Presented`.
	sheet : SheetProps(msg), View(msg) -> View(msg)
	sheet = |props, content|
		if props.presentation == Presented {
			elem(
				"ui-sheet",
				[attr("label", props.label)]
					|> UiAttrs.add_set(attr, "resizable", Look.bool_word(props.resizable), Look.usual.sheet_resizable),
				[],
				add_tap_listener([], "cancel", props.on_cancel),
				Unnamed,
				[content],
			)
		} else {
			empty()
		}

	# --- Buttons & inputs ---

	ButtonProps(msg) := {
		focus_name : FocusName ?? Unnamed,
		on_press : msg,
		enabled : Bool ?? Bool.True,
		bezel : Bezel ?? Push,
		role : ButtonRole ?? Normal,
		tint : Tint ?? Standard,
		icon : Icon ?? NoIcon,
		title_display : TitleDisplay ?? Visible,
		size : ControlSize ?? Regular,
		width : Length ?? Auto,
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## Runs `on_press` when the user activates the button.
	button : Str, ButtonProps(msg) -> View(msg)
	button = |title, props|
		elem(
			"ui-button",
			UiAttrs.button_look([], attr, Look.role_word(props.role), props.height, props)
				|> UiAttrs.add_set(attr, "enabled", Look.bool_word(props.enabled), Look.usual.enabled)
				|> add_focus_attr(props.focus_name),
			[],
			[on_click_tap(props.on_press)],
			props.focus_name,
			[TeaRuntime.text(title)],
		)

	LinkProps(msg) := {
		focus_name : FocusName ?? Unnamed,
		on_press : msg,
		enabled : Bool ?? Bool.True,
		tint : Tint ?? Standard,
		size : ControlSize ?? Regular,
		width : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## A clickable link in the system link colour, or in its `tint`.
	link : Str, LinkProps(msg) -> View(msg)
	link = |title, props|
		elem(
			"ui-link",
			UiAttrs.link_look([], attr, props)
				|> UiAttrs.add_set(attr, "enabled", Look.bool_word(props.enabled), Look.usual.enabled)
				|> add_focus_attr(props.focus_name),
			[],
			[on_click_tap(props.on_press)],
			props.focus_name,
			[TeaRuntime.text(title)],
		)

	SubmitProps := {
		focus_name : FocusName ?? Unnamed,
		enabled : Bool ?? Bool.True,
		bezel : Bezel ?? Push,
		tint : Tint ?? Standard,
		icon : Icon ?? NoIcon,
		title_display : TitleDisplay ?? Visible,
		size : ControlSize ?? Regular,
		width : Length ?? Auto,
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## The window's default button, which submits its enclosing `form`.
	submit_button : Str, SubmitProps -> View(msg)
	submit_button = |title, props|
		elem(
			"ui-button",
			UiAttrs.button_look([attr("submit", "")], attr, "default", props.height, props)
				|> UiAttrs.add_set(attr, "enabled", Look.bool_word(props.enabled), Look.usual.enabled)
				|> add_focus_attr(props.focus_name),
			[],
			[],
			props.focus_name,
			[TeaRuntime.text(title)],
		)

	AccessibleLabel : Look.AccessibleLabel
	accessible_label = Look.accessible_label
	label_attr_word = Look.label_attr_word
	LabelPlacement : Look.LabelPlacement
	FieldBorder : Look.FieldBorder
	FieldColors : Look.FieldColors

	TextFieldProps(msg) := {
		label : Str,
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName ?? Unnamed,
		on_input : Str -> msg,
		placeholder : Str ?? "",
		enabled : Bool ?? Bool.True,
		bezel : [Square, Rounded] ?? Square,
		border : FieldBorder ?? Bezel,
		tint : Tint ?? Standard,
		substitutions : Substitutions ?? Automatic,
		size : ControlSize ?? Regular,
		width : Length ?? AtLeast(220),
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## Single-line text field. Sends the whole text to `on_input` on every edit.
	text_field : Str, TextFieldProps(msg) -> View(msg)
	text_field = |value, props| {
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: Framed({ width: props.width, height: props.height, squeeze: props.squeeze }) })
		labeled = { tag: "ui-text-field", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		attrs = control_attrs(labeled, 1)
			.append(attr("value", value))
			|> UiAttrs.add_set(attr, "placeholder", props.placeholder, Look.usual.placeholder)
			|> UiAttrs.text_field_look(attr, props)
			|> UiAttrs.add_set(attr, "enabled", Look.bool_word(props.enabled), Look.usual.enabled)
		wrap_labeled(labeled, attrs, [on_text("input", props.on_input)])
	}

	TokenCompletions(msg) := {
		matches : List(Str),
		on_typing : Str -> msg,
	}

	TokenStyle : Look.TokenStyle

	TokenFieldProps(msg) := {
		label : Str,
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName ?? Unnamed,
		on_change : List(Str) -> msg,
		completions : [NoCompletions, Completing(TokenCompletions(msg))] ?? NoCompletions,
		style : TokenStyle ?? Standard,
		placeholder : Str ?? "",
		enabled : Bool ?? Bool.True,
		border : FieldBorder ?? Bezel,
		tint : Tint ?? Standard,
		substitutions : Substitutions ?? Automatic,
		size : ControlSize ?? Regular,
		width : Length ?? FillAtLeast(220),
		squeeze : Squeeze ?? Standard,
	}

	## Native token field.
	token_field : List(Str), TokenFieldProps(msg) -> View(msg)
	token_field = |tokens, props| {
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: Framed({ width: props.width, height: Auto, squeeze: props.squeeze }) })
		labeled = { tag: "ui-token-field", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		base_attrs = control_attrs(labeled, 1)
			.append(attr("tokens", UiWords.token_lines(tokens)))
			|> UiAttrs.add_set(attr, "placeholder", props.placeholder, Look.usual.placeholder)
			|> UiAttrs.token_field_look(attr, props)
			|> UiAttrs.add_set(attr, "enabled", Look.bool_word(props.enabled), Look.usual.enabled)
		on_change = props.on_change
		base_listeners = [on_text("change", |word| on_change(UiWords.parse_token_lines(word)))]
		(attrs, listeners) = match props.completions {
			NoCompletions => (base_attrs, base_listeners)
			Completing(completions) => (
				base_attrs.append(attr("completions", UiWords.token_lines(completions.matches))),
				base_listeners.append(on_text("typing", completions.on_typing)),
			)
		}
		wrap_labeled(labeled, attrs, listeners)
	}

	TextRange : Look.TextRange
	caret_at = Look.caret_at
	TextState : Look.TextState

	CaretFieldProps(msg) := {
		label : Str,
		label_placement : LabelPlacement ?? Hidden,
		on_edit : TextState -> msg,
		on_select : TextRange -> msg,
		focus_name : FocusName ?? Unnamed,
		placeholder : Str ?? "",
		enabled : Bool ?? Bool.True,
		bezel : [Square, Rounded] ?? Square,
		border : FieldBorder ?? Bezel,
		tint : Tint ?? Standard,
		substitutions : Substitutions ?? Automatic,
		size : ControlSize ?? Regular,
		width : Length ?? AtLeast(220),
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## Single-line field with explicit text and selection state.
	caret_field : TextState, CaretFieldProps(msg) -> View(msg)
	caret_field = |state, props| {
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: Framed({ width: props.width, height: props.height, squeeze: props.squeeze }) })
		labeled = { tag: "ui-text-field", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		attrs = control_attrs(labeled, 2)
			.append(attr("value", state.text))
			.append(attr("selection", UiWords.text_range_word(state.selection)))
			|> UiAttrs.add_set(attr, "placeholder", props.placeholder, Look.usual.placeholder)
			|> UiAttrs.text_field_look(attr, props)
			|> UiAttrs.add_set(attr, "enabled", Look.bool_word(props.enabled), Look.usual.enabled)
		on_edit = props.on_edit
		on_select = props.on_select
		listeners = [
			on_text("edit", |payload| on_edit(UiAttrs.require(UiAttrs.decode_text_state(payload)))),
			on_text("select", |word| on_select(UiAttrs.require(UiAttrs.decode_text_range(word)))),
		]
		wrap_labeled(labeled, attrs, listeners)
	}

	SecureFieldProps(msg) := {
		focus_name : FocusName ?? Unnamed,
		label : Str,
		label_placement : LabelPlacement ?? Hidden,
		on_input : Str -> msg,
		placeholder : Str ?? "",
		enabled : Bool ?? Bool.True,
		border : FieldBorder ?? Bezel,
		tint : Tint ?? Standard,
		size : ControlSize ?? Regular,
		width : Length ?? AtLeast(220),
		squeeze : Squeeze ?? Standard,
	}

	## Password entry field showing bullets.
	secure_field : Str, SecureFieldProps(msg) -> View(msg)
	secure_field = |value, props|
		labelled_field(
			"ui-secure-field",
			value,
			{ label: props.label, label_placement: props.label_placement, on_input: props.on_input, placeholder: props.placeholder, border: props.border, tint: props.tint, substitutions: Automatic, enabled: props.enabled, size: props.size, width: props.width, squeeze: props.squeeze, focus_name: props.focus_name },
			NoSuggestions,
		)

	SearchFieldProps(msg) := {
		focus_name : FocusName ?? Unnamed,
		label : Str,
		label_placement : LabelPlacement ?? Hidden,
		on_input : Str -> msg,
		placeholder : Str ?? "",
		enabled : Bool ?? Bool.True,
		border : FieldBorder ?? Bezel,
		tint : Tint ?? Standard,
		substitutions : Substitutions ?? Automatic,
		size : ControlSize ?? Regular,
		width : Length ?? AtLeast(220),
		squeeze : Squeeze ?? Standard,
	}

	## Native search field. Its clear button sends `""`.
	search_field : Str, SearchFieldProps(msg) -> View(msg)
	search_field = |value, props|
		labelled_field(
			"ui-search-field",
			value,
			{ label: props.label, label_placement: props.label_placement, on_input: props.on_input, placeholder: props.placeholder, border: props.border, tint: props.tint, substitutions: props.substitutions, enabled: props.enabled, size: props.size, width: props.width, squeeze: props.squeeze, focus_name: props.focus_name },
			NoSuggestions,
		)

	ComboBoxProps(msg) := {
		focus_name : FocusName ?? Unnamed,
		label : Str,
		label_placement : LabelPlacement ?? Hidden,
		suggestions : List(Str),
		on_input : Str -> msg,
		placeholder : Str ?? "",
		enabled : Bool ?? Bool.True,
		border : FieldBorder ?? Bezel,
		tint : Tint ?? Standard,
		substitutions : Substitutions ?? Automatic,
		size : ControlSize ?? Regular,
		width : Length ?? AtLeast(220),
		squeeze : Squeeze ?? Standard,
	}

	## Offer suggestions and accept free text.
	combo_box : Str, ComboBoxProps(msg) -> View(msg)
	combo_box = |value, props|
		labelled_field(
			"ui-combo-box",
			value,
			{ label: props.label, label_placement: props.label_placement, on_input: props.on_input, placeholder: props.placeholder, border: props.border, tint: props.tint, substitutions: props.substitutions, enabled: props.enabled, size: props.size, width: props.width, squeeze: props.squeeze, focus_name: props.focus_name },
			Suggesting(props.suggestions),
		)

	TextAreaProps(msg) := {
		label : Str,
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName ?? Unnamed,
		on_input : Str -> msg,
		enabled : Bool ?? Bool.True,
		design : Design ?? Inherited,
		digits : Digits ?? Standard,
		color : Color ?? Label,
		size : ControlSize ?? Regular,
		border : AreaBorder ?? Bezel,
		background : Color ?? TextBackground,
		tint : Tint ?? Standard,
		substitutions : Substitutions ?? Automatic,
		width : Length ?? FillAtLeast(220),
		height : Length ?? AtLeast(96),
	}

	## Editable multiline text area.
	text_area : Str, TextAreaProps(msg) -> View(msg)
	text_area = |value, props| {
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.True, placement: props.label_placement, frame: Framed({ width: props.width, height: props.height, squeeze: Standard }) })
		labeled = { tag: "ui-text-area", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		attrs = control_attrs(labeled, 1)
			.append(attr("value", value))
			|> UiAttrs.text_area_look(attr, props)
			|> UiAttrs.add_set(attr, "enabled", Look.bool_word(props.enabled), Look.usual.enabled)
		wrap_labeled(labeled, attrs, [on_text("input", props.on_input)])
	}

	CheckboxProps(msg) := {
		focus_name : FocusName ?? Unnamed,
		checked : Bool,
		on_change : Bool -> msg,
		enabled : Bool ?? Bool.True,
		title_display : TitleDisplay ?? Visible,
		size : ControlSize ?? Regular,
		tint : Tint ?? Standard,
		width : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## Native checkbox.
	checkbox : Str, CheckboxProps(msg) -> View(msg)
	checkbox = |title, props|
		elem(
			"ui-checkbox",
			[attr("title", title), attr("checked", Look.bool_word(props.checked))]
				|> UiAttrs.add_set(attr, "enabled", Look.bool_word(props.enabled), Look.usual.enabled)
				|> UiAttrs.checkbox_look(attr, props)
				|> add_focus_attr(props.focus_name),
			[],
			[on_checked(props.on_change)],
			props.focus_name,
			[],
		)

	ToggleSwitchProps(msg) := {
		focus_name : FocusName ?? Unnamed,
		checked : Bool,
		label_placement : LabelPlacement ?? Hidden,
		on_change : Bool -> msg,
		enabled : Bool ?? Bool.True,
		size : ControlSize ?? Regular,
	}

	## Native toggle switch.
	toggle_switch : Str, ToggleSwitchProps(msg) -> View(msg)
	toggle_switch = |label, props| {
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: NaturalFrame })
		labeled = { tag: "ui-switch", label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		attrs = control_attrs(labeled, 1)
			.append(attr("checked", Look.bool_word(props.checked)))
			|> add_control(props.enabled, props.size)
		wrap_labeled(labeled, attrs, [on_checked(props.on_change)])
	}

	CheckState : Look.CheckState
	check_state = Look.check_state

	AggregateCheckboxProps(msg) := {
		focus_name : FocusName ?? Unnamed,
		state : CheckState,
		on_change : Bool -> msg,
		enabled : Bool ?? Bool.True,
		size : ControlSize ?? Regular,
		tint : Tint ?? Standard,
	}

	## A checkbox that can show an indeterminate dash.
	aggregate_checkbox : Str, AggregateCheckboxProps(msg) -> View(msg)
	aggregate_checkbox = |title, props|
		elem(
			"ui-checkbox",
			[attr("title", title), attr("checked", UiWords.check_state_word(props.state))]
				|> UiAttrs.add_set(attr, "enabled", Look.bool_word(props.enabled), Look.usual.enabled)
				|> UiAttrs.aggregate_checkbox_look(attr, props)
				|> add_focus_attr(props.focus_name),
			[],
			[on_checked(props.on_change)],
			props.focus_name,
			[],
		)

	DisclosureProps(msg) := {
		focus_name : FocusName ?? Unnamed,
		title : Str,
		expanded : Bool,
		on_toggle : Bool -> msg,
		enabled : Bool ?? Bool.True,
		spacing : U32 ?? 8,
		size : ControlSize ?? Regular,
		tint : Tint ?? Standard,
		width : Length ?? Auto,
	}

	## Disclosure triangle beside its title. Builds `content()` only while expanded.
	disclosure : DisclosureProps(msg), (() -> View(msg)) -> View(msg)
	disclosure = |props, content| {
		triangle = elem(
			"ui-disclosure",
			[attr("label", props.title), attr("checked", Look.bool_word(props.expanded))]
				|> UiAttrs.add_set(attr, "enabled", Look.bool_word(props.enabled), Look.usual.enabled)
				|> UiAttrs.aggregate_checkbox_look(attr, props)
				|> add_focus_attr(props.focus_name),
			[],
			[on_checked(props.on_toggle)],
			props.focus_name,
			[],
		)
		vstack(
			{ width: props.width, spacing: props.spacing },
			[
				hstack({ spacing: props.spacing }, [triangle, control_title(props.title, props.enabled, props.size)]),
				if (props.expanded) content() else empty(),
			],
		)
	}

	SliderTicks : Look.SliderTicks

	SliderProps(msg) := {
		label : Str,
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName ?? Unnamed,
		range : { min : I64, max : I64 },
		value_of : Str ?? "",
		spoken : Str ?? "",
		ticks : SliderTicks ?? NoTicks,
		on_input : I64 -> msg,
		enabled : Bool ?? Bool.True,
		size : ControlSize ?? Regular,
		tint : Tint ?? Standard,
		width : Length ?? AtLeast(220),
		squeeze : Squeeze ?? Standard,
	}

	## Native slider over a whole-number range.
	slider : I64, SliderProps(msg) -> View(msg)
	slider = |value, props| {
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: Framed({ width: props.width, height: Auto, squeeze: props.squeeze }) })
		labeled = { tag: "ui-slider", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		attrs = control_attrs(labeled, 2)
			.append(attr("range", UiWords.range_word(props.range)))
			.append(attr("value", value.to_str()))
			|> UiAttrs.add_set(attr, "value-of", props.value_of, Look.usual.value_of)
			|> UiAttrs.add_set(attr, "spoken", props.spoken, Look.usual.spoken)
			|> UiAttrs.slider_look(attr, props)
			|> UiAttrs.add_set(attr, "enabled", Look.bool_word(props.enabled), Look.usual.enabled)
		on_input = props.on_input
		wrap_labeled(
			labeled,
			attrs,
			[on_text("input", |word| on_input(UiAttrs.require(UiAttrs.decode_whole_number(word))))],
		)
	}

	StepperEnds : Look.StepperEnds

	StepperProps(msg) := {
		label : Str,
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName ?? Unnamed,
		range : { min : I64, max : I64 },
		on_change : I64 -> msg,
		step : I64 ?? 1,
		ends : StepperEnds ?? Stops,
		enabled : Bool ?? Bool.True,
		size : ControlSize ?? Regular,
	}

	## Two arrows that step a whole value.
	stepper : I64, StepperProps(msg) -> View(msg)
	stepper = |value, props| {
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: NaturalFrame })
		labeled = { tag: "ui-stepper", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		attrs = control_attrs(labeled, 2)
			.append(attr("range", UiWords.range_word(props.range)))
			.append(attr("value", value.to_str()))
			|> UiAttrs.add_set(attr, "step", UiWords.positive_step(props.step).to_str(), Look.usual.step)
			|> UiAttrs.stepper_look(attr, props)
			|> UiAttrs.add_set(attr, "enabled", Look.bool_word(props.enabled), Look.usual.enabled)
		on_change = props.on_change
		wrap_labeled(
			labeled,
			attrs,
			[on_text("change", |word| on_change(UiAttrs.require(UiAttrs.decode_whole_number(word))))],
		)
	}

	LevelStyle : Look.LevelStyle
	LevelThreshold : Look.LevelThreshold

	LevelIndicatorProps(msg) := {
		label : Str,
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName ?? Unnamed,
		range : { min : I64, max : I64 },
		style : LevelStyle ?? ContinuousCapacity,
		warning : LevelThreshold ?? NoThreshold,
		critical : LevelThreshold ?? NoThreshold,
		on_change : [Ignored, Handled(I64 -> msg)] ?? Ignored,
		enabled : Bool ?? Bool.True,
		size : ControlSize ?? Regular,
		tint : Tint ?? Standard,
		width : Length ?? Auto,
	}

	## Show a whole value as a capacity, rating or relevancy level.
	level_indicator : I64, LevelIndicatorProps(msg) -> View(msg)
	level_indicator = |value, props| {
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: Framed({ width: props.width, height: Auto, squeeze: Standard }) })
		labeled = { tag: "ui-level", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		base_attrs = control_attrs(labeled, 2)
			.append(attr("range", UiWords.range_word(props.range)))
			.append(attr("value", value.to_str()))
			|> UiAttrs.level_indicator_look(attr, props)
			|> UiAttrs.add_set(attr, "warning", UiWords.level_threshold_word(props.warning), Look.usual.limit)
			|> UiAttrs.add_set(attr, "critical", UiWords.level_threshold_word(props.critical), Look.usual.limit)
			|> UiAttrs.add_set(attr, "enabled", Look.bool_word(props.enabled), Look.usual.enabled)
		(attrs, listeners) = match props.on_change {
			Ignored => (base_attrs, [])
			Handled(change) => (
				base_attrs.append(attr("editable", "true")),
				[on_text("change", |word| change(UiAttrs.require(UiAttrs.decode_whole_number(word))))],
			)
		}
		wrap_labeled(labeled, attrs, listeners)
	}

	ColorWellStyle : Look.ColorWellStyle

	ColorWellProps(msg) := {
		label : Str,
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName ?? Unnamed,
		on_change : U32 -> msg,
		style : ColorWellStyle ?? Standard,
		enabled : Bool ?? Bool.True,
		size : ControlSize ?? Regular,
	}

	## Show a colour as `0xRRGGBB`.
	color_well : U32, ColorWellProps(msg) -> View(msg)
	color_well = |value, props| {
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: NaturalFrame })
		labeled = { tag: "ui-color-well", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		attrs = control_attrs(labeled, 1)
			.append(attr("value", UiWords.hex6(value)))
			|> UiAttrs.color_well_look(attr, props)
			|> UiAttrs.add_set(attr, "enabled", Look.bool_word(props.enabled), Look.usual.enabled)
		on_change = props.on_change
		wrap_labeled(
			labeled,
			attrs,
			[on_text("change", |word| on_change(UiAttrs.require(UiAttrs.decode_hex_color(word))))],
		)
	}

	DateLimit : Look.DateLimit
	DatePickerStyle : Look.DatePickerStyle

	DatePickerProps(msg) := {
		label : Str,
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName ?? Unnamed,
		on_change : GregorianDate -> msg,
		min : DateLimit ?? NoLimit,
		max : DateLimit ?? NoLimit,
		style : DatePickerStyle ?? FieldAndStepper,
		enabled : Bool ?? Bool.True,
		border : FieldBorder ?? Bezel,
		size : ControlSize ?? Regular,
	}

	## Display a Gregorian civil date using the user's calendar and locale.
	date_picker : GregorianDate, DatePickerProps(msg) -> View(msg)
	date_picker = |value, props| {
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: NaturalFrame })
		labeled = { tag: "ui-date-picker", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		attrs = control_attrs(labeled, 1)
			.append(attr("value", GregorianDate.to_text(value)))
			|> UiAttrs.add_set(attr, "min", Look.date_limit_word(props.min), Look.usual.limit)
			|> UiAttrs.add_set(attr, "max", Look.date_limit_word(props.max), Look.usual.limit)
			|> UiAttrs.date_picker_look(attr, props)
			|> UiAttrs.add_set(attr, "enabled", Look.bool_word(props.enabled), Look.usual.enabled)
		on_change = props.on_change
		wrap_labeled(
			labeled,
			attrs,
			[on_text("change", |word| on_change(UiAttrs.require(UiAttrs.decode_date(word))))],
		)
	}

	TimePickerProps(msg) := {
		label : Str,
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName ?? Unnamed,
		on_change : ClockTime -> msg,
		precision : [Minutes, Seconds] ?? Minutes,
		style : [FieldAndStepper, Field, Clock] ?? FieldAndStepper,
		enabled : Bool ?? Bool.True,
		border : FieldBorder ?? Bezel,
		size : ControlSize ?? Regular,
	}

	## Display a time of day using the user's 12- or 24-hour setting.
	time_picker : ClockTime, TimePickerProps(msg) -> View(msg)
	time_picker = |value, props| {
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: NaturalFrame })
		labeled = { tag: "ui-time-picker", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		attrs = control_attrs(labeled, 1)
			.append(attr("value", ClockTime.to_text(value)))
			|> UiAttrs.time_picker_look(attr, props)
			|> UiAttrs.add_set(attr, "enabled", Look.bool_word(props.enabled), Look.usual.enabled)
		on_change = props.on_change
		wrap_labeled(
			labeled,
			attrs,
			[on_text("change", |word| on_change(UiAttrs.require(UiAttrs.decode_time(word))))],
		)
	}

	Choice : Look.Choice
	choices = Look.choices

	ChoiceProps(msg) := {
		label : Str,
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName ?? Unnamed,
		choices : List(Choice),
		on_change : Str -> msg,
		enabled : Bool ?? Bool.True,
		bezel : Bezel ?? Push,
		tint : Tint ?? Standard,
		size : ControlSize ?? Regular,
		width : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## Show the label for the selected key in a pop-up menu.
	dropdown : Str, ChoiceProps(msg) -> View(msg)
	dropdown = |selected, props| {
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: Framed({ width: props.width, height: Auto, squeeze: props.squeeze }) })
		labeled = { tag: "ui-dropdown", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		(attrs, listeners) = choice_parts(labeled, selected, { choices: props.choices, on_change: props.on_change, enabled: props.enabled })
		wrap_labeled(labeled, UiAttrs.dropdown_look(attrs, attr, props), listeners)
	}

	SegmentedProps(msg) := {
		label : Str,
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName ?? Unnamed,
		choices : List(Choice),
		on_change : Str -> msg,
		enabled : Bool ?? Bool.True,
		size : ControlSize ?? Regular,
		tint : Tint ?? Standard,
		width : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## Show one segment per choice and select the first matching key.
	segmented : Str, SegmentedProps(msg) -> View(msg)
	segmented = |selected, props| {
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: Framed({ width: props.width, height: Auto, squeeze: props.squeeze }) })
		labeled = { tag: "ui-segmented", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		(attrs, listeners) = choice_parts(labeled, selected, { choices: props.choices, on_change: props.on_change, enabled: props.enabled })
		wrap_labeled(labeled, UiAttrs.segmented_look(attrs, attr, props), listeners)
	}

	RadioGroupProps(msg) := {
		label : Str,
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName ?? Unnamed,
		choices : List(Choice),
		on_change : Str -> msg,
		direction : [Vertical, Horizontal] ?? Vertical,
		enabled : Bool ?? Bool.True,
		size : ControlSize ?? Regular,
		tint : Tint ?? Standard,
	}

	## Native radio button group.
	radio_group : Str, RadioGroupProps(msg) -> View(msg)
	radio_group = |selected, props| {
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: Framed({ width: Auto, height: Auto, squeeze: Standard }) })
		labeled = { tag: "ui-radio-group", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		(attrs, listeners) = choice_parts(labeled, selected, { choices: props.choices, on_change: props.on_change, enabled: props.enabled })
		wrap_labeled(labeled, UiAttrs.radio_group_look(attrs, attr, props), listeners)
	}

	TabsProps(msg) := {
		label : Str,
		focus_name : FocusName ?? Unnamed,
		choices : List(Choice),
		on_change : Str -> msg,
		page : Str -> View(msg),
		spacing : U32 ?? 16,
		size : ControlSize ?? Regular,
		tint : Tint ?? Standard,
	}

	## Shows the page for `selected` under a centred tab bar.
	tabs : Str, TabsProps(msg) -> View(msg)
	tabs = |selected, props| {
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: Hidden, frame: Framed({ width: Auto, height: Auto, squeeze: Standard }) })
		labeled = { tag: "ui-segmented", label: props.label, size: props.size, plan, enabled: Bool.True, focus_name: props.focus_name }
		(attrs, listeners) = choice_parts(labeled, selected, { choices: props.choices, on_change: props.on_change, enabled: Bool.True })
		bar = wrap_labeled(labeled, UiAttrs.tabs_look(attrs, attr, props), listeners)
		page_fn = props.page
		vstack(
			{ spacing: props.spacing, align: Fill },
			[
				hstack({ width: Fill }, [spacer(), bar, spacer()]),
				page_fn(selected),
			],
		)
	}

	# --- Images & progress ---

	Description : Look.Description
	ImageProps : Look.ImageProps

	## An SF Symbol by name.
	image : Str, ImageProps -> View(msg)
	image = |symbol, props|
		elem("ui-image", UiAttrs.image_look([attr("symbol", symbol)], attr, props), [], [], Unnamed, [])

	ImageScaling : Look.ImageScaling
	AssetImageProps : Look.AssetImageProps

	## An image from the app's `assets/` directory.
	asset_image : Str, AssetImageProps -> View(msg)
	asset_image = |name, props|
		elem("ui-asset-image", UiAttrs.asset_image_look([attr("asset", name)], attr, props), [], [], Unnamed, [])

	PictureFailure : Look.PictureFailure

	FileImageProps(msg) := {
		description : Description,
		scaling : ImageScaling ?? Fit,
		width : Length ?? Auto,
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
		on_fail : [Ignored, Handled(PictureFailure -> msg)] ?? Ignored,
	}

	## The picture in a file handle. In TEA, the model already retains the `Files.File`.
	file_image : [NoFile, Show(Files.File)], FileImageProps(msg) -> View(msg)
	file_image = |file, props| {
		attrs = [attr("file", UiAttrs.picture_file_word(file))]
			|> UiAttrs.add_set(attr, "label", Look.image_description_word(props.description), Look.usual.description)
			|> UiAttrs.file_image_static(attr, props)
		listeners = match props.on_fail {
			Ignored => []
			Handled(handler) => [on_text("picture-failed", |word| handler(Look.picture_failure(word)))]
		}
		elem("ui-file-image", attrs, [], listeners, Unnamed, [])
	}

	Progress : Look.Progress
	DockBadge : Look.DockBadge

	DockTileProps := {
		badge : DockBadge ?? NoBadge,
		progress : Progress ?? Idle,
	}

	## Show a badge and progress on the app's Dock icon.
	dock_tile : DockTileProps -> View(msg)
	dock_tile = |props|
		elem(
			"ui-dock-tile",
			[attr("badge", UiAttrs.dock_badge_word(props.badge)), attr("progress", UiWords.dock_progress_word(props.progress))],
			[],
			[],
			Unnamed,
			[],
		)

	ProgressBarProps := {
		label : Str,
		label_placement : LabelPlacement ?? Hidden,
		size : ControlSize ?? Regular,
		tint : Tint ?? Standard,
		width : Length ?? FillAtLeast(160),
	}

	## Horizontal native progress bar.
	progress_bar : Progress, ProgressBarProps -> View(msg)
	progress_bar = |progress, props| {
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: Framed({ width: props.width, height: Auto, squeeze: Standard }) })
		labeled = { tag: "ui-progress", label: props.label, size: props.size, plan, enabled: Bool.True, focus_name: Unnamed }
		attrs = control_attrs(labeled, 1)
			.append(attr("progress", UiWords.progress_word(progress)))
			|> UiAttrs.progress_bar_look(attr, props)
		wrap_labeled(labeled, attrs, [])
	}

	ProgressSpinnerProps := {
		label : Str,
		label_placement : LabelPlacement ?? Hidden,
		size : ControlSize ?? Regular,
	}

	## Native spinning or determinate progress ring.
	progress_spinner : Progress, ProgressSpinnerProps -> View(msg)
	progress_spinner = |progress, props| {
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: NaturalFrame })
		labeled = { tag: "ui-spinner", label: props.label, size: props.size, plan, enabled: Bool.True, focus_name: Unnamed }
		attrs = control_attrs(labeled, 1)
			.append(attr("progress", UiWords.progress_word(progress)))
			|> UiAttrs.progress_spinner_look(attr, props)
		wrap_labeled(labeled, attrs, [])
	}

	# --- Shortcuts, Edit menu, paste, menus & toolbars ---

	ShortcutProps(msg) := { on_key : msg }
	ShortcutKeyProps(msg) := { on_key : Key -> msg }

	## A window-wide keyboard shortcut that sends `props.on_key`.
	shortcut : List(Chord), ShortcutProps(msg) -> View(msg)
	shortcut = |chords, props| window_command(Shortcut(chords, props))

	## A window-wide keyboard shortcut that passes the pressed `Look.Key`.
	shortcut_key : List(Chord), ShortcutKeyProps(msg) -> View(msg)
	shortcut_key = |chords, props| window_command(ShortcutKey(chords, props))

	EditCommand : Look.EditCommand
	EditTitle : [StandardTitle, Titled(Str)]

	EditCommandProps(msg) := {
		on_run : msg,
		enabled : Bool ?? Bool.True,
		title : EditTitle ?? StandardTitle,
	}

	## Answer a command of the standard Edit menu in this window.
	edit_command : EditCommand, EditCommandProps(msg) -> View(msg)
	edit_command = |command, props| window_command(Edit(command, props))

	PasteFilesProps(msg) := {
		on_files : Files.Received -> msg,
		folders : [Refuse, Take] ?? Refuse,
		pictures : [Skip, Take] ?? Skip,
	}

	## Take files that the user pastes with Edit > Paste or Command-V.
	paste_files : PasteFilesProps(msg) -> View(msg)
	paste_files = |props| window_command(PasteFiles(props))

	PasteTextProps(msg) := { on_text : Try(Str, [TooLarge, Unavailable]) -> msg }

	## Take plain text pasted while no editable text has focus.
	paste_text : PasteTextProps(msg) -> View(msg)
	paste_text = |props| window_command(PasteText(props))

	Command(msg) := {
		title : Str,
		on_run : msg,
		key : KeyEquivalent ?? NoKey,
		icon : Icon ?? NoIcon,
		enabled : Bool ?? Bool.True,
		always_enabled : Bool ?? Bool.False,
	}

	## A menu item that runs `command.on_run` when selected.
	menu_action : Command(msg) -> View(msg)
	menu_action = |command|
		elem(
			"ui-menu-item",
			command_attrs(command)
				|> UiAttrs.add_set(attr, "always-enabled", Look.bool_word(command.always_enabled), Look.usual.always_enabled),
			add_menu_key([], command.key),
			[on_tap("select", command.on_run)],
			Unnamed,
			[],
		)

	MenuToggleProps(msg) := {
		checked : Bool,
		on_toggle : Bool -> msg,
		key : KeyEquivalent ?? NoKey,
		enabled : Bool ?? Bool.True,
		always_enabled : Bool ?? Bool.False,
	}

	## A checkable menu item.
	menu_toggle : Str, MenuToggleProps(msg) -> View(msg)
	menu_toggle = |title, props| {
		on_toggle = props.on_toggle
		elem(
			"ui-menu-item",
			[attr("title", title), attr("checked", Look.bool_word(props.checked))]
				|> UiAttrs.add_set(attr, "enabled", Look.bool_word(props.enabled), Look.usual.enabled)
				|> UiAttrs.add_set(attr, "always-enabled", Look.bool_word(props.always_enabled), Look.usual.always_enabled),
			add_menu_key([], props.key),
			# Host.swift sends UTF-8 "true"/"false" for checked menu items (empty payload).
			[on_text("change", |word| on_toggle(UiAttrs.decode_checked_word(word)))],
			Unnamed,
			[],
		)
	}

	## A custom menu in the menu bar, or a submenu within another menu.
	menu : Str, List(View(msg)) -> View(msg)
	menu = |title, items| elem("ui-menu", [attr("title", title)], [], [], Unnamed, items)

	## A separator between groups of items.
	menu_separator : () -> View(msg)
	menu_separator = || elem("ui-menu-separator", [], [], [], Unnamed, [])

	MenuBarProps(msg) := {
		application : List(View(msg)) ?? [],
		settings : List(View(msg)) ?? [],
		file : List(View(msg)) ?? [],
		edit : List(View(msg)) ?? [],
		view : List(View(msg)) ?? [],
		window : List(View(msg)) ?? [],
		help : List(View(msg)) ?? [],
	}

	## Declare the app's viewless menu bar.
	menu_bar : MenuBarProps(msg), List(View(msg)) -> View(msg)
	menu_bar = |props, menus| {
		settings_slot = if (props.settings.is_empty()) [] else [menu_slot("settings", props.settings)]
		elem(
			"ui-menu-bar",
			[],
			[],
			[],
			Unnamed,
			settings_slot.concat([
				menu_slot("app", props.application),
				menu_slot("file", props.file),
				menu_slot("edit", props.edit),
				menu_slot("view", props.view),
				menu_slot("window", props.window),
				menu_slot("help", props.help),
			]).concat(menus),
		)
	}

	## Attach `items` as the context menu on `content`.
	context_menu : List(View(msg)), View(msg) -> View(msg)
	context_menu = |items, content|
		elem("ui-context-menu", [], [], [], Unnamed, [content, elem("ui-menu", [], [], [], Unnamed, items)])

	MenuButtonProps(msg) := {
		items : List(View(msg)),
		focus_name : FocusName ?? Unnamed,
		enabled : Bool ?? Bool.True,
		bezel : Bezel ?? Push,
		tint : Tint ?? Standard,
		icon : Icon ?? NoIcon,
		title_display : TitleDisplay ?? Visible,
		size : ControlSize ?? Regular,
		width : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## Pull down a menu of actions, toggles, submenus and separators.
	menu_button : Str, MenuButtonProps(msg) -> View(msg)
	menu_button = |title, props|
		elem(
			"ui-menu-button",
			UiAttrs.button_look([attr("title", title)], attr, "normal", Auto, props)
				|> UiAttrs.add_set(attr, "enabled", Look.bool_word(props.enabled), Look.usual.enabled)
				|> add_focus_attr(props.focus_name),
			[],
			[],
			props.focus_name,
			[elem("ui-menu", [], [], [], Unnamed, props.items)],
		)

	StatusIcon : Look.StatusIcon

	StatusItemProps := {
		icon : StatusIcon,
		title : Str ?? "",
		key : Str ?? "main",
		enabled : Bool ?? Bool.True,
	}

	StatusItemContent(msg) : [Menu(List(View(msg))), Press(msg)]

	## An item on the right of the menu bar.
	status_item : Str, StatusItemProps, StatusItemContent(msg) -> View(msg)
	status_item = |name, props, content| {
		attrs = |opens| [
			attr("key", props.key),
			attr("opens", opens),
			attr("label", name),
			attr("icon", UiAttrs.status_icon_word(props.icon)),
			attr("title", props.title),
		]
			|> UiAttrs.add_set(attr, "enabled", Look.bool_word(props.enabled), Look.usual.enabled)
		match content {
			Menu(items) => TeaRuntime.elem({ tag: "ui-status-item", key: Key(props.key), attrs: attrs("menu"), props: [], listeners: [], focus_name: Unnamed, children: [elem("ui-menu", [], [], [], Unnamed, items)] })
			Press(msg) => TeaRuntime.elem({ tag: "ui-status-item", key: Key(props.key), attrs: attrs("press"), props: [], listeners: [on_click_tap(msg)], focus_name: Unnamed, children: [] })
		}
	}

	ToolbarStyle : Look.ToolbarStyle
	encode_toolbar_style = Look.encode_toolbar_style
	decode_toolbar_style = Look.decode_toolbar_style

	ToolbarDisplay : Look.ToolbarDisplay
	encode_toolbar_display = Look.encode_toolbar_display
	decode_toolbar_display = Look.decode_toolbar_display

	ToolbarProps : Look.ToolbarProps

	## Declare one viewless toolbar in the window.
	toolbar : ToolbarProps, List(View(msg)) -> View(msg)
	toolbar = |props, items|
		elem("ui-toolbar", UiAttrs.toolbar([], attr, props), [], [], Unnamed, items)

	ToolbarButtonProps : Look.ToolbarButtonProps

	## Run a command from the toolbar. Its shortcut belongs to the menu bar.
	toolbar_button : Command(msg), ToolbarButtonProps -> View(msg)
	toolbar_button = |command, props|
		TeaRuntime.elem({
			tag: "ui-toolbar-item",
			key: Key(props.key),
			attrs: command_attrs(command).append(attr("key", props.key)),
			props: [],
			listeners: [on_tap("select", command.on_run)],
			focus_name: Unnamed,
			children: [],
		})

	ToolbarMenuProps(msg) := {
		key : Str,
		items : List(View(msg)),
		icon : Icon ?? NoIcon,
		enabled : Bool ?? Bool.True,
	}

	## Pull down a menu from the toolbar.
	toolbar_menu : Str, ToolbarMenuProps(msg) -> View(msg)
	toolbar_menu = |title, props|
		TeaRuntime.elem({
			tag: "ui-toolbar-menu",
			key: Key(props.key),
			attrs: [attr("key", props.key), attr("title", title)]
				|> UiAttrs.add_set(attr, "icon", Look.icon_word(props.icon), Look.usual.icon)
				|> UiAttrs.add_set(attr, "enabled", Look.bool_word(props.enabled), Look.usual.enabled),
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [menu(title, props.items)],
		})

	ToolbarSearchProps(msg) := {
		label : Str,
		on_input : Str -> msg,
		on_submit : [Ignored, Handled(msg)] ?? Ignored,
		placeholder : Str ?? "Search",
	}

	## A search field in the toolbar.
	toolbar_search : Str, ToolbarSearchProps(msg) -> View(msg)
	toolbar_search = |value, props|
		elem(
			"ui-toolbar-search",
			[attr("label", props.label), attr("value", value)]
				|> UiAttrs.add_set(attr, "placeholder", props.placeholder, Look.usual.placeholder),
			[],
			[on_text("input", props.on_input)]
				|> add_tap_listener("submit", props.on_submit),
			Unnamed,
			[],
		)

	toolbar_space : () -> View(msg)
	toolbar_space = || elem("ui-toolbar-space", [], [], [], Unnamed, [])

	toolbar_flexible_space : () -> View(msg)
	toolbar_flexible_space = || elem("ui-toolbar-flexible-space", [], [], [], Unnamed, [])

	toolbar_toggle_sidebar : () -> View(msg)
	toolbar_toggle_sidebar = || elem("ui-toolbar-toggle-sidebar", [], [], [], Unnamed, [])

	toolbar_sidebar_separator : () -> View(msg)
	toolbar_sidebar_separator = || elem("ui-toolbar-sidebar-separator", [], [], [], Unnamed, [])

	toolbar_toggle_inspector : () -> View(msg)
	toolbar_toggle_inspector = || elem("ui-toolbar-toggle-inspector", [], [], [], Unnamed, [])

	toolbar_inspector_separator : () -> View(msg)
	toolbar_inspector_separator = || elem("ui-toolbar-inspector-separator", [], [], [], Unnamed, [])

	# --- Files, drag/drop, hover, tooltip & popover ---

	FileButtonProps(msg) := {
		focus_name : FocusName ?? Unnamed,
		on_files : Files.Received -> msg,
		selection : [SingleFile, MultipleFiles] ?? SingleFile,
		filters : List(Files.FileFilter) ?? [],
		folders : [Refuse, Take] ?? Refuse,
		bezel : Bezel ?? Push,
		tint : Tint ?? Standard,
		icon : Icon ?? NoIcon,
		title_display : TitleDisplay ?? Visible,
		size : ControlSize ?? Regular,
		width : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## A button that opens an open panel. With `folders: Take` it accepts folders
	## as well as files; filters apply only to files. Requires `Grants.files`.
	file_button : Str, FileButtonProps(msg) -> View(msg)
	file_button = |title, props|
		elem(
			"ui-file-button",
			UiAttrs.button_look([], attr, "normal", Auto, props)
				|> add_focus_attr(props.focus_name)
				|> UiAttrs.file_button_options(attr, props),
			[],
			[on_files("change", props.on_files)],
			props.focus_name,
			[TeaRuntime.text(title)],
		)

	DropOutline : Look.DropOutline

	DropZoneProps(msg) := {
		label : Str ?? "",
		on_drop : Files.Received -> msg,
		filters : List(Files.FileFilter) ?? [],
		folders : [Refuse, Take] ?? Refuse,
		padding : Insets ?? All(16),
		radius : U32 ?? 10,
		outline : DropOutline ?? Always,
		width : Length ?? Fill,
		height : Length ?? Auto,
	}

	## A drop target around `content`. Requires `Grants.files`.
	drop_zone : DropZoneProps(msg), View(msg) -> View(msg)
	drop_zone = |props, content|
		elem(
			"ui-drop-zone",
			UiAttrs.add_set([], attr, "label", props.label, "")
				|> UiAttrs.drop_zone_static(attr, props),
			[],
			[on_files("drop", props.on_drop)],
			Unnamed,
			[content],
		)

	DragSourceProps(msg) := {
		name : Str,
		on_drop : Files.DropPlace -> msg,
		width : Length ?? Auto,
		height : Length ?? Auto,
	}

	## Lets the user drag `content` out of the app as a file. Requires `Grants.files`.
	drag_source : DragSourceProps(msg), View(msg) -> View(msg)
	drag_source = |props, content| {
		on_drop = props.on_drop
		elem(
			"ui-drag-source",
			UiAttrs.drag_source_frame([attr("drag-out", FileInternal.drag_name(props.name))], attr, props),
			[],
			[on_drag_out(|{ place, .. }| on_drop(place))],
			Unnamed,
			[content],
		)
	}

	HoverProps(msg) := { on_hover : Bool -> msg }

	## Hear when the pointer enters (`True`) or leaves (`False`) `content`.
	hover : HoverProps(msg), View(msg) -> View(msg)
	hover = |props, content| {
		on_hover = props.on_hover
		elem(
			"ui-hover",
			[],
			[],
			[on_text("hover", |word| on_hover(UiAttrs.decode_hover_word(word)))],
			Unnamed,
			[content],
		)
	}

	## Add supplemental help text to `content`.
	tooltip : Str, View(msg) -> View(msg)
	tooltip = |help, content|
		elem("ui-tooltip", [attr("text", help)], [], [], Unnamed, [content])

	PopoverEdge : Look.PopoverEdge
	PopoverPresentation : Look.PopoverPresentation
	PopoverBehavior : Look.PopoverBehavior

	PopoverProps(msg) := {
		presentation : PopoverPresentation,
		on_dismiss : [Ignored, Handled(msg)] ?? Ignored,
		label : Str,
		content : () -> View(msg),
		edge : PopoverEdge ?? Below,
		behavior : PopoverBehavior ?? Transient,
		background : PaneBackground ?? Standard,
	}

	## Wrap an anchor with a controlled popover.
	popover : PopoverProps(msg), View(msg) -> View(msg)
	popover = |props, anchor| {
		content_fn = props.content
		body = if (props.presentation == Presented) content_fn() else empty()
		elem(
			"ui-popover",
			[
				attr("presentation", Look.popover_presentation_word(props.presentation)),
				attr("label", props.label),
			]
				|> UiAttrs.popover_static(attr, props),
			[],
			add_tap_listener([], "dismiss", props.on_dismiss),
			Unnamed,
			[elem("ui-popover-anchor", [], [], [], Unnamed, [anchor]), body],
		)
	}

	# --- Drawing ---

	Point : Look.Point
	Area : Look.Area
	Number : Look.Number
	Segment : Look.Segment
	Shape : Look.Shape
	Join : Look.Join
	Cap : Look.Cap
	Scaling : Look.Scaling
	Dash : Look.Dash
	Pen : Look.Pen
	SymbolKind : Look.SymbolKind
	SymbolProps : Look.SymbolProps
	TextAnchor : Look.TextAnchor
	SceneDesign : Look.SceneDesign
	SceneText : Look.SceneText
	Mark : Look.Mark
	Space : Look.Space
	Pacing : Look.Pacing
	Trail : Look.Trail
	Shader : Look.Shader
	Stage : Look.Stage
	ShaderProps : Look.ShaderProps
	ShaderStage : Look.ShaderStage
	ShaderError : Look.ShaderError
	ShaderStatus : Look.ShaderStatus
	SurfacePointer : Look.SurfacePointer
	SurfaceScroll : Look.SurfaceScroll
	SurfaceZoom : Look.SurfaceZoom
	SurfaceHover : Look.SurfaceHover
	Region : Look.Region
	regions_text = Look.regions_text

	GraphicDescriptionProps := {
		label : Str,
		details : [NoDetails, Details(Str)] ?? NoDetails,
	}

	GraphicDescription : [Decorative, Described(GraphicDescriptionProps)]

	SurfaceProps(msg) := {
		description : GraphicDescription,
		regions : List(Region) ?? [],
		space : Space ?? Points,
		background : Color ?? Clear,
		pacing : Pacing ?? OnDemand,
		trail : Trail ?? NoTrail,
		reset : U64 ?? 0,
		shader : Shader ?? NoShader,
		on_shader : [Ignored, Handled(ShaderStatus -> msg)] ?? Ignored,
		on_pointer : [Ignored, Handled(SurfacePointer -> msg)] ?? Ignored,
		on_scroll : [Ignored, Handled(SurfaceScroll -> msg)] ?? Ignored,
		on_zoom : [Ignored, Handled(SurfaceZoom -> msg)] ?? Ignored,
		on_hover : [Ignored, Handled(SurfaceHover -> msg)] ?? Ignored,
		on_size : [Ignored, Handled(Layout.Size -> msg)] ?? Ignored,
		width : Length ?? Fill,
		height : Length ?? Fixed(160),
		squeeze : Squeeze ?? Standard,
	}

	## A drawing surface rendering `marks` with Metal or Core Graphics.
	surface : List(Mark), SurfaceProps(msg) -> View(msg)
	surface = |marks, props| TeaUi.surface_scene(Look.scene(marks), props)

	## A pre-encoded drawing scene, created once when marks change so viewport
	## (`space`) updates do not re-serialize unchanged marks.
	Scene : Look.Scene

	## Encode marks into a reusable [Scene].
	scene = Look.scene

	## A drawing surface rendering a pre-encoded [Scene].
	surface_scene : Scene, SurfaceProps(msg) -> View(msg)
	surface_scene = |encoded, props| {
		base_attrs = [attr("scene", Look.encoded_scene(encoded))]
			|> UiAttrs.add_set(attr, "regions", Look.regions_text(props.regions), Look.usual.regions)
			|> UiAttrs.add_set(attr, "space", Look.space_word(props.space), Look.usual.space)
			|> UiAttrs.add_set(attr, "background", Look.color_word(props.background), Look.usual.background)
			|> UiAttrs.add_set(attr, "pacing", Look.pacing_word(props.pacing), Look.usual.pacing)
			|> UiAttrs.add_set(attr, "trail", Look.trail_word(props.trail), Look.usual.trail)
			|> UiAttrs.add_set(attr, "reset", props.reset.to_str(), Look.usual.reset)
			|> UiAttrs.add_set(attr, "shader-params", Look.shader_params_text(props.shader), Look.usual.shader)
			|> UiAttrs.add_set(attr, "shader-colors", Look.shader_colors_text(props.shader), Look.usual.shader)
			|> UiAttrs.add_set(attr, "shader-warp", Look.shader_source(props.shader, Warp), Look.usual.shader)
			|> UiAttrs.add_set(attr, "shader-composite", Look.shader_source(props.shader, Composite), Look.usual.shader)
			|> UiAttrs.add_frame(attr, { width: props.width, height: props.height, squeeze: props.squeeze })
		attrs = match props.description {
			Decorative => base_attrs.append(attr("label", ""))
			Described(info) =>
				base_attrs
					.append(attr("label", Look.label_attr_word(info.label)))
					.append(
						attr(
							"details",
							match info.details {
								NoDetails => ""
								Details(description) => description
							},
						),
					)
		}
		var $listeners = []
		match props.on_shader {
			Ignored => {}
			Handled(handler) => {
				$listeners = $listeners.append(on_text("shader", |word| handler(Look.shader_status(word))))
			}
		}
		match props.on_pointer {
			Ignored => {}
			Handled(handler) => {
				$listeners = $listeners.append(on_text("surface-pointer", |words| handler(Look.surface_pointer(words))))
			}
		}
		match props.on_scroll {
			Ignored => {}
			Handled(handler) => {
				$listeners = $listeners.append(on_text("surface-scroll", |words| handler(Look.surface_scroll(words))))
			}
		}
		match props.on_zoom {
			Ignored => {}
			Handled(handler) => {
				$listeners = $listeners.append(on_text("surface-zoom", |words| handler(Look.surface_zoom(words))))
			}
		}
		match props.on_hover {
			Ignored => {}
			Handled(handler) => {
				$listeners = $listeners.append(on_text("surface-hover", |words| handler(Look.surface_hover(words))))
			}
		}
		match props.on_size {
			Ignored => {}
			Handled(handler) => {
				$listeners = $listeners.append(on_size(handler))
			}
		}
		elem("ui-surface", attrs, [], $listeners, Unnamed, [])
	}

	OverlayProps : Look.OverlayProps

	## Draw `foreground` over `background`.
	overlay : OverlayProps, View(msg), View(msg) -> View(msg)
	overlay = |props, background, foreground|
		elem("ui-overlay", UiAttrs.overlay([], attr, props), [], [], Unnamed, [background, foreground])

	## Draws a horizontal separator across the available width.
	divider : () -> View(msg)
	divider = || elem("ui-divider", [], [], [], Unnamed, [])

	## Takes up extra space along its stack's axis.
	spacer : () -> View(msg)
	spacer = || elem("ui-spacer", [], [], [], Unnamed, [])
}

# --- Private VNode & listener helpers ---

elem : Str, List(TeaRuntime.Attr), List(TeaRuntime.Prop), List(TeaRuntime.Listener(msg)), TeaRuntime.FocusName, List(TeaRuntime.VNode(msg)) -> TeaRuntime.VNode(msg)
elem = |tag, attrs, props, listeners, focus_name, children|
	TeaRuntime.elem({ tag, key: NoKey, attrs, props, listeners, focus_name, children })

attr : Str, Str -> TeaRuntime.Attr
attr = |name, value| { name, value }

on_tap : Str, msg -> TeaRuntime.Listener(msg)
on_tap = |event, msg| { event, kind: 0, policies: 0, handler: Tap(msg) }

on_click_tap : msg -> TeaRuntime.Listener(msg)
on_click_tap = |msg| { event: "click", kind: 10, policies: 0, handler: Tap(msg) }

on_text : Str, (Str -> msg) -> TeaRuntime.Listener(msg)
on_text = |event, handler| { event, kind: 1, policies: 0, handler: Text(handler) }

on_checked : (Bool -> msg) -> TeaRuntime.Listener(msg)
on_checked = |handler| { event: "change", kind: 5, policies: 0, handler: Bool(handler) }

on_size : (Layout.Size -> msg) -> TeaRuntime.Listener(msg)
on_size = |handler| { event: "size", kind: 7, policies: 8, handler: Size(handler) }

on_files : Str, (Files.Received -> msg) -> TeaRuntime.Listener(msg)
on_files = |event, handler| { event, kind: FileInternal.event_kind, policies: 0, handler: Files(handler) }

on_drag_out : ({ place : Files.DropPlace, lift : U64 } -> msg) -> TeaRuntime.Listener(msg)
on_drag_out = |handler| { event: "drag-out", kind: FileInternal.event_kind, policies: 0, handler: DragOut(handler) }

on_page_gesture : ({ asked : Look.AskedGesture, row : [Row(U64), NoRow] } -> msg) -> TeaRuntime.Listener(msg)
on_page_gesture = |handler| { event: "gesture", kind: 1, policies: 0, handler: PageGesture(handler) }

add_tap_listener : List(TeaRuntime.Listener(msg)), Str, [Ignored, Handled(msg)] -> List(TeaRuntime.Listener(msg))
add_tap_listener = |listeners, event, handled| match handled {
	Ignored => listeners
	Handled(msg) => listeners.append(on_tap(event, msg))
}

# --- Private attribute helpers ---

add_control : List(TeaRuntime.Attr), Bool, Look.ControlSize -> List(TeaRuntime.Attr)
add_control = |attrs, enabled, size|
	attrs
		|> UiAttrs.add_set(attr, "enabled", Look.bool_word(enabled), Look.usual.enabled)
		|> UiAttrs.add_set(attr, "size", Look.control_size_word(size), Look.usual.size)

add_focus_attr : List(TeaRuntime.Attr), TeaRuntime.FocusName -> List(TeaRuntime.Attr)
add_focus_attr = |attrs, focus_name| match focus_name {
	Unnamed => attrs
	Named(name) => attrs.append(attr("focus-name", name))
}

Labeled : {
	tag : Str,
	label : Str,
	size : Look.ControlSize,
	plan : UiAttrs.LabeledPlan,
	enabled : Bool,
	focus_name : TeaRuntime.FocusName,
}

control_attrs : Labeled, U64 -> List(TeaRuntime.Attr)
control_attrs = |labeled, more| {
	named = add_focus_attr(List.with_capacity(more + 3), labeled.focus_name)
	with_label = match labeled.plan {
		Direct(_) => named.append(attr("label", Look.label_attr_word(labeled.label)))
		Wrapped(_) => named
	}
	UiAttrs.add_labeled_inner_frame(with_label, attr, labeled.plan)
}

control_title : Str, Bool, Look.ControlSize -> TeaRuntime.VNode(msg)
control_title = |title, enabled, size|
	elem("ui-text", add_control([], enabled, size), [], [], Unnamed, [TeaRuntime.text(title)])

wrap_labeled : Labeled, List(TeaRuntime.Attr), List(TeaRuntime.Listener(msg)) -> TeaRuntime.VNode(msg)
wrap_labeled = |labeled, attrs, listeners| {
	drawn = elem(labeled.tag, attrs, [], listeners, labeled.focus_name, [])
	match labeled.plan {
		Direct(_) => drawn
		Wrapped({ placement_word, outer_frame, .. }) =>
			elem(
				"ui-labeled",
				UiAttrs.labeled_wrapper_attrs(attr, placement_word, outer_frame),
				[],
				[],
				Unnamed,
				[control_title(Look.label_attr_word(labeled.label), labeled.enabled, labeled.size), drawn],
			)
	}
}

labelled_field : Str, Str, { focus_name : TeaRuntime.FocusName, label : Str, label_placement : Look.LabelPlacement, on_input : Str -> msg, placeholder : Str, border : Look.FieldBorder, tint : Look.Tint, substitutions : Look.Substitutions, enabled : Bool, size : Look.ControlSize, width : Look.Length, squeeze : Look.Squeeze }, [NoSuggestions, Suggesting(List(Str))] -> TeaRuntime.VNode(msg)
labelled_field = |name, value, props, suggestions| {
	plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: Framed({ width: props.width, height: Auto, squeeze: props.squeeze }) })
	labeled = { tag: name, label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
	base_attrs = control_attrs(labeled, 1)
		.append(attr("value", value))
		|> UiAttrs.add_set(attr, "placeholder", props.placeholder, Look.usual.placeholder)
		|> UiAttrs.labelled_field_look(attr, props)
		|> UiAttrs.add_set(attr, "enabled", Look.bool_word(props.enabled), Look.usual.enabled)
	attrs = match suggestions {
		NoSuggestions => base_attrs
		Suggesting(words) => base_attrs.append(attr("suggestions", UiWords.lines(words)))
	}
	wrap_labeled(labeled, attrs, [on_text("input", props.on_input)])
}

choice_parts : Labeled, Str, { choices : List(Look.Choice), on_change : Str -> msg, enabled : Bool } -> (List(TeaRuntime.Attr), List(TeaRuntime.Listener(msg)))
choice_parts = |labeled, selected, props| (
	control_attrs(labeled, 2)
		.append(attr("choices", UiWords.choice_lines(props.choices)))
		.append(attr("value", selected))
		|> UiAttrs.add_set(attr, "enabled", Look.bool_word(props.enabled), Look.usual.enabled),
	[on_text("change", props.on_change)],
)

side_pane : Str, TeaUi.SidePane(msg) -> List(TeaRuntime.VNode(msg))
side_pane = |role, pane| match pane {
	NoPane => []
	Pane({ opening, width, background }, content) => {
		attrs = UiAttrs.require(UiAttrs.side_pane_static([], attr, role, opening, width))
			|> UiAttrs.add_set(attr, "background", Look.pane_background_word(background), Look.usual.pane_background)
		[elem("ui-pane", attrs, [], [], Unnamed, [content])]
	}
}

list_attrs : TeaUi.ListProps(msg), Str -> List(TeaRuntime.Attr)
list_attrs = |props, selection|
	[attr("label", Look.label_attr_word(props.label)), attr("selection", selection)]
		|> UiAttrs.add_set(attr, "filter", props.filter, Look.usual.filter)
		|> UiAttrs.add_set(attr, "sort", ListWords.sort_word(props.sort), Look.usual.sort)
		|> UiAttrs.list_static(attr, props)
		|> UiAttrs.require
		|> add_focus_attr(props.focus_name)

list_listeners : TeaUi.ListProps(msg) -> List(TeaRuntime.Listener(msg))
list_listeners = |props| {
	base = match props.on_sort {
		Ignored => []
		Handled(handler) => [on_text("sort", |word| handler(UiAttrs.require(UiAttrs.decode_sort_request(word))))]
	}
	add_tap_listener(base, "deselect", props.on_deselect)
}

page_selection : Str, TeaUi.PageSelecting(msg, q, item), TeaUi.ListPage(q, item) -> (Str, List(TeaRuntime.Attr), List(TeaRuntime.Listener(msg)), List(TeaRuntime.VNode(msg)))
page_selection = |mode, selecting, { question, version, total, start, rows }| {
	(drag_attrs, drag_listeners) = match selecting.drag_out {
		Fixed => ([], [])
		DragOut({ name, on_drop }) => (
			[attr("drag-out", FileInternal.drag_name(name))],
			[on_drag_out(|{ place, lift }| on_drop({ dragged: selecting.chosen.dragged(lift), place }))],
		)
	}
	attrs = [attr("gesture-answer", RowSet.answer_word(selecting.chosen))].concat(drag_attrs)
	on_gesture = selecting.on_gesture
	listeners = [
		on_page_gesture(
			|g| on_gesture(
				RowSet.gesture(
					g,
					{ question, version, total, start, lines: rows.map(selecting.line) },
				),
			),
		),
	].concat(drag_listeners)
	menus = match selecting.on_menu {
		Ignored => []
		Handled(_on_menu) if selecting.menu.is_empty() => []
		Handled(on_menu) => [
			elem(
				"ui-menu",
				[attr("asked", selecting.asked.to_str())],
				[],
				[on_text("menu", |word| on_menu(UiAttrs.require(UiAttrs.decode_menu_row(word))))],
				Unnamed,
				if (selecting.asked > 0) selecting.menu else [],
			),
		]
	}
	(mode, attrs, listeners, menus)
}

menu_slot : Str, List(TeaRuntime.VNode(msg)) -> TeaRuntime.VNode(msg)
menu_slot = |slot, items| elem("ui-menu", [attr("slot", slot)], [], [], Unnamed, items)

command_attrs : TeaUi.Command(msg) -> List(TeaRuntime.Attr)
command_attrs = |command|
	[attr("title", command.title)]
		|> UiAttrs.add_set(attr, "enabled", Look.bool_word(command.enabled), Look.usual.enabled)
		|> UiAttrs.add_set(attr, "icon", Look.icon_word(command.icon), Look.usual.icon)

add_menu_key : List(TeaRuntime.Prop), Look.KeyEquivalent -> List(TeaRuntime.Prop)
add_menu_key = |props, key| match key {
	NoKey => props
	Key(chord) => props.append({ id: 4, value: Look.Chord.menu_keymap_word(chord) })
}

window_command : TeaUi.WindowCommand(msg) -> TeaRuntime.VNode(msg)
window_command = |command| match command {
	PasteFiles(props) =>
		elem(
			"ui-paste-files",
			UiAttrs.paste_files_attrs([], attr, props),
			[],
			[on_files("paste", props.on_files)],
			Unnamed,
			[],
		)
	PasteText(props) => {
		on_text_cb = props.on_text
		elem(
			"ui-paste-text",
			[],
			[],
			[
				on_text("paste", |words| on_text_cb(Ok(words))),
				on_text("paste-failed", |why| on_text_cb(Err(UiAttrs.decode_paste_error(why)))),
			],
			Unnamed,
			[],
		)
	}
	Edit(answered, props) => {
		base_attrs = [attr("command", Look.edit_command_word(answered))]
			|> UiAttrs.add_set(attr, "enabled", Look.bool_word(props.enabled), Look.usual.enabled)
		attrs = match props.title {
			StandardTitle => base_attrs
			Titled(title) => base_attrs.append(attr("title", title))
		}
		elem("ui-edit-command", attrs, [], [on_tap("select", props.on_run)], Unnamed, [])
	}
	Shortcut(chords, props) =>
		elem(
			"ui-shortcut",
			[],
			[{ id: 4, value: Look.Chord.keymap_word(chords) }],
			[{ event: "keydown", kind: 4, policies: 0, handler: Tap(props.on_key) }],
			Unnamed,
			[],
		)
	ShortcutKey(chords, props) =>
		elem(
			"ui-shortcut",
			[],
			[{ id: 4, value: Look.Chord.keymap_word(chords) }],
			[{ event: "keydown", kind: 4, policies: 0, handler: Key(props.on_key) }],
			Unnamed,
			[],
		)
}
