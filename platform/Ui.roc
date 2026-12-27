import Engine exposing [Elem, Handler, HandlerOf, Signal]
import FileInternal
import Files
import ListWords
import ProgramCore
import RowSet
import ServiceWire
import UiWords
import engine.Engine as Upstream
import engine.EngineHost
import engine.Layout
import time.ClockTime
import time.GregorianDate

# TODO(omitted-signals)

## Native macOS controls for the roc-signals engine.
##
## Control builders use `Engine.element` with native element names.
## The Swift host looks up each name in `../host/elements/ElementRegistry.swift`
## to build its native AppKit control. A viewless wrapper supplies behavior
## to its child.
##
## A control builder takes its subject first (a text, a value, a selection) and a
## props record of defaulted fields beside it; containers take their props
## first and their children last:
##
## ```roc
## Ui.vstack({ spacing: 12, align: Fill }, [
##     Ui.text("Saved", { style: Caption1, color: SecondaryLabel }),
##     Ui.button("Save", { on_press: saved, role: Default }),
## ])
## ```
##
## State is a signal; looks are values. A field that holds what a control
## shows (its text, value, checked state, `enabled`) is a `Signal`, and a text
## literal already is one. A field that says how it looks is a plain value.
## When a look must follow state, the `_s` form of a look-only builder
## (`text_s`, `vstack_s`, `hstack_s`, `box_s`, `image_s`, `asset_image_s`) takes the whole props
## record as a signal.
##
## | Builder | Element | AppKit view |
## |---|---|---|
## | `vstack`, `hstack`, `form` | `ui-vstack`, `ui-hstack`, `ui-form` | A flipped `NSView` that the host lays out |
## | `form_grid`, `form_row` | `ui-form-grid`, `ui-form-row` | A flipped `NSView` with a grouping element for each row |
## | `box` | `ui-box` | a view drawing a fill, border and corners around one child |
## | `group_box` | `ui-group-box` | titled `NSBox` |
## | `wrap`, `grid` | `ui-wrap`, `ui-grid` | Flow layout with native child views |
## | `font` | `ui-font` | No view; sets `NSControl.font` of what is in it |
## | `split` | `ui-split` | `NSSplitView` with two panes |
## | `panes` | `ui-panes`, `ui-pane` | `NSSplitViewController` around the window's content |
## | `scroll` | `ui-scroll` | `NSScrollView` around a stack |
## | `tiles`, `table_tiles`, `tile` | `ui-tiles`, `ui-tile` | `NSCollectionView` with fixed-size items |
## | `list`, `table_list`, `ordered_list`, `row` | `ui-list`, `ui-row` | view-based `NSTableView`; each `ui-row` is a table row |
## | `text`, `text_s` | `ui-text` | `NSTextField` label |
## | `status_text` | `ui-status-text` | `NSTextField` label with optional announcements |
## | `announce` | `ui-announce` | none: a VoiceOver announcement |
## | `button`, `submit_button` | `ui-button` | `NSButton` |
## | `window` | `ui-window` | one native `NSWindow` |
## | `windows` | `ui-windows` | independent windows over one store |
## | `sheet` | `ui-sheet` | AppKit sheet window |
## | `alert` | `ui-alert`, `ui-alert-button` | `NSAlert` attached to the window |
## | `link` | `ui-link` | borderless `NSButton` with the link accessibility role |
## | `text_field`, `caret_field` | `ui-text-field` | editable `NSTextField` |
## | `token_field` | `ui-token-field` | `NSTokenField` |
## | `secure_field` | `ui-secure-field` | `NSSecureTextField` |
## | `search_field` | `ui-search-field` | `NSSearchField` |
## | `combo_box` | `ui-combo-box` | `NSComboBox` |
## | `text_area` | `ui-text-area` | `NSTextView` in an `NSScrollView` |
## | `checkbox`, `aggregate_checkbox` | `ui-checkbox` | `NSButton` (checkbox) |
## | `toggle_switch` | `ui-switch` | `NSSwitch` |
## | `disclosure` | `ui-disclosure` | `NSButton` (disclosure triangle) with adjacent text |
## | `slider` | `ui-slider` | `NSSlider` |
## | `stepper` | `ui-stepper` | `NSStepper` |
## | `level_indicator` | `ui-level` | `NSLevelIndicator` |
## | `date_picker`, `time_picker` | `ui-date-picker`, `ui-time-picker` | `NSDatePicker` |
## | `color_well` | `ui-color-well` | `NSColorWell` |
## | `dropdown` | `ui-dropdown` | `NSPopUpButton` |
## | `radio_group` | `ui-radio-group` | Radio buttons in one view |
## | `segmented`, `tabs` | `ui-segmented` | `NSSegmentedControl` (`tabs` adds an `Engine.switch`) |
## | `image`, `image_s` | `ui-image` | `NSImageView` of an SF Symbol |
## | `asset_image`, `asset_image_s` | `ui-asset-image` | a view drawing an image from the app's `assets/` |
## | `file_image` | `ui-file-image` | a view drawing the picture in a file |
## | `dock_tile` | `ui-dock-tile` | the app’s Dock tile, outside the window layout |
## | `status_item` | `ui-status-item` | `NSStatusItem` in the menu bar, outside the window layout |
## | `progress_bar`, `progress_spinner` | `ui-progress`, `ui-spinner` | `NSProgressIndicator` (bar or ring) |
## | `menu_bar` | `ui-menu-bar` | app menu bar declaration |
## | `menu` | `ui-menu` | native menu or submenu |
## | `menu_action`, `menu_toggle` | `ui-menu-item` | native command |
## | `menu_separator` | `ui-menu-separator` | native menu separator |
## | `context_menu` | `ui-context-menu` | viewless attachment to an element or list row |
## | `menu_button` | `ui-menu-button` | pull-down `NSPopUpButton` |
## | `toolbar` | `ui-toolbar` | window toolbar |
## | `toolbar_button` | `ui-toolbar-item` | shared command |
## | `toolbar_menu` | `ui-toolbar-menu` | toolbar pull-down |
## | `toolbar_search` | `ui-toolbar-search` | `NSSearchToolbarItem` |
## | `toolbar_space`, `toolbar_flexible_space` | `ui-toolbar-space`, `ui-toolbar-flexible-space` | fixed and flexible gaps |
## | `toolbar_toggle_sidebar`, `toolbar_toggle_inspector` | `ui-toolbar-toggle-sidebar`, `ui-toolbar-toggle-inspector` | AppKit's buttons for the panes |
## | `toolbar_sidebar_separator`, `toolbar_inspector_separator` | `ui-toolbar-sidebar-separator`, `ui-toolbar-inspector-separator` | separators that follow the panes |
## | `shortcut` | `ui-shortcut` | none: a document key handler |
## | `edit_command` | `ui-edit-command` | none: answers an item of the Edit menu |
## | `paste_files` | `ui-paste-files` | none: takes the files of Edit > Paste |
## | `paste_text` | `ui-paste-text` | none: takes the text of Edit > Paste |
## | `file_button` | `ui-file-button` | `NSButton` opening an `NSOpenPanel` |
## | `drop_zone` | `ui-drop-zone` | a dashed drop target around one child |
## | `drag_source` | `ui-drag-source` | a view that starts a drag of a file |
## | `hover` | `ui-hover` | none: its child's view, hit-tested on each pointer move |
## | `popover` | `ui-popover`, `ui-popover-anchor` | `NSPopover` beside the anchor |
## | `tooltip` | `ui-tooltip` | none: sets help text on its child's view |
## | `surface` | `ui-surface` | one view drawing a scene with Metal or a Core Graphics fallback |
## | `overlay` | `ui-overlay` | a view holding a background and a foreground over it |
## | `divider` | `ui-divider` | `NSBox` separator |
## | `spacer` | `ui-spacer` | flexible empty `NSView` |
## | `empty` | empty text node | none |
##
## Control props supply the host attributes and their defaults.
## See `docs/architecture-views.adoc` for the attribute grammar.
Ui := [].{

	## The app's display name or the title text the app supplies.
	WindowTitle : UiWords.WindowTitle

	## An open dimension or a limit in points of content.
	BoundDim : UiWords.BoundDim

	## A size limit's width and height. Either side may remain open.
	WindowBoundAxes : UiWords.WindowBoundAxes

	## An unbounded or axis-specific size limit.
	WindowBounds : UiWords.WindowBounds

	## Whether the user can drag the edges to resize the window.
	WindowResizing : UiWords.WindowResizing

	## The semantic role of an AppKit visual effect.
	Material : UiWords.Material

	## The preferred color scheme.
	WindowScheme : UiWords.WindowScheme

	## The window fill or semantic material. `Solid` is a colour of the app's own,
	## behind the title bar and toolbar too.
	WindowBackground : UiWords.WindowBackground

	## The title bar style.
	WindowTitleBar : UiWords.WindowTitleBar

	## The look of the entire window. The defaults follow the system.
	WindowAppearance := {
		scheme : WindowScheme ?? FollowSystem,
		background : WindowBackground ?? Opaque,
		title_bar : WindowTitleBar ?? Standard,
	}

	## Remember a window's position and size under a name unique among open windows.
	## A saved frame takes precedence over the startup size and position.
	WindowFrame : UiWords.WindowFrame

	## The window's presentation, including a full-screen Space or a minimized window in the Dock.
	WindowState : UiWords.WindowState

	## Receive the initial presentation and subsequent changes, or leave them unobserved.
	WindowStateChange(ctx) : [IgnoreState, Handle(HandlerOf(ctx, WindowState))]

	## The opening position, content size and presentation, read once on mount.
	## A FixedSize window cannot open in FullScreen.
	## `At` takes points from the primary display's top-left, y down.
	WindowStartup := {
		position : UiWords.WindowPosition ?? SystemPosition,
		size : UiWords.WindowSize ?? FitContent,
		state : WindowState ?? Normal,
	}

	## Whether the page shows the window. A `Hidden` window stays open with all that is
	## in it, and its timers, tasks and subscriptions go on. macOS and the host never
	## show or hide it against this value.
	WindowVisibility : UiWords.WindowVisibility

	## Why a window hears a request to close: the person closes it, or quits the app.
	CloseReason : UiWords.CloseReason

	## How the app responds to the close button and Command-W, and to a quit that this
	## window's `edited` or a leave guard holds. A hidden window that asks a question on `Quit` writes `Visible`
	## in the same turn, or the app does not quit.
	WindowClose(ctx) : [UseDefaultClose, Handle(HandlerOf(ctx, CloseReason))]

	## Action when a window becomes the app’s main window.
	WindowActivate(ctx) : [IgnoreActivate, Handle(HandlerOf(ctx, {}))]

	## Optional bar pinned at the bottom of a window.
	WindowStatusBar(ctx) : [NoStatusBar, StatusBar(Elem(ctx))]

	## An element behind the title bar, the toolbar, the page and the status bar.
	WindowBackdrop(ctx) : [NoBackdrop, Backdrop(Elem(ctx))]

	## What a window answers while it is in front: the files or the text of Paste, a
	## command of the Edit menu, or a key. Each takes the props of `paste_files`,
	## `paste_text`, `edit_command` or `shortcut`.
	WindowCommand(ctx) : [
		PasteFiles(PasteFilesProps(ctx)),
		PasteText(PasteTextProps(ctx)),
		Edit(EditCommand, EditCommandProps(ctx)),
		Shortcut(List(Engine.Chord), ShortcutProps(ctx)),
	]

	## Reactive title, subtitle, limits and edited state, with fixed startup settings.
	## `backdrop` fills the window behind everything else, and never changes its size.
	WindowProps(ctx) := {
		title : Signal(ctx, WindowTitle) ?? Engine.const(AppTitle),
		subtitle : Signal(ctx, Str) ?? Engine.const(""),
		startup : WindowStartup ?? {},
		frame : WindowFrame ?? Forget,
		appearance : Signal(ctx, WindowAppearance) ?? Engine.const({}),
		min_size : Signal(ctx, WindowBounds) ?? Engine.const(Unbounded),
		max_size : Signal(ctx, WindowBounds) ?? Engine.const(Unbounded),
		resizing : WindowResizing ?? Resizable,
		visibility : Signal(ctx, WindowVisibility) ?? Engine.const(Visible),
		close : WindowClose(ctx) ?? UseDefaultClose,
		on_state_change : WindowStateChange(ctx) ?? IgnoreState,
		on_activate : WindowActivate(ctx) ?? IgnoreActivate,
		focus_name : FocusName(ctx) ?? Unnamed,
		edited : Signal(ctx, Bool) ?? Engine.const(Bool.False),
		status_bar : WindowStatusBar(ctx) ?? NoStatusBar,
		backdrop : WindowBackdrop(ctx) ?? NoBackdrop,
		commands : List(WindowCommand(ctx)) ?? [],
	}

	## Encode the app name or a literal title for the native host.
	encode_window_title = UiWords.encode_window_title

	## Parse an encoded title.
	decode_window_title = UiWords.decode_window_title

	## Encode the two axes of a size limit.
	encode_window_bounds = UiWords.encode_window_bounds

	## Parse an encoded size limit.
	decode_window_bounds = UiWords.decode_window_bounds

	## Encode the opening position.
	encode_window_startup_pos = UiWords.encode_window_startup_pos

	## Parse an encoded opening position.
	decode_window_startup_pos = UiWords.decode_window_startup_pos

	## Encode the opening content size.
	encode_window_startup_size = UiWords.encode_window_startup_size

	## Parse an encoded opening content size.
	decode_window_startup_size = UiWords.decode_window_startup_size

	## Encode the preferred color scheme.
	encode_window_scheme = UiWords.encode_window_scheme

	## Parse the preferred color scheme.
	decode_window_scheme = UiWords.decode_window_scheme

	## Encode the window fill or semantic material.
	encode_window_background = UiWords.encode_window_background

	## Parse the window fill or semantic material.
	decode_window_background = UiWords.decode_window_background

	## Encode the title bar style.
	encode_window_title_bar = UiWords.encode_window_title_bar

	## Parse the title bar style.
	decode_window_title_bar = UiWords.decode_window_title_bar

	## Check a frame name before passing it to AppKit.
	encode_frame_name = UiWords.encode_frame_name

	## Encode the initial window presentation for the native host.
	encode_window_state = UiWords.encode_window_state

	## Parse the current presentation of a window.
	decode_window_state = UiWords.decode_window_state

	## Configure one native window. Use it as the sole root or as a child
	## of `windows`. A `Focus` command to its `focus_name` brings it forward.
	## A window that `Engine.each` makes gets its paste, Edit commands and shortcuts
	## from `commands`, because their elements can't be in a row.
	window : WindowProps(ctx), Elem(ctx) -> Elem(ctx)
	window = |WindowProps.({ title, subtitle, startup: WindowStartup.({ position, size, state }), frame, appearance, min_size, max_size, resizing, visibility, close, on_state_change, on_activate, focus_name, edited, status_bar, backdrop, commands }), content|
		Engine.element(
			"ui-window",
			window_attrs(
				[
					Engine.attr_s("window-title", title.map(UiWords.encode_window_title)),
					Engine.attr_s("subtitle", subtitle),
					Engine.attr_s("scheme", appearance.map(|chosen| UiWords.encode_window_scheme(chosen.scheme))),
					Engine.attr_s("background", appearance.map(|chosen| UiWords.encode_window_background(chosen.background))),
					Engine.attr_s("title-bar", appearance.map(|chosen| UiWords.encode_window_title_bar(chosen.title_bar))),
					Engine.attr_s("min-size", min_size.map(UiWords.encode_window_bounds)),
					Engine.attr_s("max-size", max_size.map(UiWords.encode_window_bounds)),
					Engine.attr("startup-position", UiWords.encode_window_startup_pos(position)),
					Engine.attr("startup-size", UiWords.encode_window_startup_size(size)),
					Engine.attr("startup-state", UiWords.encode_window_state(state)),
					Engine.attr("resizing", UiWords.encode_window_resizing(resizing)),
					Engine.attr_s("visibility", visibility.map(UiWords.encode_window_visibility)),
					Engine.attr_s("edited", edited.map(|value| if (value) "true" else "false")),
				],
				{ frame, close, on_state_change, on_activate, focus_name },
			).concat(
				match backdrop {
					NoBackdrop => []
					Backdrop(_) => [Engine.attr("backdrop", "true")]
				},
			),
			match status_bar {
				NoStatusBar => [content]
				StatusBar(bar) => [content, Engine.element("ui-status-bar", [], [bar])]
			}.concat(
				match backdrop {
					NoBackdrop => []
					Backdrop(behind) => [Engine.element("ui-backdrop", [], [behind])]
				},
			).concat(commands.map(window_command)),
		)

	## Mount independent native windows over one store. Use this as the app’s
	## sole outermost element. Start with at least one `window` and give every
	## window a close handler. Dynamic children can add and remove windows.
	## The app’s menu bar and Dock tile can be siblings of the windows.
	windows : List(Elem(ctx)) -> Elem(ctx)
	windows = |children| Engine.element("ui-windows", [], children)

	## A name for the engine's `Focus`, `Blur` and `SelectText` commands.
	## Nonempty names must be unique among mounted elements. Use a signal
	## derived from the row key to give each row's control its own name.
	FocusName(ctx) : [Unnamed, Named(Signal(ctx, Str))]

	# --- Shared looks ---

	## A side of an element's frame. `Auto` is its natural size; `Fill` takes
	## the room its stack offers on that side (`FillAtLeast(n)` too, but never
	## less than `n` points, and `FillAtMost(n)` never more); the others bound it,
	## in points. The alignment of its container places an element that takes less
	## than the room.
	Length : [Auto, Fill, FillAtLeast(U32), FillAtMost(U32), Fixed(U32), AtLeast(U32), AtMost(U32), Between({ min : U32, max : U32 })]

	## Which element gives way first when its row is too narrow: `Yield`
	## truncates or shrinks before its neighbours, `Resist` after them.
	Squeeze : [Standard, Yield, Resist]

	## Each edge of an inset, in points; name only those that are not zero.
	Edges := { top : U32 ?? 0, leading : U32 ?? 0, bottom : U32 ?? 0, trailing : U32 ?? 0 }

	## Space inside a container's edges: `All(12)`, `Axes({ horizontal: 12,
	## vertical: 4 })` or `Each({ top: 8 })`.
	Insets : [Zero, All(U32), Axes({ horizontal : U32, vertical : U32 }), Each(Edges)]

	## Where a vertical stack places its children across its width; `Fill`
	## stretches each to it.
	HorizontalAlign : [Leading, Center, Trailing, Fill]

	## Where a horizontal stack places its children across its height;
	## `Fill` stretches each to it.
	VerticalAlign : [Top, Center, Bottom, FirstBaseline, Fill]

	## How a stack shares out its length. `Gravity` packs children at the
	## start, and a child with a `Fill` length takes the spare room. With
	## `Fill`, all children share it equally when none of them has one.
	Distribution : [Gravity, Fill, FillEqually, FillProportionally, EqualSpacing, EqualCentering]

	## AppKit's text styles (NSFont.TextStyle), which follow the system font.
	TextStyle : [LargeTitle, Title1, Title2, Title3, Headline, Subheadline, Body, Callout, Footnote, Caption1, Caption2]

	## A text's point size: the text style's own, or a fixed size for a
	## display such as a large readout.
	FontSize : [Standard, Fixed(U32)]

	## A weight over the text style's; `Standard` keeps the style's own.
	Weight : [Standard, Light, Regular, Medium, Semibold, Bold, Heavy]

	## The design of the system font. `Inherited` is that of the `Ui.font`
	## around it, or else `Proportional`, the usual one. `Rounded` and `Serif`
	## suit a title or a large readout, and `Monospaced` gives every character
	## the same width.
	Design : [Inherited, Proportional, Rounded, Serif, Monospaced]

	## The digits of the design. `Monospaced` gives them all the same width, so
	## that a number keeps still while it changes: `{ design: Rounded, digits: Monospaced }`.
	Digits : [Standard, Monospaced]

	## The bold and italic traits requested from a packaged font file.
	FontFace : UiWords.FontFace

	## A static TTF or OTF in assets/, its exact family name and its face.
	PackagedFontProps : UiWords.PackagedFontProps

	## Choose the system face or a face the app ships in assets/.
	TextFont : [SystemFont, PackagedFont(PackagedFontProps)]

	## Choose clipping, an ellipsis, or wrapping when text exceeds its width.
	## `WrapUpTo(n)` limits wrapping to a positive number of lines.
	TextOverflow : [Clip, TruncateHead, TruncateMiddle, TruncateTail, Wrap, WrapUpTo(U32)]

	## How lines of text sit in their frame. `Natural` follows the language.
	TextAlign : [Natural, Leading, Center, Trailing, Justified]

	## A colour. The named ones are AppKit's semantic colours, which follow
	## light and dark mode, increased contrast and the user's accent colour.
	## `Adaptive` is the escape hatch: a `0xRRGGBB` for light windows and one
	## for dark ones, so a chosen colour is never wrong in either.
	Color : UiWords.Color

	## The system size for a control. Most controls default to `Regular`.
	ControlSize : [Mini, Small, Regular, Large]

	## How a button is drawn (NSButton.BezelStyle); `Borderless` draws only
	## its title or symbol. `Help` draws a round question mark and keeps
	## the title as its VoiceOver label.
	## `Face` is a push button whose surface the app describes.
	Bezel : [Push, FlexiblePush, Toolbar, AccessoryBar, Badge, Circular, SmallSquare, Borderless, Help, Face(ButtonFace)]

	## The surface of a button in the words of a `box`, on which the title and the
	## symbol have the `color`. A radius of more than half the height makes a
	## capsule. The button keeps AppKit's size, keys and focus ring, and fades while
	## it is disabled. A `tint` changes nothing on it.
	ButtonFace := {
		fill : FaceFill ?? Solid(ControlBackground),
		border : Border ?? NoBorder,
		radius : U32 ?? 8,
		color : Color ?? Label,
		pressed : PressedFace ?? Shaded,
	}

	## What a `ButtonFace` is filled with.
	FaceFill : [Solid(Color), Gradient(LinearGradient)]

	## How a `ButtonFace` looks while it is held. `Shaded` is a little darker in a
	## light window and lighter in a dark one, as AppKit's own buttons are.
	PressedFace : [Shaded, Look({ fill : FaceFill, border : Border, color : Color })]

	## The colour that marks a control. `Standard` is AppKit's own, which is the
	## accent colour that the user chose wherever AppKit marks something with it.
	## `Tinted` is the app's own, for the few controls that stand for something in
	## the app. AppKit chooses a title that can be read on it, dims it while the
	## control is disabled and takes it away while the window is inactive. The
	## controls that have the option are in docs/ui.adoc, Tints.
	Tint : [Standard, Tinted(Color)]

	## Whether macOS may change what a person types, such as straight quotes to curly
	## ones, two hyphens to a dash, or an abbreviation to its text. `System` follows the
	## person's own settings, and `Off` keeps every character as typed. `Automatic` is
	## `Off` where the view's own `design` is `Monospaced`, because that text is code or
	## data, and `System` elsewhere. Pasted text always stays as it is.
	Substitutions : [Automatic, System, Off]

	## What a button means to its window: `Default` answers Return and is
	## drawn in the accent colour, `Cancel` answers Escape, `Destructive` is
	## drawn as destructive.
	ButtonRole : [Normal, Default, Cancel, Destructive]

	## An SF Symbol beside a control's title, by name (`"trash"`).
	Icon : [NoIcon, Symbol(Str)]

	## Whether a control shows its title. A `Hidden` title still names the
	## control to VoiceOver, so an icon-only button keeps one.
	TitleDisplay : [Visible, Hidden]

	## The line around a box: none, solid or dashed, in points. `Sides` draws
	## a straight line along each edge that has a width, and the box's rounded
	## corners cut off their ends. Light lines at the top and the leading edge and
	## dark ones at the others make a box look raised, and the reverse makes it
	## look sunken.
	Border : [NoBorder, Line({ color : Color, width : U32 }), Dashed({ color : Color, width : U32 }), Sides({ colors : SideColors, widths : Edges })]

	## The colours of a box's side lines: `All(Separator)`, or one for each side.
	SideColors : [All(Color), Each({ top : Color, leading : Color, bottom : Color, trailing : Color })]

	## The scale of an SF Symbol relative to its text style. Images default
	## to `Medium`.
	SymbolScale : [Small, Medium, Large]

	## How the layers of an SF Symbol take their colours. The `color` of the
	## image draws all of them with `Monochrome`, and `Hierarchical` draws the
	## layers behind the first one fainter. With `TwoColors(behind)` it draws
	## the first layer and `behind` the others, and `ThreeColors(second, third)`
	## has a colour for each. `Multicolor` ignores it and draws the symbol's own
	## colours. Use that only for a symbol that has some: AppKit draws a layer
	## without a colour of its own in black, in dark mode too.
	SymbolRendering : [Monochrome, Hierarchical, TwoColors(Color), ThreeColors(Color, Color), Multicolor]

	# --- Containers ---

	## A vertical stack leaves 8 points between children by default, with no
	## padding and children aligned to the leading edge.
	VStackProps := {
		spacing : U32 ?? 8,
		padding : Insets ?? Zero,
		align : HorizontalAlign ?? Leading,
		distribution : Distribution ?? Gravity,
		width : Length ?? Auto,
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## Children laid out top to bottom: `Ui.vstack({ spacing: 12, align: Fill }, kids)`,
	## or `Ui.vstack({}, kids)` for the defaults.
	vstack : VStackProps, List(Elem(ctx)) -> Elem(ctx)
	vstack = |props, kids|
		Engine.element(
			"ui-vstack",
			add_stack([], props.spacing, props.padding, props.distribution)
				|> add_set("align", horizontal_align_word(props.align), usual.align_down)
				|> add_frame({ width: props.width, height: props.height, squeeze: props.squeeze }),
			kids,
		)

	## Like `vstack`, with spacing, padding, alignment and frame that can follow
	## state. Spacing and padding are in points.
	vstack_s : Signal(ctx, VStackProps), List(Elem(ctx)) -> Elem(ctx)
	vstack_s = |props, kids|
		match EngineHost.constant_value(props) {
			Ok(fixed) => vstack(fixed, kids)
			Err(Varies) => Engine.element("ui-vstack", [EngineHost.attrs_s(props, stack_names, vstack_values)], kids)
		}

	## A horizontal stack leaves 8 points between children by default, with no
	## padding and children centred vertically.
	HStackProps := {
		spacing : U32 ?? 8,
		padding : Insets ?? Zero,
		align : VerticalAlign ?? Center,
		distribution : Distribution ?? Gravity,
		width : Length ?? Auto,
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## Lays children out leading to trailing with 8 points of spacing by default.
	hstack : HStackProps, List(Elem(ctx)) -> Elem(ctx)
	hstack = |props, kids| Engine.element("ui-hstack", horizontal_attrs(props, []), kids)

	## Like `hstack`, with spacing, padding, alignment and frame that can follow
	## state. Spacing and padding are in points.
	hstack_s : Signal(ctx, HStackProps), List(Elem(ctx)) -> Elem(ctx)
	hstack_s = |props, kids|
		match EngineHost.constant_value(props) {
			Ok(fixed) => hstack(fixed, kids)
			Err(Varies) => Engine.element("ui-hstack", [EngineHost.attrs_s(props, stack_names, hstack_values)], kids)
		}

	## Alignment of children along each wrapped line.
	WrapAlign : [Leading, Center, Trailing]

	## Where a wrapped line places a child that is lower than the line.
	## `FirstBaseline` puts the first lines of text on one line; a child
	## without text stands on it.
	LineAlign : [Top, Center, Bottom, FirstBaseline]

	## Wrap spacing and padding in points. By default the wrap fills its
	## parent's width and grows in height as children form more lines.
	WrapProps := {
		spacing_x : U32 ?? 8,
		spacing_y : U32 ?? 8,
		padding : Insets ?? Zero,
		align : WrapAlign ?? Leading,
		line_align : LineAlign ?? Top,
		width : Length ?? Fill,
	}

	## Place children leading to trailing, starting a new line when the next
	## child does not fit. An oversized child gets its own line and is
	## clamped to the available width. All children stay mounted.
	wrap : WrapProps, List(Elem(ctx)) -> Elem(ctx)
	wrap = |props, kids|
		Engine.element(
			"ui-wrap",
			add_set([], "spacing-x", props.spacing_x.to_str(), usual.spacing)
				|> add_set("spacing-y", props.spacing_y.to_str(), usual.spacing)
				|> add_set("padding", insets_word(props.padding), usual.padding)
				|> add_set("align", ListWords.wrap_align_word(props.align), usual.align_down)
				|> add_set("line-align", ListWords.line_align_word(props.line_align), usual.line_align)
				|> add_set("width", length_word(props.width), usual.length),
			kids,
		)

	## A positive fixed column count, or as many columns as fit at a
	## positive minimum width in points.
	GridColumns : [FixedColumns(U32), AutoFill({ min_width : U32 })]

	## Equal columns, with 8 points between them and no padding by default.
	GridProps := {
		columns : GridColumns ?? AutoFill({ min_width: 220 }),
		spacing_x : U32 ?? 8,
		spacing_y : U32 ?? 8,
		padding : Insets ?? Zero,
		width : Length ?? Fill,
	}

	## Place children in equal-width columns. Each row is as tall as its
	## tallest child. All children stay mounted.
	grid : GridProps, List(Elem(ctx)) -> Elem(ctx)
	grid = |props, kids| {
		columns = match ListWords.grid_columns_word(props.columns) {
			Ok(word) => word
			Err(ZeroColumnCount) => crash "Ui.grid: the column count must be positive."
			Err(ZeroMinWidth) => crash "Ui.grid: the minimum column width must be positive."
		}
		Engine.element(
			"ui-grid",
			add_set([], "columns", columns, usual.grid_columns)
				|> add_set("spacing-x", props.spacing_x.to_str(), usual.spacing)
				|> add_set("spacing-y", props.spacing_y.to_str(), usual.spacing)
				|> add_set("padding", insets_word(props.padding), usual.padding)
				|> add_set("width", length_word(props.width), usual.length),
			kids,
		)
	}

	## A form: a vertical stack whose `on_submit` runs when Return is pressed
	## in one of its text fields, or its `submit_button` is clicked.
	FormProps(ctx) := {
		on_submit : Handler(ctx),
		spacing : U32 ?? 8,
		padding : Insets ?? Zero,
		align : HorizontalAlign ?? Leading,
		width : Length ?? Auto,
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## Lays fields out top to bottom. Pressing Return in a text field or clicking
	## the form's `submit_button` runs `on_submit`.
	form : FormProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	form = |props, kids|
		Engine.element(
			"ui-form",
			add_stack([Engine.on("submit", props.on_submit)], props.spacing, props.padding, Gravity)
				|> add_set("align", horizontal_align_word(props.align), usual.align_down)
				|> add_frame({ width: props.width, height: props.height, squeeze: props.squeeze }),
			kids,
		)

	## Where a column's cells sit across its width.
	ColumnPlacement : [Leading, Center, Trailing, Fill]

	## Vertical text baseline alignment within each form grid row.
	GridBaseline : [FirstBaseline, LastBaseline, Unaligned]

	## Column placement, spacing in points, baseline alignment and the grid's width.
	FormGridProps := {
		columns : List(ColumnPlacement) ?? [Trailing, Leading],
		row_spacing : U32 ?? 8,
		column_spacing : U32 ?? 8,
		baseline : GridBaseline ?? FirstBaseline,
		width : Length ?? Auto,
	}

	## Aligns form rows in columns, with trailing-aligned labels and leading controls
	## by default. It also suits details that are only read, with a name or a
	## described symbol before each value. Each short row spans its last cell across the remaining
	## columns. The column list must be nonempty. Use `list` for tabular data.
	form_grid : FormGridProps, List(Elem(ctx)) -> Elem(ctx)
	form_grid = |props, rows| {
		columns = ListWords.columns_placement_word(props.columns) ?? crash "Ui.form_grid: columns must not be empty"
		Engine.element(
			"ui-form-grid",
			add_set([], "columns", columns, usual.form_columns)
				|> add_set("row-spacing", props.row_spacing.to_str(), usual.spacing)
				|> add_set("column-spacing", props.column_spacing.to_str(), usual.spacing)
				|> add_set("baseline", ListWords.baseline_word(props.baseline), usual.baseline)
				|> add_set("width", length_word(props.width), usual.length),
			rows,
		)
	}

	## One row of a `form_grid`. The row cannot have more cells than the grid
	## has columns.
	form_row : List(Elem(ctx)) -> Elem(ctx)
	form_row = |cells| Engine.element("ui-form-row", [], cells)

	## What a box is filled with: a colour by its name, a colour that the app
	## already holds as a `Color`, a material, or a gradient. `Material` blurs
	## what the window shows behind the box, and `MaterialBehindWindow` what
	## lies behind the window.
	BoxFill : [
		Solid(Color),
		Material(Material),
		MaterialBehindWindow(Material),
		Gradient(LinearGradient),
		Label,
		SecondaryLabel,
		TertiaryLabel,
		QuaternaryLabel,
		Accent,
		Link,
		PlaceholderText,
		Separator,
		WindowBackground,
		ControlBackground,
		UnderPageBackground,
		TextBackground,
		SelectedContentBackground,
		Red,
		Orange,
		Yellow,
		Green,
		Mint,
		Teal,
		Cyan,
		Blue,
		Indigo,
		Purple,
		Pink,
		Brown,
		Gray,
		Clear,
		Adaptive({ light : U32, dark : U32 }),
	]

	## Where a gradient's last colour is. Leading and trailing follow the language.
	GradientDirection : [ToBottom, ToTrailing, ToBottomTrailing, ToTopTrailing]

	## Colours at even distances, the first one at the top or the leading edge.
	LinearGradient := { colors : List(Color), direction : GradientDirection ?? ToBottom }

	## A soft shadow around a box, or none. It takes no room.
	Shadow : [NoShadow, DropShadow(ShadowProps)]

	## The softness and offset of a shadow in points, each at most 100. A
	## positive `down` moves it down, and a positive `across` to the trailing
	## side. `opacity` goes from 0 to 1.
	ShadowProps := {
		blur : U32 ?? 8,
		down : I32 ?? 2,
		across : I32 ?? 0,
		color : Color ?? Adaptive({ light: 0x000000, dark: 0x000000 }),
		opacity : F64 ?? 0.25,
	}

	## A surface around one child: a fill, a border and rounded corners,
	## with `padding` between them and the child. `opacity` goes from 0 to 1 and
	## fades the box with all that is in it, which can still be clicked and read.
	BoxProps := {
		fill : BoxFill ?? ControlBackground,
		border : Border ?? NoBorder,
		shadow : Shadow ?? NoShadow,
		opacity : F64 ?? 1,
		radius : U32 ?? 8,
		padding : Insets ?? All(12),
		width : Length ?? Auto,
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## Frames one child, with 12 points of padding on every edge and an
	## 8-point corner radius by default.
	box : BoxProps, Elem(ctx) -> Elem(ctx)
	box = |props, content|
		Engine.element(
			"ui-box",
			add_set([], "fill", fill_word(props.fill), usual.box_fill)
				|> add_set("border", border_word(props.border), usual.border)
				|> add_set("shadow", shadow_word(props.shadow), usual.shadow)
				|> add_set("opacity", num(props.opacity), usual.opacity)
				|> add_set("radius", props.radius.to_str(), usual.box_radius)
				|> add_set("padding", insets_word(props.padding), usual.box_padding)
				|> add_frame({ width: props.width, height: props.height, squeeze: props.squeeze }),
			[content],
		)

	## Like `box`, with a look and padding that can follow state.
	box_s : Signal(ctx, BoxProps), Elem(ctx) -> Elem(ctx)
	box_s = |props, content|
		match EngineHost.constant_value(props) {
			Ok(fixed) => box(fixed, content)
			Err(Varies) => Engine.element("ui-box", [EngineHost.attrs_s(props, box_names, box_values)], [content])
		}

	## A native group box with a title and space around its child.
	GroupBoxProps(ctx) := {
		title : Signal(ctx, Str),
		padding : Insets ?? All(12),
		width : Length ?? Auto,
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## Frames one child in a native group. An empty title leaves the border
	## untitled and reserves no title space.
	group_box : GroupBoxProps(ctx), Elem(ctx) -> Elem(ctx)
	group_box = |props, content|
		Engine.element(
			"ui-group-box",
			[Engine.attr_s("title", props.title)]
				|> add_set("padding", insets_word(props.padding), usual.box_padding)
				|> add_frame({ width: props.width, height: props.height, squeeze: props.squeeze }),
			[content],
		)

	## Side by side, or the primary pane above the secondary pane.
	SplitAxis : [SideBySide, Stacked]

	## The native divider's thickness and appearance.
	SplitDivider : [Thin, Thick, PaneSplitter]

	## Both panes visible, the primary hidden or the secondary hidden.
	SplitCollapse : [Expanded, FirstCollapsed, SecondCollapsed]

	## Each pane holds one element. Use a stack for several controls.
	SplitPanes(ctx) : { primary : Elem(ctx), secondary : Elem(ctx) }

	## Whether a side pane is shown in a window that has nothing remembered.
	PaneState : [Shown, Collapsed]

	## The widths that a person can drag a pane to. `Standard` leaves them to
	## AppKit, and `Between` gives them in points.
	PaneWidth : [Standard, Between({ min : U32, max : U32 })]

	## How a pane at the side of a window opens, and how wide it can be.
	SidePaneProps(ctx) := {
		opening : PaneState ?? Shown,
		width : PaneWidth ?? Standard,
		background : Signal(ctx, PaneBackground) ?? Engine.const(Standard),
	}

	## What is behind a side pane, up to the top of the window. `Standard` is AppKit's
	## own: a material for a sidebar, and the window's background for an inspector.
	PaneBackground : [Standard, Solid(Color)]

	## A pane holds one element. Use a stack for several controls.
	SidePane(ctx) : [NoPane, Pane(SidePaneProps(ctx), Elem(ctx))]

	## With `Remember`, the width and state that the person chose last come
	## back when the window opens again. Give each window its own name.
	PanesProps(ctx) := {
		sidebar : SidePane(ctx) ?? NoPane,
		inspector : SidePane(ctx) ?? NoPane,
		remember : [Forget, Remember(Str)] ?? Forget,
	}

	## Put a sidebar before the window's content and an inspector after it. Use
	## it as the app's whole view or as the one child of `window`. The person
	## shows and hides them, and AppKit does while the window is too narrow.
	panes : PanesProps(ctx), Elem(ctx) -> Elem(ctx)
	panes = |props, content| {
		attrs = match props.remember {
			Forget => []
			Remember("") => crash "Ui.panes: remember name must not be empty"
			Remember(name) => [Engine.attr("remember", name)]
		}
		Engine.element("ui-panes", attrs, side_pane("sidebar", props.sidebar).append(Engine.element("ui-pane", [], [content])).concat(side_pane("inspector", props.inspector)))
	}

	## Distances are points along the split axis. AppKit owns the divider
	## position. The app owns `collapsed` and can accept a user's request
	## to hide or restore a pane by changing that signal.
	SplitProps(ctx) := {
		focus_name : FocusName(ctx) ?? Unnamed,
		axis : SplitAxis ?? SideBySide,
		opening_primary : U32 ?? 260,
		min_primary : U32 ?? 140,
		min_secondary : U32 ?? 180,
		divider : SplitDivider ?? Thin,
		divider_tint : Signal(ctx, Tint) ?? Engine.const(Standard),
		remember : [Forget, Remember(Str)] ?? Forget,
		collapsed : Signal(ctx, SplitCollapse) ?? Engine.const(Expanded),
		on_collapse : [Ignored, Handled(HandlerOf(ctx, SplitCollapse))] ?? Ignored,
		width : Length ?? Fill,
		height : Length ?? Fill,
	}

	## Put two panes on either side of a draggable divider. Each pane needs
	## one element, even if its content disappears. Put a conditional that
	## can return `Ui.empty()` inside a `Ui.box`. Give each remembered split
	## a distinct nonempty name. Specs ignore saved positions.
	split : SplitProps(ctx), SplitPanes(ctx) -> Elem(ctx)
	split = |props, sides| {
		var $attrs = add_set([], "axis", ListWords.split_axis_word(props.axis), usual.split_axis)
			|> add_set("divider", ListWords.split_divider_word(props.divider), usual.divider)
			|> add_set_s("divider-tint", props.divider_tint.map(tint_word), usual.tint)
			|> add_set("opening-primary", props.opening_primary.to_str(), usual.opening_primary)
			|> add_set("min-primary", props.min_primary.to_str(), usual.min_primary)
			|> add_set("min-secondary", props.min_secondary.to_str(), usual.min_secondary)
			|> add_set_s("collapsed", props.collapsed.map(ListWords.split_collapse_word), usual.collapse)
			|> add_frame({ width: props.width, height: props.height, squeeze: Standard })
		match props.remember {
			Forget => {}
			Remember("") => crash "Ui.split: remember name must not be empty"
			Remember(name) => {
				$attrs = $attrs.append(Engine.attr("remember", name))
			}
		}
		match props.on_collapse {
			Ignored => {}
			Handled(handler) => {
				$attrs = $attrs.append(Engine.on("collapse", handler.from_payload_by(Engine.const({}), |_, word|
					ListWords.parse_split_collapse(word) ?? crash "Ui.split: unknown collapse state ${Str.inspect(word)}")))
			}
		}
		Engine.element(
			"ui-split",
			add_focus($attrs, props.focus_name),
			[sides.primary, sides.secondary],
		)
	}

	## The direction an area scrolls. Content lays out top to bottom for
	## `Vertical` and `Both`, and leading to trailing for `Horizontal`.
	ScrollAxis : [Vertical, Horizontal, Both]

	## A scroll area. It opens `opening_height` points high (the window opens
	## to fit it) and from then on the window decides its height, within
	## `height`. A window holding a scroll area or a list stops growing to
	## fit its content: the scroll area takes the slack. `opening_width` is
	## the preferred starting width for `Horizontal` and `Both`.
	ScrollProps := {
		axis : ScrollAxis ?? Vertical,
		opening_width : U32 ?? 320,
		opening_height : U32 ?? 240,
		height : Length ?? AtLeast(80),
		width : Length ?? Fill,
		spacing : U32 ?? 8,
		padding : Insets ?? Zero,
	}

	## A scroll area holding `content`, which may stand for several elements.
	## Vertical content fills the viewport's width. Horizontal content
	## lays out in a row. In `Both`, content keeps its natural width.
	## Use `overflow: Clip` for a label that should scroll without wrapping.
	scroll : ScrollProps, Elem(ctx) -> Elem(ctx)
	scroll = |props, content|
		Engine.element(
			"ui-scroll",
			add_stack([], props.spacing, props.padding, Gravity)
				|> add_set("axis", ListWords.scroll_axis_word(props.axis), usual.scroll_axis)
				|> add_set("opening-width", props.opening_width.to_str(), usual.scroll_width)
				|> add_set("opening-height", props.opening_height.to_str(), usual.scroll_height)
				|> add_frame({ width: props.width, height: props.height, squeeze: Standard }),
			[content],
		)

	## How wide a column is. A `Fill` column takes the room that the others leave in
	## the list, but never less than its `min_width`. Several share that room
	## equally. A person who drags the edge of a column gives it a width that it keeps.
	ColumnWidth : [Points(U32), Fill]

	## One named column under a header. Widths are in points.
	Column := {
		key : Str,
		heading : Str,
		width : ColumnWidth ?? Points(120),
		min_width : U32 ?? 40,
		max_width : [Unbounded, AtMost(U32)] ?? Unbounded,
		align : [Leading, Center, Trailing] ?? Leading,
		resize : [Resizable, Locked] ?? Resizable,
		sort : [Unsortable, Sortable] ?? Unsortable,
	}

	## A headerless list, or a table whose row children follow this declaration.
	Columns : [OneColumn, Columns(List(Column))]

	## The lines of a list or an outline: under each row, and between named columns.
	## Without named columns there are no lines between columns. The usual colour is AppKit's.
	## Another one gets stronger with Increase Contrast.
	GridLines := {
		rows : [NoLine, Solid, Dashed] ?? NoLine,
		columns : [NoLine, Solid] ?? NoLine,
		tint : Tint ?? Standard,
	}

	## The frame around a list, an outline, tiles or a text area. `Bezel` is
	## AppKit's own. `NoBorder` leaves it out, for one that reaches the edges of its
	## window, pane or box. A text area with `background: Clear` as well has no room
	## around its text, so give it a `Ui.box` with padding.
	AreaBorder : [Bezel, NoBorder]

	## The table's native style. Automatic follows the list's placement.
	ListStyle : [Automatic, Inset, FullWidth, Plain, SourceList]

	## The shape behind a selected row or tile. `Automatic` is AppKit's for the style of the
	## list, and slightly rounded for a tile. `Square` has corners. `Pill` has round ends,
	## whose radius is 18 points at most, so that they stay clear of the text in a high row.
	## `Rounded` has a radius of the app's own in points, up to half the height and the width.
	SelectionShape : [Automatic, Square, Pill, Rounded(U32)]

	## The column and direction shown in the header. The app sorts the rows.
	ColumnSort : ListWords.ColumnSort

	## The rows of a `table_list` or an `ordered_list`, and whether the user can select them.
	## `Rows` is a table whose rows only show something. The other two take a
	## selectable table (`Engine.selectable_table`), which also holds what is
	## selected: at most one row, or any number.
	TableRows(ctx, st, k, v) : [Rows(Engine.Cell(st, Engine.Table(k, v))), SelectOne(Selecting(ctx, st, k, v)), SelectMany(Selecting(ctx, st, k, v))]

	## A table whose rows the user selects in a list. The engine applies every
	## click and key press to the selection, also for a row that the list has
	## not loaded, so an app needs neither handler to keep a selection.
	##
	## `on_change` runs once after each gesture that changed the selection,
	## before the list shows it. Refuse a row there: select the rows you allow.
	## `on_activate` gets the key of a row that is double-clicked, or opened
	## with Return.
	## `menu` makes the context menu of the rows from a signal of the keys that
	## it is for: the selected rows that the list shows, in its order, if the
	## clicked row is one of them, and otherwise that row alone. They stay the same
	## while the menu is open. A row can leave the table meanwhile, so expect a key
	## without a row.
	Selecting(ctx, st, k, v) := {
		table : Engine.SelectableTable(st, k, v),
		on_change : [Ignored, Handled(HandlerOf(ctx, Engine.Chosen(k)))] ?? Ignored,
		on_activate : [Ignored, Handled(HandlerOf(ctx, k))] ?? Ignored,
		menu : (Signal(ctx, List(k)) -> List(Elem(ctx))) ?? |_| [],
	}

	## The rows of an `ordered_list`, as `TableRows` for an ordered table.
	OrderedRows(ctx, st, k, v) : [Rows(Engine.Cell(st, Engine.OrderedTable(k, v))), SelectOne(SelectingOrdered(ctx, st, k, v)), SelectMany(SelectingOrdered(ctx, st, k, v))]

	## `Selecting` for an ordered table (`Engine.selectable_ordered_table`).
	##
	## `on_move` lets the user drag rows, in the list and to another list of the
	## same table that has an `on_move` too. The other one's handler then runs. It gets the
	## `keys` of the rows, chosen as for `menu`, and the `place` where they go:
	##
	## ```roc
	## on_move: Handled(Engine.handle(|{ keys, place }| [cells.tasks.rows.update(|table| table.apply(keys.map(|key| Move(key, place))))]))
	## ```
	##
	## `Before` names the next row that the list shows, never one of `keys`. `Last` is
	## the end of the table, also behind rows that the filter hides. The place is never `First`
	## or `After`, so the rows keep their order. The handler doesn't run if the rows
	## are there already. With `on_move`, dragging moves rows and selects none. The rows of
	## `Rows` can't be dragged, because nothing selects them for a menu command either. Give the
	## app menu commands that do the same, for the keyboard and for VoiceOver.
	SelectingOrdered(ctx, st, k, v) := {
		table : Engine.SelectableOrderedTable(st, k, v),
		on_change : [Ignored, Handled(HandlerOf(ctx, Engine.Chosen(k)))] ?? Ignored,
		on_activate : [Ignored, Handled(HandlerOf(ctx, k))] ?? Ignored,
		on_move : [Ignored, Handled(HandlerOf(ctx, Engine.Moved(k)))] ?? Ignored,
		menu : (Signal(ctx, List(k)) -> List(Elem(ctx))) ?? |_| [],
	}

	## What a `table_list` or an `ordered_list` keeps for itself: which rows it draws, and which its
	## menu was opened for.
	ListState(k) :: { window : Engine.Window, meant : List(k), menus : U64 }

	## What the menu of a `paged_list` keeps: the rows that it was opened for.
	PageMenu :: { meant : RowSet.Rows, menus : U64 }

	## Whether a section header stays pinned while its section scrolls.
	## `Auto` floats in `list` and scrolls in the others.
	SectionHeaders : ListWords.SectionHeaders

	## A list's columns, appearance, sorting, selection and size.
	##
	## `filter` is a text that stands for what decides which rows are shown,
	## such as the search text, the chosen mailbox or both joined. The list
	## goes to its first row when it changes, and keeps its place in any other
	## change. Leave the sort order out of it.
	## A row is as high as its content needs. `min_row_height` is the least height in
	## points of each row but the section headers.
	## `tint` is the colour of the selected rows while the list has the keyboard focus, and
	## `selection_shape` is their shape.
	## `background` is what lies behind the rows. Give a list in a coloured box
	## `background: Clear` and `border: NoBorder`, and the box shows through. The rows of a
	## sidebar lie on the pane by themselves.
	## `on_deselect` is for a `list`, whose app hears of each row by itself. A
	## `table_list` or a `paged_list` stops with a message if it is given one.
	ListProps(ctx) := {
		label : Signal(ctx, Str),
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
		sort : Signal(ctx, ColumnSort) ?? Engine.const(Unsorted),
		on_sort : [Ignored, Handled(HandlerOf(ctx, ColumnSort))] ?? Ignored,
		filter : Signal(ctx, Str) ?? Engine.const(""),
		on_deselect : [Ignored, Handled(Handler(ctx))] ?? Ignored,
		focus_name : FocusName(ctx) ?? Unnamed,
		opening_height : U32 ?? 320,
		height : Length ?? AtLeast(120),
		width : Length ?? FillAtLeast(240),
	}

	## A scrolling table whose rows are the elements of `rows`: an
	## `Engine.table_view` (or `each`) of `row`s. AppKit draws only the rows
	## on screen, each row the engine inserts, removes or moves is one
	## incremental change to the table, and a row's views are made when it
	## is first scrolled into sight; but the engine draws every row in the
	## view's window. For the rows of a table, `table_list` draws only
	## those near the visible ones. With named columns, supply one child per
	## column in declaration order.
	## The user selects one row at a time here, and the app keeps which. Use a
	## `table_list` to let the user select several rows, and a `paged_list` when
	## the page doesn't hold every row.
	## VoiceOver names the control from `props.label`.
	list : ListProps(ctx), Elem(ctx) -> Elem(ctx)
	list = |props, rows| Engine.element("ui-list", list_attrs(props, "one"), [rows])

	## `ListProps` for an `ordered_list`, which has no sort.
	OrderedListProps(ctx) := {
		label : Signal(ctx, Str),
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
		filter : Signal(ctx, Str) ?? Engine.const(""),
		focus_name : FocusName(ctx) ?? Unnamed,
		opening_height : U32 ?? 320,
		height : Length ?? AtLeast(120),
		width : Length ?? FillAtLeast(240),
	}

	## The query and plan for a `table_list`. The list gets
	## `initial_rows` rows at first. Once it is measured, the host asks for the
	## rows around those in sight, so a taller list gets its last ones one turn later.
	ListView(ctx, q, k, v, s) := {
		query : Signal(ctx, q),
		plan : (q -> Engine.QueryPlan(k, v, s)),
		initial_rows : U64 ?? 40,
	}

	## A list of the rows of a table that draws only the rows around those in
	## sight: the list keeps the view's window itself and moves it as the user
	## scrolls, and the table is sized for every row the query keeps. Mounting
	## it, holding it and a filter that lets many rows in or out cost the rows
	## drawn (a screenful or two), not the table; a row scrolled into sight is
	## drawn then. The template returns a `table_row`. Its context is the
	## list's (`Engine.In(ctx, Ui.ListState(k))`); cells read and write there as
	## anywhere, and a signal of the enclosing context enters with `lift`.
	##
	## `rows` says whether the user can select rows. A row stays selected
	## while the query hides it, and leaves the selection with the table.
	## The page holds the whole table. Use a `paged_list` for rows that a worker
	## has, such as those of a database.
	## VoiceOver names the control from `props.label`.
	##
	## ```roc
	## Ui.table_list({ label: "Contacts" }, SelectMany({ table: cells.contacts }), { query: cells.search.signal(), plan }, |key, contact| Ui.table_row({}, [Ui.text(contact.signal().map(|c| c.name))]))
	## ```
	table_list : ListProps(ctx), TableRows(Engine.In(ctx, ListState(k)), st, k, v), ListView(Engine.In(ctx, ListState(k)), q, k, v, s), (Signal(Engine.ViewRow(Engine.In(ctx, ListState(k)), k), k), Engine.State(Engine.ViewRow(Engine.In(ctx, ListState(k)), k), v) -> TableRow(Engine.ViewRow(Engine.In(ctx, ListState(k)), k))) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, q.is_eq : q, q -> Bool, s.order_relative_to : s, s -> [Before, Same, After]]
	table_list = |props, rows, view, template| windowed_list(
		"table_list",
		props,
		view.initial_rows,
		rows,
		Fixed,
		|rows_near, table, ranges, draw| Engine.table_view(table, { query: view.query, plan: view.plan, window: rows_near, count: Counted("view-rows"), ranges }, draw),
		template,
	)

	## The query of an `ordered_list`, and which rows it shows: `keep` gets the
	## query, and then each row with its key. `initial_rows` is as for a `ListView`.
	OrderedListView(ctx, q, k, v) := {
		query : Signal(ctx, q),
		keep : (q -> (k, v -> Bool)),
		initial_rows : U64 ?? 40,
	}

	## A list of the rows of an ordered table, in the order that the user gave
	## them. It draws the rows around those in sight and selects as a
	## `table_list` does. It has no sort, so its props have none.
	##
	## Move a row with `OrderedTable.move`. It keeps its views and its state, and
	## no other row is drawn again. The list doesn't follow it. When the user
	## moves or adds a row, return `selection.show(key)` with the write to scroll
	## to it.
	##
	## A query can hide rows. To move a row by one among those shown, place it
	## beside the next one that `keep` lets through (`OrderedTable.neighbours`),
	## and the hidden rows between them keep their order.
	## VoiceOver names the control from `props.label`.
	##
	## ```roc
	## Ui.ordered_list({ label: "Tasks" }, SelectOne({ table: cells.tasks }), { query: cells.filter.signal(), keep }, |key, task| Ui.table_row({}, [Ui.text(task.signal().map(|t| t.title))]))
	## ```
	ordered_list : OrderedListProps(ctx), OrderedRows(Engine.In(ctx, ListState(k)), st, k, v), OrderedListView(Engine.In(ctx, ListState(k)), q, k, v), (Signal(Engine.ViewRow(Engine.In(ctx, ListState(k)), k), k), Engine.State(Engine.ViewRow(Engine.In(ctx, ListState(k)), k), v) -> TableRow(Engine.ViewRow(Engine.In(ctx, ListState(k)), k))) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, q.is_eq : q, q -> Bool]
	ordered_list = |props, rows, view, template| windowed_list(
		"ordered_list",
		unsorted(props),
		view.initial_rows,
		rows,
		match rows {
			SelectOne({ table, on_move: Handled(handler), .. }) | SelectMany({ table, on_move: Handled(handler), .. }) => Movable({ table: Engine.table_number(table), handler })
			_ => Fixed
		},
		|rows_near, table, ranges, draw| Engine.ordered_view_where(table, { query: view.query, keep: view.keep, window: rows_near, count: Counted("view-rows"), ranges }, draw),
		template,
	)

	## One answer about a long list: the rows from position `start` among all
	## `total` rows that answer `question`. The question is everything that
	## decides which rows there are and their order, such as the search and the
	## sort, without the window asked for. `version` is a number that the
	## owner of the data counts up at every change, or 0 for data that never
	## changes. Take them all from the same answer. Two questions are compared
	## on every answer, so keep them small.
	ListPage(q, item) : { question : q, version : U64, total : U64, start : U64, rows : List(item) }

	## What a `paged_list` draws and how it asks for more. `key` names a row on the
	## page, so no two rows of a page have the same one. `on_window` gets the
	## rows wanted around those in sight. `selection` says whether the user can
	## select one row or any number, and without it the rows only show something.
	PageSource(ctx, q, item) := {
		page : Signal(ctx, ListPage(q, item)),
		key : (item -> Str),
		on_window : HandlerOf(ctx, Engine.Window),
		selection : [Unselectable, SelectOne(PageSelecting(ctx, q, item)), SelectMany(PageSelecting(ctx, q, item))] ?? Unselectable,
	}

	## The selection of a `paged_list`. The app keeps it as a `RowSet`, because the
	## list doesn't know the rows outside its page. `line` gives the number of a
	## row, or says that it is a heading. `on_gesture` gets each click and key press,
	## and passes it to `RowSet.asked`.
	## `menu` makes the context menu of the rows from a signal of the rows that it
	## is for: all of `chosen` if the clicked row is one of them, and otherwise
	## that row alone. They stay the same while the menu is open. `chosen` can hold
	## rows that a search hides, and the list doesn't know which, so put no number
	## of rows in a title. Let the job that acts keep the rows that the search finds.
	PageSelecting(ctx, q, item) := {
		chosen : Signal(ctx, RowSet(q)),
		line : (item -> RowSet.Line),
		on_gesture : HandlerOf(ctx, RowSet.Gesture(q)),
		drag_out : [Fixed, DragOut(PageDragOut(ctx, q))] ?? Fixed,
		menu : (Signal(Engine.In(ctx, PageMenu), RowSet.Rows) -> List(Elem(Engine.In(ctx, PageMenu)))) ?? |_| [],
	}

	## Lets the user drag the selected rows out of the app as one file. `name` is
	## what the file is called, and its ending says what kind of file it is. macOS
	## asks for the name before the app can know which rows are dragged, so don't
	## name rows in it.
	##
	## `on_drop` runs when somebody has taken the drop. Only then make the file, in a
	## job with `on_quit: Finish`, and give it to `Files.finish_drop`. `dragged` has
	## the rows that were selected when the drag began, or the pressed row alone if
	## it wasn't selected, and the question that the list answered then. A search
	## can hide some of them, and some can be deleted by now. Let the job keep the
	## rows that the question finds. If there is none, answer `NoFile` and tell the
	## user, as for `Waiting` and `RowsChanged` (`RowSet.dragged`).
	##
	## Give the app a command that saves the same file, for the keyboard and for
	## VoiceOver. Requires `Grants.files`. The rows of a `table_list` or an
	## `ordered_list` can't be dragged out.
	PageDragOut(ctx, q) := {
		name : Signal(ctx, Str),
		on_drop : HandlerOf(ctx, { dragged : Try(RowSet.Dragged(q), [Waiting, RowsChanged]), place : Files.DropPlace }),
	}

	## A list whose rows live outside the page, such as in a database that a
	## worker reads. The app holds one page of rows and the list shows empty
	## rows of the same height around it. Memory, commands and turns follow the
	## page, whatever the total. The template returns a `table_row`.
	##
	## `on_window` asks for the rows around those in sight when scrolling
	## nears the edge of the page. Keep the asked window in a cell and make it
	## part of a worker's input. The list does not ask before it holds a row,
	## so load the first page yourself. Keep the last page when a job fails.
	## Take `filter` from the question answered, so that the list goes to the
	## top when the new rows arrive.
	##
	## The keys, clicks and commands of the window wait while `chosen` does not know
	## yet what a gesture means, for at most 5 seconds.
	##
	## Typing to select searches only the rows the list holds, so offer a
	## search field that asks the source.
	## VoiceOver names the control from `props.label` and reads the total.
	##
	## ```roc
	## Ui.paged_list(
	##     { label: "Contacts", filter: page.map(|{ question, .. }| question.search) },
	##     {
	##         page,
	##         key: |{ id, .. }| id.to_str(),
	##         on_window: Engine.handle(|asked| [cells.wanted.set(asked)]),
	##         selection: SelectMany({
	##             chosen: cells.chosen.signal(),
	##             line: |{ id, .. }| Row(id),
	##             on_gesture: Engine.handle(|gesture| [cells.chosen.update(|set| set.asked(gesture))]),
	##         }),
	##     },
	##     |contact| Ui.table_row({}, [Ui.text(contact.item().map(|{ name, .. }| name), {})]),
	## )
	## ```
	paged_list : ListProps(ctx), PageSource(ctx, q, item), (Engine.RowRef(ctx, item) -> TableRow(Engine.Row(ctx, item))) -> Elem(ctx)
		where [q.is_eq : q, q -> Bool, item.is_eq : item, item -> Bool]
	paged_list = |props, { page, key, on_window, selection }, template| {
		match props.on_deselect {
			Ignored => {}
			Handled(_) => crash "Ui.paged_list: a click beside the rows is a gesture like any other, so use on_gesture in place of on_deselect"
		}
		(mode, attrs, menus) = match selection {
			Unselectable => ("none", [], [])
			SelectOne(selecting) => ("one", gesture_attrs(selecting, page), page_menu(selecting))
			SelectMany(selecting) => ("many", gesture_attrs(selecting, page), page_menu(selecting))
		}
		drawn = |record| {
			numbered = match selection {
				Unselectable => []
				SelectOne({ line, .. }) | SelectMany({ line, .. }) => [
					Engine.attr_s(
						"row-number",
						record.item().map(
							|item| match line(item) {
								Row(number) => number.to_str()
								Heading => ""
							},
						),
					),
				]
			}
			chosen = match selection {
				Unselectable => Unselectable
				SelectOne(selecting) | SelectMany(selecting) => {
					line = selecting.line
					Selectable(
						Engine.attr_s(
							"selected",
							record.item().map2(
								selecting.chosen.lift_row(),
								|item, set| ListWords.selected_word(
									match line(item) {
										Row(number) if set.contains(number) => Selected
										_ => Unselected
									},
								),
							),
						),
					)
				}
			}
			table_row_elem(numbered_row(template(record), numbered), chosen)
		}
		Engine.element(
			"ui-list",
			page_attrs(props, mode, page, on_window).concat(attrs),
			menus.concat([page_marker(page), Engine.each(page.map(|{ rows, .. }| page_rows(rows, key)), drawn)]),
		)
	}

	## Whether a row in a list is an item or a section header.
	RowKind : ListWords.RowKind

	## Whether the app has selected this row.
	RowSelection : [Selected, Unselected]

	## One row of a `list`, with app-owned selection.
	RowProps(ctx) := {
		kind : Signal(ctx, RowKind) ?? Engine.const(Item),
		selected : Signal(ctx, RowSelection),
		on_select : Handler(ctx),
		on_activate : [Ignored, Handled(Handler(ctx))] ?? Ignored,
		spacing : U32 ?? 8,
		padding : Insets ?? Zero,
		align : VerticalAlign ?? Center,
	}

	## Lays out the children side by side in a headerless list, or places one
	## child in each named column. A section header spans the named columns
	## with a single child and cannot be selected.
	row : RowProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	row = |props, kids|
		Engine.element(
			"ui-row",
			add_handler(
				horizontal_attrs(
					{ spacing: props.spacing, padding: props.padding, align: props.align, distribution: Gravity, width: Fill, height: Auto, squeeze: Standard },
					[
						Engine.attr_s("selected", props.selected.map(ListWords.selected_word)),
						Engine.on("select", props.on_select),
					],
				)
					|> add_set_s("kind", props.kind.map(ListWords.row_kind_word), usual.row_kind),
				"activate",
				props.on_activate,
			),
			kids,
		)

	## How a row of a `table_list`, an `ordered_list` or a `paged_list` looks. The list says which rows are selected
	## and handles their clicks. A `SectionHeader` can't be selected, and the
	## table's `selectable` or the page's `line` must say the same.
	TableRowProps(ctx) := {
		kind : Signal(ctx, RowKind) ?? Engine.const(Item),
		spacing : U32 ?? 8,
		padding : Insets ?? Zero,
		align : VerticalAlign ?? Center,
	}

	## A row for the template of a `table_list`, an `ordered_list` or a `paged_list`.
	TableRow(ctx) :: { attrs : List(Engine.Attr(ctx)), kids : List(Elem(ctx)) }

	## A row of a `table_list`, an `ordered_list` or a `paged_list`, with its children laid out as in `row`.
	table_row : TableRowProps(ctx), List(Elem(ctx)) -> TableRow(ctx)
	table_row = |props, kids| {
		attrs: horizontal_attrs({ spacing: props.spacing, padding: props.padding, align: props.align, distribution: Gravity, width: Fill, height: Auto, squeeze: Standard }, List.with_capacity(3))
			|> add_set_s("kind", props.kind.map(ListWords.row_kind_word), usual.row_kind),
		kids,
	}

	# --- Outlines ---

	## Whether a row has children and shows them.
	Disclosure : ListWords.Disclosure

	## Which change the user requested with the triangle or arrow keys.
	DiscloseRequest : ListWords.DiscloseRequest

	## The depth, disclosure and selection of one visible outline row.
	OutlineRowProps(ctx) := {
		depth : Signal(ctx, U32),
		disclosure : Signal(ctx, Disclosure),
		on_disclose : HandlerOf(ctx, DiscloseRequest),
		selected : Signal(ctx, RowSelection),
		on_select : Handler(ctx),
		on_activate : [Ignored, Handled(Handler(ctx))] ?? Ignored,
	}

	## Start at depth zero. A row can be at most one level deeper than
	## its predecessor. Give a tree table one child per named column.
	outline_row : OutlineRowProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	outline_row = |props, kids|
		Engine.element(
			"ui-outline-row",
			add_handler(
				horizontal_attrs(
					{ spacing: 8, padding: Zero, align: Center, distribution: Gravity, width: Fill, height: Auto, squeeze: Standard },
					[
						Engine.attr_s("depth", props.depth.map(|n| n.to_str())),
						Engine.attr_s("disclosure", props.disclosure.map(ListWords.disclosure_word)),
						Engine.attr_s("selected", props.selected.map(ListWords.selected_word)),
						Engine.on("select", props.on_select),
						Engine.on("disclose", props.on_disclose.from_payload_by(Engine.const({}), |_, word|
							ListWords.parse_disclose(word) ?? crash "Ui.outline_row: unknown disclosure request ${Str.inspect(word)}")),
					],
				),
				"activate",
				props.on_activate,
			),
			kids,
		)

	## A tree or tree table. VoiceOver names it from `label`.
	OutlineProps(ctx) := {
		label : Signal(ctx, Str),
		columns : Columns ?? OneColumn,
		style : ListStyle ?? Automatic,
		stripes : [Plain, Striped] ?? Plain,
		grid : GridLines ?? {},
		min_row_height : U32 ?? 16,
		tint : Tint ?? Standard,
		selection_shape : SelectionShape ?? Automatic,
		border : AreaBorder ?? Bezel,
		background : Color ?? ControlBackground,
		on_deselect : [Ignored, Handled(Handler(ctx))] ?? Ignored,
		opening_height : U32 ?? 320,
		height : Length ?? AtLeast(120),
		width : Length ?? FillAtLeast(240),
	}

	## Supply every visible `outline_row` in pre-order, omitting descendants
	## of collapsed items. Change the disclosure and rows together to accept
	## a request. Only the rows in view need native cells.
	outline : OutlineProps(ctx), Elem(ctx) -> Elem(ctx)
	outline = |props, rows|
		Engine.element(
			"ui-outline",
			[Engine.attr_s("label", props.label.map(label_attr_word))]
				|> add_opening(props.opening_height, props.width, props.height)
				|> add_area(props.border, props.background, usual.list_background)
				|> add_list_appearance(props.columns, Fixed, Forget, props.style, props.stripes, Auto)
				|> add_rows(props.grid, props.min_row_height, props.tint, props.selection_shape)
				|> add_handler("deselect", props.on_deselect),
			[rows],
		)

	## The size in points of each tile in a grid. Both dimensions must be positive.
	TileSize : ListWords.TileSize

	## One tile reads its selection from the app.
	TileProps(ctx) := {
		selected : Signal(ctx, RowSelection),
		on_select : Handler(ctx),
		on_activate : [Ignored, Handled(Handler(ctx))] ?? Ignored,
	}

	## Stack the children vertically in a fixed-size grid cell.
	tile : TileProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	tile = |props, children|
		Engine.element(
			"ui-tile",
			add_handler([Engine.attr_s("selected", props.selected.map(ListWords.selected_word)), Engine.on("select", props.on_select)], "activate", props.on_activate),
			children,
		)

	## The accessible name, tile dimensions and layout of a scrolling grid.
	## `tint` is the colour of the ring around the selected tile while the grid has
	## the keyboard focus. The selection reaches up to 4 points into the gaps and `padding`.
	TilesProps(ctx) := {
		label : Signal(ctx, Str),
		tile_size : TileSize,
		spacing : U32 ?? 8,
		line_spacing : U32 ?? 8,
		padding : Insets ?? Zero,
		border : AreaBorder ?? Bezel,
		background : Color ?? ControlBackground,
		tint : Tint ?? Standard,
		selection_shape : SelectionShape ?? Automatic,
		on_deselect : [Ignored, Handled(Handler(ctx))] ?? Ignored,
		opening_height : U32 ?? 320,
		height : Length ?? AtLeast(120),
		width : Length ?? FillAtLeast(240),
	}

	## A grid holding the supplied tiles. For large tables use `table_tiles`.
	tiles : TilesProps(ctx), Elem(ctx) -> Elem(ctx)
	tiles = |props, items|
		Engine.element(
			"ui-tiles",
			List.with_capacity(5)
				.append(Engine.attr_s("label", props.label.map(label_attr_word)))
				|> add_tile_layout(props.tile_size, props.spacing, props.line_spacing, props.padding, props.opening_height, props.width, props.height)
				|> add_area(props.border, props.background, usual.list_background)
				|> add_set("tint", tint_word(props.tint), usual.tint)
				|> add_set("selection-shape", ListWords.selection_shape_word(props.selection_shape), usual.selection_shape)
				|> add_handler("deselect", props.on_deselect),
			[items],
		)

	## The table, query and row template for `table_tiles`.
	TileSource(ctx, st, q, k, v, s) : {
		table : Engine.Cell(st, Engine.Table(k, v)),
		view : ListView(Engine.In(ctx, Engine.Window), q, k, v, s),
		tile : (Signal(Engine.ViewRow(Engine.In(ctx, Engine.Window), k), k), Engine.State(Engine.ViewRow(Engine.In(ctx, Engine.Window), k), v) -> Elem(Engine.ViewRow(Engine.In(ctx, Engine.Window), k))),
	}

	## Draw a window of tiles around the visible rows. Keep selection and
	## other persistent state in the store so it survives a change of window.
	table_tiles : TilesProps(ctx), TileSource(ctx, st, q, k, v, s) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, q.is_eq : q, q -> Bool, s.order_relative_to : s, s -> [Before, Same, After]]
	table_tiles = |props, source| {
		view = source.view
		if view.initial_rows == 0 {
			crash "Ui.table_tiles: initial_rows must be positive"
		}
		Engine.state(
			ListWords.opening_window(view.initial_rows),
			|row_window|
				Engine.element(
					"ui-tiles",
					List.with_capacity(7)
						.append(Engine.attr_s("label", props.label.lift().map(label_attr_word)))
						.append(Engine.attr_s("window-start", row_window.signal().map(|w| w.start.to_str())))
						.append(Engine.on("window", row_window.set_value(|_, asked| ListWords.window_of(asked) ?? crash "Ui.table_tiles: invalid window \"${asked}\"")))
						|> add_tile_layout(props.tile_size, props.spacing, props.line_spacing, props.padding, props.opening_height, props.width, props.height)
						|> add_area(props.border, props.background, usual.list_background)
						|> add_set("tint", tint_word(props.tint), usual.tint)
						|> add_set("selection-shape", ListWords.selection_shape_word(props.selection_shape), usual.selection_shape)
						|> add_handler(
							"deselect",
							match props.on_deselect {
								Ignored => Ignored
								Handled(handler) => Handled(handler.lift())
							},
						),
					[Engine.table_view(source.table, { query: view.query, plan: view.plan, window: row_window.signal(), count: Counted("view-rows") }, source.tile)],
				),
		)
	}

	# --- Text ---

	## The font of what is in a part of the page.
	FontProps(ctx) := { design : Signal(ctx, Design) ?? Engine.const(Inherited) }

	## `content` in another design of the system font: every text, control,
	## label, placeholder and table heading in it, also in its sheets and
	## popovers. A text that names a design keeps its own, and the innermost
	## `font` wins. It adds no view: `content` keeps its place.
	## `Ui.font({ design: Engine.const(Rounded) }, page)`.
	font : FontProps(ctx), Elem(ctx) -> Elem(ctx)
	font = |props, content|
		Engine.element("ui-font", add_set_s([], "design", props.design.map(|design| design_word(design, Standard)), usual.design), [content])

	## Text defaults to the system's `Body` style and `Label` colour. It shows
	## an ellipsis at the end if it exceeds the available width.
	TextProps := {
		style : TextStyle ?? Body,
		size : FontSize ?? Standard,
		weight : Weight ?? Standard,
		design : Design ?? Inherited,
		digits : Digits ?? Standard,
		font : TextFont ?? SystemFont,
		color : Color ?? Label,
		overflow : TextOverflow ?? TruncateTail,
		align : TextAlign ?? Natural,
		width : Length ?? Auto,
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## Text: `Ui.text("To-do", { style: Title1 })`. A literal is constant;
	## `"${count} left"` or a mapped signal follows its value.
	text : Signal(ctx, Str), TextProps -> Elem(ctx)
	text = |content, props| Engine.element("ui-text", add_text_look([], props), [Engine.text_s(content)])

	## Whether a label can be edited in place.
	EditingMode : ListWords.EditingMode

	## A label with the same style and sizing options as ordinary list text.
	EditableTextProps(ctx) := {
		on_commit : HandlerOf(ctx, Str),
		editing : Signal(ctx, EditingMode) ?? Engine.const(Editable),
		style : TextStyle ?? Body,
		color : Signal(ctx, Color) ?? Engine.const(Label),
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

	## Click to edit. Outside a list, Tab to the label and press Return.
	## In a list, press Return on the selected row. Return, Tab or leaving
	## the field sends the changed text once. Escape discards the draft.
	## The label then shows the app's value, even if it refused the edit.
	## `background` is behind the text only during an edit. A `tint` is the colour of the
	## caret and, in a pale form, of the selected text.
	editable_text : Signal(ctx, Str), EditableTextProps(ctx) -> Elem(ctx)
	editable_text = |value, props| {
		appearance = TextProps.{
			style: props.style,
			design: props.design,
			digits: props.digits,
			overflow: props.overflow,
			align: props.align,
			width: props.width,
			squeeze: props.squeeze,
		}
		Engine.element(
			"ui-editable-text",
			[Engine.attr_s("value", value), Engine.on("commit", props.on_commit)]
				|> add_set_s("editing", props.editing.map(ListWords.editing_mode_word), usual.editing)
				|> add_set_s("color", props.color.map(color_word), usual.color)
				|> add_set("background", color_word(props.background), usual.text_background)
				|> add_set("tint", tint_word(props.tint), usual.tint)
				|> add_set("substitutions", substitutions_word(props.substitutions, props.design), usual.substitutions)
				|> add_text_look(appearance),
			[],
		)
	}

	## Text whose look follows a signal:
	## `Ui.text_s(total, over.map(|o| if (o) { color: Red } else {}))`.
	text_s : Signal(ctx, Str), Signal(ctx, TextProps) -> Elem(ctx)
	text_s = |content, props|
		match EngineHost.constant_value(props) {
			Ok(fixed) => text(content, fixed)
			Err(Varies) => Engine.element("ui-text", [EngineHost.attrs_s(props, text_names, text_values)], [Engine.text_s(content)])
		}

	## Whether a status text is announced when it changes, and how urgently.
	Announcement : [Quiet, Polite, Assertive]

	## How soon a spoken announcement is presented.
	Politeness : [Polite, Assertive]

	## A status text announces changes politely by default and uses ordinary text styling.
	StatusTextProps := {
		announcement : Announcement ?? Polite,
		text : TextProps ?? {},
	}

	## A visible label that announces text changes without moving focus.
	## Its initial text is silent, as are blank and whitespace-only values.
	status_text : Signal(ctx, Str), StatusTextProps -> Elem(ctx)
	status_text = |content, props|
		Engine.element(
			"ui-status-text",
			[Engine.attr_s("text", content)]
				|> add_set("announcement", announcement_word(props.announcement), usual.announcement)
				|> add_text_look(props.text),
			[],
		)

	## An announcement's sequence number identifies the event. Give repeated
	## messages fresh numbers, and use empty text to start silently.
	AnnouncementEvent := {
		seq : U64,
		text : Str,
		politeness : Politeness ?? Polite,
	}

	## Announces each new event with non-blank text, including at mount.
	## Takes no space and leaves focus in place.
	announce : Signal(ctx, AnnouncementEvent) -> Elem(ctx)
	announce = |event| Engine.element("ui-announce", announce_attrs(event), [])

	## Encode the face, asset and family after checking them for invalid fields.
	encode_packaged_font = UiWords.encode_packaged_font

	## Read a packaged font attribute without crashing on malformed input.
	decode_packaged_font = UiWords.decode_packaged_font

	# --- Controls ---

	## How prominently the window presents an alert.
	AlertStyle : UiWords.AlertStyle

	## The Cancel button answers Escape. A Destructive button warns of a change that cannot be undone.
	AlertButtonRole : UiWords.AlertButtonRole

	## The app controls whether its window is asking the question.
	AlertPresentation : [Presented, Dismissed]

	## One answer to a question. Return chooses the first button.
	AlertButton(ctx) := {
		title : Str,
		on_press : HandlerOf(ctx, {}),
		role : AlertButtonRole ?? Normal,
	}

	## A question has one to three answers. At most one can be Cancel.
	AlertProps(ctx) := {
		presentation : Signal(ctx, AlertPresentation),
		buttons : List(AlertButton(ctx)),
		detail : Signal(ctx, Str) ?? Engine.const(""),
		style : AlertStyle ?? Informational,
	}

	## Check a list assembled by the app before passing it to `alert`.
	validate_alert_buttons : List(AlertButton(ctx)) -> Try(List(AlertButton(ctx)), [EmptyButtons, TooManyButtons(U64), MultipleCancelButtons])
	validate_alert_buttons = |buttons| {
		UiWords.validate_alert_roles(buttons.map(|answer| answer.role))?
		Ok(buttons)
	}

	## Ask a question in a native sheet while `presentation` is `Presented`.
	## Set it to `Dismissed` in each answer's handler to close the alert.
	## Leaving it presented asks the question again. It takes no layout space.
	alert : Signal(ctx, Str), AlertProps(ctx) -> Elem(ctx)
	alert = |message, props| {
		buttons = match validate_alert_buttons(props.buttons) {
			Ok(checked) => checked
			Err(EmptyButtons) => crash "Ui.alert: give the alert at least one button."
			Err(TooManyButtons(count)) => crash "Ui.alert: give the alert at most three buttons (received ${count.to_str()})."
			Err(MultipleCancelButtons) => crash "Ui.alert: choose at most one Cancel button."
		}
		Engine.when(
			props.presentation.map(|state| state == Presented),
			|| Engine.element(
				"ui-alert",
				add_set([], "style", UiWords.alert_style_word(props.style), usual.alert_style)
					|> add_set_s("detail", props.detail, usual.detail),
				[Engine.text_s(message)].concat(
					buttons.map(
						|answer| Engine.element(
							"ui-alert-button",
							[Engine.on("click", answer.on_press.from_payload_by(Engine.const({}), |_, _| {}))]
								|> add_set("role", UiWords.alert_role_word(answer.role), usual.role),
							[Engine.text(answer.title)],
						),
					),
				),
			),
			|| empty(),
		)
	}

	## Whether the sheet is attached to its owner window or waiting to attach.
	SheetPresentation : [Presented, Dismissed]

	## An attached form with a dismissal handler and an optional accessible label.
	SheetProps(ctx) := {
		presentation : Signal(ctx, SheetPresentation),
		on_cancel : HandlerOf(ctx, {}),
		label : Signal(ctx, Str) ?? Engine.const(""),
	}

	## Present content as a window-attached sheet. The declaration takes no layout
	## space. Its content and local state live only while it is presented.
	## Change presentation to Dismissed in on_cancel to close it.
	sheet : SheetProps(ctx), Elem(ctx) -> Elem(ctx)
	sheet = |props, content|
		Engine.when(
			props.presentation.map(|state| state == Presented),
			|| Engine.element(
				"ui-sheet",
				[Engine.attr_s("label", props.label), Engine.on("cancel", props.on_cancel.from_payload_by(Engine.const({}), |_, _| {}))],
				[content],
			),
			|| empty(),
		)

	## A button: `on_press` runs when it is clicked.
	ButtonProps(ctx) := {
		focus_name : FocusName(ctx) ?? Unnamed,
		on_press : HandlerOf(ctx, Engine.Click),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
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

	## Runs `on_press` with the click when the user activates it. The button is
	## enabled by default: `Ui.button("Save", { on_press: saved })`.
	button : Signal(ctx, Str), ButtonProps(ctx) -> Elem(ctx)
	button = |title, props|
		Engine.element(
			"ui-button",
			button_attrs(role_word(props.role), Engine.on_click(props.on_press), { enabled: props.enabled, bezel: props.bezel, tint: props.tint, icon: props.icon, title_display: props.title_display, size: props.size, width: props.width, height: props.height, squeeze: props.squeeze, focus_name: props.focus_name }),
			[Engine.text_s(title)],
		)

	## The link runs `on_press` on activation and is enabled by default.
	LinkProps(ctx) := {
		focus_name : FocusName(ctx) ?? Unnamed,
		on_press : HandlerOf(ctx, Engine.Click),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		tint : Tint ?? Standard,
		size : ControlSize ?? Regular,
		width : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## A clickable link in the system link colour, or in its `tint`. VoiceOver reads its
	## title as a link, and Space activates it when it has keyboard focus.
	link : Signal(ctx, Str), LinkProps(ctx) -> Elem(ctx)
	link = |title, props|
		Engine.element(
			"ui-link",
			add_control([Engine.on_click(props.on_press)], props.enabled, props.size)
				|> add_set("tint", tint_word(props.tint), usual.tint)
				|> add_frame({ width: props.width, height: Auto, squeeze: props.squeeze })
				|> add_focus(props.focus_name),
			[Engine.text_s(title)],
		)

	## The submit button is enabled by default. It uses the enclosing form's
	## `on_submit` handler.
	SubmitProps(ctx) := {
		focus_name : FocusName(ctx) ?? Unnamed,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		bezel : Bezel ?? Push,
		tint : Tint ?? Standard,
		icon : Icon ?? NoIcon,
		title_display : TitleDisplay ?? Visible,
		size : ControlSize ?? Regular,
		width : Length ?? Auto,
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## The window's default button, which submits its enclosing `form`:
	## Return presses it.
	submit_button : Signal(ctx, Str), SubmitProps(ctx) -> Elem(ctx)
	submit_button = |title, props|
		Engine.element(
			"ui-button",
			button_attrs("default", Engine.attr("submit", ""), { enabled: props.enabled, bezel: props.bezel, tint: props.tint, icon: props.icon, title_display: props.title_display, size: props.size, width: props.width, height: props.height, squeeze: props.squeeze, focus_name: props.focus_name }),
			[Engine.text_s(title)],
		)

	## A control's VoiceOver name. Empty and whitespace-only labels are unnamed.
	AccessibleLabel : [Unnamed, Named(Str)]

	## Use `Str.trim` to detect blank labels and send every other label verbatim.
	accessible_label : Str -> AccessibleLabel
	accessible_label = |raw| if (raw.trim().is_empty()) Unnamed else Named(raw)

	## Encode an unnamed control as an empty attribute to clear its native label.
	label_attr_word : Str -> Str
	label_attr_word = |raw| match accessible_label(raw) {
		Unnamed => ""
		Named(name) => name
	}

	## `Hidden` names the control for VoiceOver. `Above` and `Leading` also show the label beside it.
	## A visible label fades while the control is disabled.
	LabelPlacement : [Hidden, Above, Leading]

	## The frame of a field. `Bezel` is AppKit's own, with AppKit's colours.
	## `NoBorder` leaves it out, and only then do the colours apply, because AppKit
	## doesn't fill the whole of a field that has a bezel.
	FieldBorder : [Bezel, NoBorder(FieldColors)]

	## The colours of a field without a border. The placeholder has a faint form
	## of `color`. With `Clear`, what lies behind the field shows through.
	FieldColors := {
		color : Color ?? Label,
		background : Color ?? Clear,
	}

	## A single-line text field; `on_input` receives the text on every edit. A `tint` on
	## this and every other field that a person types in is the colour of the caret and,
	## in a pale form, of the selected text.
	TextFieldProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName(ctx) ?? Unnamed,
		on_input : Handler(ctx),
		placeholder : Signal(ctx, Str) ?? "",
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		bezel : [Square, Rounded] ?? Square,
		border : FieldBorder ?? Bezel,
		tint : Tint ?? Standard,
		substitutions : Substitutions ?? Automatic,
		size : ControlSize ?? Regular,
		width : Length ?? AtLeast(220),
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## Shows `value` and sends the whole text to `on_input` on every edit. Its
	## default minimum width is 220 points.
	## VoiceOver names the control from `props.label`.
	text_field : Signal(ctx, Str), TextFieldProps(ctx) -> Elem(ctx)
	text_field = |value, props| {
		labeled = { tag: "ui-text-field", label: props.label, size: props.size, placement: props.label_placement, enabled: props.enabled, frame: Framed({ width: props.width, height: props.height, squeeze: props.squeeze }), focus_name: props.focus_name }
		wrap_labeled(
			labeled,
			control_attrs(labeled, 1)
				.append(edited_text(value, props.on_input))
				|> add_set_s("placeholder", props.placeholder, usual.placeholder)
				|> add_set(
					"bezel",
					match props.bezel {
						Square => "square"
						Rounded => "rounded"
					},
					usual.field_bezel,
				)
				|> add_field_border(props.border)
				|> add_set("tint", tint_word(props.tint), usual.tint)
				|> add_set("substitutions", substitutions_word(props.substitutions, Inherited), usual.substitutions)
				|> add_control(props.enabled, props.size),
		)
	}

	## Completions for the token a user is typing.
	TokenCompletions(ctx) := {
		## The completions to list, best first.
		matches : Signal(ctx, List(Str)),

		## Receives the untokenized text as the user types.
		on_typing : Handler(ctx),
	}

	## How a token is drawn (NSTokenField.TokenStyle). `Standard` and `Squared` have
	## a fill in a light form of the accent colour. `PlainSquared` has none.
	TokenStyle : [Standard, Squared, PlainSquared]

	## The handler receives the entire requested list after a token edit.
	TokenFieldProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName(ctx) ?? Unnamed,
		on_change : HandlerOf(ctx, List(Str)),
		completions : [NoCompletions, Completing(TokenCompletions(ctx))] ?? NoCompletions,
		style : TokenStyle ?? Standard,
		placeholder : Signal(ctx, Str) ?? "",
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		border : FieldBorder ?? Bezel,
		tint : Tint ?? Standard,
		substitutions : Substitutions ?? Automatic,
		size : ControlSize ?? Regular,
		width : Length ?? FillAtLeast(220),
		squeeze : Squeeze ?? Standard,
	}

	## Draw the app's accepted list as native tokens, named by `props.label`
	## for VoiceOver. Save the list in `on_change` to accept the edit, or
	## save a different list to apply the app's validation.
	token_field : Signal(ctx, List(Str)), TokenFieldProps(ctx) -> Elem(ctx)
	token_field = |tokens, props| {
		labeled = { tag: "ui-token-field", label: props.label, size: props.size, placement: props.label_placement, enabled: props.enabled, frame: Framed({ width: props.width, height: Auto, squeeze: props.squeeze }), focus_name: props.focus_name }
		attrs = control_attrs(labeled, 2)
			.append(Engine.attr_s("tokens", tokens.map(UiWords.token_lines)))
			.append(Engine.on("change", props.on_change.from_payload_by(Engine.const({}), |_, word|
				UiWords.parse_token_lines(word))))
			|> add_set("style", token_style_word(props.style), usual.token_style)
			|> add_set_s("placeholder", props.placeholder, usual.placeholder)
			|> add_field_border(props.border)
			|> add_set("tint", tint_word(props.tint), usual.tint)
			|> add_set("substitutions", substitutions_word(props.substitutions, Inherited), usual.substitutions)
			|> add_control(props.enabled, props.size)
		wrap_labeled(
			labeled,
			match props.completions {
				NoCompletions => attrs
				Completing(completions) =>
					attrs
						.append(Engine.attr_s("completions", completions.matches.map(UiWords.token_lines)))
						.append(Engine.on("typing", completions.on_typing))
			},
		)
	}

	## An undirected range of Unicode scalar offsets. Equal endpoints mark a caret.
	TextRange : UiWords.TextRange

	## Place an insertion point before the scalar at `offset`.
	caret_at : U64 -> TextRange
	caret_at = |offset| UiWords.TextRange.{ start: offset, end: offset }

	## The field's text and selection, updated together after an edit.
	TextState : UiWords.TextState

	## Receive committed edits and selection moves separately. Accept a move by
	## saving the range in the field's state. Ignoring it holds the caret still.
	CaretFieldProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		on_edit : HandlerOf(ctx, TextState),
		on_select : HandlerOf(ctx, TextRange),
		focus_name : FocusName(ctx) ?? Unnamed,
		placeholder : Signal(ctx, Str) ?? "",
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		bezel : [Square, Rounded] ?? Square,
		border : FieldBorder ?? Bezel,
		tint : Tint ?? Standard,
		substitutions : Substitutions ?? Automatic,
		size : ControlSize ?? Regular,
		width : Length ?? AtLeast(220),
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## A single-line field that shows the app's text and, while editing, its
	## selection. The host leaves an input method's marked text alone.
	caret_field : Signal(ctx, TextState), CaretFieldProps(ctx) -> Elem(ctx)
	caret_field = |state, props| {
		labeled = { tag: "ui-text-field", label: props.label, size: props.size, placement: props.label_placement, enabled: props.enabled, frame: Framed({ width: props.width, height: props.height, squeeze: props.squeeze }), focus_name: props.focus_name }
		wrap_labeled(
			labeled,
			control_attrs(labeled, 3)
				.append(
					Engine.attr_edited({
						name: "value",
						value: state.map(|current| current.text),
						event: "edit",
						shown: UiWords.edited_text,
						on_edit: props.on_edit.from_payload_by(Engine.const({}), |_, payload|
							UiWords.parse_text_state(payload) ?? crash "Ui.caret_field received a malformed edit from the host."),
					}),
				)
				.append(Engine.attr_s("selection", state.map(|current| UiWords.text_range_word(current.selection))))
				.append(Engine.on("select", props.on_select.from_payload_by(Engine.const({}), |_, word|
					UiWords.parse_text_range(word) ?? crash "Ui.caret_field received a malformed selection from the host.")))
				|> add_set_s("placeholder", props.placeholder, usual.placeholder)
				|> add_set(
					"bezel",
					match props.bezel {
						Square => "square"
						Rounded => "rounded"
					},
					usual.field_bezel,
				)
				|> add_field_border(props.border)
				|> add_set("tint", tint_word(props.tint), usual.tint)
				|> add_set("substitutions", substitutions_word(props.substitutions, Inherited), usual.substitutions)
				|> add_control(props.enabled, props.size),
		)
	}

	## Name the field for VoiceOver. The input handler receives the actual text.
	SecureFieldProps(ctx) := {
		focus_name : FocusName(ctx) ?? Unnamed,
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		on_input : Handler(ctx),
		placeholder : Signal(ctx, Str) ?? "",
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		border : FieldBorder ?? Bezel,
		tint : Tint ?? Standard,
		size : ControlSize ?? Regular,
		width : Length ?? AtLeast(220),
		squeeze : Squeeze ?? Standard,
	}

	## Show bullets as the user types. A spec can check whether this field is filled.
	secure_field : Signal(ctx, Str), SecureFieldProps(ctx) -> Elem(ctx)
	secure_field = |value, props|
		labelled_field(
			"ui-secure-field",
			value,
			{ label: props.label, label_placement: props.label_placement, on_input: props.on_input, placeholder: props.placeholder, border: props.border, tint: props.tint, substitutions: Automatic, enabled: props.enabled, size: props.size, width: props.width, squeeze: props.squeeze, focus_name: props.focus_name },
			NoSuggestions,
		)

	## A labelled search field. Each edit sends the entire query.
	SearchFieldProps(ctx) := {
		focus_name : FocusName(ctx) ?? Unnamed,
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		on_input : Handler(ctx),
		placeholder : Signal(ctx, Str) ?? "",
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		border : FieldBorder ?? Bezel,
		tint : Tint ?? Standard,
		substitutions : Substitutions ?? Automatic,
		size : ControlSize ?? Regular,
		width : Length ?? AtLeast(220),
		squeeze : Squeeze ?? Standard,
	}

	## Show a native search field. Its clear button sends the empty string.
	search_field : Signal(ctx, Str), SearchFieldProps(ctx) -> Elem(ctx)
	search_field = |value, props|
		labelled_field(
			"ui-search-field",
			value,
			{ label: props.label, label_placement: props.label_placement, on_input: props.on_input, placeholder: props.placeholder, border: props.border, tint: props.tint, substitutions: props.substitutions, enabled: props.enabled, size: props.size, width: props.width, squeeze: props.squeeze, focus_name: props.focus_name },
			NoSuggestions,
		)

	## The suggestions can change while the user edits the field.
	ComboBoxProps(ctx) := {
		focus_name : FocusName(ctx) ?? Unnamed,
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		suggestions : Signal(ctx, List(Str)),
		on_input : Handler(ctx),
		placeholder : Signal(ctx, Str) ?? "",
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		border : FieldBorder ?? Bezel,
		tint : Tint ?? Standard,
		substitutions : Substitutions ?? Automatic,
		size : ControlSize ?? Regular,
		width : Length ?? AtLeast(220),
		squeeze : Squeeze ?? Standard,
	}

	## Offer suggestions and accept free text. The handler receives either kind of input.
	combo_box : Signal(ctx, Str), ComboBoxProps(ctx) -> Elem(ctx)
	combo_box = |value, props|
		labelled_field(
			"ui-combo-box",
			value,
			{ label: props.label, label_placement: props.label_placement, on_input: props.on_input, placeholder: props.placeholder, border: props.border, tint: props.tint, substitutions: props.substitutions, enabled: props.enabled, size: props.size, width: props.width, squeeze: props.squeeze, focus_name: props.focus_name },
			Suggesting(props.suggestions),
		)

	## A multi-line text area; `on_input` receives the whole text on every edit.
	## `color` is that of the text while the area is enabled. `size` is the size of the
	## text, as in a `text_field`.
	TextAreaProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName(ctx) ?? Unnamed,
		on_input : Handler(ctx),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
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

	## Shows editable multiline text and sends the whole text to `on_input`
	## on every edit. Its default minimum height is 96 points.
	## VoiceOver names the control from `props.label`.
	text_area : Signal(ctx, Str), TextAreaProps(ctx) -> Elem(ctx)
	text_area = |value, props| {
		labeled = { tag: "ui-text-area", label: props.label, size: props.size, placement: props.label_placement, enabled: props.enabled, frame: Framed({ width: props.width, height: props.height, squeeze: Standard }), focus_name: props.focus_name }
		wrap_labeled(
			labeled,
			control_attrs(labeled, 1)
				.append(edited_text(value, props.on_input))
				|> add_set("design", design_word(props.design, props.digits), usual.design)
				|> add_set("color", color_word(props.color), usual.color)
				|> add_set("size", control_size_word(props.size), usual.size)
				|> add_area(props.border, props.background, usual.text_background)
				|> add_set("tint", tint_word(props.tint), usual.tint)
				|> add_set("substitutions", substitutions_word(props.substitutions, props.design), usual.substitutions)
				|> add_set_s("enabled", props.enabled.map(bool_word), usual.enabled),
		)
	}

	## A checkbox; `on_change` receives its new state.
	CheckboxProps(ctx) := {
		focus_name : FocusName(ctx) ?? Unnamed,
		checked : Signal(ctx, Bool),
		on_change : HandlerOf(ctx, Bool),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		title_display : TitleDisplay ?? Visible,
		size : ControlSize ?? Regular,
		tint : Tint ?? Standard,
		width : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## The `checked` signal controls its state. `on_change` receives the new
	## Boolean when the user toggles it.
	checkbox : Signal(ctx, Str), CheckboxProps(ctx) -> Elem(ctx)
	checkbox = |title, props|
		Engine.element(
			"ui-checkbox",
			[
				Engine.attr_s("title", title),
				Engine.attr_s("checked", props.checked.map(bool_word)),
				Engine.on_checked(props.on_change),
			]
				|> add_control(props.enabled, props.size)
				|> add_set("tint", tint_word(props.tint), usual.tint)
				|> add_set("title-display", title_display_word(props.title_display), usual.title_display)
				|> add_frame({ width: props.width, height: Auto, squeeze: props.squeeze })
				|> add_focus(props.focus_name),
			[],
		)

	## A switch; `on_change` receives its new state.
	ToggleSwitchProps(ctx) := {
		checked : Signal(ctx, Bool),
		label_placement : LabelPlacement ?? Hidden,
		on_change : HandlerOf(ctx, Bool),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		size : ControlSize ?? Regular,
	}

	## VoiceOver names the switch from `label`.
	toggle_switch : Signal(ctx, Str), ToggleSwitchProps(ctx) -> Elem(ctx)
	toggle_switch = |label, props| {
		labeled = { tag: "ui-switch", label: label, size: props.size, placement: props.label_placement, enabled: props.enabled, frame: NaturalFrame, focus_name: Unnamed }
		wrap_labeled(
			labeled,
			control_attrs(labeled, 2)
				.append(Engine.attr_s("checked", props.checked.map(bool_word)))
				.append(Engine.on_checked(props.on_change))
				|> add_control(props.enabled, props.size),
		)
	}

	## What an aggregate checkbox shows.
	CheckState : UiWords.CheckState

	## Derive the aggregate state. An empty list is unchecked.
	check_state : List(Bool) -> CheckState
	check_state = UiWords.check_state

	## A checkbox for several items. `on_change` requests true from unchecked
	## or mixed, and false from checked.
	AggregateCheckboxProps(ctx) := {
		state : Signal(ctx, CheckState),
		on_change : HandlerOf(ctx, Bool),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		size : ControlSize ?? Regular,
		tint : Tint ?? Standard,
	}

	## A checkbox titled `title` that can show a dash.
	aggregate_checkbox : Signal(ctx, Str), AggregateCheckboxProps(ctx) -> Elem(ctx)
	aggregate_checkbox = |title, props|
		Engine.element(
			"ui-checkbox",
			[
				Engine.attr_s("title", title),
				Engine.attr_s("checked", props.state.map(UiWords.check_state_word)),
				Engine.on_checked(props.on_change),
			]
				|> add_control(props.enabled, props.size)
				|> add_set("tint", tint_word(props.tint), usual.tint),
			[],
		)

	## A disclosure triangle and its title; `on_toggle` receives the new state.
	DisclosureProps(ctx) := {
		focus_name : FocusName(ctx) ?? Unnamed,
		title : Signal(ctx, Str),
		expanded : Signal(ctx, Bool),
		on_toggle : HandlerOf(ctx, Bool),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		spacing : U32 ?? 8,
		size : ControlSize ?? Regular,
		tint : Tint ?? Standard,
		width : Length ?? Auto,
	}

	## A triangle beside its title text. It builds `content()` only while
	## expanded and disposes that child's state when the section closes.
	## A `tint` is the colour of the triangle.
	## The body keeps its width, and a body with `width: Fill` stretches
	## across the section.
	disclosure : DisclosureProps(ctx), (() -> Elem(ctx)) -> Elem(ctx)
	disclosure = |props, content| {
		triangle = Engine.element(
			"ui-disclosure",
			[
				Engine.attr_s("label", props.title),
				Engine.attr_s("checked", props.expanded.map(bool_word)),
				Engine.on_checked(props.on_toggle),
			]
				|> add_control(props.enabled, props.size)
				|> add_set("tint", tint_word(props.tint), usual.tint)
				|> add_focus(props.focus_name),
			[],
		)
		vstack(
			{ width: props.width, spacing: props.spacing },
			[
				hstack({ spacing: props.spacing }, [triangle, control_title(props.title, props.enabled, props.size)]),
				Engine.when(props.expanded, content, || empty()),
			],
		)
	}

	## The marks along a slider: none, some that only show where the thumb is, or
	## some that it stops at. The number counts both ends, so `Ticks(11)` marks
	## every ten from 0 to 100. Below two there are none.
	SliderTicks : UiWords.SliderTicks

	## The input handler receives the new whole value while the user drags. With
	## `StopAtTicks` it is always the value of a mark, rounded to a whole number. A drag
	## goes on when `range` changes, and stays within the new one. `value_of` says
	## what the value belongs to, such as the id of a song. Every change of it,
	## also one from an empty text, ends a drag that began before. `spoken` is
	## what VoiceOver says for the value, such as "1 minute 23 seconds". Without
	## it, VoiceOver says the number.
	SliderProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName(ctx) ?? Unnamed,
		range : Signal(ctx, { min : I64, max : I64 }),
		value_of : Signal(ctx, Str) ?? "",
		spoken : Signal(ctx, Str) ?? "",
		ticks : SliderTicks ?? NoTicks,
		on_input : HandlerOf(ctx, I64),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		size : ControlSize ?? Regular,
		tint : Tint ?? Standard,
		width : Length ?? AtLeast(220),
		squeeze : Squeeze ?? Standard,
	}

	## Show `value` within the range. A value outside it shows the nearest end and
	## sends nothing. A maximum below the minimum becomes the minimum, leaving a
	## slider with a single possible value.
	## VoiceOver names the control from `props.label`.
	slider : Signal(ctx, I64), SliderProps(ctx) -> Elem(ctx)
	slider = |value, props| {
		labeled = { tag: "ui-slider", label: props.label, size: props.size, placement: props.label_placement, enabled: props.enabled, frame: Framed({ width: props.width, height: Auto, squeeze: props.squeeze }), focus_name: props.focus_name }
		wrap_labeled(
			labeled,
			control_attrs(labeled, 4)
				.append(Engine.attr_s("range", props.range.map(UiWords.range_word)))
				.append(Engine.attr_s("value", value.map(|n| n.to_str())))
				.append(Engine.on("input", props.on_input.from_payload_by(Engine.const({}), |_, word|
					UiWords.parse_whole_number(word) ?? crash "Ui.slider: host sent invalid whole number ${Str.inspect(word)}")))
				|> add_set_s("value-of", props.value_of, usual.value_of)
				|> add_set_s("spoken", props.spoken, usual.spoken)
				|> add_set("ticks", UiWords.slider_ticks_word(props.ticks), usual.ticks)
				|> add_set("tint", tint_word(props.tint), usual.tint)
				|> add_control(props.enabled, props.size),
		)
	}

	## What a stepper does at an end of its range.
	StepperEnds : UiWords.StepperEnds

	## The change handler receives the new whole value. A step below one
	## becomes one, and a maximum below the minimum becomes the minimum.
	StepperProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		range : Signal(ctx, { min : I64, max : I64 }),
		on_change : HandlerOf(ctx, I64),
		step : Signal(ctx, I64) ?? Engine.const(1),
		ends : StepperEnds ?? Stops,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		size : ControlSize ?? Regular,
	}

	## Draw two arrows that step a whole value. Put a text display or
	## text field beside the arrows to show the number.
	stepper : Signal(ctx, I64), StepperProps(ctx) -> Elem(ctx)
	stepper = |value, props| {
		labeled = { tag: "ui-stepper", label: props.label, size: props.size, placement: props.label_placement, enabled: props.enabled, frame: NaturalFrame, focus_name: Unnamed }
		wrap_labeled(
			labeled,
			control_attrs(labeled, 4)
				.append(Engine.attr_s("range", props.range.map(UiWords.range_word)))
				.append(Engine.attr_s("value", value.map(|n| n.to_str())))
				.append(Engine.on("change", props.on_change.from_payload_by(Engine.const({}), |_, word|
					UiWords.parse_whole_number(word) ?? crash "Ui.stepper: host sent invalid whole number ${Str.inspect(word)}")))
				|> add_set_s("step", props.step.map(|step| UiWords.positive_step(step).to_str()), usual.step)
				|> add_set("ends", UiWords.stepper_ends_word(props.ends), usual.stepper_ends)
				|> add_control(props.enabled, props.size),
		)
	}

	## Draw a continuous or discrete capacity bar, stars, or a relevancy bar.
	LevelStyle : UiWords.LevelStyle

	## The first value drawn in the warning or critical colour.
	LevelThreshold : UiWords.LevelThreshold

	## A level is read-only by default. Supply `Handled(h)` to edit it.
	## The maximum becomes the minimum if it would be below it.
	LevelIndicatorProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		range : Signal(ctx, { min : I64, max : I64 }),
		style : LevelStyle ?? ContinuousCapacity,
		warning : Signal(ctx, LevelThreshold) ?? Engine.const(NoThreshold),
		critical : Signal(ctx, LevelThreshold) ?? Engine.const(NoThreshold),
		on_change : [Ignored, Handled(HandlerOf(ctx, I64))] ?? Ignored,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		size : ControlSize ?? Regular,
		tint : Tint ?? Standard,
		width : Length ?? Auto,
	}

	## Show a whole value as a capacity, rating or relevancy level.
	level_indicator : Signal(ctx, I64), LevelIndicatorProps(ctx) -> Elem(ctx)
	level_indicator = |value, props| {
		labeled = { tag: "ui-level", label: props.label, size: props.size, placement: props.label_placement, enabled: props.enabled, frame: Framed({ width: props.width, height: Auto, squeeze: Standard }), focus_name: Unnamed }
		attrs = control_attrs(labeled, 3)
			.append(Engine.attr_s("range", props.range.map(UiWords.range_word)))
			.append(Engine.attr_s("value", value.map(|n| n.to_str())))
			|> add_set("style", UiWords.level_style_word(props.style), usual.level_style)
			|> add_set("tint", tint_word(props.tint), usual.tint)
			|> add_set_s("warning", props.warning.map(UiWords.level_threshold_word), usual.limit)
			|> add_set_s("critical", props.critical.map(UiWords.level_threshold_word), usual.limit)
			|> add_control(props.enabled, props.size)
		wrap_labeled(
			labeled,
			match props.on_change {
				Ignored => attrs
				Handled(change) =>
					attrs
						.append(Engine.attr("editable", "true"))
						.append(Engine.on("change", change.from_payload_by(Engine.const({}), |_, word|
							UiWords.parse_whole_number(word) ?? crash "Ui.level_indicator: host sent invalid whole number ${Str.inspect(word)}")))
			},
		)
	}

	## Standard opens the colour panel, Minimal opens a popover of swatches,
	## and Expanded offers both.
	ColorWellStyle : [Standard, Minimal, Expanded]

	## The change handler receives the chosen sRGB colour as `0xRRGGBB`.
	ColorWellProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		on_change : HandlerOf(ctx, U32),
		style : ColorWellStyle ?? Standard,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		size : ControlSize ?? Regular,
	}

	## Show a colour as `0xRRGGBB`. The high byte is ignored.
	color_well : Signal(ctx, U32), ColorWellProps(ctx) -> Elem(ctx)
	color_well = |value, props| {
		style = match props.style {
			Standard => "standard"
			Minimal => "minimal"
			Expanded => "expanded"
		}
		labeled = { tag: "ui-color-well", label: props.label, size: props.size, placement: props.label_placement, enabled: props.enabled, frame: NaturalFrame, focus_name: Unnamed }
		wrap_labeled(
			labeled,
			control_attrs(labeled, 2)
				.append(Engine.attr_s("value", value.map(UiWords.hex6)))
				.append(Engine.on("change", props.on_change.from_payload_by(Engine.const({}), |_, word|
					UiWords.parse_hex6(word) ?? crash "Ui.color_well: host sent invalid sRGB colour ${Str.inspect(word)}")))
				|> add_set("style", style, usual.well_style)
				|> add_control(props.enabled, props.size),
		)
	}

	## An inclusive date bound, or the corresponding edge of the picker range.
	DateLimit : [NoLimit, Limit(GregorianDate)]

	## A date field with an optional stepper, or a month calendar.
	DatePickerStyle : [FieldAndStepper, Field, Calendar]

	DatePickerProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		on_change : HandlerOf(ctx, GregorianDate),
		min : Signal(ctx, DateLimit) ?? Engine.const(NoLimit),
		max : Signal(ctx, DateLimit) ?? Engine.const(NoLimit),
		style : DatePickerStyle ?? FieldAndStepper,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		border : FieldBorder ?? Bezel,
		size : ControlSize ?? Regular,
	}

	## Display a Gregorian civil date using the user's calendar and locale.
	## The picker clamps to years 1583 through 9999 and the supplied limits.
	## If the limits cross, the minimum wins. Clamping sends no event.
	date_picker : Signal(ctx, GregorianDate), DatePickerProps(ctx) -> Elem(ctx)
	date_picker = |value, props| {
		style = match props.style {
			FieldAndStepper => "field-and-stepper"
			Field => "field"
			Calendar => "calendar"
		}
		labeled = { tag: "ui-date-picker", label: props.label, size: props.size, placement: props.label_placement, enabled: props.enabled, frame: NaturalFrame, focus_name: Unnamed }
		wrap_labeled(
			labeled,
			control_attrs(labeled, 2)
				.append(Engine.attr_s("value", value.map(GregorianDate.to_text)))
				.append(Engine.on("change", props.on_change.from_payload_by(Engine.const({}), |_, word|
					GregorianDate.parse(word) ?? crash "Ui.date_picker: host sent invalid date ${Str.inspect(word)}")))
				|> add_set_s("min", props.min.map(date_limit_word), usual.limit)
				|> add_set_s("max", props.max.map(date_limit_word), usual.limit)
				|> add_set("style", style, usual.picker_style)
				|> add_field_border(props.border)
				|> add_control(props.enabled, props.size),
		)
	}

	TimePickerProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,

		## Minutes precision delivers zero seconds. Both precisions deliver zero microseconds.
		on_change : HandlerOf(ctx, ClockTime),
		precision : [Minutes, Seconds] ?? Minutes,
		style : [FieldAndStepper, Field, Clock] ?? FieldAndStepper,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		border : FieldBorder ?? Bezel,
		size : ControlSize ?? Regular,
	}

	## Display a time of day using the user's 12- or 24-hour setting.
	time_picker : Signal(ctx, ClockTime), TimePickerProps(ctx) -> Elem(ctx)
	time_picker = |value, props| {
		style = match props.style {
			FieldAndStepper => "field-and-stepper"
			Field => "field"
			Clock => "clock"
		}
		precision = match props.precision {
			Minutes => "minutes"
			Seconds => "seconds"
		}
		labeled = { tag: "ui-time-picker", label: props.label, size: props.size, placement: props.label_placement, enabled: props.enabled, frame: NaturalFrame, focus_name: Unnamed }
		wrap_labeled(
			labeled,
			control_attrs(labeled, 2)
				.append(Engine.attr_s("value", value.map(ClockTime.to_text)))
				.append(Engine.on("change", props.on_change.from_payload_by(Engine.const({}), |_, word|
					ClockTime.parse(word) ?? crash "Ui.time_picker: host sent invalid time ${Str.inspect(word)}")))
				|> add_set("style", style, usual.picker_style)
				|> add_set("precision", precision, usual.precision)
				|> add_field_border(props.border)
				|> add_control(props.enabled, props.size),
		)
	}

	## A dropdown item, segment, tab or radio button stores `key` and shows `label`. Labels
	## can repeat. Keys must differ, because a pick sends one: of two choices with
	## the same key the first is shown as selected, and the app says so on stderr.
	Choice : UiWords.Choice

	## Use each title as its own key, as in `Ui.choices(["Low", "High"])`.
	choices : List(Str) -> List(Choice)
	choices = |titles| titles.map(|label| { key: label, label })

	## The handler receives the key of the choice that the user saw, which can
	## have left `choices` since. A selected key outside `choices` shows no
	## selection, and shows again when its choice comes back.
	ChoiceProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName(ctx) ?? Unnamed,
		choices : Signal(ctx, List(Choice)),
		on_change : Handler(ctx),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		bezel : Bezel ?? Push,
		tint : Tint ?? Standard,
		size : ControlSize ?? Regular,
		width : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## Show the label for the selected key in a pop-up menu. Only the bezel `Push`
	## has the accent colour behind its arrows. With `Borderless` it takes a `tint`.
	## VoiceOver names the control from `props.label`.
	dropdown : Signal(ctx, Str), ChoiceProps(ctx) -> Elem(ctx)
	dropdown = |selected, props| {
		labeled = { tag: "ui-dropdown", label: props.label, size: props.size, placement: props.label_placement, enabled: props.enabled, frame: Framed({ width: props.width, height: Auto, squeeze: props.squeeze }), focus_name: props.focus_name }
		wrap_labeled(
			labeled,
			choice_attrs(labeled, selected, { choices: props.choices, on_change: props.on_change, enabled: props.enabled, size: props.size })
				|> add_set("bezel", bezel_word(props.bezel), usual.button_bezel)
				|> add_set("tint", tint_word(props.tint), usual.tint),
		)
	}

	## The choices of a segmented control, with a colour for the selected segment.
	SegmentedProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName(ctx) ?? Unnamed,
		choices : Signal(ctx, List(Choice)),
		on_change : Handler(ctx),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		size : ControlSize ?? Regular,
		tint : Tint ?? Standard,
		width : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## Show one segment per choice and select the first matching key.
	## VoiceOver names the control from `props.label`.
	segmented : Signal(ctx, Str), SegmentedProps(ctx) -> Elem(ctx)
	segmented = |selected, props| {
		labeled = { tag: "ui-segmented", label: props.label, size: props.size, placement: props.label_placement, enabled: props.enabled, frame: Framed({ width: props.width, height: Auto, squeeze: props.squeeze }), focus_name: props.focus_name }
		wrap_labeled(labeled, choice_attrs(labeled, selected, { choices: props.choices, on_change: props.on_change, enabled: props.enabled, size: props.size }) |> add_set("tint", tint_word(props.tint), usual.tint))
	}

	## Radio buttons share the group's enabled state. The handler receives the chosen key.
	RadioGroupProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		choices : Signal(ctx, List(Choice)),
		on_change : Handler(ctx),
		direction : [Vertical, Horizontal] ?? Vertical,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		size : ControlSize ?? Regular,
		tint : Tint ?? Standard,
	}

	## Select the first choice with the matching key, or leave all buttons unselected.
	## VoiceOver names the group from `props.label` and each button from its choice label.
	radio_group : Signal(ctx, Str), RadioGroupProps(ctx) -> Elem(ctx)
	radio_group = |selected, props| {
		direction = match props.direction {
			Vertical => "vertical"
			Horizontal => "horizontal"
		}
		labeled = { tag: "ui-radio-group", label: props.label, size: props.size, placement: props.label_placement, enabled: props.enabled, frame: Framed({ width: Auto, height: Auto, squeeze: Standard }), focus_name: Unnamed }
		attrs = choice_attrs(labeled, selected, { choices: props.choices, on_change: props.on_change, enabled: props.enabled, size: props.size })
		wrap_labeled(labeled, attrs |> add_set("direction", direction, usual.direction) |> add_set("tint", tint_word(props.tint), usual.tint))
	}

	## A segmented control above `page(key)`. The tabs stay as they are, and each
	## possible selected key must be one of them, because `Engine.switch` uses them
	## as cases. For choices that change, put `segmented` above your own content.
	TabsProps(ctx) := {
		label : Signal(ctx, Str),
		focus_name : FocusName(ctx) ?? Unnamed,
		choices : List(Choice),
		on_change : Handler(ctx),
		page : Str -> Elem(ctx),
		spacing : U32 ?? 16,
		size : ControlSize ?? Regular,
		tint : Tint ?? Standard,
	}

	## Shows the page for `selected` under a centred tab bar, with 16 points
	## between them by default. Switching tabs disposes the old page's state.
	## VoiceOver names the control from `props.label`.
	tabs : Signal(ctx, Str), TabsProps(ctx) -> Elem(ctx)
	tabs = |selected, props| {
		labeled = { tag: "ui-segmented", label: props.label, size: props.size, placement: Hidden, enabled: Engine.const(Bool.True), frame: Framed({ width: Auto, height: Auto, squeeze: Standard }), focus_name: props.focus_name }
		look = { choices: Engine.const(props.choices), on_change: props.on_change, enabled: Engine.const(Bool.True), size: props.size }
		# The host tells a look at another tab from a changed value by this.
		bar = wrap_labeled(labeled, choice_attrs(labeled, selected, look).append(Engine.attr("tabs", "true")) |> add_set("tint", tint_word(props.tint), usual.tint))
		vstack(
			{ spacing: props.spacing, align: Fill },
			[
				hstack({ width: Fill }, [spacer(), bar, spacer()]),
				Engine.switch(selected, props.choices.map(|item| item.key), props.page),
			],
		)
	}

	## Describe what an image tells the reader. Leave it out of the
	## accessibility tree if nearby text already says the same thing.
	Description : [Decorative, Described(Str)]

	## How an SF Symbol is drawn: its colour or colours, and its size and weight
	## as the text style it sits beside, at a scale. `weight` replaces the
	## style's own.
	ImageProps := {
		description : Description ?? Decorative,
		color : Color ?? Label,
		rendering : SymbolRendering ?? Monochrome,
		style : TextStyle ?? Body,
		weight : Weight ?? Standard,
		scale : SymbolScale ?? Medium,
		width : Length ?? Auto,
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## An SF Symbol by name: `Ui.image("star.fill", { color: Yellow })`, or
	## `Ui.image("person.2.fill", { color: Accent, rendering: Hierarchical })`.
	image : Str, ImageProps -> Elem(ctx)
	image = |symbol, props|
		Engine.element(
			"ui-image",
			[Engine.attr("symbol", symbol)]
				|> add_set("label", image_description_word(props.description), usual.description)
				|> add_set("color", symbol_color_word(props.color, props.rendering), usual.color)
				|> add_set("text-style", text_style_word(props.style), usual.text_style)
				|> add_set("scale", symbol_scale_word(props.scale, props.weight), usual.symbol_scale)
				|> add_frame({ width: props.width, height: props.height, squeeze: props.squeeze }),
			[],
		)

	## The description, colours, text style, weight and scale can follow state.
	## The symbol name stays fixed.
	image_s : Str, Signal(ctx, ImageProps) -> Elem(ctx)
	image_s = |symbol, props|
		match EngineHost.constant_value(props) {
			Ok(fixed) => image(symbol, fixed)
			Err(Varies) => Engine.element("ui-image", [Engine.attr("symbol", symbol), EngineHost.attrs_s(props, image_names, image_values)], [])
		}

	## How an image fits a frame of another shape: `Fit` shows all of it,
	## `Fill` covers the frame and crops what overflows, `Stretch` distorts
	## it to the frame, and `Original` draws it at its own size, centred and
	## clipped.
	ImageScaling : [Fit, Fill, Stretch, Original]

	## How an image from the app's assets is drawn. Its natural size is the
	## image's own, in points; bound one side and the other follows the
	## image's aspect ratio, bound both and `scaling` fits it. Choose
	## `Described(text)` for an informative image or `Decorative` to skip it.
	AssetImageProps := {
		description : Description,
		scaling : ImageScaling ?? Fit,
		width : Length ?? Auto,
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## An image from the app's `assets/` directory, by its path there:
	## `Ui.asset_image("logo.png", { width: Fixed(64), description: Described("Logo") })`.
	## PNG, JPEG, PDF or any other file AppKit reads as an image. A name that
	## is not in `assets/` stops the app with an error naming it.
	asset_image : Signal(ctx, Str), AssetImageProps -> Elem(ctx)
	asset_image = |name, props|
		Engine.element(
			"ui-asset-image",
			[Engine.attr_s("asset", name)]
				|> add_set("label", image_description_word(props.description), usual.description)
				|> add_set("scaling", image_scaling_word(props.scaling), usual.scaling)
				|> add_frame({ width: props.width, height: props.height, squeeze: props.squeeze }),
			[],
		)

	## The asset, description, frame and scaling can follow state. When
	## only one dimension is set, the other keeps the aspect ratio.
	asset_image_s : Signal(ctx, Str), Signal(ctx, AssetImageProps) -> Elem(ctx)
	asset_image_s = |name, props|
		match EngineHost.constant_value(props) {
			Ok(fixed) => asset_image(name, fixed)
			Err(Varies) => Engine.element("ui-asset-image", [Engine.attr_s("asset", name), EngineHost.attrs_s(props, asset_image_names, asset_image_values)], [])
		}

	## Why a file is not shown. `NotAPicture`: macOS reads no picture in it. PDF and SVG
	## files are none here. `TooLarge`: it has more than 256 MiB or 268 million pixels.
	## `Unreadable`: it changed or went since the app got it, or its volume did.
	PictureFailure : [NotAPicture, TooLarge, Unreadable]

	## How the picture in a file is drawn, as for `AssetImageProps`. `on_fail` hears why
	## a file is not shown.
	FileImageProps(ctx) := {
		description : Signal(ctx, Description),
		scaling : ImageScaling ?? Fit,
		width : Length ?? Auto,
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
		on_fail : [Ignored, Handled(HandlerOf(ctx, PictureFailure))] ?? Ignored,
	}

	## The picture in a file that the person chose, dropped or pasted, or that a job
	## made, such as PNG, JPEG or HEIC. A photo is shown upright, and a moving GIF by its first frame:
	## `Ui.file_image(photo.signal(), { width: Fixed(96), height: Fixed(96), scaling: Fill, description: name.map(|text| Described("Photo of ${text}")) })`.
	##
	## The host reads the file away from the main thread and makes the picture about as large as
	## it is shown. Until then its place is empty, and a file that is not shown gets a grey
	## symbol. With one side `Auto` the size of the view follows the picture once that is
	## read, so set both sides where nothing may move, as in a list.
	file_image : Signal(ctx, [NoFile, Show(Engine.File)]), FileImageProps(ctx) -> Elem(ctx)
	file_image = |file, props| match EngineHost.constant_value(file) {
		# The host can ask for the file as long as the view is there. A state holds one that
		# never changes, and a signal that varies is read from what holds its file.
		Ok(shown) => Engine.state(
			shown,
			|held| file_picture(
				held.signal(),
				{
					on_fail: match props.on_fail {
						Handled(handler) => Handled(handler.lift())
						Ignored => Ignored
					},
					look: file_image_look(props, props.description.lift()),
				},
			),
		)
		Err(Varies) => file_picture(file, { on_fail: props.on_fail, look: file_image_look(props, props.description) })
	}

	## A task at rest, working toward an unknown total, or counting completed units.
	## A zero total draws as 0/1 and completed units stop at the total.
	Progress : UiWords.Progress

	## Short text displayed beside the app's Dock icon, or no badge.
	DockBadge : UiWords.DockBadge

	## What the Dock icon shows beside the app icon itself.
	DockTileProps(ctx) := {
		badge : Signal(ctx, DockBadge) ?? Engine.const(NoBadge),
		progress : Signal(ctx, Progress) ?? Engine.const(Idle),
	}

	## Show a badge and progress on the app's Dock icon. Mount at most one
	## beside the app's views. A tile takes no space, so it cannot replace
	## the row that a `table_list` template must return for each record.
	dock_tile : DockTileProps(ctx) -> Elem(ctx)
	dock_tile = |props|
		Engine.element(
			"ui-dock-tile",
			[
				Engine.attr_s(
					"badge",
					props.badge.map(
						|badge| match UiWords.dock_badge_word(badge) {
							Absent => "none"
							Word(word) => word
						},
					),
				),
				Engine.attr_s("progress", props.progress.map(UiWords.dock_progress_word)),
			],
			[],
		)

	## Name the bar for VoiceOver and specs. It fills at least 160 points by default.
	ProgressBarProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		size : ControlSize ?? Regular,
		tint : Tint ?? Standard,
		width : Length ?? FillAtLeast(160),
	}

	## Show an empty bar for `Idle`, an animated bar for `Indeterminate`
	## and a filled fraction for `Determinate`. A `tint` takes the place of the
	## accent colour in the bar.
	progress_bar : Signal(ctx, Progress), ProgressBarProps(ctx) -> Elem(ctx)
	progress_bar = |progress, props| {
		labeled = { tag: "ui-progress", label: props.label, size: props.size, placement: props.label_placement, enabled: Engine.const(Bool.True), frame: Framed({ width: props.width, height: Auto, squeeze: Standard }), focus_name: Unnamed }
		wrap_labeled(
			labeled,
			control_attrs(labeled, 1)
				.append(Engine.attr_s("progress", progress.map(UiWords.progress_word)))
				|> add_set("size", control_size_word(props.size), usual.size)
				|> add_set("tint", tint_word(props.tint), usual.tint),
		)
	}

	## Name the spinner for VoiceOver and specs and choose a native size.
	ProgressSpinnerProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		size : ControlSize ?? Regular,
	}

	## Spin while work is `Indeterminate` and draw a filling ring for
	## `Determinate`. An `Idle` spinner keeps its space without drawing.
	progress_spinner : Signal(ctx, Progress), ProgressSpinnerProps(ctx) -> Elem(ctx)
	progress_spinner = |progress, props| {
		labeled = { tag: "ui-spinner", label: props.label, size: props.size, placement: props.label_placement, enabled: Engine.const(Bool.True), frame: NaturalFrame, focus_name: Unnamed }
		wrap_labeled(
			labeled,
			control_attrs(labeled, 1)
				.append(Engine.attr_s("progress", progress.map(UiWords.progress_word)))
				|> add_set("size", control_size_word(props.size), usual.size),
		)
	}

	## The shortcut's handler receives the key and its modifiers as `Engine.Key`.
	ShortcutProps(ctx) := { on_key : HandlerOf(ctx, Engine.Key) }

	## A window-wide shortcut after the focused element's keymaps and menu bar.
	## Command chords run wherever focus is. Control chords without Command
	## run immediately outside text entry and yield to focused editors, so
	## macOS text bindings and Control-Space keep working. Chords without
	## either modifier yield to any focused control that uses the key.
	## Explicit chords wait while an input method is composing.
	## A shortcut that hears the key prevents its default action. Compare
	## the payload's `heard` with a chord to tell several apart.
	## `Ui.shortcut([Ui.command_key("n")], { on_key: Engine.handle(|_key| ...) })`.
	shortcut : List(Engine.Chord), ShortcutProps(ctx) -> Elem(ctx)
		where [ctx.outside_rows : () -> Engine.OutsideRows(ctx)]
	shortcut = |chords, props| window_command(Shortcut(chords, props))

	## A command of the standard Edit menu that an app can answer.
	EditCommand : [Undo, Redo, Cut, Copy, Delete]

	## The title of an Edit menu item: the standard one, or one that says what
	## the command does now, such as `"Undo Remove Task"`.
	EditTitle(ctx) : [StandardTitle, Titled(Signal(ctx, Str))]

	## What an app does for an Edit command. The menu item is dimmed while
	## `enabled` is false.
	EditCommandProps(ctx) := {
		on_run : Handler(ctx),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		title : EditTitle(ctx) ?? StandardTitle,
	}

	## Answer a command of the Edit menu in this window. It draws nothing, and
	## the newest one mounted for a command counts. A focused text field or area
	## keeps Copy, Cut and Delete, and Undo and Redo while it has something to
	## undo or redo. For Copy, run `Clipboard.copy_text`. For Cut, take the rows
	## away only when that has answered `Ok`, so a copy that fails loses nothing.
	## The Delete key runs `Delete` when a list, tiles or an outline has the
	## focus, or nothing has. A `shortcut` that hears that key runs instead.
	## `Cut`, `Copy` and `Delete` inside a pane of `panes`, a side of a `split`
	## or a popover are only for the focus there.
	## `Ui.edit_command(Undo, { on_run: undo, enabled: can_undo, title: Titled(undo_title) })`.
	edit_command : EditCommand, EditCommandProps(ctx) -> Elem(ctx)
		where [ctx.outside_rows : () -> Engine.OutsideRows(ctx)]
	edit_command = |command, props| window_command(Edit(command, props))

	## What an app does with files that the user pastes.
	## `folders` says whether folders arrive too, as for `drop_zone`. With `pictures: Take`
	## the app also gets pictures, such as a screenshot or one copied in a browser. Without
	## it a picture alone leaves Paste dimmed.
	PasteFilesProps(ctx) := {
		on_files : Engine.FilesHandler(ctx),
		folders : [Refuse, Take] ?? Refuse,
		pictures : [Skip, Take] ?? Skip,
	}

	## Take the files that the user copied, for example in Finder, and pastes
	## with Edit > Paste or Command-V. It draws nothing. `on_files` receives the
	## handles together, as `on_drop` of a `drop_zone` does, so both can have one
	## handler. They come here also while a text field or area has the focus, and
	## everything else that is pasted goes to the text. A picture comes as a file named
	## `Pasted picture.png` or `Pasted picture.jpg`, unless there is a text beside the
	## picture and an editable text has the focus or the app has a `paste_text` there. A TIFF becomes a PNG. `refused` counts a picture over
	## 32 MiB, and those after the first 256 MiB of one paste. The file is the app's own copy and goes with its last handle, so save it
	## with `Files.save_file` or store it to keep it. The newest one mounted in
	## the window counts, and one inside a pane of `panes`, a side of a `split` or a
	## popover is only for the focus there. A paste never moves or deletes a file. Requires `Grants.files`: without it
	## the app stops when it shows this.
	## `Ui.paste_files({ on_files: Engine.handle(received) })`.
	paste_files : PasteFilesProps(ctx) -> Elem(ctx)
		where [ctx.outside_rows : () -> Engine.OutsideRows(ctx)]
	paste_files = |props| window_command(PasteFiles(props))

	## What an app does with a text that the user pastes. `TooLarge`: it is over 1 MiB
	## (1,048,576 bytes of UTF-8). `Unavailable`: the app that it was copied in did not
	## deliver it.
	PasteTextProps(ctx) := { on_text : HandlerOf(ctx, Try(Str, [TooLarge, Unavailable])) }

	## Take the plain text that the user pastes with Edit > Paste or Command-V while no
	## editable text has the focus. It draws nothing. The cells of a spreadsheet are lines
	## with tabs between them. A long text can have many lines, so refuse what is over a limit, or give
	## it to a worker job that also stores the result. The newest one mounted in the window counts, and one inside a
	## pane of `panes`, a side of a `split` or a popover is only for the focus there.
	## It needs no grant, because the user gives the text.
	## `Ui.paste_text({ on_text: Engine.handle(pasted) })`.
	paste_text : PasteTextProps(ctx) -> Elem(ctx)
		where [ctx.outside_rows : () -> Engine.OutsideRows(ctx)]
	paste_text = |props| window_command(PasteText(props))

	## The chord of Command and `key` (a lower-case letter, or a key name
	## such as `"Enter"`).
	command_key : Str -> Engine.Chord
	command_key = |key| Engine.Chord.plain(key).primary()

	## The chord of `key` with no modifiers, such as `"Escape"`.
	plain_key : Str -> Engine.Chord
	plain_key = |key| Engine.Chord.plain(key)

	## The chord of Control and `key`.
	control : Str -> Engine.Chord
	control = |key| Engine.Chord.plain(key).with_ctrl()

	## Add Shift to a chord.
	with_shift : Engine.Chord -> Engine.Chord
	with_shift = |chord| chord.with_shift()

	## Add Option (Alt) to a chord.
	with_alt : Engine.Chord -> Engine.Chord
	with_alt = |chord| chord.with_alt()

	## A command can have a native menu key equivalent.
	KeyEquivalent : [NoKey, Key(Engine.Chord)]

	## A reusable command title, handler, icon and enabled signal.
	## The key equivalent only takes effect in the menu bar.
	Command(ctx) := {
		title : Signal(ctx, Str),
		on_run : Handler(ctx),
		key : KeyEquivalent ?? NoKey,
		icon : Icon ?? NoIcon,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	}

	## A menu item that runs the command when selected.
	menu_action : Command(ctx) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, st)]
	menu_action = |command|
		Engine.element(
			"ui-menu-item",
			add_menu_key(command_attrs(command, 1), command.key),
			[],
		)

	## A toggle's current state and the handler for a requested state.
	MenuToggleProps(ctx) := {
		checked : Signal(ctx, Bool),
		on_toggle : HandlerOf(ctx, Bool),
		key : KeyEquivalent ?? NoKey,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	}

	## A checkable menu item. The checkmark follows the checked signal.
	menu_toggle : Signal(ctx, Str), MenuToggleProps(ctx) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, st)]
	menu_toggle = |title, props|
		Engine.element(
			"ui-menu-item",
			add_menu_key(
				[
					Engine.attr_s("title", title),
					Engine.attr_s("checked", props.checked.map(bool_word)),
					Engine.on("change", props.on_toggle.from_payload_by(Engine.const({}), |_, word| word == "true")),
				]
					|> add_set_s("enabled", props.enabled.map(bool_word), usual.enabled),
				props.key,
			),
			[],
		)

	## A custom menu in the menu bar, or a submenu within another menu.
	menu : Signal(ctx, Str), List(Elem(ctx)) -> Elem(ctx)
	menu = |title, items| Engine.element("ui-menu", [Engine.attr_s("title", title)], items)

	## A separator between groups of items.
	menu_separator : () -> Elem(ctx)
	menu_separator = || Engine.element("ui-menu-separator", [], [])

	## Items added at the fixed positions in the standard menus.
	MenuBarProps(ctx) := {
		application : List(Elem(ctx)) ?? [],
		file : List(Elem(ctx)) ?? [],
		edit : List(Elem(ctx)) ?? [],
		view : List(Elem(ctx)) ?? [],
		window : List(Elem(ctx)) ?? [],
		help : List(Elem(ctx)) ?? [],
	}

	## Declare the app's viewless menu bar. Custom menus go between
	## View and Window. The most recently mounted bar is active.
	menu_bar : MenuBarProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	menu_bar = |props, menus|
		Engine.element(
			"ui-menu-bar",
			[],
			[
				menu_slot("app", props.application),
				menu_slot("file", props.file),
				menu_slot("edit", props.edit),
				menu_slot("view", props.view),
				menu_slot("window", props.window),
				menu_slot("help", props.help),
			].concat(menus),
		)

	## Attach `items` as the menu for a secondary click or Control-click on
	## `content`. Around a `row`, the menu covers the whole row. The innermost of
	## several menus opens, also with Control-Return and for VoiceOver. Offer its
	## commands in a button or the menu bar too, because nothing shows that
	## the menu is there. The host omits item key equivalents from this menu.
	context_menu : List(Elem(ctx)), Elem(ctx) -> Elem(ctx)
	context_menu = |items, content|
		Engine.element("ui-context-menu", [], [content, Engine.element("ui-menu", [], items)])

	## A pull-down menu button's items and appearance.
	MenuButtonProps(ctx) := {
		items : List(Elem(ctx)),
		focus_name : FocusName(ctx) ?? Unnamed,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		bezel : Bezel ?? Push,
		tint : Tint ?? Standard,
		icon : Icon ?? NoIcon,
		title_display : TitleDisplay ?? Visible,
		size : ControlSize ?? Regular,
		width : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## Pull down a menu of actions, toggles, submenus and separators. The
	## title names the button even when only its icon is visible. The host
	## omits item key equivalents from this menu.
	menu_button : Signal(ctx, Str), MenuButtonProps(ctx) -> Elem(ctx)
	menu_button = |title, props|
		Engine.element(
			"ui-menu-button",
			button_attrs("normal", Engine.attr_s("title", title), { enabled: props.enabled, bezel: props.bezel, tint: props.tint, icon: props.icon, title_display: props.title_display, size: props.size, width: props.width, height: Auto, squeeze: props.squeeze, focus_name: props.focus_name }),
			[Engine.element("ui-menu", [], props.items)],
		)

	## What a status item draws: an SF Symbol by name, or an image from
	## `assets/`. Both are drawn in the one colour of the menu bar, and of an
	## image only its transparency counts.
	StatusIcon : [Symbol(Str), Asset(Str)]

	## The icon, and a title beside it, which starts out empty. Two items
	## of an app need different keys. macOS remembers under its key where the
	## person dragged an item to.
	StatusItemProps(ctx) := {
		icon : Signal(ctx, StatusIcon),
		title : Signal(ctx, Str) ?? Engine.const(""),
		key : Str ?? "main",
	}

	## Whether a click on the item opens a menu or runs a handler.
	StatusItemContent(ctx) : [Menu(List(Elem(ctx))), Press(HandlerOf(ctx, Engine.Click))]

	## An item on the right of the menu bar, for as long as the element is
	## mounted. The first argument names it to VoiceOver and shows when the
	## pointer rests on it. It takes no space in the window, so it cannot
	## replace the row that a `table_list` template must return for each
	## record. A full menu bar can hide the item, so offer what it does in a
	## window or the app's menus too. The host omits item key equivalents
	## from its menu.
	status_item : Signal(ctx, Str), StatusItemProps(ctx), StatusItemContent(ctx) -> Elem(ctx)
	status_item = |name, props, content| {
		icon = props.icon.map(
			|chosen| match chosen {
				Symbol(symbol) => "symbol:${symbol}"
				Asset(path) => "asset:${path}"
			},
		)
		attrs = |opens| [Engine.attr("key", props.key), Engine.attr("opens", opens), Engine.attr_s("label", name), Engine.attr_s("icon", icon), Engine.attr_s("title", props.title)]
		match content {
			Menu(items) => Engine.element("ui-status-item", attrs("menu"), [Engine.element("ui-menu", [], items)])
			Press(handler) => Engine.element("ui-status-item", attrs("press").append(Engine.on_click(handler)), [])
		}
	}

	## How the toolbar sits against the title.
	ToolbarStyle : UiWords.ToolbarStyle

	## The wire word for a toolbar's style.
	encode_toolbar_style = UiWords.encode_toolbar_style

	## Parse the style or return the unrecognized word.
	decode_toolbar_style = UiWords.decode_toolbar_style

	## How toolbar items show their icons and labels.
	ToolbarDisplay : UiWords.ToolbarDisplay

	## The wire word for a toolbar's display.
	encode_toolbar_display = UiWords.encode_toolbar_display

	## Parse the display or return the unrecognized word.
	decode_toolbar_display = UiWords.decode_toolbar_display

	## The window toolbar's placement and item display.
	ToolbarProps := {
		style : ToolbarStyle ?? Automatic,
		display : ToolbarDisplay ?? Standard,
	}

	## Declare one viewless toolbar in the window, with items in display order.
	toolbar : ToolbarProps, List(Elem(ctx)) -> Elem(ctx)
	toolbar = |props, items| Engine.element(
		"ui-toolbar",
		add_set([], "style", UiWords.encode_toolbar_style(props.style), usual.toolbar_style)
			|> add_set("display", UiWords.encode_toolbar_display(props.display), usual.toolbar_display),
		items,
	)

	## A stable, nonempty key unique among buttons and menus in this toolbar.
	ToolbarButtonProps := { key : Str }

	## Run a command from the toolbar. Its shortcut belongs to the menu bar.
	toolbar_button : Command(ctx), ToolbarButtonProps -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, st)]
	toolbar_button = |command, props|
		Engine.element("ui-toolbar-item", command_attrs(command, 1).append(Engine.attr("key", props.key)), [])

	## A pull-down menu with a stable key, menu items and an optional symbol.
	ToolbarMenuProps(ctx) := {
		key : Str,
		items : List(Elem(ctx)),
		icon : Icon ?? NoIcon,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	}

	## Pull down a menu of actions, toggles, separators and submenus.
	toolbar_menu : Signal(ctx, Str), ToolbarMenuProps(ctx) -> Elem(ctx)
	toolbar_menu = |title, props| Engine.element(
		"ui-toolbar-menu",
		[Engine.attr("key", props.key), Engine.attr_s("title", title)]
			|> add_set("icon", icon_word(props.icon), usual.icon)
			|> add_set_s("enabled", props.enabled.map(bool_word), usual.enabled),
		[menu(title, props.items)],
	)

	## What names a toolbar's search field for VoiceOver, its edits, and the grey
	## text in it while it is empty. `on_submit` runs when Return is pressed in
	## the field, for example to open the first match.
	ToolbarSearchProps(ctx) := {
		label : Signal(ctx, Str),
		on_input : Handler(ctx),
		on_submit : [Ignored, Handled(Handler(ctx))] ?? Ignored,
		placeholder : Signal(ctx, Str) ?? "Search",
	}

	## A search field with the text `value`. `on_input` gets the whole text at each
	## edit, and `""` when it is cleared. A toolbar has one at most. With it comes
	## Edit > Find… with Command-F, which shows a hidden toolbar and goes to the
	## field. AppKit chooses its width, and shows a button in a narrow window.
	toolbar_search : Signal(ctx, Str), ToolbarSearchProps(ctx) -> Elem(ctx)
	toolbar_search = |value, props| Engine.element(
		"ui-toolbar-search",
		[Engine.attr_s("label", props.label), edited_text(value, props.on_input)]
			.concat(
				match props.on_submit {
					Ignored => []
					Handled(handler) => [Engine.on("submit", handler)]
				},
			)
			|> add_set_s("placeholder", props.placeholder, usual.placeholder),
		[],
	)

	## A fixed gap between items. A toolbar can have several.
	toolbar_space : () -> Elem(ctx)
	toolbar_space = || Engine.element("ui-toolbar-space", [], [])

	## A gap that shares the remaining toolbar width with other flexible gaps.
	toolbar_flexible_space : () -> Elem(ctx)
	toolbar_flexible_space = || Engine.element("ui-toolbar-flexible-space", [], [])

	## AppKit's button that shows and hides the sidebar of `panes`.
	toolbar_toggle_sidebar : () -> Elem(ctx)
	toolbar_toggle_sidebar = || Engine.element("ui-toolbar-toggle-sidebar", [], [])

	## Keep the toolbar items before this one over the sidebar.
	toolbar_sidebar_separator : () -> Elem(ctx)
	toolbar_sidebar_separator = || Engine.element("ui-toolbar-sidebar-separator", [], [])

	## AppKit's button that shows and hides the inspector of `panes`.
	toolbar_toggle_inspector : () -> Elem(ctx)
	toolbar_toggle_inspector = || Engine.element("ui-toolbar-toggle-inspector", [], [])

	## Keep the toolbar items after this one over the inspector.
	toolbar_inspector_separator : () -> Elem(ctx)
	toolbar_inspector_separator = || Engine.element("ui-toolbar-inspector-separator", [], [])

	## A button that opens an open panel. The user can choose one file, or
	## several with `selection: MultipleFiles`. `filters` limits the choice to
	## the files that fit any of them, and an empty list takes every file.
	FileButtonProps(ctx) := {
		focus_name : FocusName(ctx) ?? Unnamed,
		on_files : Engine.FilesHandler(ctx),
		selection : [SingleFile, MultipleFiles] ?? SingleFile,
		filters : List(Files.FileFilter) ?? [],
		bezel : Bezel ?? Push,
		tint : Tint ?? Standard,
		icon : Icon ?? NoIcon,
		title_display : TitleDisplay ?? Visible,
		size : ControlSize ?? Regular,
		width : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## A button titled `title` that opens an open panel; `on_files`
	## receives the chosen file handles together. Read them in a worker job.
	## Requires `Grants.files`: without it the app stops when it shows the button.
	## `Ui.file_button("Import…", { on_files, filters: ["csv", "tsv"] })`.
	file_button : Signal(ctx, Str), FileButtonProps(ctx) -> Elem(ctx)
	file_button = |title, props|
		Engine.element(
			"ui-file-button",
			button_attrs("normal", Engine.on_files(Change, props.on_files), { enabled: Engine.const(Bool.True), bezel: props.bezel, tint: props.tint, icon: props.icon, title_display: props.title_display, size: props.size, width: props.width, height: Auto, squeeze: props.squeeze, focus_name: props.focus_name })
				|> add_set("multiple", bool_word(props.selection == MultipleFiles), "false")
				|> add_set("filters", FileInternal.filter_words(props.filters), ""),
			[Engine.text_s(title)],
		)

	## When a drop zone has an outline: `Always`, dashed until files are over
	## the zone, or only `WhileDragging` them over it, for a zone around content
	## that has a look of its own.
	DropOutline : [Always, WhileDragging]

	## A drop target: a dashed outline, accent while files are dragged over.
	DropZoneProps(ctx) := {
		on_drop : Engine.FilesHandler(ctx),
		folders : [Refuse, Take] ?? Refuse,
		padding : Insets ?? All(16),
		radius : U32 ?? 10,
		outline : DropOutline ?? Always,
		width : Length ?? Fill,
		height : Length ?? Auto,
	}

	## A drop target around `content` that takes files from the Finder, and
	## files that another app promises, such as an attachment from Mail.
	## `on_drop` receives the file handles together. For promised files it
	## comes once the other app has written them all, and meanwhile the zone
	## shows a spinner and a Stop button. Keep the zone in the page until then.
	## With `folders: Take` the folders of the drop come in `folders`, to read in a worker
	## job as one from `Files.pick_folder`. Otherwise they count in `refused`.
	## The outline, whose corners have the `radius`, uses the accent colour while the
	## user drags files over it. With `outline: WhileDragging` it shows only then. Requires
	## `Grants.files`: without it the app stops when it shows the zone.
	drop_zone : DropZoneProps(ctx), Elem(ctx) -> Elem(ctx)
	drop_zone = |props, content|
		Engine.element(
			"ui-drop-zone",
			[Engine.on_files(Drop, props.on_drop)]
				|> add_set("folders", folders_word(props.folders), "refuse")
				|> add_set("padding", insets_word(props.padding), usual.drop_padding)
				|> add_set("radius", props.radius.to_str(), usual.drop_radius)
				|> add_set("outline", drop_outline_word(props.outline), usual.drop_outline)
				|> add_frame({ width: props.width, height: props.height, squeeze: Standard }),
			[content],
		)

	## What the user drags out of `drag_source`. `name` is what the file is called,
	## and its ending says what kind of file it is. `on_drop` runs when somebody has
	## taken the drop, and gives them the file with `Files.finish_drop`.
	DragSourceProps(ctx) := {
		name : Signal(ctx, Str),
		on_drop : HandlerOf(ctx, Files.DropPlace),
		width : Length ?? Auto,
		height : Length ?? Auto,
	}

	## Lets the user drag `content` out of the app as a file, to the Finder or into
	## another app. Make the file only when `on_drop` runs, or give one that the app
	## holds. Buttons, links, fields and other controls in it keep their presses, and
	## a click on anything else in it goes to the row or tile around it. The drag keeps
	## the `name` that it began with. If an answer can change what `content` shows, give
	## each its own `drag_source`, because `on_drop` sees the app as it is at the drop.
	## Give the app a command that saves the same file, for the keyboard and for
	## VoiceOver. Requires `Grants.files`: without it the app stops when it shows it.
	drag_source : DragSourceProps(ctx), Elem(ctx) -> Elem(ctx)
	drag_source = |props, content|
		Engine.element(
			"ui-drag-source",
			[
				Engine.attr_s("drag-out", props.name.map(FileInternal.drag_name)),
				FileInternal.on_drag_out(props.on_drop.from_payload_by(Engine.const({}), |_, { place, .. }| place)),
			]
				|> add_frame({ width: props.width, height: props.height, squeeze: Standard }),
			[content],
		)

	## The handler receives `True` on entry and `False` when the pointer leaves
	## the wrapped element or the window.
	HoverProps(ctx) := { on_hover : HandlerOf(ctx, Bool) }

	## `content`, hearing the pointer: `on_hover` receives `True` when the
	## pointer enters it and `False` when it leaves it or the window. Hovers
	## nest: an outer one stays entered while the pointer is over an inner
	## one. It adds no view: `content` keeps its place and its frame.
	## `Ui.hover({ on_hover: Engine.handle(|inside| [cells.hot.set(inside)]) }, Ui.box_s(look, Ui.text("Hover me", {})))`.
	hover : HoverProps(ctx), Elem(ctx) -> Elem(ctx)
	hover = |props, content|
		Engine.element(
			"ui-hover",
			[Engine.on("hover", props.on_hover.from_payload_by(Engine.const({}), |_, word| word == "enter"))],
			[content],
		)

	## Adds supplemental help to `content` without changing its view or frame.
	## AppKit chooses where and when to show it. VoiceOver reads it as help.
	## Empty text clears the help.
	tooltip : Signal(ctx, Str), Elem(ctx) -> Elem(ctx)
	tooltip = |help, content|
		Engine.element("ui-tooltip", [Engine.attr_s("text", help)], [content])

	## The preferred edge of the anchor. AppKit can choose a different
	## edge when the popover would not fit there.
	PopoverEdge : [Above, Below, Leading, Trailing]

	## Whether to present the popover beside its anchor.
	PopoverPresentation : [Presented, Dismissed]

	## Controlled presentation, a dismissal handler, accessible label,
	## preferred edge, and content built only while presented.
	PopoverProps(ctx) := {
		presentation : Signal(ctx, PopoverPresentation),
		on_dismiss : HandlerOf(ctx, {}),
		label : Signal(ctx, Str),
		content : () -> Elem(ctx),
		edge : PopoverEdge ?? Below,
		background : PaneBackground ?? Standard,
	}

	## Wrap an anchor with a popover the app opens and closes through
	## `presentation`. `background` colours all of it, with its edges and its arrow. Escape or a click outside calls `on_dismiss`. Set
	## the signal to `Dismissed` to close and dispose of its content.
	popover : PopoverProps(ctx), Elem(ctx) -> Elem(ctx)
	popover = |props, anchor|
		Engine.element(
			"ui-popover",
			[
				Engine.attr_s("presentation", props.presentation.map(popover_presentation_word)),
				Engine.attr_s("label", props.label),
				Engine.on("dismiss", props.on_dismiss.from_payload_by(Engine.const({}), |_, _| {})),
			]
				|> add_set("edge", popover_edge_word(props.edge), usual.popover_edge)
				|> add_set("background", pane_background_word(props.background), usual.pane_background),
			[
				Engine.element("ui-popover-anchor", [], [anchor]),
				Engine.when(props.presentation.map(|state| state == Presented), props.content, || empty()),
			],
		)

	# --- Drawing ---

	## A point of a surface's scene, in its `space`'s units.
	Point : { x : F64, y : F64 }

	## A rectangle measured from its top-left corner, with position and size
	## expressed in the surface's coordinate space.
	Area : { x : F64, y : F64, width : F64, height : F64 }

	## A number in a scene: a constant, the latest scalar of the native
	## source named `source` (`Source`), or the value at `index` (from 0) of
	## its latest series (`Element`), as `offset + scale * value`. A source
	## that is not registered, or has nothing yet, and an index past the end
	## of the series, count as 0, so the number is `offset`.
	Number : [
		Value(F64),
		Source({ source : Str, scale : F64, offset : F64 }),
		Element({ source : Str, index : U64, scale : F64, offset : F64 }),
	]

	## One step of a `Path`, from where the last one ended.
	Segment : [MoveTo(Point), LineTo(Point), QuadTo(Point, Point), CurveTo(Point, Point, Point), Close]

	## A shape. `Wave`, `Ring` and `Bars` draw the latest series of the
	## native source named `source`: each value `v` counts as
	## `(v - low) / (high - low)`, 0 at `low` and 1 at `high`. `Wave` is a
	## polyline across `area`, its first value at the left edge, its last at
	## the right, 0 on the bottom edge and 1 on the top. `Ring` is a closed
	## polyline around (`x`, `y`), the first value at the top and the rest
	## clockwise, each `radius + depth * t` from the centre. `Bars` divides
	## `area` into one column per value, `gap` apart, each bar rising from the
	## bottom edge to `t` of the height. `Lissajous` plots the series named
	## `across` against the one named `down`, value by value, as a polyline
	## in `area`: `t` of `across` 0 at the left edge and 1 at the right, `t`
	## of `down` 0 at the bottom and 1 at the top (a stereo vectorscope of
	## `audio.left` and `audio.right`, say); it has as many points as the
	## shorter series. A source that is not registered, or has nothing yet,
	## draws nothing.
	Shape : [
		Rect(Area),
		Oval(Area),
		Polyline(List(Point)),
		Polygon(List(Point)),
		Path(List(Segment)),
		Wave({ source : Str, area : Area, low : F64, high : F64 }),
		Ring({ source : Str, x : F64, y : F64, radius : F64, depth : F64, low : F64, high : F64 }),
		Bars({ source : Str, area : Area, low : F64, high : F64, gap : F64 }),
		Lissajous({ across : Str, down : Str, area : Area, low : F64, high : F64 }),
	]

	## How a shape's outline is drawn: its colour and its line width, in the
	## scene's units, with round joins and caps. The width is a `Number`, so
	## a source can drive it; a width below 0 draws as 0, so nothing.
	Pen : { color : Color, width : Number }

	## The part of a text's box that is at its place. A scene is never
	## mirrored, so these are the sides that a person sees.
	TextAnchor : [Center, Top, Bottom, Left, Right, TopLeft, TopRight, BottomLeft, BottomRight]

	## The design of a text in a scene. A scene is a drawing, so it takes no
	## design from a `Ui.font` around it.
	SceneDesign : [Proportional, Rounded, Serif, Monospaced]

	## One line of text in a scene. `anchor` says which part of it is at `at`.
	## `size` is the size of the font and `max_width` the most room it may take,
	## both in the scene's units, so they grow with it. A longer text ends in
	## an ellipsis, and with room for neither it is not drawn. Line breaks, tabs and other control characters are spaces.
	SceneText := {
		text : Str,
		at : Point,
		color : Color ?? Label,
		size : F64 ?? 11,
		weight : Weight ?? Regular,
		design : SceneDesign ?? Proportional,
		digits : Digits ?? Standard,
		anchor : TextAnchor ?? Center,
		max_width : [Unbounded, AtMost(F64)] ?? Unbounded,
	}.{
		is_eq : _
	}

	## One step of a surface's scene, drawn in order, as a canvas draws.
	## `Fill` and `Stroke` draw a shape, and `Text` a line of text; `Translate`, `Rotate` (radians,
	## clockwise), `Scale` and `Matrix` (`x' = a x + c y + tx`, `y' = b x + d y
	## + ty`) move what is drawn after them, and `Opacity` multiplies its
	## opacity; `Save` keeps the current transform and opacity, and the
	## matching `Restore` returns to them.
	Mark : [
		Fill(Shape, Color),
		Stroke(Shape, Pen),
		Text(SceneText),
		Save,
		Restore,
		Translate(Number, Number),
		Rotate(Number),
		Scale(Number, Number),
		Matrix({ a : F64, b : F64, c : F64, d : F64, tx : F64, ty : F64 }),
		Opacity(Number),
	]

	## A scene's units. `Points`: one unit is one point, from the surface's
	## top-left corner, y down. `Fit(area)`: that rectangle of the scene,
	## scaled without distortion to the largest size that fits the surface,
	## and centred in it, so it follows the surface as it resizes. Another
	## `area` pans and zooms, and sends no scene.
	Space : [Points, Fit(Area)]

	## When a surface draws a new frame. `OnDemand`: when its scene, look or
	## size changes, or a source it reads says it changed. `Display`: at
	## every refresh of its display, while it is in a window and not hidden,
	## reading its native sources each time without a turn of the engine; a
	## change of scene, look or size shows from the next refresh. `Ambient`:
	## at up to 30 frames a second, for a picture that is only there for its
	## looks. It stands still, as with `OnDemand`, while the person has Reduce
	## Motion on or the Mac is in Low Power Mode, and then goes on from there.
	Pacing : [OnDemand, Display, Ambient]

	## Each new frame first draws the previous one beneath it (`Trail`), or
	## not. `half_life_ms` is how long the old picture takes to fade to half
	## its opacity; `zoom` is how much it grows each second (1 for none),
	## `turn` how far it turns each second (radians, clockwise), both about
	## the surface's centre, and `shift` how far it moves each second, in
	## points. All four are rates, so a trail lasts as long at any refresh
	## rate.
	Trail : [NoTrail, Trail({ half_life_ms : F64, zoom : F64, turn : F64, shift : Point })]

	## A surface's own GPU shaders, in two stages (docs/ui.adoc, "Shaders").
	## Each is Metal Shading Language source defining one function,
	## `float4 warp(Frame f, Params p)` or `float4 composite(Frame f, Params p)`,
	## and any helpers above it; the host supplies the header (`Frame`,
	## `Params` and the helpers) and the entry point around it.
	##
	## Each frame, `warp` makes the new frame from the previous one (`f.image`)
	## in place of the trail, the scene's marks are drawn over it, and the
	## result is the next frame's `f.image`. `composite` then maps that frame
	## (its `f.image`) to the screen without feeding back. With `composite`
	## alone, the frame under it is the scene over the background (and the
	## trail, if there is one), drawn fresh.
	##
	## `params` name numbers the stages read as `p.NAME` (a `float`): each a
	## `Number`, so a native source can drive it, read once per frame in the
	## host without a turn of the engine. A name is lowercase letters, digits
	## and `_`, not starting with a digit, at most 32 bytes, and there are at
	## most 16.
	##
	## With `OnDemand` pacing the stages run once for each new frame, and
	## `f.time` is the moment it was drawn.
	##
	## Shaders run only with the Metal renderer. Elsewhere the surface draws its marks and its trail, as without them:
	## `on_shader` reports which (`Fallback`).
	Shader : [NoShader, Shaders(ShaderProps)]

	## The source of one stage, or none.
	Stage : [NoStage, Stage(Str)]

	## Name the stages that the surface has, and the numbers that they read.
	## A stage reads each of its `colors` as a `float4`: the red, green and blue light
	## that the colour has in the view's appearance now, and its opacity.
	ShaderProps := { warp : Stage ?? NoStage, composite : Stage ?? NoStage, params : List((Str, Number)) ?? [], colors : List((Str, Color)) ?? [] }

	## The stage whose source failed. `Warp` transforms the previous frame,
	## and `Composite` maps the current frame to the screen.
	ShaderStage : [Warp, Composite]

	## A compile error at the line and column of the stage's own source,
	## counting from 1; 0 for an error outside it (a missing function, too
	## long a source, a bad param name, the GPU stopping a frame).
	ShaderError : { stage : ShaderStage, line : U32, column : U32, message : Str }

	## What a surface's shaders are doing, reported by `on_shader` whenever
	## it changes: none asked for (`NoShader`); both stages compiled and
	## drawing (`Running`); drawing with Core Graphics, so the marks and the
	## trail alone (`Fallback`); or a stage that does not compile (`Failed`),
	## while the surface keeps drawing that stage's last good source, or none.
	ShaderStatus : [NoShader, Running, Fallback, Failed(List(ShaderError))]

	## What the pointer does on a surface with its main button. Places are in the units
	## of the surface's `space`, and a drag can take them outside the surface.
	##
	## After each `Press` comes exactly one `Release`, while the surface is in the page.
	## A press becomes a drag when the pointer is 3 points away from where it began, so a
	## `Click` has no `Drag` before it. `from` is where the press began, `by` is the way
	## since the last `Drag`, and `at` is the pointer now. `Interruption` means that the
	## press could not end by itself, as when the surface was hidden.
	SurfacePointer : [
		Press({ at : Point }),
		Drag({ from : Point, by : Point, at : Point }),
		Release({ at : Point, after : [Click, Drag, Interruption] }),
	]

	## `by` is the way that the picture should go: a positive `y` is down. `Points` come
	## from a trackpad and are in the units of the surface's `space`. `Lines` come from a wheel
	## with notches. `at` is the place under the pointer.
	SurfaceScroll : { by : Point, at : Point, unit : [Points, Lines] }

	## Two fingers make the picture `factor` times as large, about the place under the
	## pointer.
	SurfaceZoom : { factor : F64, at : Point }

	## Where the pointer is while no button is down.
	SurfaceHover : [Outside, Over(Point)]

	## The short name of a drawing and a longer description that can change
	## as the picture changes. `NoDetails` clears an earlier description.
	GraphicDescriptionProps(ctx) := {
		label : Signal(ctx, Str),
		details : Signal(ctx, [NoDetails, Details(Str)]) ?? Engine.const(NoDetails),
	}

	## VoiceOver reads a `Described` surface and skips a `Decorative` one.
	GraphicDescription(ctx) : [Decorative, Described(GraphicDescriptionProps(ctx))]

	## One read-only part of a drawing, in the same coordinate space as its
	## marks. Keep `key` stable so VoiceOver can stay on it as its value changes.
	Region : {
		key : Str,
		label : Str,
		value : [NoValue, Value(Str)],
		area : Area,
	}

	## Encode one line per region for the host. Empty text is a value in
	## its own right and differs from `NoValue`.
	regions_text : List(Region) -> Str
	regions_text = |regions| Str.join_with(regions.map(region_line), "\n")

	## How a drawing surface draws. Only a described surface can have
	## `regions`. Supply up to 1,024 in reading order with distinct, nonempty
	## keys. Give a dense plot a summary in `details` and group related marks.
	## A change of `reset` clears the trail. The trail is also cleared when the
	## surface is first shown and whenever its size or backing scale changes.
	## `shader` adds GPU stages to it (`Shader`), and `on_shader`, when
	## `Handled(handler)`, hears what they are doing (`ShaderStatus`).
	## `on_pointer`, `on_scroll` and `on_zoom` hear the person's hand. Give each
	## thing that they do a button, menu item or shortcut as well, for a person
	## who can't make the gesture. `on_hover` hears where the pointer is. Show nothing there
	## that a person can't reach without it.
	## `on_size` hears how large the surface is, in whole points: once when it has
	## its place, and again when that has changed.
	SurfaceProps(ctx) := {
		description : GraphicDescription(ctx),
		regions : Signal(ctx, List(Region)) ?? Engine.const([]),
		space : Signal(ctx, Space) ?? Engine.const(Points),
		background : Signal(ctx, Color) ?? Engine.const(Clear),
		pacing : Signal(ctx, Pacing) ?? Engine.const(OnDemand),
		trail : Signal(ctx, Trail) ?? Engine.const(NoTrail),
		reset : Signal(ctx, U64) ?? Engine.const(0),
		shader : Signal(ctx, Shader) ?? Engine.const(NoShader),
		on_shader : [Ignored, Handled(HandlerOf(ctx, ShaderStatus))] ?? Ignored,
		on_pointer : [Ignored, Handled(HandlerOf(ctx, SurfacePointer))] ?? Ignored,
		on_scroll : [Ignored, Handled(HandlerOf(ctx, SurfaceScroll))] ?? Ignored,
		on_zoom : [Ignored, Handled(HandlerOf(ctx, SurfaceZoom))] ?? Ignored,
		on_hover : [Ignored, Handled(HandlerOf(ctx, SurfaceHover))] ?? Ignored,
		on_size : [Ignored, Handled(HandlerOf(ctx, Layout.Size))] ?? Ignored,
		width : Length ?? Fill,
		height : Length ?? Fixed(160),
		squeeze : Squeeze ?? Standard,
	}

	## A drawing surface: one native view drawing `scene`, an ordered list of
	## marks, over `background`. A new scene redraws only this view, with no
	## view per shape and no layout pass.
	## `Ui.surface(points.map(|ps| [Stroke(Polyline(ps), { color: Green, width: Value(2) })]), { description: Described({ label: Engine.const("Plot") }) })`.
	surface : Signal(ctx, List(Mark)), SurfaceProps(ctx) -> Elem(ctx)
	surface = |scene, props| {
		var $attrs = [Engine.attr_s("scene", scene.map(scene_text))]
			|> add_set_s("regions", props.regions.map(regions_text), usual.regions)
			|> add_set_s("space", props.space.map(space_word), usual.space)
			|> add_set_s("background", props.background.map(color_word), usual.background)
			|> add_set_s("pacing", props.pacing.map(pacing_word), usual.pacing)
			|> add_set_s("trail", props.trail.map(trail_word), usual.trail)
			|> add_set_s("reset", props.reset.map(|n| n.to_str()), usual.reset)
			|> add_set_s("shader-params", props.shader.map(shader_params_text), usual.shader)
			|> add_set_s("shader-colors", props.shader.map(shader_colors_text), usual.shader)
			|> add_set_s("shader-warp", props.shader.map(|s| shader_source(s, Warp)), usual.shader)
			|> add_set_s("shader-composite", props.shader.map(|s| shader_source(s, Composite)), usual.shader)
			|> add_frame({ width: props.width, height: props.height, squeeze: props.squeeze })
		match props.description {
			Decorative => {
				$attrs = $attrs.append(Engine.attr("label", ""))
			}
			Described(info) => {
				$attrs = $attrs
					.append(Engine.attr_s("label", info.label.map(label_attr_word)))
					.append(
						Engine.attr_s(
							"details",
							info.details.map(
								|detail| match detail {
									NoDetails => ""
									Details(description) => description
								},
							),
						),
					)
			}
		}
		match props.on_shader {
			Ignored => {}
			Handled(handler) => {
				$attrs = $attrs.append(Engine.on("shader", handler.from_payload_by(Engine.const({}), |_, word| shader_status(word))))
			}
		}
		match props.on_pointer {
			Ignored => {}
			Handled(handler) => {
				$attrs = $attrs.append(Engine.on("surface-pointer", handler.from_payload_by(Engine.const({}), |_, words| surface_pointer(words))))
			}
		}
		match props.on_scroll {
			Ignored => {}
			Handled(handler) => {
				$attrs = $attrs.append(Engine.on("surface-scroll", handler.from_payload_by(Engine.const({}), |_, words| surface_scroll(words))))
			}
		}
		match props.on_zoom {
			Ignored => {}
			Handled(handler) => {
				$attrs = $attrs.append(Engine.on("surface-zoom", handler.from_payload_by(Engine.const({}), |_, words| surface_zoom(words))))
			}
		}
		match props.on_hover {
			Ignored => {}
			Handled(handler) => {
				$attrs = $attrs.append(Engine.on("surface-hover", handler.from_payload_by(Engine.const({}), |_, words| surface_hover(words))))
			}
		}
		match props.on_size {
			Ignored => {}
			Handled(handler) => {
				$attrs = $attrs.append(Upstream.on_size(handler))
			}
		}
		Engine.element(
			"ui-surface",
			$attrs,
			[],
		)
	}

	## By default the foreground fills horizontally, sits at the bottom, and
	## is inset 16 points from the background's edges.
	## `sized_by` names the child that gives the overlay its size. `Foreground` makes a
	## background as large as the text on it.
	OverlayProps := {
		sized_by : [Background, Foreground] ?? Background,
		horizontal : HorizontalAlign ?? Fill,
		vertical : [Top, Center, Bottom, Fill] ?? Bottom,
		padding : Insets ?? All(16),
		width : Length ?? Fill,
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## `foreground` over `background`, in its frame: the background (a
	## `surface`, say) fills the overlay and sizes it, and the foreground is
	## an ordinary native view tree, inside `padding`, that wraps, scrolls and
	## reads to VoiceOver as anywhere else, and never draws into a surface's
	## trail. `Ui.overlay({ vertical: Bottom }, plot, Ui.text(line, { overflow: Wrap, width: Fill }))`.
	overlay : OverlayProps, Elem(ctx), Elem(ctx) -> Elem(ctx)
	overlay = |props, background, foreground|
		Engine.element(
			"ui-overlay",
			add_set([], "horizontal", horizontal_align_word(props.horizontal), usual.overlay_across)
				|> add_set("sized-by", if (props.sized_by == Foreground) "foreground" else "background", usual.overlay_size)
				|> add_set(
					"vertical",
					match props.vertical {
						Top => "top"
						Center => "center"
						Bottom => "bottom"
						Fill => "fill"
					},
					usual.overlay_down,
				)
				|> add_set("padding", insets_word(props.padding), usual.overlay_padding)
				|> add_frame({ width: props.width, height: props.height, squeeze: props.squeeze }),
			[background, foreground],
		)

	## Draws a horizontal separator across the available width.
	divider : () -> Elem(ctx)
	divider = || Engine.element("ui-divider", [], [])

	## Takes up extra space along its stack's axis. Multiple spacers in the
	## same stack share that space equally.
	spacer : () -> Elem(ctx)
	spacer = || Engine.element("ui-spacer", [], [])

	## An empty element for a branch of `Engine.when` or `match` that shows
	## nothing. It takes no layout space in a stack.
	## `box`, `overlay`, and `hover` skip it.
	empty : () -> Elem(ctx)
	empty = || Engine.text("")
}

## A status item has a menu or a handler, and says which.
expect {
	words = |content| {
		(_, batch, _) = (ProgramCore.driver(Engine.program(|| Ui.status_item("Watch", { icon: Engine.const(Symbol("stopwatch")) }, content))).init)([])
		Str.from_utf8_lossy(batch)
	}
	menu = words(Menu([Ui.menu_separator()]))
	press = words(Press(Engine.does([])))
	["ui-status-item", "main", "symbol:stopwatch", "Watch", "ui-menu-separator"].all(|word| menu.contains(word))
		and press.contains("click") and !press.contains("ui-menu")
}

## The Dock tile mounts only attributes, with defaults for both signals.
expect {
	(_, defaults, _) = (ProgramCore.driver(Engine.program(|| Ui.dock_tile({}))).init)([])
	(_, custom, _) = (ProgramCore.driver(Engine.program(|| Ui.dock_tile({ badge: Engine.const(Badge("none")), progress: Engine.const(Determinate({ completed: 2, total: 0 })) }))).init)([])
	(_, badge_only, _) = (ProgramCore.driver(Engine.program(|| Ui.dock_tile({ badge: Engine.const(Badge("2")) }))).init)([])
	(_, progress_only, _) = (ProgramCore.driver(Engine.program(|| Ui.dock_tile({ progress: Engine.const(Indeterminate) }))).init)([])
	default_words = Str.from_utf8_lossy(defaults)
	custom_words = Str.from_utf8_lossy(custom)
	badge_words = Str.from_utf8_lossy(badge_only)
	progress_words = Str.from_utf8_lossy(progress_only)
	["ui-dock-tile", "badge", "none", "progress", "idle"].all(|word| default_words.contains(word))
		and ["text:none", "determinate 0 1"].all(|word| custom_words.contains(word))
		and ["text:2", "idle"].all(|word| badge_words.contains(word))
		and ["none", "indeterminate"].all(|word| progress_words.contains(word))
}

## A disclosure keeps the section and body widths independent.
expect {
	(_, commands, _) = (
		ProgramCore.driver(
			Engine.program(
				|| Ui.disclosure(
					{ title: "Details", width: Fixed(300), expanded: Engine.const(Bool.True), on_toggle: Engine.handle(|_| []) },
					|| Ui.text("Body", { width: Fixed(80) }),
				),
			),
		).init
	)([])
	wire = Str.from_utf8_lossy(commands)
	wire.contains("fixed:300") and wire.contains("fixed:80")
}

## An empty element mounts with the same command stream as an empty text node.
expect {
	(_, empty_commands, _) = (ProgramCore.driver(Engine.program(Ui.empty)).init)([])
	(_, text_commands, _) = (ProgramCore.driver(Engine.program(|| Engine.text(""))).init)([])
	empty_commands == text_commands
}

## Validate the actual buttons, including a default role and each bad list shape.
expect {
	ok : Ui.AlertButton(Engine.Root)
	ok = Ui.AlertButton.{ title: "OK", on_press: Engine.handle(|_| []) }
	cancel = Ui.AlertButton.{ title: "Keep", on_press: Engine.handle(|_| []), role: Cancel }
	remove = Ui.AlertButton.{ title: "Delete", on_press: Engine.handle(|_| []), role: Destructive }
	check = |buttons| Ui.validate_alert_buttons(buttons).map_ok(List.len)
	check([ok]) == Ok(1)
		and check([remove, ok, cancel]) == Ok(3)
		and check([]) == Err(EmptyButtons)
		and check([ok, ok, ok, ok]) == Err(TooManyButtons(4))
		and check([cancel, remove, cancel]) == Err(MultipleCancelButtons)
}

## Only the presented branch mounts the native question and its button listener.
expect {
	mount = |state| {
		program = Engine.program(
			|| Ui.alert(
				"Empty the list?",
				{ presentation: Engine.const(state), style: Warning, detail: "This clears the list.", buttons: [{ title: "Keep", role: Cancel, on_press: Engine.handle(|_| []) }] },
			),
		)
		(_, commands, _) = (ProgramCore.driver(program).init)([])
		Str.from_utf8_lossy(commands)
	}
	words = mount(Presented)
	["ui-alert", "Empty the list?", "warning", "This clears the list.", "ui-alert-button", "cancel", "click", "Keep"].all(|word| words.contains(word))
		and !mount(Dismissed).contains("ui-alert")
}

## Only the presented branch mounts the sheet, its label and its cancellation listener.
expect {
	mount = |state| {
		program = Engine.program(
			|| Ui.sheet(
				{ presentation: Engine.const(state), label: "New Contact", on_cancel: Engine.handle(|_| []) },
				Ui.text("Name goes here", {}),
			),
		)
		(_, commands, _) = (ProgramCore.driver(program).init)([])
		Str.from_utf8_lossy(commands)
	}
	words = mount(Presented)
	dismissed = mount(Dismissed)
	["ui-sheet", "label", "New Contact", "cancel", "Name goes here"].all(|word| words.contains(word) and !dismissed.contains(word))
}

# --- Attribute encoding (private) ---

## An element's frame props.
Frame : { width : Ui.Length, height : Ui.Length, squeeze : Ui.Squeeze }

## The look props every button shares.
ButtonLook(ctx) : { enabled : Signal(ctx, Bool), bezel : Ui.Bezel, tint : Ui.Tint, icon : Ui.Icon, title_display : Ui.TitleDisplay, size : Ui.ControlSize, width : Ui.Length, height : Ui.Length, squeeze : Ui.Squeeze, focus_name : Ui.FocusName(ctx) }

## A label that keeps its look sends what differs from the usual look, after
## `attrs`.
add_text_look : List(Engine.Attr(ctx)), Ui.TextProps -> List(Engine.Attr(ctx))
add_text_look = |attrs, p|
	(
		match font_presence(p.font) {
			Absent => attrs
			Present(word) => attrs.append(Engine.attr("font", word))
		}
	)
		|> add_set("text-style", text_style_word(p.style), usual.text_style)
		|> add_set("font-size", font_size_word(p.size), usual.font_size)
		|> add_set("weight", weight_word(p.weight), usual.weight)
		|> add_set("design", design_word(p.design, p.digits), usual.design)
		|> add_set("color", color_word(p.color), usual.color)
		|> add_set("overflow", overflow_word(p.overflow), usual.overflow)
		|> add_set("text-align", text_align_word(p.align), usual.text_align)
		|> add_frame({ width: p.width, height: p.height, squeeze: p.squeeze })

## A label with the usual look has no attribute, and every change that the app
## asked for is sent.
expect {
	varied = Ui.TextProps.{ style: Headline, size: Fixed(16), weight: Bold, digits: Monospaced, color: Red, overflow: Wrap, align: Center, width: Fill, height: Fixed(22), squeeze: Yield }
	add_text_look([], Ui.TextProps.{}).is_empty() and add_text_look([], varied).len() == 10
}

font_presence = |font| match font {
	SystemFont => Absent
	PackagedFont(props) => match Ui.encode_packaged_font(props) {
		Ok(word) => Present(word)
		Err(EmptyAsset) => crash "Ui.text: give the packaged font a path inside assets/."
		Err(EmptyFamily) => crash "Ui.text: give the packaged font a family name."
		Err(InvalidFontFieldCharacter) => crash "Ui.text: a packaged font path or family cannot contain CR, LF or NUL."
		Err(PathTraversal) => crash "Ui.text: a packaged font path cannot contain a .. segment."
	}
}

announce_attrs : Signal(ctx, Ui.AnnouncementEvent) -> List(Engine.Attr(ctx))
announce_attrs = |event|
	[
		Engine.attr_s("seq", event.map(|e| e.seq.to_str())),
		Engine.attr_s("text", event.map(|e| e.text)),
		Engine.attr_s("politeness", event.map(|e| politeness_word(e.politeness))),
	]

## An announcement setting as its wire word.
announcement_word : Ui.Announcement -> Str
announcement_word = |level| match level {
	Quiet => "quiet"
	Polite => "polite"
	Assertive => "assertive"
}

## A politeness level as its wire word.
politeness_word : Ui.Politeness -> Str
politeness_word = |level| match level {
	Polite => "polite"
	Assertive => "assertive"
}

## Status text uses one of three announcement words.
expect [Quiet, Polite, Assertive].map(announcement_word) == ["quiet", "polite", "assertive"]

## Event announcements use either the polite or assertive priority.
expect [Polite, Assertive].map(politeness_word) == ["polite", "assertive"]

## A one-off announcement emits its sequence, message and politeness attributes.
expect (announce_attrs(Engine.const({ seq: 1, text: "Saved" }))).len() == 3

## The attributes of the builders that take their props as one signal: the names
## and, in their order, what each sends. They are values of the module, so a view
## doesn't make them again.
stack_names : List(Engine.AttrName)
stack_names = ["spacing", "padding", "align", "distribution", "width", "height", "squeeze"]

vstack_values : Ui.VStackProps -> List([Absent, Present(Str)])
vstack_values = |p| [
	Present(p.spacing.to_str()),
	Present(insets_word(p.padding)),
	Present(horizontal_align_word(p.align)),
	Present(distribution_word(p.distribution)),
	Present(length_word(p.width)),
	Present(length_word(p.height)),
	Present(squeeze_word(p.squeeze)),
]

hstack_values : Ui.HStackProps -> List([Absent, Present(Str)])
hstack_values = |p| [
	Present(p.spacing.to_str()),
	Present(insets_word(p.padding)),
	Present(vertical_align_word(p.align)),
	Present(distribution_word(p.distribution)),
	Present(length_word(p.width)),
	Present(length_word(p.height)),
	Present(squeeze_word(p.squeeze)),
]

box_names : List(Engine.AttrName)
box_names = ["fill", "border", "shadow", "opacity", "radius", "padding", "width", "height", "squeeze"]

box_values : Ui.BoxProps -> List([Absent, Present(Str)])
box_values = |p| [
	Present(fill_word(p.fill)),
	Present(border_word(p.border)),
	match p.shadow {
		NoShadow => Absent
		shadow => Present(shadow_word(shadow))
	},
	if (p.opacity == 1) Absent else Present(num(p.opacity)),
	Present(p.radius.to_str()),
	Present(insets_word(p.padding)),
	Present(length_word(p.width)),
	Present(length_word(p.height)),
	Present(squeeze_word(p.squeeze)),
]

image_names : List(Engine.AttrName)
image_names = ["label", "color", "text-style", "scale", "width", "height", "squeeze"]

image_values : Ui.ImageProps -> List([Absent, Present(Str)])
image_values = |p| [
	Present(image_description_word(p.description)),
	Present(symbol_color_word(p.color, p.rendering)),
	Present(text_style_word(p.style)),
	Present(symbol_scale_word(p.scale, p.weight)),
	Present(length_word(p.width)),
	Present(length_word(p.height)),
	Present(squeeze_word(p.squeeze)),
]

asset_image_names : List(Engine.AttrName)
asset_image_names = ["label", "scaling", "width", "height", "squeeze"]

asset_image_values : Ui.AssetImageProps -> List([Absent, Present(Str)])
asset_image_values = |p| [
	Present(image_description_word(p.description)),
	Present(image_scaling_word(p.scaling)),
	Present(length_word(p.width)),
	Present(length_word(p.height)),
	Present(squeeze_word(p.squeeze)),
]

text_names : List(Engine.AttrName)
text_names = ["text-style", "font-size", "weight", "design", "color", "overflow", "text-align", "font", "width", "height", "squeeze"]

text_values : Ui.TextProps -> List([Absent, Present(Str)])
text_values = |p| [
	Present(text_style_word(p.style)),
	Present(font_size_word(p.size)),
	Present(weight_word(p.weight)),
	Present(design_word(p.design, p.digits)),
	Present(color_word(p.color)),
	Present(overflow_word(p.overflow)),
	Present(text_align_word(p.align)),
	font_presence(p.font),
	Present(length_word(p.width)),
	Present(length_word(p.height)),
	Present(squeeze_word(p.squeeze)),
]

## What the host takes for an attribute that a view doesn't have. Each is the
## default of docs/ui.adoc, and the screen "Defaults" of tests/apps/builders
## holds the host to it.
usual = {
	pane_opening: "shown",
	pane_background: "standard",
	length: "auto",
	squeeze: "standard",
	spacing: "8",
	padding: "0 0 0 0",
	align_down: "leading",
	align_across: "center",
	line_align: "top",
	distribution: "gravity",
	grid_columns: "auto-fill:220",
	form_columns: "trailing leading",
	baseline: "first-baseline",
	box_fill: "control-background",
	border: "none",
	shadow: "none",
	opacity: "1",
	box_radius: "8",
	box_padding: "12 12 12 12",
	drop_radius: "10",
	drop_padding: "16 16 16 16",
	drop_outline: "always",
	overlay_across: "fill",
	overlay_size: "background",
	overlay_down: "bottom",
	overlay_padding: "16 16 16 16",
	split_axis: "side-by-side",
	divider: "thin",
	opening_primary: "260",
	min_primary: "140",
	min_secondary: "180",
	collapse: "expanded",
	scroll_axis: "vertical",
	scroll_width: "320",
	scroll_height: "240",
	list_height: "320",
	area_border: "bezel",
	selection_shape: "automatic",
	grid: "none none",
	min_row_height: "16",
	list_background: "control-background",
	text_background: "text-background",
	filter: "",
	sort: "none",
	row_kind: "item",
	text_style: "body",
	font_size: "standard",
	weight: "standard",
	design: "inherited",
	color: "label",
	overflow: "truncate-tail",
	text_align: "natural",
	editing: "editable",
	announcement: "polite",
	description: "",
	symbol_scale: "medium",
	scaling: "fit",
	enabled: "true",
	size: "regular",
	role: "normal",
	button_bezel: "push",
	tint: "standard",
	substitutions: "system",
	icon: "none",
	title_display: "visible",
	placeholder: "",
	value_of: "",
	spoken: "",
	ticks: "none",
	field_bezel: "square",
	token_style: "standard",
	field_border: "bezel",
	field_background: "clear",
	placement: "leading",
	step: "1",
	stepper_ends: "stops",
	level_style: "continuous",
	limit: "none",
	well_style: "standard",
	picker_style: "field-and-stepper",
	precision: "minutes",
	direction: "vertical",
	toolbar_style: "automatic",
	toolbar_display: "standard",
	alert_style: "informational",
	detail: "",
	popover_edge: "below",
	regions: "",
	space: "points",
	background: "clear",
	pacing: "on-demand",
	trail: "none",
	reset: "0",
	shader: "",
}

pane_background_word : Ui.PaneBackground -> Str
pane_background_word = |background| match background {
	Standard => "standard"
	Solid(color) => "solid:${color_word(color)}"
}

expect [Standard, Solid(TextBackground), Solid(Adaptive({ light: 0xf1e7d0, dark: 0x211a13 }))].map(pane_background_word) == ["standard", "solid:text-background", "solid:adaptive:f1e7d0:211a13"]

## A window's side pane, or nothing.
side_pane : Str, Ui.SidePane(ctx) -> List(Elem(ctx))
side_pane = |role, pane| match pane {
	NoPane => []
	Pane({ opening, width, background }, content) => {
		attrs =
			[Engine.attr("role", role)]
				|> add_set("opening", ListWords.pane_state_word(opening), usual.pane_opening)
				|> add_set_s("background", background.map(pane_background_word), usual.pane_background)
		limits = match ListWords.pane_widths(width) {
			Ok(Unset) => []
			Ok(Limits({ min, max })) => [Engine.attr("min-width", min), Engine.attr("max-width", max)]
			Err(MinAboveMax) => crash "Ui.panes: the min width of the ${role} is above its max width"
		}
		[Engine.element("ui-pane", attrs.concat(limits), [content])]
	}
}

## Add an attribute unless its word is the usual one.
add_set : List(Engine.Attr(ctx)), Engine.AttrName, Str, Str -> List(Engine.Attr(ctx))
add_set = |attrs, name, word, usual_word| if (word == usual_word) attrs else attrs.append(Engine.attr(name, word))

## The same for a word that can follow state. One that varies is always sent,
## because it can become the usual word again.
add_set_s : List(Engine.Attr(ctx)), Engine.AttrName, Signal(ctx, Str), Str -> List(Engine.Attr(ctx))
add_set_s = |attrs, name, words, usual_word| match EngineHost.constant_value(words) {
	Ok(word) => add_set(attrs, name, word, usual_word)
	Err(Varies) => attrs.append(Engine.attr_s(name, words))
}

## Add what lays the children of a stack out, except how they align.
add_stack : List(Engine.Attr(ctx)), U32, Ui.Insets, Ui.Distribution -> List(Engine.Attr(ctx))
add_stack = |attrs, spacing, padding, distribution|
	add_set(attrs, "spacing", spacing.to_str(), usual.spacing)
		|> add_set("padding", insets_word(padding), usual.padding)
		|> add_set("distribution", distribution_word(distribution), usual.distribution)

## Add whether a control takes input, and its size.
add_control : List(Engine.Attr(ctx)), Signal(ctx, Bool), Ui.ControlSize -> List(Engine.Attr(ctx))
add_control = |attrs, enabled, size|
	add_set_s(attrs, "enabled", enabled.map(bool_word), usual.enabled)
		|> add_set("size", control_size_word(size), usual.size)

## Add the frame of a list, an outline or tiles.
add_opening : List(Engine.Attr(ctx)), U32, Ui.Length, Ui.Length -> List(Engine.Attr(ctx))
add_opening = |attrs, opening_height, width, height|
	add_set(attrs, "opening-height", opening_height.to_str(), usual.list_height)
		|> add_frame({ width, height, squeeze: Standard })

## Add the frame that AppKit draws around a scrolling area, and what is behind its content.
add_area : List(Engine.Attr(ctx)), Ui.AreaBorder, Ui.Color, Str -> List(Engine.Attr(ctx))
add_area = |attrs, border, background, usual_background|
	add_set(attrs, "border", ListWords.area_border_word(border), usual.area_border)
		|> add_set("background", color_word(background), usual_background)

## Add a frame whose lengths are fixed values.
add_frame : List(Engine.Attr(ctx)), Frame -> List(Engine.Attr(ctx))
add_frame = |attrs, frame|
	add_set(attrs, "width", length_word(frame.width), usual.length)
		|> add_set("height", length_word(frame.height), usual.length)
		|> add_set("squeeze", squeeze_word(frame.squeeze), usual.squeeze)

## Controls with native sizes omit frame attributes when the label is hidden.
LabelFrame : [NaturalFrame, Framed(Frame)]

## A control that can show its label beside it.
Labeled(ctx) : { tag : Engine.Tag, label : Signal(ctx, Str), size : Ui.ControlSize, placement : Ui.LabelPlacement, enabled : Signal(ctx, Bool), frame : LabelFrame, focus_name : Ui.FocusName(ctx) }

## The attributes that every labeled control starts with, with room for `more`
## that are always sent. A hidden label names the control, which keeps its own
## frame. Beside a visible one the stack has the requested frame, and the control
## fills it.
control_attrs : Labeled(ctx), U64 -> List(Engine.Attr(ctx))
control_attrs = |labeled, more| {
	named = add_focus(List.with_capacity(more + 3), labeled.focus_name)
	match labeled.placement {
		Hidden => {
			with_label = named.append(Engine.attr_s("label", labeled.label.map(Ui.label_attr_word)))
			match labeled.frame {
				NaturalFrame => with_label
				Framed(frame) => add_frame(with_label, frame)
			}
		}
		_ => {
			height = match labeled.frame {
				Framed(frame) if labeled.tag == "ui-text-area" and frame.height != Auto => Fill
				_ => Auto
			}
			add_frame(named, { width: Fill, height, squeeze: Standard })
		}
	}
}

## The title beside a control, in the font of the control's size. It fades with the control.
control_title : Signal(ctx, Str), Signal(ctx, Bool), Ui.ControlSize -> Elem(ctx)
control_title = |title, enabled, size| Engine.element("ui-text", add_control([], enabled, size), [Engine.text_s(title)])

## Draw the control, inside a stack with its label if the label is visible.
wrap_labeled : Labeled(ctx), List(Engine.Attr(ctx)) -> Elem(ctx)
wrap_labeled = |labeled, attrs| {
	drawn = Engine.element(labeled.tag, attrs, [])
	match labeled.placement {
		Hidden => drawn
		placement => {
			frame = match labeled.frame {
				NaturalFrame => { width: Auto, height: Auto, squeeze: Standard }
				Framed(given) => given
			}
			Engine.element(
				"ui-labeled",
				add_set([], "placement", if (placement == Above) "above" else "leading", usual.placement) |> add_frame(frame),
				[control_title(labeled.label.map(Ui.label_attr_word), labeled.enabled, labeled.size), drawn],
			)
		}
	}
}

## The table used by tests/apps/packages stores dates without a text conversion.
expect {
	day = GregorianDate.parse("2024-02-29")?
	table = Engine.Table.empty({}).insert(1.U64, day)
	table.fold(Bool.False, |_, _, value| value == day)
}

## Empty and whitespace-only labels are unnamed, and a nonblank name keeps every character.
expect ["", " ", "\t\r\n", "\u(00A0)", "\u(200E)", "\u(200F)"].all(|raw| Ui.accessible_label(raw) == Unnamed)
	and ["  音量 🎵  ", "\u(200B)"].all(|raw| Ui.accessible_label(raw) == Named(raw))

## Send an empty word to clear an old label. Send a nonblank label verbatim.
expect ["", " \t", "\u(200E)\u(200F)", "  音量 🎵  ", "\u(200B)"].map(Ui.label_attr_word) == ["", "", "", "  音量 🎵  ", "\u(200B)"]

## Hidden emits only the native control and its normalized label attribute.
expect {
	commands = sample_label_commands(Hidden)
	commands.contains("ui-text-area") and commands.contains("label\u(0001)") and commands.contains("Memo")
		and !commands.contains("ui-labeled") and !commands.contains("placement")
}

## Visible placements put the text before the control and move its frame onto
## the wrapper. The constrained text area fills the wrapper on both axes.
expect [(Above, Bool.True), (Leading, Bool.False)].all(
	|(placement, is_sent)| {
		commands = sample_label_commands(placement)
		match commands.split_on("ui-text-area") {
			[wrapper, control] => {
				wrapper.contains("ui-labeled")
					and wrapper.contains("above") == is_sent
					and wrapper.contains("fixed:280")
					and wrapper.contains("fixed:100")
					and wrapper.contains("Memo")
					and !control.contains("fixed:")
					and !control.contains("label\u(0001)")
					and control.contains(Str.from_utf8_lossy(ServiceWire.put_str(ServiceWire.put_str([], "height").append(1), "fill")))
					and control.contains(Str.from_utf8_lossy(ServiceWire.put_str(ServiceWire.put_str([], "width").append(1), "fill")))
			}
			_ => Bool.False
		}
	},
)

## The title beside a small control is small too, and a regular size is not sent.
expect small_words(Small) == 3 and small_words(Regular) == 1

small_words : Ui.ControlSize -> U64
small_words = |size| {
	program = Engine.program(
		|| Ui.toggle_switch("Snap", { checked: Engine.const(Bool.True), size, label_placement: Leading, on_change: Engine.does([]) }),
	)
	(_, commands, _) = (ProgramCore.driver(program).init)([])
	Str.from_utf8_lossy(commands).split_on("small").len()
}

sample_label_commands : Ui.LabelPlacement -> Str
sample_label_commands = |label_placement| {
	program = Engine.program(
		|| Ui.text_area("", { label: "Memo", label_placement, width: Fixed(280), height: Fixed(100), on_input: Engine.does([]) }),
	)
	(_, commands, _) = (ProgramCore.driver(program).init)([])
	Str.from_utf8_lossy(commands)
}

## All nine control builders send their name, including the tab bar inside Ui.tabs.
expect {
	names = ["Draft field", "Notes area", "Level slider", "Theme menu", "Playback mode", "Settings tabs", "Upload progress", "Import activity", "Contacts list"]
	program = Engine.program(
		|| Engine.state(
			{},
			|state| Ui.vstack(
				{},
				[
					Ui.text_field("", { label: "Draft field", placeholder: "", on_input: state.update(|_| {}) }),
					Ui.text_area("", { label: "Notes area", on_input: state.update(|_| {}) }),
					Ui.slider(Engine.const(0), { label: "Level slider", value_of: "", spoken: "", range: Engine.const({ min: 0, max: 1 }), on_input: state.update(|_| {}) }),
					Ui.dropdown("Light", { label: "Theme menu", choices: Engine.const(Ui.choices(["Light"])), on_change: state.update(|_| {}) }),
					Ui.segmented("Normal", { label: "Playback mode", choices: Engine.const(Ui.choices(["Normal"])), on_change: state.update(|_| {}) }),
					Ui.tabs("General", { label: "Settings tabs", choices: Ui.choices(["General"]), on_change: state.update(|_| {}), page: |_| Ui.empty() }),
					Ui.progress_bar(Engine.const(Idle), { label: "Upload progress" }),
					Ui.progress_spinner(Engine.const(Indeterminate), { label: "Import activity" }),
					Ui.list({ label: "Contacts list" }, Ui.empty()),
				],
			),
		),
	)
	(_, commands, _) = (ProgramCore.driver(program).init)([])
	words = Str.from_utf8_lossy(commands)
	# ATTR stores a length-prefixed local name, a presence byte, and a length-prefixed value.
	names.all(
		|name| {
			attribute = ServiceWire.put_str(ServiceWire.put_str([], "label").append(1), name)
			words.contains(Str.from_utf8_lossy(attribute))
		},
	)
}

## Every title beside a control says when its control can't be used, and one that can sends nothing.
expect {
	day = GregorianDate.parse("2024-02-29")?
	time = ClockTime.parse("09:15")?
	[(Bool.True, 0), (Bool.False, 2)].all(
		|(is_enabled, sent)| {
			enabled = Engine.const(is_enabled)
			on_input = Engine.does([])
			range = Engine.const({ min: 0, max: 1 })
			choices = Engine.const(Ui.choices(["One"]))
			views = [
				Ui.text_field("", { label: "Off", placeholder: "", label_placement: Leading, enabled, on_input }),
				Ui.caret_field(Engine.const({ text: "", selection: { start: 0, end: 0 } }), { label: "Off", placeholder: "", label_placement: Leading, enabled, on_edit: Engine.does([]), on_select: Engine.does([]) }),
				Ui.secure_field("", { label: "Off", placeholder: "", label_placement: Leading, enabled, on_input }),
				Ui.search_field("", { label: "Off", placeholder: "", label_placement: Leading, enabled, on_input }),
				Ui.combo_box("", { label: "Off", placeholder: "", label_placement: Leading, enabled, on_input, suggestions: Engine.const([]) }),
				Ui.token_field(Engine.const([]), { label: "Off", placeholder: "", label_placement: Leading, enabled, on_change: Engine.does([]) }),
				Ui.text_area("", { label: "Off", label_placement: Leading, enabled, on_input }),
				Ui.toggle_switch("Off", { checked: Engine.const(Bool.True), label_placement: Leading, enabled, on_change: Engine.does([]) }),
				Ui.slider(Engine.const(0), { label: "Off", value_of: "", spoken: "", label_placement: Leading, enabled, range, on_input: Engine.does([]) }),
				Ui.stepper(Engine.const(0), { label: "Off", label_placement: Leading, enabled, range, on_change: Engine.does([]) }),
				Ui.level_indicator(Engine.const(0), { label: "Off", label_placement: Leading, enabled, range }),
				Ui.color_well(Engine.const(0), { label: "Off", label_placement: Leading, enabled, on_change: Engine.does([]) }),
				Ui.date_picker(Engine.const(day), { label: "Off", label_placement: Leading, enabled, on_change: Engine.does([]) }),
				Ui.time_picker(Engine.const(time), { label: "Off", label_placement: Leading, enabled, on_change: Engine.does([]) }),
				Ui.dropdown("One", { label: "Off", label_placement: Leading, enabled, choices, on_change: on_input }),
				Ui.segmented("One", { label: "Off", label_placement: Leading, enabled, choices, on_change: on_input }),
				Ui.radio_group("One", { label: "Off", label_placement: Leading, enabled, choices, on_change: on_input }),
				Ui.disclosure({ title: "Off", expanded: Engine.const(Bool.False), enabled, on_toggle: Engine.does([]) }, || Ui.empty()),
			]
			views.all(
				|view| {
					(_, commands, _) = (ProgramCore.driver(Engine.program(|| view)).init)([])
					Str.from_utf8_lossy(commands).split_on("enabled").len() == sent + 1
				},
			)
		},
	)
}

## Name the element for focus, if the app gave it a name. The host sees the name
## too, and passes the focus to the next control that has it.
add_focus : List(Engine.Attr(ctx)), Ui.FocusName(ctx) -> List(Engine.Attr(ctx))
add_focus = |attrs, focus_name| match focus_name {
	Unnamed => attrs
	Named(name) => attrs.append(Engine.ref_s(name)).append(Engine.attr_s("focus-name", name))
}

## Listen for an event only when the app handles it.
add_handler : List(Engine.Attr(ctx)), Engine.EventType, [Ignored, Handled(Handler(ctx))] -> List(Engine.Attr(ctx))
add_handler = |attrs, event, handled| match handled {
	Ignored => attrs
	Handled(handler) => attrs.append(Engine.on(event, handler))
}

## Unnamed controls carry no reference attribute.
expect (add_focus([], Unnamed)).is_empty()

## A named control carries a reference and its name, including a signal name.
expect (add_focus([], Named(Engine.const("draft")))).len() == 2

## Each named builder registers its own native element for focus. The engine
## emits one REF per name at the end of mount, in command order.
expect {
	names = ["button", "link", "submit", "field", "secure", "search", "combo", "area", "check", "disclosure", "slider", "dropdown", "segments", "tabs", "files", "list", "split"]
	program = ProgramCore.program(
		|| Engine.state(
			{},
			|state| {
				changes = Engine.watch(Engine.const({}), |_| names.map(|name| Engine.command(Focus(name))), Engine.ignore({}))
				Ui.vstack(
					{},
					[
						Ui.button("Button", { on_press: state.update(|_| {}), focus_name: Named("button") }),
						Ui.link("Link", { on_press: state.update(|_| {}), focus_name: Named("link") }),
						Ui.submit_button("Submit", { focus_name: Named("submit") }),
						Ui.text_field("", { label: "Draft", placeholder: "", on_input: state.update(|_| {}), focus_name: Named("field") }),
						Ui.secure_field("", { label: "Password", placeholder: "", on_input: state.update(|_| {}), focus_name: Named("secure") }),
						Ui.search_field("", { label: "Search", placeholder: "", on_input: state.update(|_| {}), focus_name: Named("search") }),
						Ui.combo_box("", { label: "City", placeholder: "", suggestions: Engine.const([]), on_input: state.update(|_| {}), focus_name: Named("combo") }),
						Ui.text_area("", { label: "Notes", on_input: state.update(|_| {}), focus_name: Named("area") }),
						Ui.checkbox("Check", { checked: Engine.const(Bool.False), on_change: state.update(|_| {}), focus_name: Named("check") }),
						Ui.disclosure({ title: "Disclosure", expanded: Engine.const(Bool.False), on_toggle: state.update(|_| {}), focus_name: Named("disclosure") }, || Ui.empty()),
						Ui.slider(Engine.const(0), { label: "Level", value_of: "", spoken: "", range: Engine.const({ min: 0, max: 1 }), on_input: state.update(|_| {}), focus_name: Named("slider") }),
						Ui.dropdown("One", { label: "Choice", choices: Engine.const(Ui.choices(["One"])), on_change: state.update(|_| {}), focus_name: Named("dropdown") }),
						Ui.segmented("One", { label: "Mode", choices: Engine.const(Ui.choices(["One"])), on_change: state.update(|_| {}), focus_name: Named("segments") }),
						Ui.tabs("One", { label: "Page", choices: Ui.choices(["One"]), on_change: state.update(|_| {}), focus_name: Named("tabs"), page: |_| Ui.empty() }),
						Ui.file_button("Open", { on_files: state.update(|_| {}), focus_name: Named("files") }),
						Ui.list({ label: "Items", focus_name: Named("list") }, Ui.empty()),
						Ui.split({ focus_name: Named("split") }, { primary: Ui.empty(), secondary: Ui.empty() }),
						changes,
					],
				)
			},
		),
	)
	(_, commands, _) = (ProgramCore.driver(program).init)([])
	refs = commands.take_last(names.len() * 6)
	names.map_with_index(|_, index| refs.sublist({ start: index * 6, len: 2 })) == names.map(|_| [18, 1])
}

## Add the look of a horizontal stack or a row to `attrs`.
horizontal_attrs : Ui.HStackProps, List(Engine.Attr(ctx)) -> List(Engine.Attr(ctx))
horizontal_attrs = |props, attrs|
	add_stack(attrs, props.spacing, props.padding, props.distribution)
		|> add_set("align", vertical_align_word(props.align), usual.align_across)
		|> add_frame({ width: props.width, height: props.height, squeeze: props.squeeze })

## What every button sends, with its role and `own`, which says what it does.
button_attrs : Str, Engine.Attr(ctx), ButtonLook(ctx) -> List(Engine.Attr(ctx))
button_attrs = |role, own, props|
	[own]
		|> add_set("role", role, usual.role)
		|> add_set_s("enabled", props.enabled.map(bool_word), usual.enabled)
		|> add_set("bezel", bezel_word(props.bezel), usual.button_bezel)
		|> add_set("tint", tint_word(props.tint), usual.tint)
		|> add_set("icon", icon_word(props.icon), usual.icon)
		|> add_set("title-display", title_display_word(props.title_display), usual.title_display)
		|> add_set("size", control_size_word(props.size), usual.size)
		|> add_frame({ width: props.width, height: props.height, squeeze: props.squeeze })
		|> add_focus(props.focus_name)

FieldLook(ctx) : { focus_name : Ui.FocusName(ctx), label : Signal(ctx, Str), label_placement : Ui.LabelPlacement, on_input : Handler(ctx), placeholder : Signal(ctx, Str), border : Ui.FieldBorder, tint : Ui.Tint, substitutions : Ui.Substitutions, enabled : Signal(ctx, Bool), size : Ui.ControlSize, width : Ui.Length, squeeze : Ui.Squeeze }

## The text of a field and the edits the user makes to it, as one pair, so
## that text stored as it was typed is not sent back to the field.
edited_text : Signal(ctx, Str), Handler(ctx) -> Engine.Attr(ctx)
edited_text = |value, on_input| Engine.attr_edited({ name: "value", value, event: "input", shown: |sent| sent, on_edit: on_input })

labelled_field : Engine.Tag, Signal(ctx, Str), FieldLook(ctx), [NoSuggestions, Suggesting(Signal(ctx, List(Str)))] -> Elem(ctx)
labelled_field = |name, value, props, suggestions| {
	labeled = { tag: name, label: props.label, size: props.size, placement: props.label_placement, enabled: props.enabled, frame: Framed({ width: props.width, height: Auto, squeeze: props.squeeze }), focus_name: props.focus_name }
	attrs = control_attrs(labeled, 1)
		.append(edited_text(value, props.on_input))
		|> add_set_s("placeholder", props.placeholder, usual.placeholder)
		|> add_field_border(props.border)
		|> add_set("tint", tint_word(props.tint), usual.tint)
		|> add_set("substitutions", substitutions_word(props.substitutions, Inherited), usual.substitutions)
		|> add_control(props.enabled, props.size)
	wrap_labeled(
		labeled,
		match suggestions {
			NoSuggestions => attrs
			Suggesting(words) => attrs.append(Engine.attr_s("suggestions", words.map(UiWords.lines)))
		},
	)
}

## Add the frame of a field, and its colours when it has none.
add_field_border : List(Engine.Attr(ctx)), Ui.FieldBorder -> List(Engine.Attr(ctx))
add_field_border = |attrs, border| match border {
	Bezel => attrs
	NoBorder({ color, background }) =>
		attrs
			|> add_set("border", "none", usual.field_border)
			|> add_set("color", color_word(color), usual.color)
			|> add_set("background", color_word(background), usual.field_background)
}

token_style_word : Ui.TokenStyle -> Str
token_style_word = |style| match style {
	Standard => "standard"
	Squared => "squared"
	PlainSquared => "plain-squared"
}

expect [Standard, Squared, PlainSquared].map(token_style_word) == ["standard", "squared", "plain-squared"]

date_limit_word : Ui.DateLimit -> Str
date_limit_word = |limit| match limit {
	NoLimit => "none"
	Limit(date) => date.to_text()
}

ChoiceLook(ctx) : {
	choices : Signal(ctx, List(Ui.Choice)),
	on_change : Handler(ctx),
	enabled : Signal(ctx, Bool),
	size : Ui.ControlSize,
}

## What a control with choices sends, with room for one attribute of its own.
## The host finds the choice for the key, and answers with the key of a pick.
choice_attrs : Labeled(ctx), Signal(ctx, Str), ChoiceLook(ctx) -> List(Engine.Attr(ctx))
choice_attrs = |labeled, selected, props|
	control_attrs(labeled, 3)
		.append(Engine.attr_s("choices", props.choices.map(UiWords.choice_lines)))
		.append(Engine.attr_s("value", selected))
		.append(Engine.on("change", props.on_change))
		|> add_control(props.enabled, props.size)

pictures_word : [Skip, Take] -> Str
pictures_word = |pictures| match pictures {
	Skip => "skip"
	Take => "take"
}

drop_outline_word : Ui.DropOutline -> Str
drop_outline_word = |outline| match outline {
	Always => "always"
	WhileDragging => "while-dragging"
}

folders_word : [Refuse, Take] -> Str
folders_word = |folders| match folders {
	Refuse => "refuse"
	Take => "take"
}

bool_word : Bool -> Str
bool_word = |on| if (on) "true" else "false"

length_word : Ui.Length -> Str
length_word = |length|
	match length {
		Auto => "auto"
		Fill => "fill"
		FillAtLeast(points) => "fill-at-least:${points.to_str()}"
		FillAtMost(points) => "fill-at-most:${points.to_str()}"
		Fixed(points) => "fixed:${points.to_str()}"
		AtLeast(points) => "at-least:${points.to_str()}"
		AtMost(points) => "at-most:${points.to_str()}"
		Between({ min, max }) => "between:${min.to_str()}:${max.to_str()}"
	}

squeeze_word : Ui.Squeeze -> Str
squeeze_word = |squeeze|
	match squeeze {
		Standard => "standard"
		Yield => "yield"
		Resist => "resist"
	}

## Top, leading, bottom and trailing, in points.
insets_word : Ui.Insets -> Str
insets_word = |insets| {
	word = |top, leading, bottom, trailing| Str.join_with([top.to_str(), leading.to_str(), bottom.to_str(), trailing.to_str()], " ")
	match insets {
		Zero => "0 0 0 0"
		All(points) => word(points, points, points, points)
		Axes({ horizontal, vertical }) => word(vertical, horizontal, vertical, horizontal)
		Each({ top, leading, bottom, trailing }) => word(top, leading, bottom, trailing)
	}
}

horizontal_align_word : Ui.HorizontalAlign -> Str
horizontal_align_word = |align|
	match align {
		Leading => "leading"
		Center => "center"
		Trailing => "trailing"
		Fill => "fill"
	}

vertical_align_word : Ui.VerticalAlign -> Str
vertical_align_word = |align|
	match align {
		Top => "top"
		Center => "center"
		Bottom => "bottom"
		FirstBaseline => "first-baseline"
		Fill => "fill"
	}

distribution_word : Ui.Distribution -> Str
distribution_word = |distribution|
	match distribution {
		Gravity => "gravity"
		Fill => "fill"
		FillEqually => "fill-equally"
		FillProportionally => "fill-proportionally"
		EqualSpacing => "equal-spacing"
		EqualCentering => "equal-centering"
	}

text_style_word : Ui.TextStyle -> Str
text_style_word = |style|
	match style {
		LargeTitle => "large-title"
		Title1 => "title1"
		Title2 => "title2"
		Title3 => "title3"
		Headline => "headline"
		Subheadline => "subheadline"
		Body => "body"
		Callout => "callout"
		Footnote => "footnote"
		Caption1 => "caption1"
		Caption2 => "caption2"
	}

font_size_word : Ui.FontSize -> Str
font_size_word = |size|
	match size {
		Standard => "standard"
		Fixed(points) => points.to_str()
	}

weight_word : Ui.Weight -> Str
weight_word = |weight|
	match weight {
		Standard => "standard"
		Light => "light"
		Regular => "regular"
		Medium => "medium"
		Semibold => "semibold"
		Bold => "bold"
		Heavy => "heavy"
	}

## The design and its digits are one word, because together they name one font.
design_word : Ui.Design, Ui.Digits -> Str
design_word = |design, digits|
	match (design, digits) {
		(Inherited, Standard) => "inherited"
		(Inherited, Monospaced) => "monospaced-digits"
		(Proportional, Standard) => "proportional"
		(Proportional, Monospaced) => "proportional-monospaced-digits"
		(Rounded, Standard) => "rounded"
		(Rounded, Monospaced) => "rounded-monospaced-digits"
		(Serif, Standard) => "serif"
		(Serif, Monospaced) => "serif-monospaced-digits"
		(Monospaced, _) => "monospaced"
	}

## Every design can keep its digits still, and a monospaced one always does.
expect [Inherited, Proportional, Rounded, Serif, Monospaced].map(|design| [Standard, Monospaced].map(|digits| design_word(design, digits)))
	== [["inherited", "monospaced-digits"], ["proportional", "proportional-monospaced-digits"], ["rounded", "rounded-monospaced-digits"], ["serif", "serif-monospaced-digits"], ["monospaced", "monospaced"]]

overflow_word : Ui.TextOverflow -> Str
overflow_word = |overflow|
	match overflow {
		Clip => "clip"
		TruncateHead => "truncate-head"
		TruncateMiddle => "truncate-middle"
		TruncateTail => "truncate-tail"
		Wrap => "wrap"
		WrapUpTo(lines) => "wrap:${lines.to_str()}"
	}

text_align_word : Ui.TextAlign -> Str
text_align_word = |align|
	match align {
		Natural => "natural"
		Leading => "leading"
		Center => "center"
		Trailing => "trailing"
		Justified => "justified"
	}

tint_word : Ui.Tint -> Str
tint_word = |tint| match tint {
	Standard => "standard"
	Tinted(color) => color_word(color)
}

## A tint is sent only when the app gives one, and then as the word of its colour.
expect [Standard, Tinted(Purple), Tinted(Adaptive({ light: 0x1a3359, dark: 0xbfd9ff }))].map(tint_word) == ["standard", "purple", "adaptive:1a3359:bfd9ff"]

## The design is the view's own. One that comes from a `Ui.font` is a look and says nothing of the text.
substitutions_word : Ui.Substitutions, Ui.Design -> Str
substitutions_word = |substitutions, design| match (substitutions, design) {
	(Off, _) | (Automatic, Monospaced) => "off"
	(System, _) | (Automatic, _) => "system"
}

expect [Automatic, System, Off].map(|choice| [Inherited, Serif, Monospaced].map(|design| substitutions_word(choice, design)))
	== [["system", "system", "off"], ["system", "system", "system"], ["off", "off", "off"]]

color_word : Ui.Color -> Str
color_word = UiWords.encode_color

control_size_word : Ui.ControlSize -> Str
control_size_word = |size|
	match size {
		Mini => "mini"
		Small => "small"
		Regular => "regular"
		Large => "large"
	}

bezel_word : Ui.Bezel -> Str
bezel_word = |bezel|
	match bezel {
		Push => "push"
		FlexiblePush => "flexible-push"
		Toolbar => "toolbar"
		AccessoryBar => "accessory-bar"
		Badge => "badge"
		Circular => "circular"
		SmallSquare => "small-square"
		Borderless => "borderless"
		Help => "help"
		Face({ fill, border, radius, color, pressed }) => {
			held = match pressed {
				Shaded => ""
				Look(look) => ";${face_word(look)}"
			}
			"face;${radius.to_str()};${face_word({ fill, border, color })}${held}"
		}
	}

face_word : { fill : Ui.FaceFill, border : Ui.Border, color : Ui.Color } -> Str
face_word = |{ fill, border, color }| {
	filled = match fill {
		Solid(plain) => color_word(plain)
		Gradient(colors) => fill_word(Gradient(colors))
	}
	"${filled};${border_word(border)};${color_word(color)}"
}

## A help button sends the native help bezel word.
expect bezel_word(Help) == "help"

## A face has its radius and its look, and another look while it is held if the app gives one.
expect bezel_word(Face({ fill: Solid(Pink), radius: 99 })) == "face;99;pink;none;label"
	and bezel_word(Face({ fill: Gradient({ colors: [Blue, Purple] }), border: Line({ color: Red, width: 1 }), pressed: Look({ fill: Solid(Blue), border: NoBorder, color: Yellow }) })) == "face;8;gradient:to-bottom:blue,purple;line:1:red;label;blue;none;yellow"

role_word : Ui.ButtonRole -> Str
role_word = |role|
	match role {
		Normal => "normal"
		Default => "default"
		Cancel => "cancel"
		Destructive => "destructive"
	}

icon_word : Ui.Icon -> Str
icon_word = |icon|
	match icon {
		NoIcon => "none"
		Symbol(name) => "symbol:${name}"
	}

title_display_word : Ui.TitleDisplay -> Str
title_display_word = |display|
	match display {
		Visible => "visible"
		Hidden => "hidden"
	}

border_word : Ui.Border -> Str
border_word = |border|
	match border {
		NoBorder => "none"
		Line({ color, width }) => "line:${width.to_str()}:${color_word(color)}"
		Dashed({ color, width }) => "dashed:${width.to_str()}:${color_word(color)}"
		Sides({ colors: All(color), widths }) => "sides:${insets_word(Each(widths))}:${color_word(color)}"
		Sides({ colors: Each({ top, leading, bottom, trailing }), widths }) => "sides:${insets_word(Each(widths))}:${Str.join_with([top, leading, bottom, trailing].map(color_word), ",")}"
	}

fill_word : Ui.BoxFill -> Str
fill_word = |fill|
	match fill {
		Solid(color) => color_word(color)
		Material(material) => "material:${Ui.encode_window_background(Material(material))}"
		MaterialBehindWindow(material) => "material-behind-window:${Ui.encode_window_background(Material(material))}"
		Gradient({ colors, direction }) => "gradient:${gradient_direction_word(direction)}:${Str.join_with(colors.map(color_word), ",")}"
		Label => color_word(Label)
		SecondaryLabel => color_word(SecondaryLabel)
		TertiaryLabel => color_word(TertiaryLabel)
		QuaternaryLabel => color_word(QuaternaryLabel)
		Accent => color_word(Accent)
		Link => color_word(Link)
		PlaceholderText => color_word(PlaceholderText)
		Separator => color_word(Separator)
		WindowBackground => color_word(WindowBackground)
		ControlBackground => color_word(ControlBackground)
		UnderPageBackground => color_word(UnderPageBackground)
		TextBackground => color_word(TextBackground)
		SelectedContentBackground => color_word(SelectedContentBackground)
		Red => color_word(Red)
		Orange => color_word(Orange)
		Yellow => color_word(Yellow)
		Green => color_word(Green)
		Mint => color_word(Mint)
		Teal => color_word(Teal)
		Cyan => color_word(Cyan)
		Blue => color_word(Blue)
		Indigo => color_word(Indigo)
		Purple => color_word(Purple)
		Pink => color_word(Pink)
		Brown => color_word(Brown)
		Gray => color_word(Gray)
		Clear => color_word(Clear)
		Adaptive(pair) => color_word(Adaptive(pair))
	}

gradient_direction_word : Ui.GradientDirection -> Str
gradient_direction_word = |direction|
	match direction {
		ToBottom => "to-bottom"
		ToTrailing => "to-trailing"
		ToBottomTrailing => "to-bottom-trailing"
		ToTopTrailing => "to-top-trailing"
	}

## The blur, the offset across and down, the opacity and the colour.
shadow_word : Ui.Shadow -> Str
shadow_word = |shadow|
	match shadow {
		NoShadow => "none"
		DropShadow({ blur, across, down, opacity, color }) => "drop:${blur.to_str()} ${across.to_str()} ${down.to_str()} ${num(opacity)}:${color_word(color)}"
	}

## Each fill of a box in its grammar. A colour has the same word however it is given.
expect {
	fills : List(Ui.BoxFill)
	fills = [
		TextBackground,
		Solid(TextBackground),
		Adaptive({ light: 0x24404b, dark: 0xF0F0F0 }),
		Material(HudWindow),
		MaterialBehindWindow(Sidebar),
		Gradient({ colors: [Blue, Adaptive({ light: 0x24404b, dark: 0xF0F0F0 }), Clear] }),
		Gradient({ colors: [], direction: ToTopTrailing }),
	]
	fills.map(fill_word)
		== [
			"text-background",
			"text-background",
			"adaptive:24404b:f0f0f0",
			"material:hud-window",
			"material-behind-window:sidebar",
			"gradient:to-bottom:blue,adaptive:24404b:f0f0f0,clear",
			"gradient:to-top-trailing:",
		]
}

## A shadow and lines on single sides in their grammar.
expect shadow_word(NoShadow) == "none"
	and shadow_word(DropShadow({})) == "drop:8 0 2 0.25:adaptive:000000:000000"
	and shadow_word(DropShadow({ blur: 12, across: -3, down: 4, opacity: 0.5, color: Accent })) == "drop:12 -3 4 0.5:accent"
	and border_word(Sides({ colors: All(Separator), widths: { bottom: 1, leading: 3 } })) == "sides:0 3 1 0:separator"
	and border_word(Sides({ colors: Each({ top: Red, leading: Blue, bottom: Label, trailing: Separator }), widths: { top: 2, bottom: 1 } })) == "sides:2 0 1 0:red,blue,label,separator"

## A box with the usual look sends no attribute of its own, also when its props
## are a signal and the look has a shadow or an opacity.
expect box_values({}).keep_if(|value| value == Absent).len() == 2
	and box_values({ shadow: DropShadow({}), opacity: 0.5 }).all(|value| value != Absent)
	and num(1) == usual.opacity

## The scale of a symbol, and after a colon a weight in place of the style's.
symbol_scale_word : Ui.SymbolScale, Ui.Weight -> Str
symbol_scale_word = |scale, weight| {
	word = match scale {
		Small => "small"
		Medium => "medium"
		Large => "large"
	}
	if (weight == Standard) word else "${word}:${weight_word(weight)}"
}

expect symbol_scale_word(Medium, Standard) == "medium" and symbol_scale_word(Large, Bold) == "large:bold"

## All the colours of a symbol in one word. The colours of its layers follow
## `palette:` in their order, with a space between them.
symbol_color_word : Ui.Color, Ui.SymbolRendering -> Str
symbol_color_word = |color, rendering|
	match rendering {
		Monochrome => color_word(color)
		Hierarchical => "hierarchical:${color_word(color)}"
		TwoColors(behind) => "palette:${color_word(color)} ${color_word(behind)}"
		ThreeColors(second, third) => "palette:${color_word(color)} ${color_word(second)} ${color_word(third)}"
		Multicolor => "multicolor"
	}

expect [Monochrome, Hierarchical, TwoColors(Red), ThreeColors(Accent, Adaptive({ light: 0x112233, dark: 0xffffff })), Multicolor].map(|rendering| symbol_color_word(Label, rendering))
	== ["label", "hierarchical:label", "palette:label red", "palette:label accent adaptive:112233:ffffff", "multicolor"]

image_description_word : Ui.Description -> Str
image_description_word = |description|
	match description {
		Decorative => ""
		Described(text) => text
	}

FileImageLook(ctx) : { label : Signal(ctx, Str), scaling : Str, width : Ui.Length, height : Ui.Length, squeeze : Ui.Squeeze }

file_image_look : Ui.FileImageProps(outer), Signal(ctx, Ui.Description) -> FileImageLook(ctx)
file_image_look = |props, description| { label: description.map(image_description_word), scaling: image_scaling_word(props.scaling), width: props.width, height: props.height, squeeze: props.squeeze }

file_picture : Signal(ctx, [NoFile, Show(Engine.File)]), { on_fail : [Ignored, Handled(HandlerOf(ctx, Ui.PictureFailure))], look : FileImageLook(ctx) } -> Elem(ctx)
file_picture = |file, { on_fail, look }| {
	attrs = [Engine.attr_s("file", file.map(picture_file_word))]
		|> add_set_s("label", look.label, usual.description)
		|> add_set("scaling", look.scaling, usual.scaling)
		|> add_frame({ width: look.width, height: look.height, squeeze: look.squeeze })
	heard = match on_fail {
		Handled(handler) => attrs.append(Engine.on("picture-failed", handler.from_payload_by(Engine.const({}), |_, word| picture_failure(word))))
		Ignored => attrs
	}
	Engine.element("ui-file-image", heard, [])
}

## The token, the start and the length of a file, or nothing.
picture_file_word : [NoFile, Show(Engine.File)] -> Str
picture_file_word = |file| match file {
	NoFile => ""
	Show(shown) => {
		{ token, start, len } = FileInternal.file_ref(shown)
		"${token.to_str()} ${start.to_str()} ${len.to_str()}"
	}
}

picture_failure : Str -> Ui.PictureFailure
picture_failure = |word| match word {
	"not-a-picture" => NotAPicture
	"too-large" => TooLarge
	"unreadable" => Unreadable
	_ => crash "Ui.file_image: the host sent an unknown failure ${Str.inspect(word)}"
}

image_scaling_word : Ui.ImageScaling -> Str
image_scaling_word = |scaling|
	match scaling {
		Fit => "fit"
		Fill => "fill"
		Stretch => "stretch"
		Original => "original"
	}

space_word : Ui.Space -> Str
space_word = |space|
	match space {
		Points => "points"
		Fit({ x, y, width, height }) => "fit ${num(x)} ${num(y)} ${num(width)} ${num(height)}"
	}

pacing_word : Ui.Pacing -> Str
pacing_word = |pacing|
	match pacing {
		OnDemand => "on-demand"
		Display => "display"
		Ambient => "ambient"
	}

trail_word : Ui.Trail -> Str
trail_word = |trail|
	match trail {
		NoTrail => "none"
		Trail({ half_life_ms, zoom, turn, shift }) => "trail ${num(half_life_ms)} ${num(zoom)} ${num(turn)} ${num(shift.x)} ${num(shift.y)}"
	}

## A stage's source, or empty for none.
shader_source : Ui.Shader, Ui.ShaderStage -> Str
shader_source = |shader, stage|
	match shader {
		NoShader => ""
		Shaders({ warp, composite, .. }) =>
			match (if (stage == Warp) warp else composite) {
				Stage(source) => source
				NoStage => ""
			}
	}

## The params, one `NAME NUMBER` a line, NUMBER as a scene's.
shader_params_text : Ui.Shader -> Str
shader_params_text = |shader|
	match shader {
		NoShader => ""
		Shaders({ params, .. }) => Str.join_with(params.map(|(name, number)| "${name} ${number_word(number)}"), "\n")
	}

shader_colors_text : Ui.Shader -> Str
shader_colors_text = |shader|
	match shader {
		NoShader => ""
		Shaders({ colors, .. }) => Str.join_with(colors.map(|(name, color)| "${name} ${color_word(color)}"), "\n")
	}

expect shader_colors_text(Shaders({ colors: [("deep", Adaptive({ light: 0xFFFFFF, dark: 0x0A0F24 })), ("glow", Accent)] })) == "deep adaptive:ffffff:0a0f24\nglow accent"

## The `shader` event's payload: `none`, `running`, `fallback`, or `failed`
## and then one `STAGE LINE COLUMN MESSAGE` a line.
shader_status : Str -> Ui.ShaderStatus
shader_status = |word|
	match word.split_on("\n") {
		["running"] => Running
		["fallback"] => Fallback
		["failed", .. as lines] => Failed(lines.map(shader_error))
		_ => NoShader
	}

## The host writes these words, so any others are a bug in it.
surface_pointer : Str -> Ui.SurfacePointer
surface_pointer = |words|
	match words.split_on(" ") {
		["press", x, y] => Press({ at: point_of(x, y) })
		["drag", from_x, from_y, by_x, by_y, x, y] => Drag({ from: point_of(from_x, from_y), by: point_of(by_x, by_y), at: point_of(x, y) })
		["release", "click", x, y] => Release({ at: point_of(x, y), after: Click })
		["release", "drag", x, y] => Release({ at: point_of(x, y), after: Drag })
		["release", "interruption", x, y] => Release({ at: point_of(x, y), after: Interruption })
		_ => crash "the host sent \"${words}\" for the pointer on a surface"
	}

surface_scroll : Str -> Ui.SurfaceScroll
surface_scroll = |words|
	match words.split_on(" ") {
		["points", by_x, by_y, x, y] => { by: point_of(by_x, by_y), at: point_of(x, y), unit: Points }
		["lines", by_x, by_y, x, y] => { by: point_of(by_x, by_y), at: point_of(x, y), unit: Lines }
		_ => crash "the host sent \"${words}\" for a scroll on a surface"
	}

surface_zoom : Str -> Ui.SurfaceZoom
surface_zoom = |words|
	match words.split_on(" ") {
		[factor, x, y] => { factor: host_number(factor), at: point_of(x, y) }
		_ => crash "the host sent \"${words}\" for a pinch on a surface"
	}

surface_hover : Str -> Ui.SurfaceHover
surface_hover = |words|
	match words.split_on(" ") {
		["outside"] => Outside
		["over", x, y] => Over(point_of(x, y))
		_ => crash "the host sent \"${words}\" for the pointer on a surface"
	}

expect surface_hover("over 1.5 -2.0") == Over({ x: 1.5, y: -2 }) and surface_hover("outside") == Outside

point_of : Str, Str -> Ui.Point
point_of = |x, y| { x: host_number(x), y: host_number(y) }

host_number : Str -> F64
host_number = |word|
	match F64.from_str(word) {
		Ok(n) => n
		Err(_) => crash "the host sent \"${word}\" for a number"
	}

## Swift writes a very small or large number with an exponent.
expect surface_pointer("press -1.5 2.5e-05") == Press({ at: { x: -1.5, y: 0.000025 } })
	and surface_pointer("drag 1.0 2.0 3.0 4.0 5.0 6.0") == Drag({ from: { x: 1, y: 2 }, by: { x: 3, y: 4 }, at: { x: 5, y: 6 } })
	and surface_pointer("release interruption 1.0 1e+16") == Release({ at: { x: 1, y: 1e16 }, after: Interruption })
expect surface_scroll("lines 0.0 -3.0 1.0 2.0") == { by: { x: 0, y: -3 }, at: { x: 1, y: 2 }, unit: Lines }
	and surface_zoom("1.5 1.0 2.0") == { factor: 1.5, at: { x: 1, y: 2 } }

shader_error : Str -> Ui.ShaderError
shader_error = |line|
	match line.split_on(" ") {
		[stage, row, column, .. as words] =>
			{
				stage: if (stage == "composite") Composite else Warp,
				line: U32.from_str(row) ?? 0,
				column: U32.from_str(column) ?? 0,
				message: Str.join_with(words, " "),
			}
		_ => { stage: Warp, line: 0, column: 0, message: line }
	}

## A scene, one mark per line (docs/architecture-media.adoc, "Drawing surfaces").
region_line : Ui.Region -> Str
region_line = |{ key, label, value, area }| {
	field = match value {
		NoValue => ""
		Value(text) => "=${region_field(text)}"
	}
	"${region_field(key)}\t${region_field(label)}\t${field}\t${area_words(area)}"
}

region_field : Str -> Str
region_field = |text| if (!text.to_utf8().any(|byte| byte < 32 or byte == 92)) text else text.replace_each("\\", "\\\\").replace_each("\t", "\\t").replace_each("\n", "\\n").replace_each("\r", "\\r")

## Escapes keep tabs and line endings inside their field, including
## a backslash followed by a literal `n`.
expect {
	area = { x: -1, y: 0, width: 2.5, height: 3 }
	Ui.regions_text([{ key: "a\tb", label: "c\\n", value: Value("é\r\n"), area }]) == "a\\tb\tc\\\\n\t=é\\r\\n\t-1 0 2.5 3"
}

## An empty value has a marker. An absent value has no marker.
expect {
	one = { key: "a", label: "A", value: NoValue, area: { x: 0, y: 0, width: 0, height: 0 } }
	Ui.regions_text([]) == ""
		and Ui.regions_text([one, { ..one, key: "b", value: Value("") }]) == "a\tA\t\t0 0 0 0\nb\tA\t=\t0 0 0 0"
}

scene_text : List(Ui.Mark) -> Str
scene_text = |marks| Str.join_with(marks.map(mark_line), "\n")

mark_line : Ui.Mark -> Str
mark_line = |mark|
	match mark {
		Fill(shape, color) => "fill ${color_word(color)} ${shape_words(shape)}"
		Stroke(shape, { color, width }) => "stroke ${color_word(color)} ${number_word(width)} ${shape_words(shape)}"
		Text(text) => text_line(text)
		Save => "save"
		Restore => "restore"
		Translate(x, y) => "translate ${number_word(x)} ${number_word(y)}"
		Rotate(angle) => "rotate ${number_word(angle)}"
		Scale(x, y) => "scale ${number_word(x)} ${number_word(y)}"
		Matrix({ a, b, c, d, tx, ty }) => "matrix ${nums([a, b, c, d, tx, ty])}"
		Opacity(amount) => "opacity ${number_word(amount)}"
	}

scene_design_word : Ui.SceneDesign, Ui.Digits -> Str
scene_design_word = |design, digits|
	match (design, digits) {
		(Proportional, Standard) => "proportional"
		(Proportional, Monospaced) => "monospaced-digits"
		(Rounded, _) => design_word(Rounded, digits)
		(Serif, _) => design_word(Serif, digits)
		(Monospaced, _) => "monospaced"
	}

## The text is the rest of the line, so it may have spaces but no line end.
text_line : Ui.SceneText -> Str
text_line = |{ text, at, color, size, weight, design, digits, anchor, max_width }| {
	room = match max_width {
		Unbounded => "any"
		# A width that an app works out can come out below 0 in a small window.
		AtMost(width) if width > 0 => num(width.min(1_000_000))
		AtMost(_) => "0"
	}
	"text ${point_words(at)} ${num(size)} ${room} ${weight_word(weight)} ${scene_design_word(design, digits)} ${anchor_word(anchor)} ${color_word(color)} ${one_line(text)}"
}

## A byte below 32 is never a part of another character.
one_line : Str -> Str
one_line = |text| {
	bytes = text.to_utf8()
	if (bytes.any(|byte| byte < 32)) Str.from_utf8(bytes.map(|byte| if (byte < 32) 32 else byte)) ?? "" else text
}

anchor_word : Ui.TextAnchor -> Str
anchor_word = |anchor|
	match anchor {
		Center => "center"
		Top => "top"
		Bottom => "bottom"
		Left => "left"
		Right => "right"
		TopLeft => "top-left"
		TopRight => "top-right"
		BottomLeft => "bottom-left"
		BottomRight => "bottom-right"
	}

## A text can't add a mark of its own, whatever is in it.
expect {
	plain : Ui.Mark
	plain = Text({ text: "Two  words", at: { x: 1, y: 2.5 } })
	hostile : Ui.Mark
	hostile = Text({ text: "é\nsave\t\r", at: { x: 0, y: 0 }, color: Red, size: 9, weight: Bold, digits: Monospaced, anchor: BottomRight, max_width: AtMost(40) })
	rooms : List(Ui.Mark)
	rooms = [-3, 0.0 / 0, 0, 2e7].map(|width| Text({ text: "", at: { x: 0, y: 0 }, max_width: AtMost(width) }))
	empty : Ui.Mark
	empty = Text({ text: "", at: { x: 0, y: 0 } })
	scene_text([plain, hostile, empty]) == "text 1 2.5 11 any regular proportional center label Two  words\ntext 0 0 9 40 bold monospaced-digits bottom-right red é save  \ntext 0 0 11 any regular proportional center label "
		and scene_text(rooms).split_on("\n").map(|line| line.split_on(" ").get(4)) == [Ok("0"), Ok("0"), Ok("0"), Ok("1000000")]
}

shape_words : Ui.Shape -> Str
shape_words = |shape|
	match shape {
		Rect(area) => "rect ${area_words(area)}"
		Oval(area) => "oval ${area_words(area)}"
		Polyline(points) => "line ${points.len().to_str()} ${points_words(points)}".trim()
		Polygon(points) => "polygon ${points.len().to_str()} ${points_words(points)}".trim()
		Path(segments) => "path ${segments.len().to_str()} ${Str.join_with(segments.map(segment_words), " ")}".trim()
		Wave({ source, area, low, high }) => "wave ${source} ${area_words(area)} ${num(low)} ${num(high)}"
		Ring({ source, x, y, radius, depth, low, high }) => "ring ${source} ${nums([x, y, radius, depth, low, high])}"
		Bars({ source, area, low, high, gap }) => "bars ${source} ${area_words(area)} ${nums([low, high, gap])}"
		Lissajous({ across, down, area, low, high }) => "lissajous ${across} ${down} ${area_words(area)} ${num(low)} ${num(high)}"
	}

segment_words : Ui.Segment -> Str
segment_words = |segment|
	match segment {
		MoveTo(p) => "M ${point_words(p)}"
		LineTo(p) => "L ${point_words(p)}"
		QuadTo(c, p) => "Q ${point_words(c)} ${point_words(p)}"
		CurveTo(c1, c2, p) => "C ${point_words(c1)} ${point_words(c2)} ${point_words(p)}"
		Close => "Z"
	}

area_words : Ui.Area -> Str
area_words = |{ x, y, width, height }| "${num(x)} ${num(y)} ${num(width)} ${num(height)}"

point_words : Ui.Point -> Str
point_words = |{ x, y }| "${num(x)} ${num(y)}"

points_words : List(Ui.Point) -> Str
points_words = |points| Str.join_with(points.map(point_words), " ")

## A constant, `@source:scale:offset`, or `@source[index]:scale:offset`.
number_word : Ui.Number -> Str
number_word = |number|
	match number {
		Value(v) => num(v)
		Source({ source, scale, offset }) => "@${source}:${num(scale)}:${num(offset)}"
		Element({ source, index, scale, offset }) => "@${source}[${index.to_str()}]:${num(scale)}:${num(offset)}"
	}

nums : List(F64) -> Str
nums = |values| Str.join_with(values.map(num), " ")

num : F64 -> Str
num = |value| value.to_str()

## A scene's marks in their grammar.
expect {
	scene : List(Ui.Mark)
	scene = [
		Fill(Rect({ x: 10, y: 20, width: 30.5, height: 40 }), Red),
		Save,
		Translate(Source({ source: "synthetic.level", scale: 200, offset: 10 }), Value(0)),
		Scale(Element({ source: "audio.bands", index: 3, scale: 0.5, offset: 1 }), Value(1)),
		Opacity(Value(0.5)),
		Stroke(Polyline([{ x: 0, y: 0 }, { x: 4, y: 2 }]), { color: Adaptive({ light: 0x112233, dark: 0xffffff }), width: Value(2) }),
		Restore,
		Fill(Path([MoveTo({ x: 0, y: 0 }), LineTo({ x: 1, y: 0 }), Close]), Green),
		Stroke(Wave({ source: "synthetic.wave", area: { x: 0, y: 0, width: 100, height: 50 }, low: -1, high: 1 }), { color: Green, width: Value(1.5) }),
		Fill(Bars({ source: "audio.bands", area: { x: 0, y: 0, width: 240, height: 60 }, low: 0, high: 1, gap: 2 }), Orange),
		Stroke(Ring({ source: "audio.waveform", x: 50, y: 50, radius: 20, depth: 8, low: -1, high: 1 }), { color: Yellow, width: Source({ source: "synthetic.level", scale: 4, offset: 1 }) }),
		Matrix({ a: 1, b: 0, c: 0, d: 1, tx: 3, ty: 4 }),
		Stroke(Polygon([]), { color: Blue, width: Value(1) }),
		Stroke(Lissajous({ across: "audio.left", down: "audio.right", area: { x: 0, y: 0, width: 200, height: 200 }, low: -1, high: 1 }), { color: Green, width: Value(1) }),
	]
	actual = scene_text(scene)
	expected =
		\\fill red rect 10 20 30.5 40
		\\save
		\\translate @synthetic.level:200:10 0
		\\scale @audio.bands[3]:0.5:1 1
		\\opacity 0.5
		\\stroke adaptive:112233:ffffff 2 line 2 0 0 4 2
		\\restore
		\\fill green path 3 M 0 0 L 1 0 Z
		\\stroke green 1.5 wave synthetic.wave 0 0 100 50 -1 1
		\\fill orange bars audio.bands 0 0 240 60 0 1 2
		\\stroke yellow @synthetic.level:4:1 ring audio.waveform 50 50 20 8 -1 1
		\\matrix 1 0 0 1 3 4
		\\stroke blue 1 polygon 0
		\\stroke green 1 lissajous audio.left audio.right 0 0 200 200 -1 1
	actual == expected
}

## A surface's space, pacing and trail in their grammar.
expect {
	actual = "${space_word(Points)}|${space_word(Fit({ x: -10, y: 2.5, width: 400, height: 300 }))}|${pacing_word(Display)}|${pacing_word(Ambient)}|${trail_word(NoTrail)}|${trail_word(Trail({ half_life_ms: 300, zoom: 1.25, turn: 0, shift: { x: 100, y: -2 } }))}"
	actual == "points|fit -10 2.5 400 300|display|ambient|none|trail 300 1.25 0 100 -2"
}

## A surface's shaders in their attributes, and its status read back.
expect {
	shader : Ui.Shader
	shader = Shaders({ warp: Stage("float4 warp(Frame f, Params p) { return sample(f, f.uv); }"), params: [("zoom", Value(1.5)), ("push", Source({ source: "audio.bass", scale: 0.2, offset: 1 }))] })
	attrs = (shader_source(shader, Warp), shader_source(shader, Composite), shader_params_text(shader), shader_params_text(NoShader))
	statuses = ["none", "running", "fallback", "failed\nwarp 3 12 use of undeclared identifier 'x'\ncomposite 0 0 too long"].map(shader_status)
	attrs == ("float4 warp(Frame f, Params p) { return sample(f, f.uv); }", "", "zoom 1.5\npush @audio.bass:0.2:1", "")
		and statuses
			== [
				NoShader,
				Running,
				Fallback,
				Failed([{ stage: Warp, line: 3, column: 12, message: "use of undeclared identifier 'x'" }, { stage: Composite, line: 0, column: 0, message: "too long" }]),
			]
}

## A blank description leaves the graphic out of the accessibility tree.
expect image_description_word(Decorative) == ""
	and image_description_word(Described("Done")) == "Done"
	and image_description_word(Described("")) == ""

## Image scalings in their grammar.
expect {
	cases : List(Ui.ImageScaling)
	cases = [Fit, Fill, Stretch, Original]
	Str.join_with(cases.map(image_scaling_word), " ") == "fit fill stretch original"
}

## Every `Length` reaches the host in its grammar.
expect {
	cases : List(Ui.Length)
	cases = [Auto, Fill, FillAtLeast(240), FillAtMost(520), Fixed(36), AtLeast(220), AtMost(400), Between({ min: 80, max: 200 })]
	actual = Str.join_with(cases.map(length_word), "\n")
	expected =
		\\auto
		\\fill
		\\fill-at-least:240
		\\fill-at-most:520
		\\fixed:36
		\\at-least:220
		\\at-most:400
		\\between:80:200
	actual == expected
}

## Insets expand to four numbers: top, leading, bottom, trailing.
expect {
	cases : List(Ui.Insets)
	cases = [Zero, All(12), Axes({ horizontal: 8, vertical: 2 }), Each({ top: 4 }), Each({ leading: 1, trailing: 3 })]
	actual = Str.join_with(cases.map(insets_word), "\n")
	expected =
		\\0 0 0 0
		\\12 12 12 12
		\\2 8 2 8
		\\4 0 0 0
		\\0 1 0 3
	actual == expected
}

## Colours: semantic words, and adaptive pairs as six hex digits each.
expect {
	cases : List(Ui.Color)
	cases = [Label, SecondaryLabel, SelectedContentBackground, Red, Clear, Adaptive({ light: 0x24404b, dark: 0xF0F0F0 }), Adaptive({ light: 0, dark: 0x0a0b0c })]
	actual = Str.join_with(cases.map(color_word), "\n")
	expected =
		\\label
		\\secondary-label
		\\selected-content-background
		\\red
		\\clear
		\\adaptive:24404b:f0f0f0
		\\adaptive:000000:0a0b0c
	actual == expected
}

## Text styles, sizes, borders and icons in their grammar.
expect {
	actual =
		\\${text_style_word(LargeTitle)} ${text_style_word(Caption2)} ${text_style_word(Title1)}
		\\${font_size_word(Standard)} ${font_size_word(Fixed(36))}
		\\${overflow_word(WrapUpTo(2))} ${overflow_word(TruncateMiddle)}
		\\${border_word(NoBorder)} ${border_word(Line({ color: Separator, width: 1 }))} ${border_word(Dashed({ color: Accent, width: 2 }))}
		\\${icon_word(NoIcon)} ${icon_word(Symbol("trash"))}
		\\${distribution_word(FillEqually)} ${vertical_align_word(FirstBaseline)} ${bezel_word(AccessoryBar)}
	expected =
		\\large-title caption2 title1
		\\standard 36
		\\wrap:2 truncate-middle
		\\none line:1:separator dashed:2:accent
		\\none symbol:trash
		\\fill-equally first-baseline accessory-bar
	actual == expected
}

popover_presentation_word : Ui.PopoverPresentation -> Str
popover_presentation_word = |state| match state {
	Presented => "presented"
	Dismissed => "dismissed"
}

popover_edge_word : Ui.PopoverEdge -> Str
popover_edge_word = |edge| match edge {
	Above => "above"
	Below => "below"
	Leading => "leading"
	Trailing => "trailing"
}

## The host receives one of two closed presentation words.
expect [Presented, Dismissed].map(popover_presentation_word) == ["presented", "dismissed"]

## Leading and trailing preserve their logical sides on the wire.
expect [Above, Below, Leading, Trailing].map(popover_edge_word) == ["above", "below", "leading", "trailing"]

## A file with no requested traits uses Regular.
expect {
	font = Ui.PackagedFontProps.{ asset: "fonts/IBMPlexMono-Medium.ttf", family: "IBM Plex Mono" }
	Ui.encode_packaged_font(font) == Ok("regular\nfonts/IBMPlexMono-Medium.ttf\nIBM Plex Mono")
}

## Reject empty fields, line separators, NUL and parent path segments.
expect Ui.encode_packaged_font({ asset: "", family: "Plex" }) == Err(EmptyAsset)
	and Ui.encode_packaged_font({ asset: "Plex.ttf", family: "" }) == Err(EmptyFamily)
	and Ui.encode_packaged_font({ asset: "fonts/../Plex.ttf", family: "Plex" }) == Err(PathTraversal)
	and ["\n", "\r", "\u(0000)"].all(
		|char|
			Ui.encode_packaged_font({ asset: "Plex${char}.ttf", family: "Plex" }) == Err(InvalidFontFieldCharacter)
				and Ui.encode_packaged_font({ asset: "Plex.ttf", family: "Plex${char}" }) == Err(InvalidFontFieldCharacter),
	)

## A constant system style omits the font attribute. Both paths send the
## same attributes when every field differs from its default.
expect {
	props = Ui.TextProps.{
		style: Headline,
		size: Fixed(22),
		weight: Bold,
		digits: Monospaced,
		font: PackagedFont({ asset: "one.otf", family: "One" }),
		color: SecondaryLabel,
		overflow: Clip,
		align: Center,
		width: Fill,
		height: Fixed(30),
		squeeze: Resist,
	}
	(_, direct, _) = (ProgramCore.driver(Engine.program(|| Ui.text("Sample", props))).init)([])
	(_, mapped, _) = (ProgramCore.driver(Engine.program(|| Ui.text_s("Sample", Engine.const(props)))).init)([])
	direct == mapped
		and Str.from_utf8_lossy(direct).contains("regular\none.otf\nOne")
		and add_text_look([], { ..props, font: SystemFont }).len() + 1 == add_text_look([], props).len()
}

## A builder and its `_s` form send the same attributes, here with every prop
## different from its default.
expect {
	sent = |view| {
		(_, commands, _) = (ProgramCore.driver(Engine.program(view)).init)([])
		commands
	}
	v = Ui.VStackProps.{ spacing: 3, padding: All(4), align: Fill, distribution: FillEqually, width: Fill, height: Fixed(30), squeeze: Resist }
	h = Ui.HStackProps.{ spacing: 3, padding: All(4), align: Fill, distribution: FillEqually, width: Fill, height: Fixed(30), squeeze: Resist }
	b = Ui.BoxProps.{ fill: Orange, border: Line({ color: Separator, width: 2 }), shadow: DropShadow({}), opacity: 0.5, radius: 3, padding: All(4), width: Fill, height: Fixed(30), squeeze: Resist }
	i = Ui.ImageProps.{ description: Described("Star"), color: Orange, rendering: ThreeColors(Red, Blue), style: Headline, weight: Heavy, scale: Large, width: Fill, height: Fixed(30), squeeze: Resist }
	a = Ui.AssetImageProps.{ description: Described("Map"), scaling: Stretch, width: Fill, height: Fixed(30), squeeze: Resist }
	sent(|| Ui.vstack(v, [])) == sent(|| Ui.vstack_s(Engine.const(v), []))
		and sent(|| Ui.hstack(h, [])) == sent(|| Ui.hstack_s(Engine.const(h), []))
		and sent(|| Ui.box(b, Ui.empty())) == sent(|| Ui.box_s(Engine.const(b), Ui.empty()))
		and sent(|| Ui.image("star", i)) == sent(|| Ui.image_s("star", Engine.const(i)))
		and sent(|| Ui.asset_image("map.png", a)) == sent(|| Ui.asset_image_s("map.png", Engine.const(a)))
}

## Several windows mount under one outer container in declaration order.
expect {
	first = || Ui.window({ title: Engine.const(Title("Directory")), close: Handle(Engine.handle_by(Engine.const({}), |_, _| [])) }, Ui.empty())
	second = || Ui.window({ title: Engine.const(Title("Card")), close: Handle(Engine.handle_by(Engine.const({}), |_, _| [])) }, Ui.empty())
	(_, batch, _) = (ProgramCore.driver(Engine.program(|| Ui.windows([first(), second()]))).init)([])
	match Str.from_utf8_lossy(batch).split_on("ui-window") {
		[_, container, one, two] => container.starts_with("s") and one.contains("Directory") and two.contains("Card")
		_ => Bool.False
	}
}

## The default window ignores activation. A handled window listens for it.
expect {
	(_, ordinary, _) = (ProgramCore.driver(Engine.program(|| Ui.window({}, Ui.empty()))).init)([])
	(_, handled, _) = (ProgramCore.driver(Engine.program(|| Ui.window({ on_activate: Handle(Engine.handle_by(Engine.const({}), |_, _| [])) }, Ui.empty()))).init)([])
	!Str.from_utf8_lossy(ordinary).contains("activate") and Str.from_utf8_lossy(handled).contains("activate")
}

## The default omits the status bar wrapper from the mount batch.
expect {
	(_, batch, _) = (ProgramCore.driver(Engine.program(|| Ui.window({}, Ui.text("Page", {})))).init)([])
	!Str.from_utf8_lossy(batch).contains("ui-status-bar")
}

## A window without a backdrop says nothing of one.
expect {
	mounted = |props| Str.from_utf8_lossy((ProgramCore.driver(Engine.program(|| Ui.window(props, Ui.text("Page", {})))).init)([]).1)
	!mounted({}).contains("backdrop") and mounted({ backdrop: Backdrop(Ui.empty()) }).contains("ui-backdrop")
}

## A status bar mounts after the page and owns its own element.
expect {
	(_, batch, _) = (ProgramCore.driver(Engine.program(|| Ui.window({ status_bar: StatusBar(Ui.text("Status", {})) }, Ui.text("Page", {})))).init)([])
	parts = Str.from_utf8_lossy(batch).split_on("ui-status-bar")
	match parts {
		[before, after] => before.contains("Page") and after.contains("Status")
		_ => Bool.False
	}
}

## Startup and state-change events agree on the four presentations.
expect [Normal, Minimized, Zoomed, FullScreen].all(|state| Ui.decode_window_state(Ui.encode_window_state(state)) == Ok(state))

## Decode only the host's exact state names.
expect Ui.decode_window_state("maximized") == Err(UnknownWindowState("maximized"))

## Public codecs preserve literal titles and reject bare text.
expect Ui.decode_window_title(Ui.encode_window_title(Title("app"))) == Ok(Title("app"))
	and Ui.decode_window_title("bare") == Err(MalformedWindowTitle("bare"))

## Public bounds allow an omitted axis and reject extra coordinates.
expect Ui.decode_window_bounds(Ui.encode_window_bounds(Constrained({ width: Points(480) }))) == Ok(Constrained({ width: Points(480) }))
	and Ui.decode_window_bounds("1,2,3") == Err(MalformedWindowBounds("1,2,3"))

## Public startup codecs preserve position and size and reject malformed pairs.
expect Ui.decode_window_startup_pos(Ui.encode_window_startup_pos(At({ x: -80, y: 12 }))) == Ok(At({ x: -80, y: 12 }))
	and Ui.decode_window_startup_pos("1.5,2") == Err(MalformedWindowPos("1.5,2"))
	and Ui.decode_window_startup_size(Ui.encode_window_startup_size(Size({ width: 520, height: 640 }))) == Ok(Size({ width: 520, height: 640 }))
	and Ui.decode_window_startup_size("1,-2") == Err(MalformedWindowSize("1,-2"))

## Share the same dimensions and insets across both grid builders.
add_tile_layout : List(Engine.Attr(ctx)), Ui.TileSize, U32, U32, Ui.Insets, U32, Ui.Length, Ui.Length -> List(Engine.Attr(ctx))
add_tile_layout = |attrs, size, spacing, line_spacing, padding, opening_height, width, height| {
	word = ListWords.tile_size_word(size) ?? crash "Ui.tiles: tile_size width and height must be at least 1"
	attrs
		.append(Engine.attr("tile-size", word))
		|> add_set("spacing", spacing.to_str(), usual.spacing)
		|> add_set("line-spacing", line_spacing.to_str(), usual.spacing)
		|> add_set("padding", insets_word(padding), usual.padding)
		|> add_opening(opening_height, width, height)
}

## A list and an outline have no lines and rows of 16 points or more unless the app
## asks for others, and send nothing for the usual ones. Neither do tiles.
expect {
	batch_of = |page| {
		(_, batch, _) = (ProgramCore.driver(Engine.program(page)).init)([])
		Str.from_utf8_lossy(batch)
	}
	usual_ones = [batch_of(|| Ui.list({ label: "Rows" }, Ui.empty())), batch_of(|| Ui.outline({ label: "Tree" }, Ui.empty())), batch_of(|| Ui.tiles({ label: "Tiles", tile_size: { width: 40, height: 20 } }, Ui.empty()))]
	own_tiles = batch_of(|| Ui.tiles({ label: "Tiles", tile_size: { width: 40, height: 20 }, tint: Tinted(Purple), selection_shape: Rounded(6) }, Ui.empty()))
	others = [
		batch_of(|| Ui.list({ label: "Rows", grid: { rows: Solid, columns: Solid, tint: Tinted(Teal) }, min_row_height: 40, tint: Tinted(Purple), selection_shape: Pill }, Ui.empty())),
		batch_of(|| Ui.outline({ label: "Tree", grid: { rows: Solid, columns: Solid, tint: Tinted(Teal) }, min_row_height: 40, stripes: Striped, tint: Tinted(Purple), selection_shape: Pill }, Ui.empty())),
	]
	usual_ones.all(|batch| !batch.contains("grid") and !batch.contains("row-height") and !batch.contains("tint") and !batch.contains("selection-shape") and !batch.contains("stripes"))
		and others.all(|batch| batch.contains("grid") and batch.contains("solid solid") and batch.contains("grid-tint") and batch.contains("teal") and batch.contains("min-row-height") and batch.contains("40") and batch.contains("tint") and batch.contains("purple") and batch.contains("selection-shape") and batch.contains("pill"))
		and own_tiles.contains("selection-shape") and own_tiles.contains("rounded:6")
}

## A list, an outline, tiles and a text area have AppKit's frame and background unless
## the app asks for others, and send nothing for the usual ones.
expect {
	batch_of = |page| {
		(_, batch, _) = (ProgramCore.driver(Engine.program(page)).init)([])
		Str.from_utf8_lossy(batch)
	}
	usual_ones = [
		batch_of(|| Ui.list({ label: "Rows" }, Ui.empty())),
		batch_of(|| Ui.outline({ label: "Tree" }, Ui.empty())),
		batch_of(|| Ui.tiles({ label: "Tiles", tile_size: { width: 40, height: 20 } }, Ui.empty())),
		batch_of(|| Ui.text_area("", { label: "Notes", on_input: Engine.does([]) })),
	]
	others = [
		batch_of(|| Ui.list({ label: "Rows", border: NoBorder, background: Clear }, Ui.empty())),
		batch_of(|| Ui.outline({ label: "Tree", border: NoBorder, background: Clear }, Ui.empty())),
		batch_of(|| Ui.tiles({ label: "Tiles", tile_size: { width: 40, height: 20 }, border: NoBorder, background: Clear }, Ui.empty())),
		batch_of(|| Ui.text_area("", { label: "Notes", on_input: Engine.does([]), border: NoBorder, background: Clear })),
	]
	usual_ones.all(|batch| !batch.contains("border") and !batch.contains("background"))
		and others.all(|batch| batch.contains("border") and batch.contains("none") and batch.contains("background") and batch.contains("clear"))
}

## Every field that a person types in takes a tint, and sends nothing for the usual one.
expect {
	batch_of = |field| {
		(_, batch, _) = (ProgramCore.driver(Engine.program(|| field)).init)([])
		Str.from_utf8_lossy(batch)
	}
	fields = |tint| [
		Ui.text_field("", { label: "Name", tint, on_input: Engine.does([]) }),
		Ui.caret_field(Engine.const({ text: "", selection: Ui.caret_at(0) }), { label: "Code", tint, on_edit: Engine.handle(|_| []), on_select: Engine.handle(|_| []) }),
		Ui.secure_field("", { label: "Password", tint, on_input: Engine.does([]) }),
		Ui.search_field("", { label: "Search", tint, on_input: Engine.does([]) }),
		Ui.combo_box("", { label: "Fruit", tint, suggestions: Engine.const([]), on_input: Engine.does([]) }),
		Ui.token_field(Engine.const([]), { label: "Tags", tint, on_change: Engine.handle(|_| []) }),
		Ui.text_area("", { label: "Notes", tint, on_input: Engine.does([]) }),
	]
	fields(Standard).map(batch_of).all(|batch| !batch.contains("tint"))
		and fields(Tinted(Purple)).map(batch_of).all(|batch| batch.contains("tint") and batch.contains("purple"))
}

## Every view that macOS may change typed text in can keep it, and code does without being told.
expect {
	batch_of = |field| {
		(_, batch, _) = (ProgramCore.driver(Engine.program(|| field)).init)([])
		Str.from_utf8_lossy(batch)
	}
	fields = |substitutions| [
		Ui.text_field("", { label: "Name", substitutions, on_input: Engine.does([]) }),
		Ui.caret_field(Engine.const({ text: "", selection: Ui.caret_at(0) }), { label: "Code", substitutions, on_edit: Engine.handle(|_| []), on_select: Engine.handle(|_| []) }),
		Ui.search_field("", { label: "Search", substitutions, on_input: Engine.does([]) }),
		Ui.combo_box("", { label: "Fruit", substitutions, suggestions: Engine.const([]), on_input: Engine.does([]) }),
		Ui.token_field(Engine.const([]), { label: "Tags", substitutions, on_change: Engine.handle(|_| []) }),
		Ui.text_area("", { label: "Notes", substitutions, on_input: Engine.does([]) }),
		Ui.editable_text("", { substitutions, on_commit: Engine.handle(|_| []) }),
	]
	codes = |substitutions| [
		Ui.text_area("", { label: "Source", design: Monospaced, substitutions, on_input: Engine.does([]) }),
		Ui.editable_text("", { design: Monospaced, substitutions, on_commit: Engine.handle(|_| []) }),
	]
	keeps = |field| batch_of(field).contains("substitutions")
	!fields(Automatic).any(keeps) and !fields(System).any(keeps) and fields(Off).all(keeps)
		and codes(Automatic).all(keeps) and !codes(System).any(keeps)
}

## Add the lines of a list or an outline, the least height of its rows, and the colour
## and shape of the selected ones.
add_rows : List(Engine.Attr(ctx)), Ui.GridLines, U32, Ui.Tint, Ui.SelectionShape -> List(Engine.Attr(ctx))
add_rows = |attrs, grid, min_row_height, tint, selection_shape|
	add_set(attrs, "grid", ListWords.grid_word(grid.rows, grid.columns), usual.grid)
		|> add_set("grid-tint", tint_word(grid.tint), usual.tint)
		|> add_set("min-row-height", min_row_height.to_str(), usual.min_row_height)
		|> add_set("tint", tint_word(tint), usual.tint)
		|> add_set("selection-shape", ListWords.selection_shape_word(selection_shape), usual.selection_shape)

## Encode static list display options in either list builder context.
add_list_appearance : List(Engine.Attr(ctx)), Ui.Columns, [Fixed, Reorderable], [Forget, Remember(Str)], Ui.ListStyle, [Plain, Striped], Ui.SectionHeaders -> List(Engine.Attr(ctx))
add_list_appearance = |attrs, columns, order, remember, style, stripes, section_headers| {
	wire_columns = match columns {
		OneColumn => OneColumn
		Columns(items) => Columns(
			items.map(
				|item| {
					key: item.key,
					heading: item.heading,
					width: item.width,
					min_width: item.min_width,
					max_width: item.max_width,
					align: item.align,
					resize: item.resize,
					sort: item.sort,
				},
			),
		)
	}
	word = match ListWords.columns_word(wire_columns) {
		Ok(encoded) => encoded
		Err(EmptyColumns) => crash "Ui.list: expected at least one named column"
		Err(InvalidColumnKey(_)) => crash "Ui.list: column keys must be nonempty and contain no control characters"
		Err(DuplicateColumnKey(key)) => crash "Ui.list: column key \"${key}\" appears more than once"
	}
	saved = ListWords.remember_word(remember) ?? crash "Ui.list: remember needs a nonempty name"
	# Defaults keep the headerless list's wire and native geometry unchanged.
	var $attrs = attrs
	if word != "one" {
		$attrs = $attrs.append(Engine.attr("columns", word))
	}
	if order != Fixed {
		$attrs = $attrs.append(Engine.attr("column-order", ListWords.column_order_word(order)))
	}
	if saved != "forget" {
		$attrs = $attrs.append(Engine.attr("remember", saved))
	}
	if style != Inset {
		$attrs = $attrs.append(Engine.attr("style", ListWords.style_word(style)))
	}
	if stripes != Plain {
		$attrs = $attrs.append(Engine.attr("stripes", ListWords.stripes_word(stripes)))
	}
	if section_headers != Auto {
		$attrs = $attrs.append(Engine.attr("section-headers", ListWords.section_headers_word(section_headers)))
	}
	$attrs
}

## Listen for a request to sort only when the app handles it.
add_sort_handler : List(Engine.Attr(ctx)), [Ignored, Handled(HandlerOf(ctx, Ui.ColumnSort))] -> List(Engine.Attr(ctx))
add_sort_handler = |attrs, on_sort| match on_sort {
	Ignored => attrs
	Handled(handler) => attrs.append(Engine.on("sort", handler.from_payload_by(Engine.const({}), |_, word|
		ListWords.parse_sort_event(word) ?? crash "Ui.list: unknown sort request ${Str.inspect(word)}")))
}

## The attributes that `list` and `paged_list` share.
list_attrs : Ui.ListProps(ctx), Str -> List(Engine.Attr(ctx))
list_attrs = |props, selection|
	[
		Engine.attr_s("label", props.label.map(Ui.label_attr_word)),
		Engine.attr("selection", selection),
	]
		|> add_set_s("filter", props.filter, usual.filter)
		|> add_set_s("sort", props.sort.map(ListWords.sort_word), usual.sort)
		|> add_opening(props.opening_height, props.width, props.height)
		|> add_area(props.border, props.background, usual.list_background)
		|> add_list_appearance(props.columns, props.column_order, props.remember, props.style, props.stripes, props.section_headers)
		|> add_rows(props.grid, props.min_row_height, props.tint, props.selection_shape)
		|> add_sort_handler(props.on_sort)
		|> add_handler("deselect", props.on_deselect)
		|> add_focus(props.focus_name)

numbered_row : Ui.TableRow(ctx), List(Engine.Attr(ctx)) -> Ui.TableRow(ctx)
numbered_row = |{ attrs, kids }, numbered| { attrs: attrs.concat(numbered), kids }

## The row that a template described, with what the list adds.
table_row_elem : Ui.TableRow(ctx), [Unselectable, Selectable(Engine.Attr(ctx))] -> Engine.Elem(ctx)
table_row_elem = |{ attrs, kids }, selection|
	Engine.element(
		"ui-row",
		match selection {
			Unselectable => attrs
			Selectable(selected) => attrs.append(selected)
		},
		kids,
	)

## The props of a list that has no sort.
unsorted : Ui.OrderedListProps(ctx) -> Ui.ListProps(ctx)
unsorted = |{ label, columns, column_order, remember, style, stripes, grid, min_row_height, tint, selection_shape, border, background, section_headers, filter, focus_name, opening_height, height, width }| { label, columns, column_order, remember, style, stripes, grid, min_row_height, tint, selection_shape, border, background, section_headers, filter, focus_name, opening_height, height, width }

## What `table_list` and `ordered_list` share. The list keeps the window of its
## view, and `view_of` draws the table's rows in it. `moving` says whether the user
## can drag the rows, and to the lists of which table.
windowed_list = |builder, props, initial_rows, rows, moving, view_of, template| {
	match props.on_deselect {
		Ignored => {}
		Handled(_) => crash "Ui.${builder}: the list keeps its own selection, so use on_change in place of on_deselect"
	}
	Engine.state(
		Ui.ListState.({ window: ListWords.opening_window(initial_rows), meant: [], menus: 0 }),
		|list_state| {
			row_window = list_state.signal().map(|state| state.window)
			menus = {
				meant: list_state.signal().map(|state| state.meant),
				opened: list_state.signal().map(|state| state.menus),
				on_menu: list_state.set_value(|before, meant| { ..before, meant, menus: before.menus + 1 }),
			}
			(mode, kids) = match rows {
				Rows(table) => ("none", [view_of(row_window, table, Unranged, |key, value| table_row_elem(template(key, value), Unselectable))])
				SelectOne(selecting) => ("one", selecting_kids(builder, selecting, moving, menus, |table, ranges, draw| view_of(row_window, table, ranges, draw), template))
				SelectMany(selecting) => ("many", selecting_kids(builder, selecting, moving, menus, |table, ranges, draw| view_of(row_window, table, ranges, draw), template))
			}
			Engine.element(
				"ui-list",
				[
					Engine.attr_s("label", props.label.lift().map(Ui.label_attr_word)),
					Engine.attr("selection", mode),
					Engine.attr_s("window-start", row_window.map(|w| w.start.to_str())),
					Engine.on("window", list_state.set_value(|before, asked| { ..before, window: ListWords.window_of(asked) ?? crash "Ui.${builder}: the host asked for the window \"${asked}\", not \"start count\"" })),
				]
					|> add_set_s("filter", props.filter.lift(), usual.filter)
					|> add_set_s("sort", props.sort.lift().map(ListWords.sort_word), usual.sort)
					|> add_moves(moving)
					|> add_opening(props.opening_height, props.width, props.height)
					|> add_area(props.border, props.background, usual.list_background)
					|> add_list_appearance(props.columns, props.column_order, props.remember, props.style, props.stripes, props.section_headers)
					|> add_rows(props.grid, props.min_row_height, props.tint, props.selection_shape)
					|> add_sort_handler(
						match props.on_sort {
							Ignored => Ignored
							Handled(handler) => Handled(handler.lift())
						},
					)
					|> add_focus(
						match props.focus_name {
							Unnamed => Unnamed
							Named(name) => Named(name.lift())
						},
					),
				kids,
			)
		},
	)
}

## The number of the table whose rows the user can drag. Lists with the same number
## take each other's rows.
add_moves : List(Engine.Attr(ctx)), [Fixed, Movable({ table : U64, handler : HandlerOf(ctx, Engine.Moved(k)) })] -> List(Engine.Attr(ctx))
add_moves = |attrs, moving| match moving {
	Fixed => attrs
	Movable({ table, .. }) => attrs.append(Engine.attr("moves", table.to_str()))
}

## The view of a table whose rows the user selects, and the menu of its rows. The
## host sends each gesture as it is made, and the engine answers with the row it
## went to, or here with the rows that a menu is for.
selecting_kids = |builder, { table, on_change, on_activate, menu, .. }, moving, { meant, opened, on_menu }, view_of, template| {
	chosen = table.selection.rows()
	items = menu(meant)
	rows = view_of(
		table.rows,
		Selecting(
			Engine.row_gestures(
				table,
				{
					event: "gesture",
					order: "view-order",
					answer: "gesture-answer",
					read: |word| ListWords.parse_gesture(word) ?? crash "Ui.${builder}: unknown gesture ${Str.inspect(word)}",
					on_change: match on_change {
						Ignored => NoHandler
						Handled(handler) => Runs(handler)
					},
					on_activate: match on_activate {
						Ignored => NoHandler
						Handled(handler) => Runs(handler)
					},
					on_menu: if (items.is_empty()) NoHandler else Runs(on_menu),
					on_move: match moving {
						Fixed => NoHandler
						Movable({ handler, .. }) => Runs(handler)
					},
				},
			),
		),
		|key, value| table_row_elem(template(key, value), Selectable(Engine.attr_s("selected", chosen.select().map(|is| ListWords.selected_word(if (is) Selected else Unselected))))),
	)
	if (items.is_empty()) [rows] else [rows_menu([], opened, items), rows]
}

## The menu that a list has for all its rows. `menus` counts how often it was
## opened, so that the host sees that the rows are known. The items are made for the first.
rows_menu : List(Engine.Attr(ctx)), Engine.Signal(ctx, U64), List(Engine.Elem(ctx)) -> Engine.Elem(ctx)
rows_menu = |attrs, menus, items| {
	opened = menus.map(|count| count > 0)
	Engine.element("ui-menu", attrs.append(Engine.attr_s("asked", menus.map(U64.to_str))), items.map(|item| Engine.when(opened, || item, || Ui.empty())))
}

## The menu for the rows of a `paged_list`. The host names the clicked row by its
## number. While nobody knows yet which rows are selected, there is no menu. A list
## without items keeps nothing for one.
page_menu : Ui.PageSelecting(ctx, q, item) -> List(Engine.Elem(ctx))
page_menu = |{ chosen, menu, .. }| if (menu(Engine.const(RowSet.Rows.of([]))).is_empty()) [] else [
	Engine.state(
		Ui.PageMenu.({ meant: RowSet.Rows.of([]), menus: 0 }),
		|page_state| {
			asks = Engine.on(
				"menu",
				page_state.set_value_by(
					chosen.lift(),
					|before, set, word| {
						row = U64.from_str(word) ?? crash "Ui.paged_list: a menu for the row ${Str.inspect(word)}"
						match set.rows() {
							Err(Waiting) => before
							Ok(rows) if set.contains(row) => { meant: rows, menus: before.menus + 1 }
							_ => { meant: RowSet.Rows.of([row]), menus: before.menus + 1 }
						}
					},
				),
			)
			rows_menu([asks], page_state.signal().map(|state| state.menus), menu(page_state.signal().map(|state| state.meant)))
		},
	),
]

## What a `paged_list` says about its page.
page_attrs = |props, mode, page, on_window| list_attrs(props, mode)
	.append(Engine.attr_s("window-start", page.map(|{ start, .. }| start.to_str())))
	.append(Engine.attr_s("view-rows", page.map(|{ total, .. }| total.to_str())))
	.append(Engine.on("window", on_window.from_payload_by(Engine.const({}), |_, asked| ListWords.window_of(asked) ?? crash "Ui.paged_list: invalid window \"${asked}\"")))

## A new marker tells the host that positions now mean other rows.
page_marker = |page| Engine.remount_on(page.map(|{ question, version, .. }| { question, version }), || Engine.element("ui-list-question", [], []))

## A second row with a key would leave the list, and the places of all rows after it
## would be those of their neighbours.
page_rows : List(item), (item -> Str) -> Engine.Rows(item)
page_rows = |rows, key| match Engine.Rows.from_list(rows, key) {
	Ok(keyed) => keyed
	Err(_) => {
		again = rows.fold(
			{ seen: Set.empty(), twice: "" },
			|{ seen, twice }, row| {
				name = key(row)
				if (seen.contains(name)) { seen, twice: name } else { seen: seen.insert(name), twice }
			},
		)
		crash "contract: Ui.paged_list: two rows of a page have the key ${Str.inspect(again.twice)}. Give `key` something that each row has for itself, such as its id in the database."
	}
}

## Listen for each gesture, and answer the last one that is decided. The lines
## of the page go with it, read in the turn that delivers it.
gesture_attrs : Ui.PageSelecting(ctx, q, item), Engine.Signal(ctx, Ui.ListPage(q, item)) -> List(Engine.Attr(ctx))
gesture_attrs = |{ chosen, line, on_gesture, drag_out, .. }, page| [
	Engine.attr_s("gesture-answer", chosen.map(RowSet.answer_word)),
	Engine.on(
		"gesture",
		on_gesture.from_payload_by(
			page,
			|{ question, version, total, start, rows }, word| RowSet.gesture(
				ListWords.parse_page_gesture(word) ?? crash "Ui.paged_list: unknown gesture ${Str.inspect(word)}",
				{ question, version, total, start, lines: rows.map(line) },
			),
		),
	),
].concat(
	match drag_out {
		Fixed => []
		DragOut({ name, on_drop }) => [
			Engine.attr_s("drag-out", name.map(FileInternal.drag_name)),
			FileInternal.on_drag_out(on_drop.from_payload_by(chosen, |set, { place, lift }| { dragged: set.dragged(lift), place })),
		]
	},
)

## The caret is a zero-width scalar selection, including at the start.
expect Ui.caret_at(0) == Ui.TextRange.{ start: 0, end: 0 }
	and Ui.caret_at(5) == Ui.TextRange.{ start: 5, end: 5 }

## The shortcut uses the same engine chords as a menu item or key handler.
expect Ui.command_key("l") == Engine.Chord.plain("l").primary()

## Control stays distinct from the primary modifier.
expect Ui.control("a") == Engine.Chord.plain("a").with_ctrl()

## Plain keys carry no modifiers.
expect Ui.plain_key("Escape") == Engine.Chord.plain("Escape")

## Shift and Option keep the chord's key and existing modifiers.
expect Ui.with_alt(Ui.with_shift(Ui.control("x"))) == Engine.Chord.plain("x").with_ctrl().with_shift().with_alt()

## A shortcut mounts one hidden element and one keymap, in chord order.
expect {
	chords = [Ui.command_key("l"), Ui.control("a"), Ui.plain_key("Escape"), Ui.with_shift(Ui.plain_key("x")), Ui.with_alt(Ui.plain_key("x"))]
	program = ProgramCore.program(|| Ui.shortcut(chords, { on_key: Engine.handle(|_| []) }))
	(_, commands, _) = (ProgramCore.driver(program).init)([])
	word = "pa----P1:lpaC----1:apa-----6:Escapepa--S--1:xpa-A---1:x"
	# Batch, element 1, no template/path, empty namespace and hints.
	element = ServiceWire.put_str([0, 8, 1, 0, 0, 0].concat(List.repeat(0, 13)), "ui-shortcut").append(0)
	# Property 4 on element 1, followed by one keydown listener. The host hears it for the window.
	prop = ServiceWire.put_str([21, 1, 0, 0, 0, 4], word)
	listener = ServiceWire.put_str([11, 1, 0, 0, 0, 0, 0, 0, 0], "keydown").concat([4, 0, 0, 0, 0])
	commands == element.concat(prop).concat(listener)
}

menu_slot : Str, List(Elem(ctx)) -> Elem(ctx)
menu_slot = |slot, items| Engine.element("ui-menu", [Engine.attr("slot", slot)], items)

## The element that answers one command of a window. It draws nothing. The host takes
## it from the window in front, so a window made from a row can have it. Only `window`
## gives it without evidence that the context is outside all rows.
window_command : Ui.WindowCommand(ctx) -> Elem(ctx)
window_command = |command| match command {
	PasteFiles(props) => Engine.element(
		"ui-paste-files",
		[Engine.on_files(Paste, props.on_files)]
			|> add_set("folders", folders_word(props.folders), "refuse")
			|> add_set("pictures", pictures_word(props.pictures), "skip"),
		[],
	)
	PasteText(props) => Engine.element(
		"ui-paste-text",
		[
			Engine.on("paste", props.on_text.from_payload_by(Engine.const({}), |_, words| Ok(words))),
			Engine.on("paste-failed", props.on_text.from_payload_by(Engine.const({}), |_, why| Err(if (why == "too-large") TooLarge else Unavailable))),
		],
		[],
	)
	Edit(answered, props) => {
		attrs = [Engine.attr("command", edit_command_word(answered)), Engine.on("select", props.on_run)]
			|> add_set_s("enabled", props.enabled.map(bool_word), usual.enabled)
		Engine.element(
			"ui-edit-command",
			match props.title {
				StandardTitle => attrs
				Titled(title) => attrs.append(Engine.attr_s("title", title))
			},
			[],
		)
	}
	Shortcut(chords, props) => Engine.element("ui-shortcut", [Engine.on_key({ keymap: Engine.const(Engine.Keymap.prevent(chords)) }, props.on_key)], [])
}

edit_command_word : Ui.EditCommand -> Str
edit_command_word = |command| match command {
	Undo => "undo"
	Redo => "redo"
	Copy => "copy"
	Cut => "cut"
	Delete => "delete"
}

## What a menu item or toolbar button sends, with room for `more`.
command_attrs : Ui.Command(ctx), U64 -> List(Engine.Attr(ctx))
	where [ctx.store : () -> Engine.Reach(ctx, st)]
command_attrs = |command, more|
	List.with_capacity(2 + more)
		.append(Engine.attr_s("title", command.title))
		.append(Engine.on("select", command.on_run))
		|> add_set_s("enabled", command.enabled.map(bool_word), usual.enabled)
		|> add_set("icon", icon_word(command.icon), usual.icon)

add_menu_key : List(Engine.Attr(ctx)), Ui.KeyEquivalent -> List(Engine.Attr(ctx))
	where [ctx.store : () -> Engine.Reach(ctx, st)]
add_menu_key = |attrs, key| match key {
	NoKey => attrs
	Key(chord) => attrs.append(Engine.on_key({ keymap: Engine.const(Engine.Keymap.prevent([chord])) }, Engine.handle(|_| [])))
}

## A declared action emits its title, enabled state, select listener and
## key equivalent. A toggle emits its checked state and change listener.
expect {
	program = Engine.program(
		|| Ui.menu_bar(
			{ file: [Ui.menu_action({ title: "New Note", enabled: Engine.const(Bool.True), on_run: Engine.handle(|_| []), key: Key(Ui.command_key("n")) })] },
			[Ui.menu("Tools", [Ui.menu_separator(), Ui.menu_toggle("Pinned", { enabled: Engine.const(Bool.True), checked: Engine.const(Bool.True), on_toggle: Engine.handle(|_| []) })])],
		),
	)
	(_, commands, _) = (ProgramCore.driver(program).init)([])
	batch = Str.from_utf8_lossy(commands)
	batch.contains("ui-menu-bar") and batch.contains("ui-menu-separator")
		and batch.contains("select") and batch.contains("change") and batch.contains("checked")
		and batch.contains("pa----P1:n")
}

## A context menu mounts its content and a menu of the declared items.
expect {
	program = Engine.program(|| Ui.context_menu([Ui.menu_separator()], Ui.text("Target", {})))
	(_, commands, _) = (ProgramCore.driver(program).init)([])
	batch = Str.from_utf8_lossy(commands)
	["ui-context-menu", "ui-text", "Target", "ui-menu-separator"].all(|word| batch.contains(word))
}

## An empty menu button still mounts a titled, disabled control with its
## declared appearance and one menu child.
expect {
	program = Engine.program(
		|| Ui.menu_button("Sort", { items: [], enabled: Engine.const(Bool.False), bezel: Borderless, icon: Symbol("arrow.up.arrow.down"), title_display: Hidden, size: Small, width: Fixed(90), squeeze: Resist }),
	)
	(_, commands, _) = (ProgramCore.driver(program).init)([])
	batch = Str.from_utf8_lossy(commands)
	menu_tag = Str.from_utf8_lossy(ServiceWire.put_str([], "ui-menu"))
	["ui-menu-button", "title", "Sort", "false", "borderless", "symbol:arrow.up.arrow.down", "hidden", "small", "fixed:90", "resist"].all(|word| batch.contains(word))
		and batch.split_on(menu_tag).len() == 2
}

## Round-trip the preferred color scheme with stable wire words.
expect [FollowSystem, Dark].map(Ui.encode_window_scheme) == ["system", "dark"]
	and [FollowSystem, Dark].all(|value| Ui.decode_window_scheme(Ui.encode_window_scheme(value)) == Ok(value))

## Reject unknown scheme words and preserve the input for diagnostics.
expect ["", "unknown", "DARK", "system "].all(|word| Ui.decode_window_scheme(word) == Err(UnknownWindowScheme(word)))

## Round-trip the window fill or semantic material with stable wire words.
expect [Opaque, Material(Selection)].map(Ui.encode_window_background) == ["opaque", "selection"]
	and [Opaque, Material(Selection)].all(|value| Ui.decode_window_background(Ui.encode_window_background(value)) == Ok(value))

## Reject unknown background words and preserve the input for diagnostics.
expect ["", "unknown", "SELECTION", "opaque "].all(|word| Ui.decode_window_background(word) == Err(UnknownWindowBackground(word)))

## Round-trip the title bar style with stable wire words.
expect [Standard, OverContent].map(Ui.encode_window_title_bar) == ["standard", "over-content"]
	and [Standard, OverContent].all(|value| Ui.decode_window_title_bar(Ui.encode_window_title_bar(value)) == Ok(value))

## Reject unknown title bar words and preserve the input for diagnostics.
expect ["", "unknown", "OVER-CONTENT", "standard "].all(|word| Ui.decode_window_title_bar(word) == Err(UnknownWindowTitleBar(word)))

## A material window sends all three attributes, including a nonstandard title bar.
expect {
	(_, commands, _) = (
		ProgramCore.driver(
			Engine.program(|| Ui.window({ appearance: Engine.const({ scheme: Dark, background: Material(HudWindow), title_bar: OverContent }) }, Ui.empty())),
		).init
	)([])
	batch = Str.from_utf8_lossy(commands)
	["scheme", "dark", "background", "hud-window", "title-bar", "over-content"].all(|word| batch.contains(word))
}

## A window's fixed attributes, with those that the app asked for.
window_attrs : List(Engine.Attr(ctx)), { frame : Ui.WindowFrame, close : Ui.WindowClose(ctx), on_state_change : Ui.WindowStateChange(ctx), on_activate : Ui.WindowActivate(ctx), focus_name : Ui.FocusName(ctx) } -> List(Engine.Attr(ctx))
window_attrs = |fixed, { frame, close, on_state_change, on_activate, focus_name }| {
	var $attrs = fixed
	match Ui.encode_frame_name(frame) {
		Ok(Absent) => {}
		Ok(Name(name)) => {
			$attrs = $attrs.append(Engine.attr("frame-name", name))
		}
		Err(EmptyFrameName) => crash "Ui.window: frame name must not be empty"
		Err(InvalidFrameNameCharacter) => crash "Ui.window: frame name must not contain NUL"
	}
	match close {
		UseDefaultClose => {}
		Handle(handler) => {
			$attrs = $attrs.append(Engine.on("close-request", handler.from_payload_by(Engine.const({}), |_, word|
				UiWords.decode_close_reason(word) ?? crash "Ui.window: unknown reason to close ${Str.inspect(word)}")))
		}
	}
	match on_state_change {
		IgnoreState => {}
		Handle(handler) => {
			$attrs = $attrs.append(Engine.on("window-state", handler.from_payload_by(Engine.const({}), |_, word|
				Ui.decode_window_state(word) ?? crash "Ui.window: unknown window state ${Str.inspect(word)}")))
		}
	}
	match on_activate {
		IgnoreActivate => {}
		Handle(handler) => {
			$attrs = $attrs.append(Engine.on("activate", handler.from_payload_by(Engine.const({}), |_, _| {})))
		}
	}
	add_focus($attrs, focus_name)
}

## Only an explicitly remembered frame adds a name to the mount batch.
expect {
	(_, plain, _) = (ProgramCore.driver(Engine.program(|| Ui.window({}, Ui.empty()))).init)([])
	(_, named, _) = (ProgramCore.driver(Engine.program(|| Ui.window({ frame: Remember("editor 2") }, Ui.empty()))).init)([])
	!Str.from_utf8_lossy(plain).contains("frame-name") and Str.from_utf8_lossy(named).contains("frame-name") and Str.from_utf8_lossy(named).contains("editor 2")
}

## An opening state is always sent, while observing it is optional.
expect {
	(_, ordinary, _) = (ProgramCore.driver(Engine.program(|| Ui.window({}, Ui.empty()))).init)([])
	(_, handled, _) = (
		ProgramCore.driver(
			Engine.program(|| Ui.window({ startup: { state: FullScreen }, on_state_change: Handle(Engine.handle_by(Engine.const({}), |_, _| [])) }, Ui.empty())),
		).init
	)([])
	plain = Str.from_utf8_lossy(ordinary)
	custom = Str.from_utf8_lossy(handled)
	plain.contains("startup-state") and plain.contains("normal") and !plain.contains("window-state")
		and custom.contains("window-state") and custom.contains("full-screen")
}

## Only a handled window mounts a close-request listener, and edited defaults to false.
expect {
	(_, ordinary, _) = (ProgramCore.driver(Engine.program(|| Ui.window({}, Ui.empty()))).init)([])
	(_, handled, _) = (
		ProgramCore.driver(
			Engine.program(|| Ui.window({ close: Handle(Engine.handle_by(Engine.const({}), |_, _| [])), edited: Engine.const(Bool.True) }, Ui.empty())),
		).init
	)([])
	plain = Str.from_utf8_lossy(ordinary)
	custom = Str.from_utf8_lossy(handled)
	!plain.contains("close-request") and plain.contains("false") and custom.contains("close-request") and custom.contains("true")
}

## A window is shown unless the app hides it.
expect {
	(_, shown, _) = (ProgramCore.driver(Engine.program(|| Ui.window({}, Ui.empty()))).init)([])
	(_, hidden, _) = (ProgramCore.driver(Engine.program(|| Ui.window({ visibility: Engine.const(Hidden) }, Ui.empty()))).init)([])
	Str.from_utf8_lossy(shown).contains("visible") and Str.from_utf8_lossy(hidden).contains("hidden")
}

## Every reason to close has its own word, and no other word is one.
expect ["close", "quit"].map(UiWords.decode_close_reason) == [Ok(Close), Ok(Quit)]
	and ["", "Close", "exit"].all(|word| UiWords.decode_close_reason(word) == Err(UnknownCloseReason(word)))

## Every toolbar style has its own word and round-trips.
expect [Automatic, Unified, UnifiedCompact, Expanded].map(Ui.encode_toolbar_style) == ["automatic", "unified", "unified-compact", "expanded"]
	and [Automatic, Unified, UnifiedCompact, Expanded].all(|tag| Ui.decode_toolbar_style(Ui.encode_toolbar_style(tag)) == Ok(tag))

## Reject missing, unrecognized and noncanonical toolbar style words.
expect ["", "other", "UNIFIED", "automatic "].all(|word| Ui.decode_toolbar_style(word) == Err(UnknownToolbarStyle(word)))

## Every toolbar display has its own word and round-trips.
expect [Standard, IconOnly, IconAndLabel, LabelOnly].map(Ui.encode_toolbar_display) == ["standard", "icon-only", "icon-and-label", "label-only"]
	and [Standard, IconOnly, IconAndLabel, LabelOnly].all(|tag| Ui.decode_toolbar_display(Ui.encode_toolbar_display(tag)) == Ok(tag))

## Reject missing, unrecognized and noncanonical toolbar display words.
expect ["", "other", "ICON-ONLY", "standard "].all(|word| Ui.decode_toolbar_display(word) == Err(UnknownToolbarDisplay(word)))

## The search field sends its name, its text and its edits, and its placeholder
## unless that is empty.
expect {
	words = |props| {
		(_, commands, _) = (ProgramCore.driver(Engine.program(|| Ui.toolbar({}, [Ui.toolbar_search("ada", props)]))).init)([])
		Str.from_utf8_lossy(commands)
	}
	usually = words({ label: "Notes", on_input: Engine.handle(|_| []), placeholder: "Search" })
	["ui-toolbar-search", "Notes", "ada", "input", "placeholder", "Search"].all(|word| usually.contains(word))
		and !words({ label: "Notes", on_input: Engine.handle(|_| []), placeholder: "" }).contains("placeholder")
}

## All toolbar items mount in the window. Sharing a menu command adds
## the action and its symbol without installing a second key equivalent.
expect {
	program = Engine.program(
		|| Ui.toolbar(
			{ style: UnifiedCompact, display: IconAndLabel },
			[
				Ui.toolbar_button({ title: "New Note", enabled: Engine.const(Bool.True), on_run: Engine.handle(|_| []), icon: Symbol("plus"), key: Key(Ui.command_key("n")) }, { key: "create" }),
				Ui.toolbar_space(),
				Ui.toolbar_flexible_space(),
				Ui.toolbar_menu("Group", { key: "group", enabled: Engine.const(Bool.True), items: [Ui.menu_action({ title: "By City", enabled: Engine.const(Bool.True), on_run: Engine.handle(|_| []) })] }),
			],
		),
	)
	(_, commands, _) = (ProgramCore.driver(program).init)([])
	batch = Str.from_utf8_lossy(commands)
	["ui-toolbar-item", "ui-toolbar-menu", "ui-toolbar-space", "ui-toolbar-flexible-space", "unified-compact", "icon-and-label", "create", "New Note", "symbol:plus", "select", "By City"].all(|word| batch.contains(word))
		and !batch.contains("pa----P1:n")
}
