import FileInternal
import Files
import ListWords
import Look
import Program
import ProgramCore
import RowSet
import ServiceWire
import Signals exposing [Elem, Handler, HandlerOf, Signal]
import UiAttrs
import UiWords
import engine.Engine as Upstream
import engine.EngineHost
import engine.Layout
import time.ClockTime
import time.GregorianDate

# TODO(omitted-signals)

## Native macOS controls for the roc-signals engine.
##
## Control builders use `Signals.element` with native element names.
## The Swift host looks up each name in `../host/elements/ElementRegistry.swift`
## to build its native AppKit control. A viewless wrapper supplies behavior
## to its child.
##
## A control builder takes its subject first (a text, a value, a selection) and a
## props record of defaulted fields beside it; containers take their props
## first and their children last:
##
## ```roc
## SignalsUi.vstack({ spacing: 12, align: Fill }, [
##     SignalsUi.text("Saved", { style: Caption1, color: SecondaryLabel }),
##     SignalsUi.button("Save", { on_press: saved, role: Default }),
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
## | `segmented`, `tabs` | `ui-segmented` | `NSSegmentedControl` (`tabs` adds an `Signals.switch`) |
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
SignalsUi := [].{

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

	## The window fill or semantic material. `Solid` is a colour of the app's own,
	## behind the title bar and toolbar too.
	WindowBackground : Look.WindowBackground

	## The title bar style.
	WindowTitleBar : Look.WindowTitleBar

	## The look of the entire window. The defaults follow the system.
	WindowAppearance : Look.WindowAppearance

	## Remember a window's position and size under a name unique among open windows.
	## A saved frame takes precedence over the startup size and position.
	WindowFrame : Look.WindowFrame

	## The window's presentation, including a full-screen Space or a minimized window in the Dock.
	WindowState : Look.WindowState

	## Receive the initial presentation and subsequent changes, or leave them unobserved.
	WindowStateChange(ctx) : [IgnoreState, Handle(HandlerOf(ctx, WindowState))]

	## The opening position, content size and presentation, read once on mount.
	## A FixedSize window cannot open in FullScreen.
	## `At` takes points from the primary display's top-left, y down.
	WindowStartup : Look.WindowStartup

	## Whether the page shows the window. A `Hidden` window stays open with all that is
	## in it, and its timers, tasks and subscriptions go on. macOS and the host never
	## show or hide it against this value.
	WindowVisibility : Look.WindowVisibility

	## Why a window hears a request to close: the person closes it, or quits the app.
	CloseReason : Look.CloseReason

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
		Shortcut(List(Signals.Chord), ShortcutProps(ctx)),
	]

	## Reactive title, subtitle, limits and edited state, with fixed startup settings.
	## `backdrop` fills the window behind everything else, and never changes its size.
	WindowProps(ctx) := {
		title : Signal(ctx, WindowTitle) ?? Signals.const(AppTitle),
		subtitle : Signal(ctx, Str) ?? Signals.const(""),
		represented_url : Signal(ctx, Str) ?? Signals.const(""),
		startup : WindowStartup ?? {},
		frame : WindowFrame ?? Forget,
		appearance : Signal(ctx, WindowAppearance) ?? Signals.const({}),
		min_size : Signal(ctx, WindowBounds) ?? Signals.const(Unbounded),
		max_size : Signal(ctx, WindowBounds) ?? Signals.const(Unbounded),
		resizing : WindowResizing ?? Resizable,
		visibility : Signal(ctx, WindowVisibility) ?? Signals.const(Visible),
		close : WindowClose(ctx) ?? UseDefaultClose,
		on_state_change : WindowStateChange(ctx) ?? IgnoreState,
		on_activate : WindowActivate(ctx) ?? IgnoreActivate,
		focus_name : FocusName(ctx) ?? Unnamed,
		edited : Signal(ctx, Bool) ?? Signals.const(Bool.False),
		status_bar : WindowStatusBar(ctx) ?? NoStatusBar,
		backdrop : WindowBackdrop(ctx) ?? NoBackdrop,
		commands : List(WindowCommand(ctx)) ?? [],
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

	## Configure one native window. Use it as the sole root or as a child
	## of `windows`. A `Focus` command to its `focus_name` brings it forward.
	## A window that `Signals.each` makes gets its paste, Edit commands and shortcuts
	## from `commands`, because their elements can't be in a row.
	window : WindowProps(ctx), Elem(ctx) -> Elem(ctx)
	window = |WindowProps.({ title, subtitle, represented_url, startup: WindowStartup.({ position, size, state }), frame, appearance, min_size, max_size, resizing, visibility, close, on_state_change, on_activate, focus_name, edited, status_bar, backdrop, commands }), content|
		Signals.element(
			"ui-window",
			window_attrs(
				[
					Signals.attr_s("window-title", title.map(UiWords.encode_window_title)),
					Signals.attr_s("subtitle", subtitle),
					Signals.attr_s("scheme", appearance.map(|chosen| UiWords.encode_window_scheme(chosen.scheme))),
					Signals.attr_s("background", appearance.map(|chosen| UiWords.encode_window_background(chosen.background))),
					Signals.attr_s("title-bar", appearance.map(|chosen| UiWords.encode_window_title_bar(chosen.title_bar))),
					Signals.attr_s("min-size", min_size.map(UiWords.encode_window_bounds)),
					Signals.attr_s("max-size", max_size.map(UiWords.encode_window_bounds)),
				]
					|> UiAttrs.window_startup(Signals.attr, { position, size, state }, resizing)
					.append(Signals.attr_s("visibility", visibility.map(UiWords.encode_window_visibility)))
					.append(Signals.attr_s("edited", edited.map(|value| if (value) "true" else "false")))
					|> add_set_s("represented-url", represented_url, Look.usual.represented_url),
				{ frame, close, on_state_change, on_activate, focus_name },
			).concat(
				match backdrop {
					NoBackdrop => []
					Backdrop(_) => [Signals.attr("backdrop", "true")]
				},
			),
			match status_bar {
				NoStatusBar => [content]
				StatusBar(bar) => [content, Signals.element("ui-status-bar", [], [bar])]
			}.concat(
				match backdrop {
					NoBackdrop => []
					Backdrop(behind) => [Signals.element("ui-backdrop", [], [behind])]
				},
			).concat(commands.map(window_command)),
		)

	## Mount independent native windows over one store. Use this as the app’s
	## sole outermost element. Start with at least one `window` and give every
	## window a close handler. Dynamic children can add and remove windows.
	## The app’s menu bar and Dock tile can be siblings of the windows.
	windows : List(Elem(ctx)) -> Elem(ctx)
	windows = |children| Signals.element("ui-windows", [], children)

	## Configuration for `windows_with`.
	WindowsProps := {
		quit_on_last_close : Bool ?? Bool.True,
	}

	## Mount independent native windows over one store with group options such
	## as `quit_on_last_close: Bool.False`.
	windows_with : WindowsProps, List(Elem(ctx)) -> Elem(ctx)
	windows_with = |props, children|
		Signals.element(
			"ui-windows",
			UiAttrs.windows_with(Signals.attr, props.quit_on_last_close),
			children,
		)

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
	Length : Look.Length

	## Which element gives way first when its row is too narrow: `Yield`
	## truncates or shrinks before its neighbours, `Resist` after them.
	Squeeze : Look.Squeeze

	## Each edge of an inset, in points; name only those that are not zero.
	Edges : Look.Edges

	## Space inside a container's edges: `All(12)`, `Axes({ horizontal: 12,
	## vertical: 4 })` or `Each({ top: 8 })`.
	Insets : Look.Insets

	## Where a vertical stack places its children across its width; `Fill`
	## stretches each to it.
	HorizontalAlign : Look.HorizontalAlign

	## Where a horizontal stack places its children across its height;
	## `Fill` stretches each to it.
	VerticalAlign : Look.VerticalAlign

	## How a stack shares out its length. `Gravity` packs children at the
	## start, and a child with a `Fill` length takes the spare room. With
	## `Fill`, all children share it equally when none of them has one.
	Distribution : Look.Distribution

	## AppKit's text styles (NSFont.TextStyle), which follow the system font.
	TextStyle : Look.TextStyle

	## A text's point size: the text style's own, or a fixed size for a
	## display such as a large readout.
	FontSize : Look.FontSize

	## A weight over the text style's; `Standard` keeps the style's own.
	Weight : Look.Weight

	## The design of the system font. `Inherited` is that of the `SignalsUi.font`
	## around it, or else `Proportional`, the usual one. `Rounded` and `Serif`
	## suit a title or a large readout, and `Monospaced` gives every character
	## the same width.
	Design : Look.Design

	## The digits of the design. `Monospaced` gives them all the same width, so
	## that a number keeps still while it changes: `{ design: Rounded, digits: Monospaced }`.
	Digits : Look.Digits

	## The bold and italic traits requested from a packaged font file.
	FontFace : Look.FontFace

	## A static TTF or OTF in assets/, its exact family name and its face.
	PackagedFontProps : Look.PackagedFontProps

	## Choose the system face or a face the app ships in assets/.
	TextFont : Look.TextFont

	## Choose clipping, an ellipsis, or wrapping when text exceeds its width.
	## `WrapUpTo(n)` limits wrapping to a positive number of lines.
	TextOverflow : Look.TextOverflow

	## How lines of text sit in their frame. `Natural` follows the language.
	TextAlign : Look.TextAlign

	## A colour. The named ones are AppKit's semantic colours, which follow
	## light and dark mode, increased contrast and the user's accent colour.
	## `Adaptive` is the escape hatch: a `0xRRGGBB` for light windows and one
	## for dark ones, so a chosen colour is never wrong in either.
	Color : Look.Color

	## The system size for a control. Most controls default to `Regular`.
	ControlSize : Look.ControlSize

	## How a button is drawn (NSButton.BezelStyle); `Borderless` draws only
	## its title or symbol. `Help` draws a round question mark and keeps
	## the title as its VoiceOver label.
	## `Face` is a push button whose surface the app describes.
	Bezel : Look.Bezel

	## The surface of a button in the words of a `box`, on which the title and the
	## symbol have the `color`. A radius of more than half the height makes a
	## capsule. The button keeps AppKit's size, keys and focus ring, and fades while
	## it is disabled. A `tint` changes nothing on it.
	ButtonFace : Look.ButtonFace

	## What a `ButtonFace` is filled with.
	FaceFill : Look.FaceFill

	## How a `ButtonFace` looks while it is held. `Shaded` is a little darker in a
	## light window and lighter in a dark one, as AppKit's own buttons are.
	PressedFace : Look.PressedFace

	## The colour that marks a control. `Standard` is AppKit's own, which is the
	## accent colour that the user chose wherever AppKit marks something with it.
	## `Tinted` is the app's own, for the few controls that stand for something in
	## the app. AppKit chooses a title that can be read on it, dims it while the
	## control is disabled and takes it away while the window is inactive. The
	## controls that have the option are in docs/ui.adoc, Tints.
	Tint : Look.Tint

	## Whether macOS may change what a person types, such as straight quotes to curly
	## ones, two hyphens to a dash, or an abbreviation to its text. `System` follows the
	## person's own settings, and `Off` keeps every character as typed. `Automatic` is
	## `Off` where the view's own `design` is `Monospaced`, because that text is code or
	## data, and `System` elsewhere. Pasted text always stays as it is.
	Substitutions : Look.Substitutions

	## What a button means to its window: `Default` answers Return and is
	## drawn in the accent colour, `Cancel` answers Escape, `Destructive` is
	## drawn as destructive.
	ButtonRole : Look.ButtonRole

	## An SF Symbol beside a control's title, by name (`"trash"`).
	Icon : Look.Icon

	## Whether a control shows its title. A `Hidden` title still names the
	## control to VoiceOver, so an icon-only button keeps one.
	TitleDisplay : Look.TitleDisplay

	## The line around a box: none, solid or dashed, in points. `Sides` draws
	## a straight line along each edge that has a width, and the box's rounded
	## corners cut off their ends. Light lines at the top and the leading edge and
	## dark ones at the others make a box look raised, and the reverse makes it
	## look sunken.
	Border : Look.Border

	## The colours of a box's side lines: `All(Separator)`, or one for each side.
	SideColors : Look.SideColors

	## The scale of an SF Symbol relative to its text style. Images default
	## to `Medium`.
	SymbolScale : Look.SymbolScale

	## How the layers of an SF Symbol take their colours. The `color` of the
	## image draws all of them with `Monochrome`, and `Hierarchical` draws the
	## layers behind the first one fainter. With `TwoColors(behind)` it draws
	## the first layer and `behind` the others, and `ThreeColors(second, third)`
	## has a colour for each. `Multicolor` ignores it and draws the symbol's own
	## colours. Use that only for a symbol that has some: AppKit draws a layer
	## without a colour of its own in black, in dark mode too.
	SymbolRendering : Look.SymbolRendering

	# --- Containers ---

	## A vertical stack leaves 8 points between children by default, with no
	## padding and children aligned to the leading edge.
	VStackProps : Look.VStackProps

	## Children laid out top to bottom: `SignalsUi.vstack({ spacing: 12, align: Fill }, kids)`,
	## or `SignalsUi.vstack({}, kids)` for the defaults.
	vstack : VStackProps, List(Elem(ctx)) -> Elem(ctx)
	vstack = |props, kids|
		Signals.element("ui-vstack", UiAttrs.vstack([], Signals.attr, props), kids)

	## Like `vstack`, with spacing, padding, alignment and frame that can follow
	## state. Spacing and padding are in points.
	vstack_s : Signal(ctx, VStackProps), List(Elem(ctx)) -> Elem(ctx)
	vstack_s = |props, kids|
		match EngineHost.constant_value(props) {
			Ok(fixed) => vstack(fixed, kids)
			Err(Varies) => Signals.element("ui-vstack", [EngineHost.attrs_s(props, stack_names, Look.vstack_values)], kids)
		}

	## A horizontal stack leaves 8 points between children by default, with no
	## padding and children centred vertically.
	HStackProps : Look.HStackProps

	## Lays children out leading to trailing with 8 points of spacing by default.
	hstack : HStackProps, List(Elem(ctx)) -> Elem(ctx)
	hstack = |props, kids| Signals.element("ui-hstack", UiAttrs.horizontal_attrs([], Signals.attr, props), kids)

	## Like `hstack`, with spacing, padding, alignment and frame that can follow
	## state. Spacing and padding are in points.
	hstack_s : Signal(ctx, HStackProps), List(Elem(ctx)) -> Elem(ctx)
	hstack_s = |props, kids|
		match EngineHost.constant_value(props) {
			Ok(fixed) => hstack(fixed, kids)
			Err(Varies) => Signals.element("ui-hstack", [EngineHost.attrs_s(props, stack_names, Look.hstack_values)], kids)
		}

	## Alignment of children along each wrapped line.
	WrapAlign : Look.WrapAlign

	## Where a wrapped line places a child that is lower than the line.
	## `FirstBaseline` puts the first lines of text on one line; a child
	## without text stands on it.
	LineAlign : Look.LineAlign

	## Wrap spacing and padding in points. By default the wrap fills its
	## parent's width and grows in height as children form more lines.
	WrapProps : Look.WrapProps

	## Place children leading to trailing, starting a new line when the next
	## child does not fit. An oversized child gets its own line and is
	## clamped to the available width. All children stay mounted.
	wrap : WrapProps, List(Elem(ctx)) -> Elem(ctx)
	wrap = |props, kids|
		Signals.element("ui-wrap", UiAttrs.wrap([], Signals.attr, props), kids)

	## A positive fixed column count, or as many columns as fit at a
	## positive minimum width in points.
	GridColumns : Look.GridColumns

	## Equal columns, with 8 points between them and no padding by default.
	GridProps : Look.GridProps

	## Place children in equal-width columns. Each row is as tall as its
	## tallest child. All children stay mounted.
	grid : GridProps, List(Elem(ctx)) -> Elem(ctx)
	grid = |props, kids|
		Signals.element("ui-grid", UiAttrs.require(UiAttrs.grid([], Signals.attr, props)), kids)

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
		Signals.element(
			"ui-form",
			UiAttrs.form_static([Signals.on("submit", props.on_submit)], Signals.attr, props),
			kids,
		)

	## Where a column's cells sit across its width.
	ColumnPlacement : Look.ColumnPlacement

	## Vertical text baseline alignment within each form grid row.
	GridBaseline : Look.GridBaseline

	## Column placement, spacing in points, baseline alignment and the grid's width.
	FormGridProps : Look.FormGridProps

	## Aligns form rows in columns, with trailing-aligned labels and leading controls
	## by default. It also suits details that are only read, with a name or a
	## described symbol before each value. Each short row spans its last cell across the remaining
	## columns. The column list must be nonempty. Use `list` for tabular data.
	form_grid : FormGridProps, List(Elem(ctx)) -> Elem(ctx)
	form_grid = |props, rows|
		Signals.element("ui-form-grid", UiAttrs.require(UiAttrs.form_grid([], Signals.attr, props)), rows)

	## One row of a `form_grid`. The row cannot have more cells than the grid
	## has columns.
	form_row : List(Elem(ctx)) -> Elem(ctx)
	form_row = |cells| Signals.element("ui-form-row", [], cells)

	## What a box is filled with: a colour by its name, a colour that the app
	## already holds as a `Color`, a material, or a gradient. `Material` blurs
	## what the window shows behind the box, and `MaterialBehindWindow` what
	## lies behind the window.
	BoxFill : Look.BoxFill

	## Where a gradient's last colour is. Leading and trailing follow the language.
	GradientDirection : Look.GradientDirection

	## Colours at even distances, the first one at the top or the leading edge.
	LinearGradient : Look.LinearGradient

	## A soft shadow around a box, or none. It takes no room.
	Shadow : Look.Shadow

	## The softness and offset of a shadow in points, each at most 100. A
	## positive `down` moves it down, and a positive `across` to the trailing
	## side. `opacity` goes from 0 to 1.
	ShadowProps : Look.ShadowProps

	## A surface around one child: a fill, a border and rounded corners,
	## with `padding` between them and the child. `opacity` goes from 0 to 1 and
	## fades the box with all that is in it, which can still be clicked and read.
	BoxProps : Look.BoxProps

	## Frames one child, with 12 points of padding on every edge and an
	## 8-point corner radius by default.
	box : BoxProps, Elem(ctx) -> Elem(ctx)
	box = |props, content|
		Signals.element("ui-box", UiAttrs.box([], Signals.attr, props), [content])

	## Like `box`, with a look and padding that can follow state.
	box_s : Signal(ctx, BoxProps), Elem(ctx) -> Elem(ctx)
	box_s = |props, content|
		match EngineHost.constant_value(props) {
			Ok(fixed) => box(fixed, content)
			Err(Varies) => Signals.element("ui-box", [EngineHost.attrs_s(props, box_names, Look.box_values)], [content])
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
		Signals.element(
			"ui-group-box",
			UiAttrs.group_box_static([Signals.attr_s("title", props.title)], Signals.attr, props),
			[content],
		)

	## Side by side, or the primary pane above the secondary pane.
	SplitAxis : Look.SplitAxis

	## The native divider's thickness and appearance.
	SplitDivider : Look.SplitDivider

	## Both panes visible, the primary hidden or the secondary hidden.
	SplitCollapse : Look.SplitCollapse

	## Each pane holds one element. Use a stack for several controls.
	SplitPanes(ctx) : { primary : Elem(ctx), secondary : Elem(ctx) }

	## Whether a side pane is shown in a window that has nothing remembered.
	PaneState : Look.PaneState

	## The widths that a person can drag a pane to. `Standard` leaves them to
	## AppKit, and `Between` gives them in points.
	PaneWidth : Look.PaneWidth

	## How a pane at the side of a window opens, and how wide it can be.
	SidePaneProps(ctx) := {
		opening : PaneState ?? Shown,
		width : PaneWidth ?? Standard,
		background : Signal(ctx, PaneBackground) ?? Signals.const(Standard),
	}

	## What is behind a side pane, up to the top of the window. `Standard` is AppKit's
	## own: a material for a sidebar, and the window's background for an inspector.
	PaneBackground : Look.PaneBackground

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
		attrs = UiAttrs.require(UiAttrs.panes_remember([], Signals.attr, props.remember))
		Signals.element("ui-panes", attrs, side_pane("sidebar", props.sidebar).append(Signals.element("ui-pane", [], [content])).concat(side_pane("inspector", props.inspector)))
	}

	## Distances are points along the split axis. AppKit owns the divider
	## position. The app owns `collapsed` and can accept a user's request
	## to hide or restore a pane by changing that signal.
	SplitProps(ctx) := {
		label : Signal(ctx, Str) ?? Signals.const(""),
		focus_name : FocusName(ctx) ?? Unnamed,
		axis : SplitAxis ?? SideBySide,
		opening_primary : U32 ?? 260,
		min_primary : U32 ?? 140,
		min_secondary : U32 ?? 180,
		divider : SplitDivider ?? Thin,
		divider_tint : Signal(ctx, Tint) ?? Signals.const(Standard),
		remember : [Forget, Remember(Str)] ?? Forget,
		collapsed : Signal(ctx, SplitCollapse) ?? Signals.const(Expanded),
		on_collapse : [Ignored, Handled(HandlerOf(ctx, SplitCollapse))] ?? Ignored,
		width : Length ?? Fill,
		height : Length ?? Fill,
	}

	## Put two panes on either side of a draggable divider. Each pane needs
	## one element, even if its content disappears. Put a conditional that
	## can return `SignalsUi.empty()` inside a `SignalsUi.box`. Give each remembered split
	## a distinct nonempty name. Specs ignore saved positions.
	split : SplitProps(ctx), SplitPanes(ctx) -> Elem(ctx)
	split = |props, sides| {
		var $attrs = add_set_s([], "label", props.label, "")
			|> UiAttrs.split_static(Signals.attr, props)
			|> add_set_s("divider-tint", props.divider_tint.map(Look.tint_word), Look.usual.tint)
			|> add_set_s("collapsed", props.collapsed.map(ListWords.split_collapse_word), Look.usual.collapse)
			|> UiAttrs.split_remember(Signals.attr, props.remember)
			|> UiAttrs.require
		match props.on_collapse {
			Ignored => {}
			Handled(handler) => {
				$attrs = $attrs.append(Signals.on("collapse", handler.from_payload_by(Signals.const({}), |_, word|
					UiAttrs.require(UiAttrs.decode_split_collapse(word)))))
			}
		}
		Signals.element(
			"ui-split",
			add_focus($attrs, props.focus_name),
			[sides.primary, sides.secondary],
		)
	}

	## The direction an area scrolls. Content lays out top to bottom for
	## `Vertical` and `Both`, and leading to trailing for `Horizontal`.
	ScrollAxis : Look.ScrollAxis

	## A scroll area. It opens `opening_height` points high (the window opens
	## to fit it) and from then on the window decides its height, within
	## `height`. A window holding a scroll area or a list stops growing to
	## fit its content: the scroll area takes the slack. `opening_width` is
	## the preferred starting width for `Horizontal` and `Both`.
	ScrollProps : Look.ScrollProps

	## A scroll area holding `content`, which may stand for several elements.
	## Vertical content fills the viewport's width. Horizontal content
	## lays out in a row. In `Both`, content keeps its natural width.
	## Use `overflow: Clip` for a label that should scroll without wrapping.
	scroll : ScrollProps, Elem(ctx) -> Elem(ctx)
	scroll = |props, content|
		Signals.element("ui-scroll", UiAttrs.scroll([], Signals.attr, props), [content])

	## How wide a column is. A `Fill` column takes the room that the others leave in
	## the list, but never less than its `min_width`. Several share that room
	## equally. A person who drags the edge of a column gives it a width that it keeps.
	ColumnWidth : Look.ColumnWidth

	## One named column under a header. Widths are in points.
	Column : Look.Column

	## A headerless list, or a table whose row children follow this declaration.
	Columns : Look.Columns

	## The lines of a list or an outline: under each row, and between named columns.
	## Without named columns there are no lines between columns. The usual colour is AppKit's.
	## Another one gets stronger with Increase Contrast.
	GridLines : Look.GridLines

	## The frame around a list, an outline, tiles or a text area. `Bezel` is
	## AppKit's own. `NoBorder` leaves it out, for one that reaches the edges of its
	## window, pane or box. A text area with `background: Clear` as well has no room
	## around its text, so give it a `SignalsUi.box` with padding.
	AreaBorder : Look.AreaBorder

	## The table's native style. Automatic follows the list's placement.
	ListStyle : Look.ListStyle

	## The shape behind a selected row or tile. `Automatic` is AppKit's for the style of the
	## list, and slightly rounded for a tile. `Square` has corners. `Pill` has round ends,
	## whose radius is 18 points at most, so that they stay clear of the text in a high row.
	## `Rounded` has a radius of the app's own in points, up to half the height and the width.
	SelectionShape : Look.SelectionShape

	## The column and direction shown in the header. The app sorts the rows.
	ColumnSort : Look.ColumnSort

	## The rows of a `table_list` or an `ordered_list`, and whether the user can select them.
	## `Rows` is a table whose rows only show something. The other two take a
	## selectable table (`Signals.selectable_table`), which also holds what is
	## selected: at most one row, or any number.
	TableRows(ctx, st, k, v) : [Rows(Signals.Cell(st, Signals.Table(k, v))), SelectOne(Selecting(ctx, st, k, v)), SelectMany(Selecting(ctx, st, k, v))]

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
		table : Signals.SelectableTable(st, k, v),
		on_change : [Ignored, Handled(HandlerOf(ctx, Signals.Chosen(k)))] ?? Ignored,
		on_activate : [Ignored, Handled(HandlerOf(ctx, k))] ?? Ignored,
		menu : (Signal(ctx, List(k)) -> List(Elem(ctx))) ?? |_| [],
	}

	## The rows of an `ordered_list`, as `TableRows` for an ordered table.
	OrderedRows(ctx, st, k, v) : [Rows(Signals.Cell(st, Signals.OrderedTable(k, v))), SelectOne(SelectingOrdered(ctx, st, k, v)), SelectMany(SelectingOrdered(ctx, st, k, v))]

	## `Selecting` for an ordered table (`Signals.selectable_ordered_table`).
	##
	## `on_move` lets the user drag rows, in the list and to another list of the
	## same table that has an `on_move` too. The other one's handler then runs. It gets the
	## `keys` of the rows, chosen as for `menu`, and the `place` where they go:
	##
	## ```roc
	## on_move: Handled(Signals.handle(|{ keys, place }| [cells.tasks.rows.update(|table| table.apply(keys.map(|key| Move(key, place))))]))
	## ```
	##
	## `Before` names the next row that the list shows, never one of `keys`. `Last` is
	## the end of the table, also behind rows that the filter hides. The place is never `First`
	## or `After`, so the rows keep their order. The handler doesn't run if the rows
	## are there already. With `on_move`, dragging moves rows and selects none. The rows of
	## `Rows` can't be dragged, because nothing selects them for a menu command either. Give the
	## app menu commands that do the same, for the keyboard and for VoiceOver.
	SelectingOrdered(ctx, st, k, v) := {
		table : Signals.SelectableOrderedTable(st, k, v),
		on_change : [Ignored, Handled(HandlerOf(ctx, Signals.Chosen(k)))] ?? Ignored,
		on_activate : [Ignored, Handled(HandlerOf(ctx, k))] ?? Ignored,
		on_move : [Ignored, Handled(HandlerOf(ctx, Signals.Moved(k)))] ?? Ignored,
		menu : (Signal(ctx, List(k)) -> List(Elem(ctx))) ?? |_| [],
	}

	## What a `table_list` or an `ordered_list` keeps for itself: which rows it draws, and which its
	## menu was opened for.
	ListState(k) :: { window : Signals.Window, meant : List(k), menus : U64 }

	## What the menu of a `paged_list` keeps: the rows that it was opened for.
	PageMenu :: { meant : RowSet.Rows, menus : U64 }

	## Whether a section header stays pinned while its section scrolls.
	## `Auto` floats in `list` and scrolls in the others.
	SectionHeaders : Look.SectionHeaders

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
		sort : Signal(ctx, ColumnSort) ?? Signals.const(Unsorted),
		on_sort : [Ignored, Handled(HandlerOf(ctx, ColumnSort))] ?? Ignored,
		filter : Signal(ctx, Str) ?? Signals.const(""),
		on_deselect : [Ignored, Handled(Handler(ctx))] ?? Ignored,
		allows_empty_selection : Bool ?? Bool.True,
		focus_name : FocusName(ctx) ?? Unnamed,
		opening_height : U32 ?? 320,
		height : Length ?? AtLeast(120),
		width : Length ?? FillAtLeast(240),
	}

	## A scrolling table whose rows are the elements of `rows`: an
	## `Signals.table_view` (or `each`) of `row`s. AppKit draws only the rows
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
	list = |props, rows| Signals.element("ui-list", list_attrs(props, "one"), [rows])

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
		filter : Signal(ctx, Str) ?? Signals.const(""),
		allows_empty_selection : Bool ?? Bool.True,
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
		plan : (q -> Signals.QueryPlan(k, v, s)),
		initial_rows : U64 ?? 40,
	}

	## A list of the rows of a table that draws only the rows around those in
	## sight: the list keeps the view's window itself and moves it as the user
	## scrolls, and the table is sized for every row the query keeps. Mounting
	## it, holding it and a filter that lets many rows in or out cost the rows
	## drawn (a screenful or two), not the table; a row scrolled into sight is
	## drawn then. The template returns a `table_row`. Its context is the
	## list's (`Signals.In(ctx, SignalsUi.ListState(k))`); cells read and write there as
	## anywhere, and a signal of the enclosing context enters with `lift`.
	##
	## `rows` says whether the user can select rows. A row stays selected
	## while the query hides it, and leaves the selection with the table.
	## The page holds the whole table. Use a `paged_list` for rows that a worker
	## has, such as those of a database.
	## VoiceOver names the control from `props.label`.
	##
	## ```roc
	## SignalsUi.table_list({ label: "Contacts" }, SelectMany({ table: cells.contacts }), { query: cells.search.signal(), plan }, |key, contact| SignalsUi.table_row({}, [SignalsUi.text(contact.signal().map(|c| c.name))]))
	## ```
	table_list : ListProps(ctx), TableRows(Signals.In(ctx, ListState(k)), st, k, v), ListView(Signals.In(ctx, ListState(k)), q, k, v, s), (Signal(Signals.ViewRow(Signals.In(ctx, ListState(k)), k), k), Signals.State(Signals.ViewRow(Signals.In(ctx, ListState(k)), k), v) -> TableRow(Signals.ViewRow(Signals.In(ctx, ListState(k)), k))) -> Elem(ctx)
		where [ctx.store : () -> Signals.Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, q.is_eq : q, q -> Bool, s.order_relative_to : s, s -> [Before, Same, After]]
	table_list = |props, rows, view, template| windowed_list(
		"table_list",
		props,
		view.initial_rows,
		rows,
		Fixed,
		|rows_near, table, ranges, draw| Signals.table_view(table, { query: view.query, plan: view.plan, window: rows_near, count: Counted("view-rows"), ranges }, draw),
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
	## SignalsUi.ordered_list({ label: "Tasks" }, SelectOne({ table: cells.tasks }), { query: cells.filter.signal(), keep }, |key, task| SignalsUi.table_row({}, [SignalsUi.text(task.signal().map(|t| t.title))]))
	## ```
	ordered_list : OrderedListProps(ctx), OrderedRows(Signals.In(ctx, ListState(k)), st, k, v), OrderedListView(Signals.In(ctx, ListState(k)), q, k, v), (Signal(Signals.ViewRow(Signals.In(ctx, ListState(k)), k), k), Signals.State(Signals.ViewRow(Signals.In(ctx, ListState(k)), k), v) -> TableRow(Signals.ViewRow(Signals.In(ctx, ListState(k)), k))) -> Elem(ctx)
		where [ctx.store : () -> Signals.Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, q.is_eq : q, q -> Bool]
	ordered_list = |props, rows, view, template| windowed_list(
		"ordered_list",
		unsorted(props),
		view.initial_rows,
		rows,
		match rows {
			SelectOne({ table, on_move: Handled(handler), .. }) | SelectMany({ table, on_move: Handled(handler), .. }) => Movable({ table: Signals.table_number(table), handler })
			_ => Fixed
		},
		|rows_near, table, ranges, draw| Signals.ordered_view_where(table, { query: view.query, keep: view.keep, window: rows_near, count: Counted("view-rows"), ranges }, draw),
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
		on_window : HandlerOf(ctx, Signals.Window),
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
		menu : (Signal(Signals.In(ctx, PageMenu), RowSet.Rows) -> List(Elem(Signals.In(ctx, PageMenu)))) ?? |_| [],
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
	## SignalsUi.paged_list(
	##     { label: "Contacts", filter: page.map(|{ question, .. }| question.search) },
	##     {
	##         page,
	##         key: |{ id, .. }| id.to_str(),
	##         on_window: Signals.handle(|asked| [cells.wanted.set(asked)]),
	##         selection: SelectMany({
	##             chosen: cells.chosen.signal(),
	##             line: |{ id, .. }| Row(id),
	##             on_gesture: Signals.handle(|gesture| [cells.chosen.update(|set| set.asked(gesture))]),
	##         }),
	##     },
	##     |contact| SignalsUi.table_row({}, [SignalsUi.text(contact.item().map(|{ name, .. }| name), {})]),
	## )
	## ```
	paged_list : ListProps(ctx), PageSource(ctx, q, item), (Signals.RowRef(ctx, item) -> TableRow(Signals.Row(ctx, item))) -> Elem(ctx)
		where [q.is_eq : q, q -> Bool, item.is_eq : item, item -> Bool]
	paged_list = |props, { page, key, on_window, selection }, template| {
		match props.on_deselect {
			Ignored => {}
			Handled(_) => crash "SignalsUi.paged_list: a click beside the rows is a gesture like any other, so use on_gesture in place of on_deselect"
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
					Signals.attr_s(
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
						Signals.attr_s(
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
		Signals.element(
			"ui-list",
			page_attrs(props, mode, page, on_window).concat(attrs),
			menus.concat([page_marker(page), Signals.each(page.map(|{ rows, .. }| page_rows(rows, key)), drawn)]),
		)
	}

	## Whether a row in a list is an item or a section header.
	RowKind : Look.RowKind

	## Whether the app has selected this row.
	RowSelection : Look.RowSelection

	## One row of a `list`, with app-owned selection.
	RowProps(ctx) := {
		kind : Signal(ctx, RowKind) ?? Signals.const(Item),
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
		Signals.element(
			"ui-row",
			add_handler(
				UiAttrs.horizontal_attrs(
					[
						Signals.attr_s("selected", props.selected.map(ListWords.selected_word)),
						Signals.on("select", props.on_select),
					],
					Signals.attr,
					{ spacing: props.spacing, padding: props.padding, align: props.align, distribution: Gravity, width: Fill, height: Auto, squeeze: Standard },
				)
					|> add_set_s("kind", props.kind.map(ListWords.row_kind_word), Look.usual.row_kind),
				"activate",
				props.on_activate,
			),
			kids,
		)

	## How a row of a `table_list`, an `ordered_list` or a `paged_list` looks. The list says which rows are selected
	## and handles their clicks. A `SectionHeader` can't be selected, and the
	## table's `selectable` or the page's `line` must say the same.
	TableRowProps(ctx) := {
		kind : Signal(ctx, RowKind) ?? Signals.const(Item),
		spacing : U32 ?? 8,
		padding : Insets ?? Zero,
		align : VerticalAlign ?? Center,
	}

	## A row for the template of a `table_list`, an `ordered_list` or a `paged_list`.
	TableRow(ctx) :: { attrs : List(Signals.Attr(ctx)), kids : List(Elem(ctx)) }

	## A row of a `table_list`, an `ordered_list` or a `paged_list`, with its children laid out as in `row`.
	table_row : TableRowProps(ctx), List(Elem(ctx)) -> TableRow(ctx)
	table_row = |props, kids| {
		attrs: UiAttrs.horizontal_attrs(List.with_capacity(3), Signals.attr, { spacing: props.spacing, padding: props.padding, align: props.align, distribution: Gravity, width: Fill, height: Auto, squeeze: Standard })
			|> add_set_s("kind", props.kind.map(ListWords.row_kind_word), Look.usual.row_kind),
		kids,
	}

	# --- Outlines ---

	## Whether a row has children and shows them.
	Disclosure : Look.Disclosure

	## Which change the user requested with the triangle or arrow keys.
	DiscloseRequest : Look.DiscloseRequest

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
		Signals.element(
			"ui-outline-row",
			add_handler(
				UiAttrs.horizontal_attrs(
					[
						Signals.attr_s("depth", props.depth.map(|n| n.to_str())),
						Signals.attr_s("disclosure", props.disclosure.map(ListWords.disclosure_word)),
						Signals.attr_s("selected", props.selected.map(ListWords.selected_word)),
						Signals.on("select", props.on_select),
						Signals.on("disclose", props.on_disclose.from_payload_by(Signals.const({}), |_, word|
							UiAttrs.require(UiAttrs.decode_disclose_request(word)))),
					],
					Signals.attr,
					{ spacing: 8, padding: Zero, align: Center, distribution: Gravity, width: Fill, height: Auto, squeeze: Standard },
				),
				"activate",
				props.on_activate,
			),
			kids,
		)

	## Whether an outline accepts no selection, one selected row, or multiple selected rows.
	OutlineSelection : Look.OutlineSelection

	## A tree or tree table. VoiceOver names it from `label`.
	OutlineProps(ctx) := {
		label : Signal(ctx, Str),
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
		sort : Signal(ctx, ColumnSort) ?? Signals.const(Unsorted),
		on_sort : [Ignored, Handled(HandlerOf(ctx, ColumnSort))] ?? Ignored,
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
		Signals.element(
			"ui-outline",
			[Signals.attr_s("label", props.label.map(label_attr_word))]
				|> add_set_s("sort", props.sort.map(ListWords.sort_word), Look.usual.sort)
				|> UiAttrs.outline_static(Signals.attr, props)
				|> UiAttrs.require
				|> add_sort_handler(props.on_sort)
				|> add_handler("deselect", props.on_deselect),
			[rows],
		)

	## The size in points of each tile in a grid. Both dimensions must be positive.
	TileSize : Look.TileSize

	## One tile reads its selection from the app.
	TileProps(ctx) := {
		selected : Signal(ctx, RowSelection),
		on_select : Handler(ctx),
		on_activate : [Ignored, Handled(Handler(ctx))] ?? Ignored,
	}

	## Stack the children vertically in a fixed-size grid cell.
	tile : TileProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	tile = |props, children|
		Signals.element(
			"ui-tile",
			add_handler([Signals.attr_s("selected", props.selected.map(ListWords.selected_word)), Signals.on("select", props.on_select)], "activate", props.on_activate),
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
		Signals.element(
			"ui-tiles",
			List.with_capacity(5)
				.append(Signals.attr_s("label", props.label.map(label_attr_word)))
				|> UiAttrs.tiles_static(Signals.attr, props)
				|> UiAttrs.require
				|> add_handler("deselect", props.on_deselect),
			[items],
		)

	## The table, query and row template for `table_tiles`.
	TileSource(ctx, st, q, k, v, s) : {
		table : Signals.Cell(st, Signals.Table(k, v)),
		view : ListView(Signals.In(ctx, Signals.Window), q, k, v, s),
		tile : (Signal(Signals.ViewRow(Signals.In(ctx, Signals.Window), k), k), Signals.State(Signals.ViewRow(Signals.In(ctx, Signals.Window), k), v) -> Elem(Signals.ViewRow(Signals.In(ctx, Signals.Window), k))),
	}

	## Draw a window of tiles around the visible rows. Keep selection and
	## other persistent state in the store so it survives a change of window.
	table_tiles : TilesProps(ctx), TileSource(ctx, st, q, k, v, s) -> Elem(ctx)
		where [ctx.store : () -> Signals.Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, q.is_eq : q, q -> Bool, s.order_relative_to : s, s -> [Before, Same, After]]
	table_tiles = |props, source| {
		view = source.view
		if view.initial_rows == 0 {
			crash "SignalsUi.table_tiles: initial_rows must be positive"
		}
		Signals.state(
			ListWords.opening_window(view.initial_rows),
			|row_window|
				Signals.element(
					"ui-tiles",
					List.with_capacity(7)
						.append(Signals.attr_s("label", props.label.lift().map(label_attr_word)))
						.append(Signals.attr_s("window-start", row_window.signal().map(|w| w.start.to_str())))
						.append(Signals.on("window", row_window.set_value(|_, asked| UiAttrs.require(UiAttrs.decode_window_range(asked)))))
						|> UiAttrs.tiles_static(Signals.attr, props)
						|> UiAttrs.require
						|> add_handler(
							"deselect",
							match props.on_deselect {
								Ignored => Ignored
								Handled(handler) => Handled(handler.lift())
							},
						),
					[Signals.table_view(source.table, { query: view.query, plan: view.plan, window: row_window.signal(), count: Counted("view-rows") }, source.tile)],
				),
		)
	}

	# --- Text ---

	## The font of what is in a part of the page.
	FontProps(ctx) := { design : Signal(ctx, Design) ?? Signals.const(Inherited) }

	## `content` in another design of the system font: every text, control,
	## label, placeholder and table heading in it, also in its sheets and
	## popovers. A text that names a design keeps its own, and the innermost
	## `font` wins. It adds no view: `content` keeps its place.
	## `SignalsUi.font({ design: Signals.const(Rounded) }, page)`.
	font : FontProps(ctx), Elem(ctx) -> Elem(ctx)
	font = |props, content|
		Signals.element("ui-font", add_set_s([], "design", props.design.map(|design| Look.design_word(design, Standard)), Look.usual.design), [content])

	## Text defaults to the system's `Body` style and `Label` colour. It shows
	## an ellipsis at the end if it exceeds the available width.
	TextProps : Look.TextProps

	## Text: `SignalsUi.text("To-do", { style: Title1 })`. A literal is constant;
	## `"${count} left"` or a mapped signal follows its value.
	text : Signal(ctx, Str), TextProps -> Elem(ctx)
	text = |content, props| Signals.element("ui-text", UiAttrs.add_text_look([], Signals.attr, props), [Signals.text_s(content)])

	## Whether a label can be edited in place.
	EditingMode : Look.EditingMode

	InlineEditExit : Look.InlineEditExit

	## A label with the same style and sizing options as ordinary list text.
	EditableTextProps(ctx) := {
		on_commit : HandlerOf(ctx, Str),
		validation : [Unchecked, Validate({ invalid : Signal(ctx, Bool), on_exit : HandlerOf(ctx, InlineEditExit) })] ?? Unchecked,
		label : Signal(ctx, Str) ?? Signals.const(""),
		editing : Signal(ctx, EditingMode) ?? Signals.const(Editable),
		style : TextStyle ?? Body,
		color : Signal(ctx, Color) ?? Signals.const(Label),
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
	## With `Validate`, `on_commit` gets every Return. If `invalid` is true
	## after its turn, editing continues. Leaving reports `Departed(draft)`
	## instead of committing; Escape reports `Cancelled`.
	## `background` is behind the text only during an edit. A `tint` is the colour of the
	## caret and, in a pale form, of the selected text.
	editable_text : Signal(ctx, Str), EditableTextProps(ctx) -> Elem(ctx)
	editable_text = |value, props| {
		base = [Signals.attr_s("value", value), Signals.on("commit", props.on_commit)]
		attrs = match props.validation {
			Unchecked => base
			Validate({ invalid, on_exit }) => base.concat([
				Signals.attr_s("invalid", invalid.map(Look.bool_word)),
				Signals.on("edit-departure", on_exit.from_payload_by(Signals.const({}), |_, draft| Departed(draft))),
				Signals.on("edit-cancel", on_exit.from_payload_by(Signals.const({}), |_, _| Cancelled)),
			])
		}
		Signals.element(
			"ui-editable-text",
			attrs
				|> add_set_s("label", props.label, "")
				|> add_set_s("editing", props.editing.map(ListWords.editing_mode_word), Look.usual.editing)
				|> add_set_s("color", props.color.map(Look.color_word), Look.usual.color)
				|> UiAttrs.editable_text_static(Signals.attr, props),
			[],
		)
	}

	## Text whose look follows a signal:
	## `SignalsUi.text_s(total, over.map(|o| if (o) { color: Red } else {}))`.
	text_s : Signal(ctx, Str), Signal(ctx, TextProps) -> Elem(ctx)
	text_s = |content, props|
		match EngineHost.constant_value(props) {
			Ok(fixed) => text(content, fixed)
			Err(Varies) => Signals.element("ui-text", [EngineHost.attrs_s(props, text_names, Look.text_values)], [Signals.text_s(content)])
		}

	## Whether a status text is announced when it changes, and how urgently.
	Announcement : Look.Announcement

	## How soon a spoken announcement is presented.
	Politeness : Look.Politeness

	## A status text announces changes politely by default and uses ordinary text styling.
	StatusTextProps : Look.StatusTextProps

	## A visible label that announces text changes without moving focus.
	## Its initial text is silent, as are blank and whitespace-only values.
	status_text : Signal(ctx, Str), StatusTextProps -> Elem(ctx)
	status_text = |content, props|
		Signals.element(
			"ui-status-text",
			UiAttrs.status_text_static([Signals.attr_s("text", content)], Signals.attr, props),
			[],
		)

	## An announcement's sequence number identifies the event. Give repeated
	## messages fresh numbers, and use empty text to start silently.
	AnnouncementEvent : Look.AnnouncementEvent

	## Announces each new event with non-blank text, including at mount.
	## Takes no space and leaves focus in place.
	announce : Signal(ctx, AnnouncementEvent) -> Elem(ctx)
	announce = |event| Signals.element("ui-announce", announce_attrs(event), [])

	## Encode the face, asset and family after checking them for invalid fields.
	encode_packaged_font = Look.encode_packaged_font

	## Read a packaged font attribute without crashing on malformed input.
	decode_packaged_font = Look.decode_packaged_font

	# --- Controls ---

	## How prominently the window presents an alert.
	AlertStyle : Look.AlertStyle

	## The Cancel button answers Escape. A Destructive button warns of a change that cannot be undone.
	AlertButtonRole : Look.AlertButtonRole

	## Whether an alert shows AppKit's suppression checkbox and its label.
	AlertSuppression : Look.AlertSuppression

	## The app controls whether its window is asking the question.
	AlertPresentation : Look.AlertPresentation

	## One answer to a question. Return chooses the Default button, or the first non-destructive button.
	AlertButton(ctx) := {
		title : Str,
		on_press : HandlerOf(ctx, {}),
		role : AlertButtonRole ?? Normal,
	}

	## A question has one to three answers. At most one can be Cancel and one can be Default.
	AlertProps(ctx) := {
		presentation : Signal(ctx, AlertPresentation),
		buttons : List(AlertButton(ctx)),
		detail : Signal(ctx, Str) ?? Signals.const(""),
		style : AlertStyle ?? Informational,
		suppression : AlertSuppression ?? NoSuppression,
		suppressed : Bool ?? Bool.False,
	}

	## Check a list assembled by the app before passing it to `alert`.
	validate_alert_buttons : List(AlertButton(ctx)) -> Try(List(AlertButton(ctx)), [EmptyButtons, TooManyButtons(U64), MultipleCancelButtons, MultipleDefaultButtons])
	validate_alert_buttons = |buttons| {
		UiWords.validate_alert_roles(buttons.map(|answer| answer.role))?
		Ok(buttons)
	}

	## Ask a question in a native sheet while `presentation` is `Presented`.
	## Set it to `Dismissed` in each answer's handler to close the alert.
	## Leaving it presented asks the question again. It takes no layout space.
	alert : Signal(ctx, Str), AlertProps(ctx) -> Elem(ctx)
	alert = |message, { presentation, buttons, detail, style, suppression, suppressed }| {
		count = buttons.len()
		var $i = 0.U64
		var $cancels = 0.U64
		var $defaults = 0.U64
		while $i < count {
			match buttons.get($i) {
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
		static_attrs = UiAttrs.alert_static([], Signals.attr, { style, suppression, suppressed })
		Signals.when(
			presentation.map(|state| state == Presented),
			|| Signals.element(
				"ui-alert",
				static_attrs
					|> add_set_s("detail", detail, Look.usual.detail),
				[Signals.text_s(message)].concat(
					buttons.map(
						|answer| Signals.element(
							"ui-alert-button",
							UiAttrs.alert_button_role([Signals.on("click", answer.on_press.from_payload_by(Signals.const({}), |_, _| {}))], Signals.attr, answer.role),
							[Signals.text(answer.title)],
						),
					),
				),
			),
			|| empty(),
		)
	}

	## Whether the sheet is attached to its owner window or waiting to attach.
	SheetPresentation : Look.SheetPresentation

	## An attached form with a dismissal handler, optional accessible label, and optional resizing.
	SheetProps(ctx) := {
		presentation : Signal(ctx, SheetPresentation),
		on_cancel : HandlerOf(ctx, {}),
		label : Signal(ctx, Str) ?? Signals.const(""),
		resizable : Signal(ctx, Bool) ?? Signals.const(Bool.False),
	}

	## Present content as a window-attached sheet. The declaration takes no layout
	## space. Its content and local state live only while it is presented.
	## Change presentation to Dismissed in on_cancel to close it.
	sheet : SheetProps(ctx), Elem(ctx) -> Elem(ctx)
	sheet = |props, content|
		Signals.when(
			props.presentation.map(|state| state == Presented),
			|| Signals.element(
				"ui-sheet",
				[Signals.attr_s("label", props.label), Signals.on("cancel", props.on_cancel.from_payload_by(Signals.const({}), |_, _| {}))]
					|> add_set_s("resizable", props.resizable.map(Look.bool_word), Look.usual.sheet_resizable),
				[content],
			),
			|| empty(),
		)

	## A button: `on_press` runs when it is clicked.
	ButtonProps(ctx) := {
		focus_name : FocusName(ctx) ?? Unnamed,
		on_press : HandlerOf(ctx, Signals.Click),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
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
	## enabled by default: `SignalsUi.button("Save", { on_press: saved })`.
	button : Signal(ctx, Str), ButtonProps(ctx) -> Elem(ctx)
	button = |title, props|
		Signals.element(
			"ui-button",
			UiAttrs.button_look([Signals.on_click(props.on_press)], Signals.attr, Look.role_word(props.role), props.height, props)
				|> add_set_s("enabled", props.enabled.map(Look.bool_word), Look.usual.enabled)
				|> add_focus(props.focus_name),
			[Signals.text_s(title)],
		)

	## The link runs `on_press` on activation and is enabled by default.
	LinkProps(ctx) := {
		focus_name : FocusName(ctx) ?? Unnamed,
		on_press : HandlerOf(ctx, Signals.Click),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		tint : Tint ?? Standard,
		size : ControlSize ?? Regular,
		width : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## A clickable link in the system link colour, or in its `tint`. VoiceOver reads its
	## title as a link, and Space activates it when it has keyboard focus.
	link : Signal(ctx, Str), LinkProps(ctx) -> Elem(ctx)
	link = |title, props|
		Signals.element(
			"ui-link",
			UiAttrs.link_look([Signals.on_click(props.on_press)], Signals.attr, props)
				|> add_set_s("enabled", props.enabled.map(Look.bool_word), Look.usual.enabled)
				|> add_focus(props.focus_name),
			[Signals.text_s(title)],
		)

	## The submit button is enabled by default. It uses the enclosing form's
	## `on_submit` handler.
	SubmitProps(ctx) := {
		focus_name : FocusName(ctx) ?? Unnamed,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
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
		Signals.element(
			"ui-button",
			UiAttrs.button_look([Signals.attr("submit", "")], Signals.attr, "default", props.height, props)
				|> add_set_s("enabled", props.enabled.map(Look.bool_word), Look.usual.enabled)
				|> add_focus(props.focus_name),
			[Signals.text_s(title)],
		)

	## A control's VoiceOver name. Empty and whitespace-only labels are unnamed.
	AccessibleLabel : Look.AccessibleLabel

	## Use `Str.trim` to detect blank labels and send every other label verbatim.
	accessible_label = Look.accessible_label

	## Encode an unnamed control as an empty attribute to clear its native label.
	label_attr_word = Look.label_attr_word

	## `Hidden` names the control for VoiceOver. `Above` and `Leading` also show the label beside it.
	## A visible label fades while the control is disabled.
	LabelPlacement : Look.LabelPlacement

	## The frame of a field. `Bezel` is AppKit's own, with AppKit's colours.
	## `NoBorder` leaves it out, and only then do the colours apply, because AppKit
	## doesn't fill the whole of a field that has a bezel.
	FieldBorder : Look.FieldBorder

	## The colours of a field without a border. The placeholder has a faint form
	## of `color`. With `Clear`, what lies behind the field shows through.
	FieldColors : Look.FieldColors

	## A single-line text field; `on_input` receives the text on every edit. A `tint` on
	## this and every other field that a person types in is the colour of the caret and,
	## in a pale form, of the selected text.
	TextFieldProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName(ctx) ?? Unnamed,
		on_input : Handler(ctx),
		placeholder : Signal(ctx, Str) ?? "",
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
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
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: Framed({ width: props.width, height: props.height, squeeze: props.squeeze }) })
		labeled = { tag: "ui-text-field", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		wrap_labeled(
			labeled,
			control_attrs(labeled, 1)
				.append(edited_text(value, props.on_input))
				|> add_set_s("placeholder", props.placeholder, Look.usual.placeholder)
				|> UiAttrs.text_field_look(Signals.attr, props)
				|> add_set_s("enabled", props.enabled.map(Look.bool_word), Look.usual.enabled),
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
	TokenStyle : Look.TokenStyle

	## The handler receives the entire requested list after a token edit.
	TokenFieldProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName(ctx) ?? Unnamed,
		on_change : HandlerOf(ctx, List(Str)),
		completions : [NoCompletions, Completing(TokenCompletions(ctx))] ?? NoCompletions,
		style : TokenStyle ?? Standard,
		placeholder : Signal(ctx, Str) ?? "",
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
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
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: Framed({ width: props.width, height: Auto, squeeze: props.squeeze }) })
		labeled = { tag: "ui-token-field", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		attrs = control_attrs(labeled, 2)
			.append(Signals.attr_s("tokens", tokens.map(UiWords.token_lines)))
			.append(Signals.on("change", props.on_change.from_payload_by(Signals.const({}), |_, word|
				UiWords.parse_token_lines(word))))
			|> add_set_s("placeholder", props.placeholder, Look.usual.placeholder)
			|> UiAttrs.token_field_look(Signals.attr, props)
			|> add_set_s("enabled", props.enabled.map(Look.bool_word), Look.usual.enabled)
		wrap_labeled(
			labeled,
			match props.completions {
				NoCompletions => attrs
				Completing(completions) =>
					attrs
						.append(Signals.attr_s("completions", completions.matches.map(UiWords.token_lines)))
						.append(Signals.on("typing", completions.on_typing))
			},
		)
	}

	## An undirected range of Unicode scalar offsets. Equal endpoints mark a caret.
	TextRange : Look.TextRange

	## Place an insertion point before the scalar at `offset`.
	caret_at = Look.caret_at

	## The field's text and selection, updated together after an edit.
	TextState : Look.TextState

	## Receive committed edits and selection moves separately. Accept a move by
	## saving the range in the field's state. Ignoring it holds the caret still.
	CaretFieldProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		on_edit : HandlerOf(ctx, TextState),
		on_select : HandlerOf(ctx, TextRange),
		focus_name : FocusName(ctx) ?? Unnamed,
		placeholder : Signal(ctx, Str) ?? "",
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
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
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: Framed({ width: props.width, height: props.height, squeeze: props.squeeze }) })
		labeled = { tag: "ui-text-field", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		wrap_labeled(
			labeled,
			control_attrs(labeled, 3)
				.append(
					Signals.attr_edited({
						name: "value",
						value: state.map(|current| current.text),
						event: "edit",
						shown: UiWords.edited_text,
						on_edit: props.on_edit.from_payload_by(Signals.const({}), |_, payload|
							UiAttrs.require(UiAttrs.decode_text_state(payload))),
					}),
				)
				.append(Signals.attr_s("selection", state.map(|current| UiWords.text_range_word(current.selection))))
				.append(Signals.on("select", props.on_select.from_payload_by(Signals.const({}), |_, word|
					UiAttrs.require(UiAttrs.decode_text_range(word)))))
				|> add_set_s("placeholder", props.placeholder, Look.usual.placeholder)
				|> UiAttrs.text_field_look(Signals.attr, props)
				|> add_set_s("enabled", props.enabled.map(Look.bool_word), Look.usual.enabled),
		)
	}

	## Name the field for VoiceOver. The input handler receives the actual text.
	SecureFieldProps(ctx) := {
		focus_name : FocusName(ctx) ?? Unnamed,
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		on_input : Handler(ctx),
		placeholder : Signal(ctx, Str) ?? "",
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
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
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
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
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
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
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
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
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.True, placement: props.label_placement, frame: Framed({ width: props.width, height: props.height, squeeze: Standard }) })
		labeled = { tag: "ui-text-area", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		wrap_labeled(
			labeled,
			control_attrs(labeled, 1)
				.append(edited_text(value, props.on_input))
				|> UiAttrs.text_area_look(Signals.attr, props)
				|> add_set_s("enabled", props.enabled.map(Look.bool_word), Look.usual.enabled),
		)
	}

	## A checkbox; `on_change` receives its new state.
	CheckboxProps(ctx) := {
		focus_name : FocusName(ctx) ?? Unnamed,
		checked : Signal(ctx, Bool),
		on_change : HandlerOf(ctx, Bool),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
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
		Signals.element(
			"ui-checkbox",
			[
				Signals.attr_s("title", title),
				Signals.attr_s("checked", props.checked.map(Look.bool_word)),
				Signals.on_checked(props.on_change),
			]
				|> add_set_s("enabled", props.enabled.map(Look.bool_word), Look.usual.enabled)
				|> UiAttrs.checkbox_look(Signals.attr, props)
				|> add_focus(props.focus_name),
			[],
		)

	## A switch; `on_change` receives its new state.
	ToggleSwitchProps(ctx) := {
		focus_name : FocusName(ctx) ?? Unnamed,
		checked : Signal(ctx, Bool),
		label_placement : LabelPlacement ?? Hidden,
		on_change : HandlerOf(ctx, Bool),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		size : ControlSize ?? Regular,
	}

	## VoiceOver names the switch from `label`.
	toggle_switch : Signal(ctx, Str), ToggleSwitchProps(ctx) -> Elem(ctx)
	toggle_switch = |label, props| {
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: NaturalFrame })
		labeled = { tag: "ui-switch", label: label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		wrap_labeled(
			labeled,
			control_attrs(labeled, 2)
				.append(Signals.attr_s("checked", props.checked.map(Look.bool_word)))
				.append(Signals.on_checked(props.on_change))
				|> add_control(props.enabled, props.size),
		)
	}

	## What an aggregate checkbox shows.
	CheckState : Look.CheckState

	## Derive the aggregate state. An empty list is unchecked.
	check_state = Look.check_state

	## A checkbox for several items. `on_change` requests true from unchecked
	## or mixed, and false from checked.
	AggregateCheckboxProps(ctx) := {
		focus_name : FocusName(ctx) ?? Unnamed,
		state : Signal(ctx, CheckState),
		on_change : HandlerOf(ctx, Bool),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		size : ControlSize ?? Regular,
		tint : Tint ?? Standard,
	}

	## A checkbox titled `title` that can show a dash.
	aggregate_checkbox : Signal(ctx, Str), AggregateCheckboxProps(ctx) -> Elem(ctx)
	aggregate_checkbox = |title, props|
		Signals.element(
			"ui-checkbox",
			[
				Signals.attr_s("title", title),
				Signals.attr_s("checked", props.state.map(UiWords.check_state_word)),
				Signals.on_checked(props.on_change),
			]
				|> add_set_s("enabled", props.enabled.map(Look.bool_word), Look.usual.enabled)
				|> UiAttrs.aggregate_checkbox_look(Signals.attr, props)
				|> add_focus(props.focus_name),
			[],
		)

	## A disclosure triangle and its title; `on_toggle` receives the new state.
	DisclosureProps(ctx) := {
		focus_name : FocusName(ctx) ?? Unnamed,
		title : Signal(ctx, Str),
		expanded : Signal(ctx, Bool),
		on_toggle : HandlerOf(ctx, Bool),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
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
		triangle = Signals.element(
			"ui-disclosure",
			[
				Signals.attr_s("label", props.title),
				Signals.attr_s("checked", props.expanded.map(Look.bool_word)),
				Signals.on_checked(props.on_toggle),
			]
				|> add_set_s("enabled", props.enabled.map(Look.bool_word), Look.usual.enabled)
				|> UiAttrs.aggregate_checkbox_look(Signals.attr, props)
				|> add_focus(props.focus_name),
			[],
		)
		vstack(
			{ width: props.width, spacing: props.spacing },
			[
				hstack({ spacing: props.spacing }, [triangle, control_title(props.title, props.enabled, props.size)]),
				Signals.when(props.expanded, content, || empty()),
			],
		)
	}

	## The marks along a slider: none, some that only show where the thumb is, or
	## some that it stops at. The number counts both ends, so `Ticks(11)` marks
	## every ten from 0 to 100. Below two there are none.
	SliderTicks : Look.SliderTicks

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
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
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
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: Framed({ width: props.width, height: Auto, squeeze: props.squeeze }) })
		labeled = { tag: "ui-slider", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		wrap_labeled(
			labeled,
			control_attrs(labeled, 4)
				.append(Signals.attr_s("range", props.range.map(UiWords.range_word)))
				.append(Signals.attr_s("value", value.map(|n| n.to_str())))
				.append(Signals.on("input", props.on_input.from_payload_by(Signals.const({}), |_, word|
					UiAttrs.require(UiAttrs.decode_whole_number(word)))))
				|> add_set_s("value-of", props.value_of, Look.usual.value_of)
				|> add_set_s("spoken", props.spoken, Look.usual.spoken)
				|> UiAttrs.slider_look(Signals.attr, props)
				|> add_set_s("enabled", props.enabled.map(Look.bool_word), Look.usual.enabled),
		)
	}

	## What a stepper does at an end of its range.
	StepperEnds : Look.StepperEnds

	## The change handler receives the new whole value. A step below one
	## becomes one, and a maximum below the minimum becomes the minimum.
	StepperProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName(ctx) ?? Unnamed,
		range : Signal(ctx, { min : I64, max : I64 }),
		on_change : HandlerOf(ctx, I64),
		step : Signal(ctx, I64) ?? Signals.const(1),
		ends : StepperEnds ?? Stops,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		size : ControlSize ?? Regular,
	}

	## Draw two arrows that step a whole value. Put a text display or
	## text field beside the arrows to show the number.
	stepper : Signal(ctx, I64), StepperProps(ctx) -> Elem(ctx)
	stepper = |value, props| {
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: NaturalFrame })
		labeled = { tag: "ui-stepper", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		wrap_labeled(
			labeled,
			control_attrs(labeled, 4)
				.append(Signals.attr_s("range", props.range.map(UiWords.range_word)))
				.append(Signals.attr_s("value", value.map(|n| n.to_str())))
				.append(Signals.on("change", props.on_change.from_payload_by(Signals.const({}), |_, word|
					UiAttrs.require(UiAttrs.decode_whole_number(word)))))
				|> add_set_s("step", props.step.map(|step| UiWords.positive_step(step).to_str()), Look.usual.step)
				|> UiAttrs.stepper_look(Signals.attr, props)
				|> add_set_s("enabled", props.enabled.map(Look.bool_word), Look.usual.enabled),
		)
	}

	## Draw a continuous or discrete capacity bar, stars, or a relevancy bar.
	LevelStyle : Look.LevelStyle

	## The first value drawn in the warning or critical colour.
	LevelThreshold : Look.LevelThreshold

	## A level is read-only by default. Supply `Handled(h)` to edit it.
	## The maximum becomes the minimum if it would be below it.
	LevelIndicatorProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName(ctx) ?? Unnamed,
		range : Signal(ctx, { min : I64, max : I64 }),
		style : LevelStyle ?? ContinuousCapacity,
		warning : Signal(ctx, LevelThreshold) ?? Signals.const(NoThreshold),
		critical : Signal(ctx, LevelThreshold) ?? Signals.const(NoThreshold),
		on_change : [Ignored, Handled(HandlerOf(ctx, I64))] ?? Ignored,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		size : ControlSize ?? Regular,
		tint : Tint ?? Standard,
		width : Length ?? Auto,
	}

	## Show a whole value as a capacity, rating or relevancy level.
	level_indicator : Signal(ctx, I64), LevelIndicatorProps(ctx) -> Elem(ctx)
	level_indicator = |value, props| {
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: Framed({ width: props.width, height: Auto, squeeze: Standard }) })
		labeled = { tag: "ui-level", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		attrs = control_attrs(labeled, 3)
			.append(Signals.attr_s("range", props.range.map(UiWords.range_word)))
			.append(Signals.attr_s("value", value.map(|n| n.to_str())))
			|> UiAttrs.level_indicator_look(Signals.attr, props)
			|> add_set_s("warning", props.warning.map(UiWords.level_threshold_word), Look.usual.limit)
			|> add_set_s("critical", props.critical.map(UiWords.level_threshold_word), Look.usual.limit)
			|> add_set_s("enabled", props.enabled.map(Look.bool_word), Look.usual.enabled)
		wrap_labeled(
			labeled,
			match props.on_change {
				Ignored => attrs
				Handled(change) =>
					attrs
						.append(Signals.attr("editable", "true"))
						.append(Signals.on("change", change.from_payload_by(Signals.const({}), |_, word|
							UiAttrs.require(UiAttrs.decode_whole_number(word)))))
			},
		)
	}

	## Standard opens the colour panel, Minimal opens a popover of swatches,
	## and Expanded offers both.
	ColorWellStyle : Look.ColorWellStyle

	## The change handler receives the chosen sRGB colour as `0xRRGGBB`.
	ColorWellProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName(ctx) ?? Unnamed,
		on_change : HandlerOf(ctx, U32),
		style : ColorWellStyle ?? Standard,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		size : ControlSize ?? Regular,
	}

	## Show a colour as `0xRRGGBB`. The high byte is ignored.
	color_well : Signal(ctx, U32), ColorWellProps(ctx) -> Elem(ctx)
	color_well = |value, props| {
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: NaturalFrame })
		labeled = { tag: "ui-color-well", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		wrap_labeled(
			labeled,
			control_attrs(labeled, 2)
				.append(Signals.attr_s("value", value.map(UiWords.hex6)))
				.append(Signals.on("change", props.on_change.from_payload_by(Signals.const({}), |_, word|
					UiAttrs.require(UiAttrs.decode_hex_color(word)))))
				|> UiAttrs.color_well_look(Signals.attr, props)
				|> add_set_s("enabled", props.enabled.map(Look.bool_word), Look.usual.enabled),
		)
	}

	## An inclusive date bound, or the corresponding edge of the picker range.
	DateLimit : Look.DateLimit

	## A date field with an optional stepper, or a month calendar.
	DatePickerStyle : Look.DatePickerStyle

	DatePickerProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName(ctx) ?? Unnamed,
		on_change : HandlerOf(ctx, GregorianDate),
		min : Signal(ctx, DateLimit) ?? Signals.const(NoLimit),
		max : Signal(ctx, DateLimit) ?? Signals.const(NoLimit),
		style : DatePickerStyle ?? FieldAndStepper,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		border : FieldBorder ?? Bezel,
		size : ControlSize ?? Regular,
	}

	## Display a Gregorian civil date using the user's calendar and locale.
	## The picker clamps to years 1583 through 9999 and the supplied limits.
	## If the limits cross, the minimum wins. Clamping sends no event.
	date_picker : Signal(ctx, GregorianDate), DatePickerProps(ctx) -> Elem(ctx)
	date_picker = |value, props| {
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: NaturalFrame })
		labeled = { tag: "ui-date-picker", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		wrap_labeled(
			labeled,
			control_attrs(labeled, 2)
				.append(Signals.attr_s("value", value.map(GregorianDate.to_text)))
				.append(Signals.on("change", props.on_change.from_payload_by(Signals.const({}), |_, word|
					UiAttrs.require(UiAttrs.decode_date(word)))))
				|> add_set_s("min", props.min.map(Look.date_limit_word), Look.usual.limit)
				|> add_set_s("max", props.max.map(Look.date_limit_word), Look.usual.limit)
				|> UiAttrs.date_picker_look(Signals.attr, props)
				|> add_set_s("enabled", props.enabled.map(Look.bool_word), Look.usual.enabled),
		)
	}

	TimePickerProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName(ctx) ?? Unnamed,

		## Minutes precision delivers zero seconds. Both precisions deliver zero microseconds.
		on_change : HandlerOf(ctx, ClockTime),
		precision : [Minutes, Seconds] ?? Minutes,
		style : [FieldAndStepper, Field, Clock] ?? FieldAndStepper,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		border : FieldBorder ?? Bezel,
		size : ControlSize ?? Regular,
	}

	## Display a time of day using the user's 12- or 24-hour setting.
	time_picker : Signal(ctx, ClockTime), TimePickerProps(ctx) -> Elem(ctx)
	time_picker = |value, props| {
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: NaturalFrame })
		labeled = { tag: "ui-time-picker", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		wrap_labeled(
			labeled,
			control_attrs(labeled, 2)
				.append(Signals.attr_s("value", value.map(ClockTime.to_text)))
				.append(Signals.on("change", props.on_change.from_payload_by(Signals.const({}), |_, word|
					UiAttrs.require(UiAttrs.decode_time(word)))))
				|> UiAttrs.time_picker_look(Signals.attr, props)
				|> add_set_s("enabled", props.enabled.map(Look.bool_word), Look.usual.enabled),
		)
	}

	## A dropdown item, segment, tab or radio button stores `key` and shows `label`. Labels
	## can repeat. Keys must differ, because a pick sends one: of two choices with
	## the same key the first is shown as selected, and the app says so on stderr.
	Choice : Look.Choice

	## Use each title as its own key, as in `SignalsUi.choices(["Low", "High"])`.
	choices = Look.choices

	## The handler receives the key of the choice that the user saw, which can
	## have left `choices` since. A selected key outside `choices` shows no
	## selection, and shows again when its choice comes back.
	ChoiceProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName(ctx) ?? Unnamed,
		choices : Signal(ctx, List(Choice)),
		on_change : Handler(ctx),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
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
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: Framed({ width: props.width, height: Auto, squeeze: props.squeeze }) })
		labeled = { tag: "ui-dropdown", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		wrap_labeled(
			labeled,
			choice_attrs(labeled, selected, { choices: props.choices, on_change: props.on_change, enabled: props.enabled })
				|> UiAttrs.dropdown_look(Signals.attr, props),
		)
	}

	## The choices of a segmented control, with a colour for the selected segment.
	SegmentedProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName(ctx) ?? Unnamed,
		choices : Signal(ctx, List(Choice)),
		on_change : Handler(ctx),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		size : ControlSize ?? Regular,
		tint : Tint ?? Standard,
		width : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## Show one segment per choice and select the first matching key.
	## VoiceOver names the control from `props.label`.
	segmented : Signal(ctx, Str), SegmentedProps(ctx) -> Elem(ctx)
	segmented = |selected, props| {
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: Framed({ width: props.width, height: Auto, squeeze: props.squeeze }) })
		labeled = { tag: "ui-segmented", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		wrap_labeled(labeled, UiAttrs.segmented_look(choice_attrs(labeled, selected, { choices: props.choices, on_change: props.on_change, enabled: props.enabled }), Signals.attr, props))
	}

	## Radio buttons share the group's enabled state. The handler receives the chosen key.
	RadioGroupProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Hidden,
		focus_name : FocusName(ctx) ?? Unnamed,
		choices : Signal(ctx, List(Choice)),
		on_change : Handler(ctx),
		direction : [Vertical, Horizontal] ?? Vertical,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		size : ControlSize ?? Regular,
		tint : Tint ?? Standard,
	}

	## Select the first choice with the matching key, or leave all buttons unselected.
	## VoiceOver names the group from `props.label` and each button from its choice label.
	radio_group : Signal(ctx, Str), RadioGroupProps(ctx) -> Elem(ctx)
	radio_group = |selected, props| {
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: Framed({ width: Auto, height: Auto, squeeze: Standard }) })
		labeled = { tag: "ui-radio-group", label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
		attrs = choice_attrs(labeled, selected, { choices: props.choices, on_change: props.on_change, enabled: props.enabled })
		wrap_labeled(labeled, UiAttrs.radio_group_look(attrs, Signals.attr, props))
	}

	## A segmented control above `page(key)`. The tabs stay as they are, and each
	## possible selected key must be one of them, because `Signals.switch` uses them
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
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: Hidden, frame: Framed({ width: Auto, height: Auto, squeeze: Standard }) })
		labeled = { tag: "ui-segmented", label: props.label, size: props.size, plan, enabled: Signals.const(Bool.True), focus_name: props.focus_name }
		look = { choices: Signals.const(props.choices), on_change: props.on_change, enabled: Signals.const(Bool.True) }
		# The host tells a look at another tab from a changed value by this.
		bar = wrap_labeled(labeled, UiAttrs.tabs_look(choice_attrs(labeled, selected, look), Signals.attr, props))
		vstack(
			{ spacing: props.spacing, align: Fill },
			[
				hstack({ width: Fill }, [spacer(), bar, spacer()]),
				Signals.switch(selected, props.choices.map(|item| item.key), props.page),
			],
		)
	}

	## Describe what an image tells the reader. Leave it out of the
	## accessibility tree if nearby text already says the same thing.
	Description : Look.Description

	## How an SF Symbol is drawn: its colour or colours, and its size and weight
	## as the text style it sits beside, at a scale. `weight` replaces the
	## style's own.
	ImageProps : Look.ImageProps

	## An SF Symbol by name: `SignalsUi.image("star.fill", { color: Yellow })`, or
	## `SignalsUi.image("person.2.fill", { color: Accent, rendering: Hierarchical })`.
	image : Str, ImageProps -> Elem(ctx)
	image = |symbol, props|
		Signals.element("ui-image", UiAttrs.image_look([Signals.attr("symbol", symbol)], Signals.attr, props), [])

	## The description, colours, text style, weight and scale can follow state.
	## The symbol name stays fixed.
	image_s : Str, Signal(ctx, ImageProps) -> Elem(ctx)
	image_s = |symbol, props|
		match EngineHost.constant_value(props) {
			Ok(fixed) => image(symbol, fixed)
			Err(Varies) => Signals.element("ui-image", [Signals.attr("symbol", symbol), EngineHost.attrs_s(props, image_names, Look.image_values)], [])
		}

	## How an image fits a frame of another shape: `Fit` shows all of it,
	## `Fill` covers the frame and crops what overflows, `Stretch` distorts
	## it to the frame, and `Original` draws it at its own size, centred and
	## clipped.
	ImageScaling : Look.ImageScaling

	## How an image from the app's assets is drawn. Its natural size is the
	## image's own, in points; bound one side and the other follows the
	## image's aspect ratio, bound both and `scaling` fits it. Choose
	## `Described(text)` for an informative image or `Decorative` to skip it.
	AssetImageProps : Look.AssetImageProps

	## An image from the app's `assets/` directory, by its path there:
	## `SignalsUi.asset_image("logo.png", { width: Fixed(64), description: Described("Logo") })`.
	## PNG, JPEG, PDF or any other file AppKit reads as an image. A name that
	## is not in `assets/` stops the app with an error naming it.
	asset_image : Signal(ctx, Str), AssetImageProps -> Elem(ctx)
	asset_image = |name, props|
		Signals.element("ui-asset-image", UiAttrs.asset_image_look([Signals.attr_s("asset", name)], Signals.attr, props), [])

	## The asset, description, frame and scaling can follow state. When
	## only one dimension is set, the other keeps the aspect ratio.
	asset_image_s : Signal(ctx, Str), Signal(ctx, AssetImageProps) -> Elem(ctx)
	asset_image_s = |name, props|
		match EngineHost.constant_value(props) {
			Ok(fixed) => asset_image(name, fixed)
			Err(Varies) => Signals.element("ui-asset-image", [Signals.attr_s("asset", name), EngineHost.attrs_s(props, asset_image_names, Look.asset_image_values)], [])
		}

	## Why a file is not shown. `NotAPicture`: macOS reads no picture in it. PDF and SVG
	## files are none here. `TooLarge`: it has more than 256 MiB or 268 million pixels.
	## `Unreadable`: it changed or went since the app got it, or its volume did.
	PictureFailure : Look.PictureFailure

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
	## `SignalsUi.file_image(photo.signal(), { width: Fixed(96), height: Fixed(96), scaling: Fill, description: name.map(|text| Described("Photo of ${text}")) })`.
	##
	## The host reads the file away from the main thread and makes the picture about as large as
	## it is shown. Until then its place is empty, and a file that is not shown gets a grey
	## symbol. With one side `Auto` the size of the view follows the picture once that is
	## read, so set both sides where nothing may move, as in a list.
	file_image : Signal(ctx, [NoFile, Show(Files.File)]), FileImageProps(ctx) -> Elem(ctx)
	file_image = |file, props| match EngineHost.constant_value(file) {
		# The host can ask for the file as long as the view is there. A state holds one that
		# never changes, and a signal that varies is read from what holds its file.
		Ok(shown) => Signals.state(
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
	Progress : Look.Progress

	## Short text displayed beside the app's Dock icon, or no badge.
	DockBadge : Look.DockBadge

	## What the Dock icon shows beside the app icon itself.
	DockTileProps(ctx) := {
		badge : Signal(ctx, DockBadge) ?? Signals.const(NoBadge),
		progress : Signal(ctx, Progress) ?? Signals.const(Idle),
	}

	## Show a badge and progress on the app's Dock icon. Mount at most one
	## beside the app's views. A tile takes no space, so it cannot replace
	## the row that a `table_list` template must return for each record.
	dock_tile : DockTileProps(ctx) -> Elem(ctx)
	dock_tile = |props|
		Signals.element(
			"ui-dock-tile",
			[
				Signals.attr_s("badge", props.badge.map(UiAttrs.dock_badge_word)),
				Signals.attr_s("progress", props.progress.map(UiWords.dock_progress_word)),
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
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: Framed({ width: props.width, height: Auto, squeeze: Standard }) })
		labeled = { tag: "ui-progress", label: props.label, size: props.size, plan, enabled: Signals.const(Bool.True), focus_name: Unnamed }
		wrap_labeled(
			labeled,
			control_attrs(labeled, 1)
				.append(Signals.attr_s("progress", progress.map(UiWords.progress_word)))
				|> UiAttrs.progress_bar_look(Signals.attr, props),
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
		plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: NaturalFrame })
		labeled = { tag: "ui-spinner", label: props.label, size: props.size, plan, enabled: Signals.const(Bool.True), focus_name: Unnamed }
		wrap_labeled(
			labeled,
			control_attrs(labeled, 1)
				.append(Signals.attr_s("progress", progress.map(UiWords.progress_word)))
				|> UiAttrs.progress_spinner_look(Signals.attr, props),
		)
	}

	## The shortcut's handler receives the key and its modifiers as `Signals.Key`.
	ShortcutProps(ctx) := { on_key : HandlerOf(ctx, Signals.Key) }

	## A window-wide shortcut after the focused element's keymaps and menu bar.
	## Command chords run wherever focus is. Control chords without Command
	## run immediately outside text entry and yield to focused editors, so
	## macOS text bindings and Control-Space keep working. Chords without
	## either modifier yield to any focused control that uses the key.
	## Explicit chords wait while an input method is composing.
	## A shortcut that hears the key prevents its default action. Compare
	## the payload's `heard` with a chord to tell several apart.
	## `SignalsUi.shortcut([SignalsUi.command_key("n")], { on_key: Signals.handle(|_key| ...) })`.
	shortcut : List(Signals.Chord), ShortcutProps(ctx) -> Elem(ctx)
		where [ctx.outside_rows : () -> Signals.OutsideRows(ctx)]
	shortcut = |chords, props| window_command(Shortcut(chords, props))

	## A command of the standard Edit menu that an app can answer.
	EditCommand : Look.EditCommand

	## The title of an Edit menu item: the standard one, or one that says what
	## the command does now, such as `"Undo Remove Task"`.
	EditTitle(ctx) : [StandardTitle, Titled(Signal(ctx, Str))]

	## What an app does for an Edit command. The menu item is dimmed while
	## `enabled` is false.
	EditCommandProps(ctx) := {
		on_run : Handler(ctx),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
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
	## `SignalsUi.edit_command(Undo, { on_run: undo, enabled: can_undo, title: Titled(undo_title) })`.
	edit_command : EditCommand, EditCommandProps(ctx) -> Elem(ctx)
		where [ctx.outside_rows : () -> Signals.OutsideRows(ctx)]
	edit_command = |command, props| window_command(Edit(command, props))

	## What an app does with files that the user pastes.
	## `folders` says whether folders arrive too, as for `drop_zone`. With `pictures: Take`
	## the app also gets pictures, such as a screenshot or one copied in a browser. Without
	## it a picture alone leaves Paste dimmed.
	PasteFilesProps(ctx) := {
		on_files : Signals.FilesHandler(ctx),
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
	## `SignalsUi.paste_files({ on_files: Signals.handle(received) })`.
	paste_files : PasteFilesProps(ctx) -> Elem(ctx)
		where [ctx.outside_rows : () -> Signals.OutsideRows(ctx)]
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
	## `SignalsUi.paste_text({ on_text: Signals.handle(pasted) })`.
	paste_text : PasteTextProps(ctx) -> Elem(ctx)
		where [ctx.outside_rows : () -> Signals.OutsideRows(ctx)]
	paste_text = |props| window_command(PasteText(props))

	## The chord of Command and `key` (a lower-case letter, or a key name
	## such as `"Enter"`).
	command_key : Str -> Upstream.Chord
	command_key = |key| Look.command_key(key).to_signals()

	## The chord of `key` with no modifiers, such as `"Escape"`.
	plain_key : Str -> Upstream.Chord
	plain_key = |key| Look.plain_key(key).to_signals()

	## The chord of Control and `key`.
	control : Str -> Upstream.Chord
	control = |key| Look.control(key).to_signals()

	## Add Shift to a chord.
	with_shift : Upstream.Chord -> Upstream.Chord
	with_shift = |chord| chord.with_shift()

	## Add Option (Alt) to a chord.
	with_alt : Upstream.Chord -> Upstream.Chord
	with_alt = |chord| chord.with_alt()

	## A command can have a native menu key equivalent.
	KeyEquivalent : [NoKey, Key(Upstream.Chord)]

	## A reusable command title, handler, icon and enabled signal.
	## The key equivalent only takes effect in the menu bar.
	Command(ctx) := {
		title : Signal(ctx, Str),
		on_run : Handler(ctx),
		key : KeyEquivalent ?? NoKey,
		icon : Icon ?? NoIcon,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		always_enabled : Bool ?? Bool.False,
	}

	## A menu item that runs the command when selected.
	menu_action : Command(ctx) -> Elem(ctx)
		where [ctx.store : () -> Signals.Reach(ctx, st)]
	menu_action = |command|
		Signals.element(
			"ui-menu-item",
			add_menu_key(
				command_attrs(command, 1)
					|> UiAttrs.add_set(Signals.attr, "always-enabled", Look.bool_word(command.always_enabled), Look.usual.always_enabled),
				command.key,
			),
			[],
		)

	## A toggle's current state and the handler for a requested state.
	MenuToggleProps(ctx) := {
		checked : Signal(ctx, Bool),
		on_toggle : HandlerOf(ctx, Bool),
		key : KeyEquivalent ?? NoKey,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		always_enabled : Bool ?? Bool.False,
	}

	## A checkable menu item. The checkmark follows the checked signal.
	menu_toggle : Signal(ctx, Str), MenuToggleProps(ctx) -> Elem(ctx)
		where [ctx.store : () -> Signals.Reach(ctx, st)]
	menu_toggle = |title, props|
		Signals.element(
			"ui-menu-item",
			add_menu_key(
				[
					Signals.attr_s("title", title),
					Signals.attr_s("checked", props.checked.map(Look.bool_word)),
					Signals.on("change", props.on_toggle.from_payload_by(Signals.const({}), |_, word| UiAttrs.decode_checked_word(word))),
				]
					|> add_set_s("enabled", props.enabled.map(Look.bool_word), Look.usual.enabled)
					|> UiAttrs.add_set(Signals.attr, "always-enabled", Look.bool_word(props.always_enabled), Look.usual.always_enabled),
				props.key,
			),
			[],
		)

	## A custom menu in the menu bar, or a submenu within another menu.
	menu : Signal(ctx, Str), List(Elem(ctx)) -> Elem(ctx)
	menu = |title, items| Signals.element("ui-menu", [Signals.attr_s("title", title)], items)

	## A separator between groups of items.
	menu_separator : () -> Elem(ctx)
	menu_separator = || Signals.element("ui-menu-separator", [], [])

	## Items added at the fixed positions in the standard menus.
	MenuBarProps(ctx) := {
		application : List(Elem(ctx)) ?? [],
		settings : List(Elem(ctx)) ?? [],
		file : List(Elem(ctx)) ?? [],
		edit : List(Elem(ctx)) ?? [],
		view : List(Elem(ctx)) ?? [],
		window : List(Elem(ctx)) ?? [],
		help : List(Elem(ctx)) ?? [],
	}

	## Declare the app's viewless menu bar. Custom menus go between
	## View and Window. The most recently mounted bar is active.
	menu_bar : MenuBarProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	menu_bar = |props, menus| {
		settings_slot = if (props.settings.is_empty()) [] else [menu_slot("settings", props.settings)]
		Signals.element(
			"ui-menu-bar",
			[],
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

	## Attach `items` as the menu for a secondary click or Control-click on
	## `content`. Around a `row`, the menu covers the whole row. The innermost of
	## several menus opens, also with Control-Return and for VoiceOver. Offer its
	## commands in a button or the menu bar too, because nothing shows that
	## the menu is there. The host omits item key equivalents from this menu.
	context_menu : List(Elem(ctx)), Elem(ctx) -> Elem(ctx)
	context_menu = |items, content|
		Signals.element("ui-context-menu", [], [content, Signals.element("ui-menu", [], items)])

	## A pull-down menu button's items and appearance.
	MenuButtonProps(ctx) := {
		items : List(Elem(ctx)),
		focus_name : FocusName(ctx) ?? Unnamed,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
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
		Signals.element(
			"ui-menu-button",
			UiAttrs.button_look([Signals.attr_s("title", title)], Signals.attr, "normal", Auto, props)
				|> add_set_s("enabled", props.enabled.map(Look.bool_word), Look.usual.enabled)
				|> add_focus(props.focus_name),
			[Signals.element("ui-menu", [], props.items)],
		)

	## What a status item draws: an SF Symbol by name, or an image from
	## `assets/`. Both are drawn in the one colour of the menu bar, and of an
	## image only its transparency counts.
	StatusIcon : Look.StatusIcon

	## The icon, and a title beside it, which starts out empty. Two items
	## of an app need different keys. macOS remembers under its key where the
	## person dragged an item to.
	StatusItemProps(ctx) := {
		icon : Signal(ctx, StatusIcon),
		title : Signal(ctx, Str) ?? Signals.const(""),
		key : Str ?? "main",
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
	}

	## Whether a click on the item opens a menu or runs a handler.
	StatusItemContent(ctx) : [Menu(List(Elem(ctx))), Press(HandlerOf(ctx, Signals.Click))]

	## An item on the right of the menu bar, for as long as the element is
	## mounted. The first argument names it to VoiceOver and shows when the
	## pointer rests on it. It takes no space in the window, so it cannot
	## replace the row that a `table_list` template must return for each
	## record. A full menu bar can hide the item, so offer what it does in a
	## window or the app's menus too. The host omits item key equivalents
	## from its menu.
	status_item : Signal(ctx, Str), StatusItemProps(ctx), StatusItemContent(ctx) -> Elem(ctx)
	status_item = |name, props, content| {
		icon = props.icon.map(UiAttrs.status_icon_word)
		attrs = |opens| [Signals.attr("key", props.key), Signals.attr("opens", opens), Signals.attr_s("label", name), Signals.attr_s("icon", icon), Signals.attr_s("title", props.title)]
			|> add_set_s("enabled", props.enabled.map(Look.bool_word), Look.usual.enabled)
		match content {
			Menu(items) => Signals.element("ui-status-item", attrs("menu"), [Signals.element("ui-menu", [], items)])
			Press(handler) => Signals.element("ui-status-item", attrs("press").append(Signals.on_click(handler)), [])
		}
	}

	## How the toolbar sits against the title.
	ToolbarStyle : Look.ToolbarStyle

	## The wire word for a toolbar's style.
	encode_toolbar_style = Look.encode_toolbar_style

	## Parse the style or return the unrecognized word.
	decode_toolbar_style = Look.decode_toolbar_style

	## How toolbar items show their icons and labels.
	ToolbarDisplay : Look.ToolbarDisplay

	## The wire word for a toolbar's display.
	encode_toolbar_display = Look.encode_toolbar_display

	## Parse the display or return the unrecognized word.
	decode_toolbar_display = Look.decode_toolbar_display

	## The window toolbar's placement and item display.
	ToolbarProps : Look.ToolbarProps

	## Declare one viewless toolbar in the window, with items in display order.
	toolbar : ToolbarProps, List(Elem(ctx)) -> Elem(ctx)
	toolbar = |props, items| Signals.element(
		"ui-toolbar",
		UiAttrs.toolbar([], Signals.attr, props),
		items,
	)

	## A stable, nonempty key unique among buttons and menus in this toolbar.
	ToolbarButtonProps : Look.ToolbarButtonProps

	## Run a command from the toolbar. Its shortcut belongs to the menu bar.
	toolbar_button : Command(ctx), ToolbarButtonProps -> Elem(ctx)
		where [ctx.store : () -> Signals.Reach(ctx, st)]
	toolbar_button = |command, props|
		Signals.element("ui-toolbar-item", command_attrs(command, 1).append(Signals.attr("key", props.key)), [])

	## A pull-down menu with a stable key, menu items and an optional symbol.
	ToolbarMenuProps(ctx) := {
		key : Str,
		items : List(Elem(ctx)),
		icon : Icon ?? NoIcon,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
	}

	## Pull down a menu of actions, toggles, separators and submenus.
	toolbar_menu : Signal(ctx, Str), ToolbarMenuProps(ctx) -> Elem(ctx)
	toolbar_menu = |title, props| Signals.element(
		"ui-toolbar-menu",
		[Signals.attr("key", props.key), Signals.attr_s("title", title)]
			|> UiAttrs.add_set(Signals.attr, "icon", Look.icon_word(props.icon), Look.usual.icon)
			|> add_set_s("enabled", props.enabled.map(Look.bool_word), Look.usual.enabled),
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
	toolbar_search = |value, props| Signals.element(
		"ui-toolbar-search",
		[Signals.attr_s("label", props.label), edited_text(value, props.on_input)]
			.concat(
				match props.on_submit {
					Ignored => []
					Handled(handler) => [Signals.on("submit", handler)]
				},
			)
			|> add_set_s("placeholder", props.placeholder, Look.usual.placeholder),
		[],
	)

	## A fixed gap between items. A toolbar can have several.
	toolbar_space : () -> Elem(ctx)
	toolbar_space = || Signals.element("ui-toolbar-space", [], [])

	## A gap that shares the remaining toolbar width with other flexible gaps.
	toolbar_flexible_space : () -> Elem(ctx)
	toolbar_flexible_space = || Signals.element("ui-toolbar-flexible-space", [], [])

	## AppKit's button that shows and hides the sidebar of `panes`.
	toolbar_toggle_sidebar : () -> Elem(ctx)
	toolbar_toggle_sidebar = || Signals.element("ui-toolbar-toggle-sidebar", [], [])

	## Keep the toolbar items before this one over the sidebar.
	toolbar_sidebar_separator : () -> Elem(ctx)
	toolbar_sidebar_separator = || Signals.element("ui-toolbar-sidebar-separator", [], [])

	## AppKit's button that shows and hides the inspector of `panes`.
	toolbar_toggle_inspector : () -> Elem(ctx)
	toolbar_toggle_inspector = || Signals.element("ui-toolbar-toggle-inspector", [], [])

	## Keep the toolbar items after this one over the inspector.
	toolbar_inspector_separator : () -> Elem(ctx)
	toolbar_inspector_separator = || Signals.element("ui-toolbar-inspector-separator", [], [])

	## A button that opens an open panel. The user can choose one file, or
	## several with `selection: MultipleFiles`. `filters` limits the choice to
	## the files that fit any of them, and an empty list takes every file.
	## With `folders: Take` the user can choose folders too; filters apply only to files.
	FileButtonProps(ctx) := {
		focus_name : FocusName(ctx) ?? Unnamed,
		on_files : Signals.FilesHandler(ctx),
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

	## A button titled `title` that opens an open panel; `on_files`
	## receives the chosen file handles together. Read them in a worker job.
	## Requires `Grants.files`: without it the app stops when it shows the button.
	## `SignalsUi.file_button("Import…", { on_files, filters: ["csv", "tsv"] })`.
	file_button : Signal(ctx, Str), FileButtonProps(ctx) -> Elem(ctx)
	file_button = |title, props|
		Signals.element(
			"ui-file-button",
			UiAttrs.button_look([Signals.on_files(Change, props.on_files)], Signals.attr, "normal", Auto, props)
				|> add_focus(props.focus_name)
				|> UiAttrs.file_button_options(Signals.attr, props),
			[Signals.text_s(title)],
		)

	## When a drop zone has an outline: `Always`, dashed until files are over
	## the zone, or only `WhileDragging` them over it, for a zone around content
	## that has a look of its own.
	DropOutline : Look.DropOutline

	## A drop target: a dashed outline, accent while files are dragged over.
	DropZoneProps(ctx) := {
		label : Signal(ctx, Str) ?? Signals.const(""),
		on_drop : Signals.FilesHandler(ctx),
		filters : List(Files.FileFilter) ?? [],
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
		Signals.element(
			"ui-drop-zone",
			[Signals.on_files(Drop, props.on_drop)]
				|> add_set_s("label", props.label, "")
				|> UiAttrs.drop_zone_static(Signals.attr, props),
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
		Signals.element(
			"ui-drag-source",
			UiAttrs.drag_source_frame(
				[
					Signals.attr_s("drag-out", props.name.map(FileInternal.drag_name)),
					FileInternal.on_drag_out(props.on_drop.from_payload_by(Signals.const({}), |_, { place, .. }| place)),
				],
				Signals.attr,
				props,
			),
			[content],
		)

	## The handler receives `True` on entry and `False` when the pointer leaves
	## the wrapped element or the window.
	HoverProps(ctx) := { on_hover : HandlerOf(ctx, Bool) }

	## `content`, hearing the pointer: `on_hover` receives `True` when the
	## pointer enters it and `False` when it leaves it or the window. Hovers
	## nest: an outer one stays entered while the pointer is over an inner
	## one. It adds no view: `content` keeps its place and its frame.
	## `SignalsUi.hover({ on_hover: Signals.handle(|inside| [cells.hot.set(inside)]) }, SignalsUi.box_s(look, SignalsUi.text("Hover me", {})))`.
	hover : HoverProps(ctx), Elem(ctx) -> Elem(ctx)
	hover = |props, content|
		Signals.element(
			"ui-hover",
			[Signals.on("hover", props.on_hover.from_payload_by(Signals.const({}), |_, word| UiAttrs.decode_hover_word(word)))],
			[content],
		)

	## Adds supplemental help to `content` without changing its view or frame.
	## AppKit chooses where and when to show it. VoiceOver reads it as help.
	## Empty text clears the help.
	tooltip : Signal(ctx, Str), Elem(ctx) -> Elem(ctx)
	tooltip = |help, content|
		Signals.element("ui-tooltip", [Signals.attr_s("text", help)], [content])

	## The preferred edge of the anchor. AppKit can choose a different
	## edge when the popover would not fit there.
	PopoverEdge : Look.PopoverEdge

	## Whether to present the popover beside its anchor.
	PopoverPresentation : Look.PopoverPresentation

	## How AppKit dismisses a popover automatically (`NSPopover.Behavior`).
	PopoverBehavior : Look.PopoverBehavior

	## Controlled presentation, a dismissal handler, accessible label,
	## preferred edge, behavior, and content built only while presented.
	PopoverProps(ctx) := {
		presentation : Signal(ctx, PopoverPresentation),
		on_dismiss : HandlerOf(ctx, {}),
		label : Signal(ctx, Str),
		content : () -> Elem(ctx),
		edge : PopoverEdge ?? Below,
		behavior : PopoverBehavior ?? Transient,
		background : PaneBackground ?? Standard,
	}

	## Wrap an anchor with a popover the app opens and closes through
	## `presentation`. `background` colours all of it, with its edges and its arrow. Escape or a click outside calls `on_dismiss`. Set
	## the signal to `Dismissed` to close and dispose of its content.
	popover : PopoverProps(ctx), Elem(ctx) -> Elem(ctx)
	popover = |props, anchor|
		Signals.element(
			"ui-popover",
			[
				Signals.attr_s("presentation", props.presentation.map(Look.popover_presentation_word)),
				Signals.attr_s("label", props.label),
				Signals.on("dismiss", props.on_dismiss.from_payload_by(Signals.const({}), |_, _| {})),
			]
				|> UiAttrs.popover_static(Signals.attr, props),
			[
				Signals.element("ui-popover-anchor", [], [anchor]),
				Signals.when(props.presentation.map(|state| state == Presented), props.content, || empty()),
			],
		)

	# --- Drawing ---

	## A point of a surface's scene, in its `space`'s units.
	Point : Look.Point

	## A rectangle measured from its top-left corner, with position and size
	## expressed in the surface's coordinate space.
	Area : Look.Area

	## A number in a scene: a constant, the latest scalar of the native
	## source named `source` (`Source`), or the value at `index` (from 0) of
	## its latest series (`Element`), as `offset + scale * value`. A source
	## that is not registered, or has nothing yet, and an index past the end
	## of the series, count as 0, so the number is `offset`.
	Number : Look.Number

	## One step of a `Path`, from where the last one ended.
	Segment : Look.Segment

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
	Shape : Look.Shape

	## How two segments of an outline meet.
	Join : Look.Join

	## How the ends of an open outline are finished.
	Cap : Look.Cap

	## Whether lengths and sizes follow the scene's transform or stay points on screen.
	Scaling : Look.Scaling

	## A solid line, or one drawn in runs of `on`, `off`, `on`, … lengths.
	Dash : Look.Dash

	## How a shape's outline is drawn. `scaling` says whether `width` and the
	## dash lengths follow the scene's transform or stay points on screen.
	## A width below 0 draws as 0, so nothing.
	Pen : Look.Pen

	## A small fixed marker figure drawn at one point.
	SymbolKind : Look.SymbolKind

	## `at` moves with the transform. `size` is the figure's width: points on
	## screen with `Constant`, scene units with `WithScene`.
	SymbolProps : Look.SymbolProps

	## The part of a text's box that is at its place. A scene is never
	## mirrored, so these are the sides that a person sees.
	TextAnchor : Look.TextAnchor

	## The design of a text in a scene. A scene is a drawing, so it takes no
	## design from a `SignalsUi.font` around it.
	SceneDesign : Look.SceneDesign

	## One line of text in a scene. `anchor` says which part of it is at `at`.
	## `size` is the size of the font and `max_width` the most room it may take,
	## both in the scene's units, so they grow with it. A longer text ends in
	## an ellipsis, and with room for neither it is not drawn. Line breaks, tabs and other control characters are spaces.
	SceneText : Look.SceneText

	## One step of a surface's scene, drawn in order, as a canvas draws.
	## `Fill` and `Stroke` draw a shape, and `Text` a line of text; `Translate`, `Rotate` (radians,
	## clockwise), `Scale` and `Matrix` (`x' = a x + c y + tx`, `y' = b x + d y
	## + ty`) move what is drawn after them, and `Opacity` multiplies its
	## opacity; `Save` keeps the current transform and opacity, and the
	## matching `Restore` returns to them.
	Mark : Look.Mark

	## A scene's units. `Points`: one unit is one point, from the surface's
	## top-left corner, y down. `Fit(area)`: that rectangle of the scene,
	## scaled without distortion to the largest size that fits the surface,
	## and centred in it, so it follows the surface as it resizes. Another
	## `area` pans and zooms, and sends no scene.
	Space : Look.Space

	## When a surface draws a new frame. `OnDemand`: when its scene, look or
	## size changes, or a source it reads says it changed. `Display`: at
	## every refresh of its display, while it is in a window and not hidden,
	## reading its native sources each time without a turn of the engine; a
	## change of scene, look or size shows from the next refresh. `Ambient`:
	## at up to 30 frames a second, for a picture that is only there for its
	## looks. It stands still, as with `OnDemand`, while the person has Reduce
	## Motion on or the Mac is in Low Power Mode, and then goes on from there.
	Pacing : Look.Pacing

	## Each new frame first draws the previous one beneath it (`Trail`), or
	## not. `half_life_ms` is how long the old picture takes to fade to half
	## its opacity; `zoom` is how much it grows each second (1 for none),
	## `turn` how far it turns each second (radians, clockwise), both about
	## the surface's centre, and `shift` how far it moves each second, in
	## points. All four are rates, so a trail lasts as long at any refresh
	## rate.
	Trail : Look.Trail

	## A surface's own GPU shaders, in two stages (docs/ui.adoc, "Shaders").
	## Each is Metal Shading Language source defining one function,
	## `float4 warp(Look.Frame f, Params p)` or `float4 composite(Look.Frame f, Params p)`,
	## and any helpers above it; the host supplies the header (`Look.Frame`,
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
	Shader : Look.Shader

	## The source of one stage, or none.
	Stage : Look.Stage

	## Name the stages that the surface has, and the numbers that they read.
	## A stage reads each of its `colors` as a `float4`: the red, green and blue light
	## that the colour has in the view's appearance now, and its opacity.
	ShaderProps : Look.ShaderProps

	## The stage whose source failed. `Warp` transforms the previous frame,
	## and `Composite` maps the current frame to the screen.
	ShaderStage : Look.ShaderStage

	## A compile error at the line and column of the stage's own source,
	## counting from 1; 0 for an error outside it (a missing function, too
	## long a source, a bad param name, the GPU stopping a frame).
	ShaderError : Look.ShaderError

	## What a surface's shaders are doing, reported by `on_shader` whenever
	## it changes: none asked for (`NoShader`); both stages compiled and
	## drawing (`Running`); drawing with Core Graphics, so the marks and the
	## trail alone (`Fallback`); or a stage that does not compile (`Failed`),
	## while the surface keeps drawing that stage's last good source, or none.
	ShaderStatus : Look.ShaderStatus

	## What the pointer does on a surface with its main button. Places are in the units
	## of the surface's `space`, and a drag can take them outside the surface.
	##
	## After each `Press` comes exactly one `Release`, while the surface is in the page.
	## A press becomes a drag when the pointer is 3 points away from where it began, so a
	## `Click` has no `Drag` before it. `from` is where the press began, `by` is the way
	## since the last `Drag`, and `at` is the pointer now. `Interruption` means that the
	## press could not end by itself, as when the surface was hidden.
	SurfacePointer : Look.SurfacePointer

	## `by` is the way that the picture should go: a positive `y` is down. `Points` come
	## from a trackpad and are in the units of the surface's `space`. `Lines` come from a wheel
	## with notches. `at` is the place under the pointer.
	SurfaceScroll : Look.SurfaceScroll

	## Two fingers make the picture `factor` times as large, about the place under the
	## pointer.
	SurfaceZoom : Look.SurfaceZoom

	## Where the pointer is while no button is down.
	SurfaceHover : Look.SurfaceHover

	## The short name of a drawing and a longer description that can change
	## as the picture changes. `NoDetails` clears an earlier description.
	GraphicDescriptionProps(ctx) := {
		label : Signal(ctx, Str),
		details : Signal(ctx, [NoDetails, Details(Str)]) ?? Signals.const(NoDetails),
	}

	## VoiceOver reads a `Described` surface and skips a `Decorative` one.
	GraphicDescription(ctx) : [Decorative, Described(GraphicDescriptionProps(ctx))]

	## One read-only part of a drawing, in the same coordinate space as its
	## marks. Keep `key` stable so VoiceOver can stay on it as its value changes.
	Region : Look.Region

	## Encode one line per region for the host. Empty text is a value in
	## its own right and differs from `NoValue`.
	regions_text = Look.regions_text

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
		regions : Signal(ctx, List(Region)) ?? Signals.const([]),
		space : Signal(ctx, Space) ?? Signals.const(Points),
		background : Signal(ctx, Color) ?? Signals.const(Clear),
		pacing : Signal(ctx, Pacing) ?? Signals.const(OnDemand),
		trail : Signal(ctx, Trail) ?? Signals.const(NoTrail),
		reset : Signal(ctx, U64) ?? Signals.const(0),
		shader : Signal(ctx, Shader) ?? Signals.const(NoShader),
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
	## `SignalsUi.surface(points.map(|ps| [Stroke(Polyline(ps), { color: Green, width: Value(2) })]), { description: Described({ label: Signals.const("Plot") }) })`.
	surface : Signal(ctx, List(Mark)), SurfaceProps(ctx) -> Elem(ctx)
	surface = |scene, props| {
		var $attrs = [Signals.attr_s("scene", scene.map(Look.scene_text))]
			|> add_set_s("regions", props.regions.map(regions_text), Look.usual.regions)
			|> add_set_s("space", props.space.map(Look.space_word), Look.usual.space)
			|> add_set_s("background", props.background.map(Look.color_word), Look.usual.background)
			|> add_set_s("pacing", props.pacing.map(Look.pacing_word), Look.usual.pacing)
			|> add_set_s("trail", props.trail.map(Look.trail_word), Look.usual.trail)
			|> add_set_s("reset", props.reset.map(|n| n.to_str()), Look.usual.reset)
			|> add_set_s("shader-params", props.shader.map(Look.shader_params_text), Look.usual.shader)
			|> add_set_s("shader-colors", props.shader.map(Look.shader_colors_text), Look.usual.shader)
			|> add_set_s("shader-warp", props.shader.map(|s| Look.shader_source(s, Warp)), Look.usual.shader)
			|> add_set_s("shader-composite", props.shader.map(|s| Look.shader_source(s, Composite)), Look.usual.shader)
			|> UiAttrs.add_frame(Signals.attr, { width: props.width, height: props.height, squeeze: props.squeeze })
		match props.description {
			Decorative => {
				$attrs = $attrs.append(Signals.attr("label", ""))
			}
			Described(info) => {
				$attrs = $attrs
					.append(Signals.attr_s("label", info.label.map(label_attr_word)))
					.append(
						Signals.attr_s(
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
				$attrs = $attrs.append(Signals.on("shader", handler.from_payload_by(Signals.const({}), |_, word| Look.shader_status(word))))
			}
		}
		match props.on_pointer {
			Ignored => {}
			Handled(handler) => {
				$attrs = $attrs.append(Signals.on("surface-pointer", handler.from_payload_by(Signals.const({}), |_, words| Look.surface_pointer(words))))
			}
		}
		match props.on_scroll {
			Ignored => {}
			Handled(handler) => {
				$attrs = $attrs.append(Signals.on("surface-scroll", handler.from_payload_by(Signals.const({}), |_, words| Look.surface_scroll(words))))
			}
		}
		match props.on_zoom {
			Ignored => {}
			Handled(handler) => {
				$attrs = $attrs.append(Signals.on("surface-zoom", handler.from_payload_by(Signals.const({}), |_, words| Look.surface_zoom(words))))
			}
		}
		match props.on_hover {
			Ignored => {}
			Handled(handler) => {
				$attrs = $attrs.append(Signals.on("surface-hover", handler.from_payload_by(Signals.const({}), |_, words| Look.surface_hover(words))))
			}
		}
		match props.on_size {
			Ignored => {}
			Handled(handler) => {
				$attrs = $attrs.append(Upstream.on_size(handler))
			}
		}
		Signals.element(
			"ui-surface",
			$attrs,
			[],
		)
	}

	## By default the foreground fills horizontally, sits at the bottom, and
	## is inset 16 points from the background's edges.
	## `sized_by` names the child that gives the overlay its size. `Foreground` makes a
	## background as large as the text on it.
	OverlayProps : Look.OverlayProps

	## `foreground` over `background`, in its frame: the background (a
	## `surface`, say) fills the overlay and sizes it, and the foreground is
	## an ordinary native view tree, inside `padding`, that wraps, scrolls and
	## reads to VoiceOver as anywhere else, and never draws into a surface's
	## trail. `SignalsUi.overlay({ vertical: Bottom }, plot, SignalsUi.text(line, { overflow: Wrap, width: Fill }))`.
	overlay : OverlayProps, Elem(ctx), Elem(ctx) -> Elem(ctx)
	overlay = |props, background, foreground|
		Signals.element("ui-overlay", UiAttrs.overlay([], Signals.attr, props), [background, foreground])

	## Draws a horizontal separator across the available width.
	divider : () -> Elem(ctx)
	divider = || Signals.element("ui-divider", [], [])

	## Takes up extra space along its stack's axis. Multiple spacers in the
	## same stack share that space equally.
	spacer : () -> Elem(ctx)
	spacer = || Signals.element("ui-spacer", [], [])

	## An empty element for a branch of `Signals.when` or `match` that shows
	## nothing. It takes no layout space in a stack.
	## `box`, `overlay`, and `hover` skip it.
	empty : () -> Elem(ctx)
	empty = || Signals.text("")
}

## A status item has a menu or a handler, and says which.
expect {
	words = |content| {
		(_, batch, _) = (Program.driver(Signals.program(|| SignalsUi.status_item("Watch", { icon: Signals.const(Symbol("stopwatch")) }, content))).init)([])
		Str.from_utf8_lossy(batch)
	}
	menu = words(Menu([SignalsUi.menu_separator()]))
	press = words(Press(Signals.does([])))
	["ui-status-item", "main", "symbol:stopwatch", "Watch", "ui-menu-separator"].all(|word| menu.contains(word))
		and press.contains("click") and !press.contains("ui-menu")
}

## The Dock tile mounts only attributes, with defaults for both signals.
expect {
	(_, defaults, _) = (Program.driver(Signals.program(|| SignalsUi.dock_tile({}))).init)([])
	(_, custom, _) = (Program.driver(Signals.program(|| SignalsUi.dock_tile({ badge: Signals.const(Badge("none")), progress: Signals.const(Determinate({ completed: 2, total: 0 })) }))).init)([])
	(_, badge_only, _) = (Program.driver(Signals.program(|| SignalsUi.dock_tile({ badge: Signals.const(Badge("2")) }))).init)([])
	(_, progress_only, _) = (Program.driver(Signals.program(|| SignalsUi.dock_tile({ progress: Signals.const(Indeterminate) }))).init)([])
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
		Program.driver(
			Signals.program(
				|| SignalsUi.disclosure(
					{ title: "Details", width: Fixed(300), expanded: Signals.const(Bool.True), on_toggle: Signals.handle(|_| []) },
					|| SignalsUi.text("Body", { width: Fixed(80) }),
				),
			),
		).init
	)([])
	wire = Str.from_utf8_lossy(commands)
	wire.contains("fixed:300") and wire.contains("fixed:80")
}

## An empty element mounts with the same command stream as an empty text node.
expect {
	(_, empty_commands, _) = (Program.driver(Signals.program(SignalsUi.empty)).init)([])
	(_, text_commands, _) = (Program.driver(Signals.program(|| Signals.text(""))).init)([])
	empty_commands == text_commands
}

## Validate the actual buttons, including a default role and each bad list shape.
expect {
	ok : SignalsUi.AlertButton(Signals.Root)
	ok = SignalsUi.AlertButton.{ title: "OK", on_press: Signals.handle(|_| []) }
	cancel = SignalsUi.AlertButton.{ title: "Keep", on_press: Signals.handle(|_| []), role: Cancel }
	remove = SignalsUi.AlertButton.{ title: "Delete", on_press: Signals.handle(|_| []), role: Destructive }
	check = |buttons| SignalsUi.validate_alert_buttons(buttons).map_ok(List.len)
	check([ok]) == Ok(1)
		and check([remove, ok, cancel]) == Ok(3)
		and check([]) == Err(EmptyButtons)
		and check([ok, ok, ok, ok]) == Err(TooManyButtons(4))
		and check([cancel, remove, cancel]) == Err(MultipleCancelButtons)
}

## Only the presented branch mounts the native question and its button listener.
expect {
	mount = |state| {
		program = Signals.program(
			|| SignalsUi.alert(
				"Empty the list?",
				{ presentation: Signals.const(state), style: Warning, detail: "This clears the list.", buttons: [{ title: "Keep", role: Cancel, on_press: Signals.handle(|_| []) }] },
			),
		)
		(_, commands, _) = (Program.driver(program).init)([])
		Str.from_utf8_lossy(commands)
	}
	words = mount(Presented)
	["ui-alert", "Empty the list?", "warning", "This clears the list.", "ui-alert-button", "cancel", "click", "Keep"].all(|word| words.contains(word))
		and !mount(Dismissed).contains("ui-alert")
}

## Only the presented branch mounts the sheet, its label and its cancellation listener.
expect {
	mount = |state| {
		program = Signals.program(
			|| SignalsUi.sheet(
				{ presentation: Signals.const(state), label: "New Contact", on_cancel: Signals.handle(|_| []) },
				SignalsUi.text("Name goes here", {}),
			),
		)
		(_, commands, _) = (Program.driver(program).init)([])
		Str.from_utf8_lossy(commands)
	}
	words = mount(Presented)
	dismissed = mount(Dismissed)
	["ui-sheet", "label", "New Contact", "cancel", "Name goes here"].all(|word| words.contains(word) and !dismissed.contains(word))
}

# --- Attribute encoding (private) ---

announce_attrs : Signal(ctx, SignalsUi.AnnouncementEvent) -> List(Signals.Attr(ctx))
announce_attrs = |event|
	[
		Signals.attr_s("seq", event.map(|e| e.seq.to_str())),
		Signals.attr_s("text", event.map(|e| e.text)),
		Signals.attr_s("politeness", event.map(|e| Look.politeness_word(e.politeness))),
	]

## A one-off announcement emits its sequence, message and politeness attributes.
expect (announce_attrs(Signals.const({ seq: 1, text: "Saved" }))).len() == 3

## The attributes of the builders that take their props as one signal: the names
## and, in their order, what each sends. They are values of the module, so a view
## doesn't make them again.
stack_names : List(Signals.AttrName)
stack_names = ["spacing", "padding", "align", "distribution", "width", "height", "squeeze"]

box_names : List(Signals.AttrName)
box_names = ["fill", "border", "shadow", "opacity", "radius", "padding", "width", "height", "squeeze"]

image_names : List(Signals.AttrName)
image_names = ["label", "color", "text-style", "scale", "width", "height", "squeeze"]

asset_image_names : List(Signals.AttrName)
asset_image_names = ["label", "scaling", "width", "height", "squeeze"]

text_names : List(Signals.AttrName)
text_names = ["text-style", "font-size", "weight", "design", "color", "overflow", "text-align", "font", "width", "height", "squeeze", "label"]

## A window's side pane, or nothing.
side_pane : Str, SignalsUi.SidePane(ctx) -> List(Elem(ctx))
side_pane = |role, pane| match pane {
	NoPane => []
	Pane({ opening, width, background }, content) => {
		attrs = UiAttrs.require(UiAttrs.side_pane_static([], Signals.attr, role, opening, width))
			|> add_set_s("background", background.map(Look.pane_background_word), Look.usual.pane_background)
		[Signals.element("ui-pane", attrs, [content])]
	}
}

## The same for a word that can follow state. One that varies is always sent,
## because it can become the usual word again.
add_set_s : List(Signals.Attr(ctx)), Signals.AttrName, Signal(ctx, Str), Str -> List(Signals.Attr(ctx))
add_set_s = |attrs, name, words, usual_word| match EngineHost.constant_value(words) {
	Ok(word) => UiAttrs.add_set(attrs, Signals.attr, name, word, usual_word)
	Err(Varies) => attrs.append(Signals.attr_s(name, words))
}

## Add whether a control takes input, and its size.
add_control : List(Signals.Attr(ctx)), Signal(ctx, Bool), SignalsUi.ControlSize -> List(Signals.Attr(ctx))
add_control = |attrs, enabled, size|
	add_set_s(attrs, "enabled", enabled.map(Look.bool_word), Look.usual.enabled)
		|> UiAttrs.add_set(Signals.attr, "size", Look.control_size_word(size), Look.usual.size)

## A control that can show its label beside it.
Labeled(ctx) : { tag : Signals.Tag, label : Signal(ctx, Str), size : SignalsUi.ControlSize, plan : UiAttrs.LabeledPlan, enabled : Signal(ctx, Bool), focus_name : SignalsUi.FocusName(ctx) }

## The attributes that every labeled control starts with, with room for `more`
## that are always sent. A hidden label names the control, which keeps its own
## frame. Beside a visible one the stack has the requested frame, and the control
## fills it.
control_attrs : Labeled(ctx), U64 -> List(Signals.Attr(ctx))
control_attrs = |labeled, more| {
	named = add_focus(List.with_capacity(more + 3), labeled.focus_name)
	with_label = match labeled.plan {
		Direct(_) => named.append(Signals.attr_s("label", labeled.label.map(SignalsUi.label_attr_word)))
		Wrapped(_) => named
	}
	UiAttrs.add_labeled_inner_frame(with_label, Signals.attr, labeled.plan)
}

## The title beside a control, in the font of the control's size. It fades with the control.
control_title : Signal(ctx, Str), Signal(ctx, Bool), SignalsUi.ControlSize -> Elem(ctx)
control_title = |title, enabled, size| Signals.element("ui-text", add_control([], enabled, size), [Signals.text_s(title)])

## Draw the control, inside a stack with its label if the label is visible.
wrap_labeled : Labeled(ctx), List(Signals.Attr(ctx)) -> Elem(ctx)
wrap_labeled = |labeled, attrs| {
	drawn = Signals.element(labeled.tag, attrs, [])
	match labeled.plan {
		Direct(_) => drawn
		Wrapped({ placement_word, outer_frame, .. }) =>
			Signals.element(
				"ui-labeled",
				UiAttrs.labeled_wrapper_attrs(Signals.attr, placement_word, outer_frame),
				[control_title(labeled.label.map(SignalsUi.label_attr_word), labeled.enabled, labeled.size), drawn],
			)
	}
}

## The table used by tests/apps/packages stores dates without a text conversion.
expect {
	day = GregorianDate.parse("2024-02-29")?
	table = Signals.Table.empty({}).insert(1.U64, day)
	table.fold(Bool.False, |_, _, value| value == day)
}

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

small_words : SignalsUi.ControlSize -> U64
small_words = |size| {
	program = Signals.program(
		|| SignalsUi.toggle_switch("Snap", { checked: Signals.const(Bool.True), size, label_placement: Leading, on_change: Signals.does([]) }),
	)
	(_, commands, _) = (Program.driver(program).init)([])
	Str.from_utf8_lossy(commands).split_on("small").len()
}

sample_label_commands : SignalsUi.LabelPlacement -> Str
sample_label_commands = |label_placement| {
	program = Signals.program(
		|| SignalsUi.text_area("", { label: "Memo", label_placement, width: Fixed(280), height: Fixed(100), on_input: Signals.does([]) }),
	)
	(_, commands, _) = (Program.driver(program).init)([])
	Str.from_utf8_lossy(commands)
}

## All nine control builders send their name, including the tab bar inside SignalsUi.tabs.
expect {
	names = ["Draft field", "Notes area", "Level slider", "Theme menu", "Playback mode", "Settings tabs", "Upload progress", "Import activity", "Contacts list"]
	program = Signals.program(
		|| Signals.state(
			{},
			|state| SignalsUi.vstack(
				{},
				[
					SignalsUi.text_field("", { label: "Draft field", placeholder: "", on_input: state.update(|_| {}) }),
					SignalsUi.text_area("", { label: "Notes area", on_input: state.update(|_| {}) }),
					SignalsUi.slider(Signals.const(0), { label: "Level slider", value_of: "", spoken: "", range: Signals.const({ min: 0, max: 1 }), on_input: state.update(|_| {}) }),
					SignalsUi.dropdown("Light", { label: "Theme menu", choices: Signals.const(SignalsUi.choices(["Light"])), on_change: state.update(|_| {}) }),
					SignalsUi.segmented("Normal", { label: "Playback mode", choices: Signals.const(SignalsUi.choices(["Normal"])), on_change: state.update(|_| {}) }),
					SignalsUi.tabs("General", { label: "Settings tabs", choices: SignalsUi.choices(["General"]), on_change: state.update(|_| {}), page: |_| SignalsUi.empty() }),
					SignalsUi.progress_bar(Signals.const(Idle), { label: "Upload progress" }),
					SignalsUi.progress_spinner(Signals.const(Indeterminate), { label: "Import activity" }),
					SignalsUi.list({ label: "Contacts list" }, SignalsUi.empty()),
				],
			),
		),
	)
	(_, commands, _) = (Program.driver(program).init)([])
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
			enabled = Signals.const(is_enabled)
			on_input = Signals.does([])
			range = Signals.const({ min: 0, max: 1 })
			choices = Signals.const(SignalsUi.choices(["One"]))
			views = [
				SignalsUi.text_field("", { label: "Off", placeholder: "", label_placement: Leading, enabled, on_input }),
				SignalsUi.caret_field(Signals.const({ text: "", selection: { start: 0, end: 0 } }), { label: "Off", placeholder: "", label_placement: Leading, enabled, on_edit: Signals.does([]), on_select: Signals.does([]) }),
				SignalsUi.secure_field("", { label: "Off", placeholder: "", label_placement: Leading, enabled, on_input }),
				SignalsUi.search_field("", { label: "Off", placeholder: "", label_placement: Leading, enabled, on_input }),
				SignalsUi.combo_box("", { label: "Off", placeholder: "", label_placement: Leading, enabled, on_input, suggestions: Signals.const([]) }),
				SignalsUi.token_field(Signals.const([]), { label: "Off", placeholder: "", label_placement: Leading, enabled, on_change: Signals.does([]) }),
				SignalsUi.text_area("", { label: "Off", label_placement: Leading, enabled, on_input }),
				SignalsUi.toggle_switch("Off", { checked: Signals.const(Bool.True), label_placement: Leading, enabled, on_change: Signals.does([]) }),
				SignalsUi.slider(Signals.const(0), { label: "Off", value_of: "", spoken: "", label_placement: Leading, enabled, range, on_input: Signals.does([]) }),
				SignalsUi.stepper(Signals.const(0), { label: "Off", label_placement: Leading, enabled, range, on_change: Signals.does([]) }),
				SignalsUi.level_indicator(Signals.const(0), { label: "Off", label_placement: Leading, enabled, range }),
				SignalsUi.color_well(Signals.const(0), { label: "Off", label_placement: Leading, enabled, on_change: Signals.does([]) }),
				SignalsUi.date_picker(Signals.const(day), { label: "Off", label_placement: Leading, enabled, on_change: Signals.does([]) }),
				SignalsUi.time_picker(Signals.const(time), { label: "Off", label_placement: Leading, enabled, on_change: Signals.does([]) }),
				SignalsUi.dropdown("One", { label: "Off", label_placement: Leading, enabled, choices, on_change: on_input }),
				SignalsUi.segmented("One", { label: "Off", label_placement: Leading, enabled, choices, on_change: on_input }),
				SignalsUi.radio_group("One", { label: "Off", label_placement: Leading, enabled, choices, on_change: on_input }),
				SignalsUi.disclosure({ title: "Off", expanded: Signals.const(Bool.False), enabled, on_toggle: Signals.does([]) }, || SignalsUi.empty()),
			]
			views.all(
				|view| {
					(_, commands, _) = (Program.driver(Signals.program(|| view)).init)([])
					Str.from_utf8_lossy(commands).split_on("enabled").len() == sent + 1
				},
			)
		},
	)
}

## Name the element for focus, if the app gave it a name. The host sees the name
## too, and passes the focus to the next control that has it.
add_focus : List(Signals.Attr(ctx)), SignalsUi.FocusName(ctx) -> List(Signals.Attr(ctx))
add_focus = |attrs, focus_name| match focus_name {
	Unnamed => attrs
	Named(name) => attrs.append(Signals.ref_s(name)).append(Signals.attr_s("focus-name", name))
}

## Listen for an event only when the app handles it.
add_handler : List(Signals.Attr(ctx)), Signals.EventType, [Ignored, Handled(Handler(ctx))] -> List(Signals.Attr(ctx))
add_handler = |attrs, event, handled| match handled {
	Ignored => attrs
	Handled(handler) => attrs.append(Signals.on(event, handler))
}

## Unnamed controls carry no reference attribute.
expect (add_focus([], Unnamed)).is_empty()

## A named control carries a reference and its name, including a signal name.
expect (add_focus([], Named(Signals.const("draft")))).len() == 2

## Each named builder registers its own native element for focus. The engine
## emits one REF per name at the end of mount, in command order.
expect {
	names = ["button", "link", "submit", "field", "secure", "search", "combo", "area", "check", "disclosure", "slider", "dropdown", "segments", "tabs", "files", "list", "split"]
	program = ProgramCore.program(
		|| Signals.state(
			{},
			|state| {
				changes = Signals.watch(Signals.const({}), |_| names.map(|name| Signals.command(Focus(name))), Signals.ignore({}))
				SignalsUi.vstack(
					{},
					[
						SignalsUi.button("Button", { on_press: state.update(|_| {}), focus_name: Named("button") }),
						SignalsUi.link("Link", { on_press: state.update(|_| {}), focus_name: Named("link") }),
						SignalsUi.submit_button("Submit", { focus_name: Named("submit") }),
						SignalsUi.text_field("", { label: "Draft", placeholder: "", on_input: state.update(|_| {}), focus_name: Named("field") }),
						SignalsUi.secure_field("", { label: "Password", placeholder: "", on_input: state.update(|_| {}), focus_name: Named("secure") }),
						SignalsUi.search_field("", { label: "Search", placeholder: "", on_input: state.update(|_| {}), focus_name: Named("search") }),
						SignalsUi.combo_box("", { label: "City", placeholder: "", suggestions: Signals.const([]), on_input: state.update(|_| {}), focus_name: Named("combo") }),
						SignalsUi.text_area("", { label: "Notes", on_input: state.update(|_| {}), focus_name: Named("area") }),
						SignalsUi.checkbox("Check", { checked: Signals.const(Bool.False), on_change: state.update(|_| {}), focus_name: Named("check") }),
						SignalsUi.disclosure({ title: "Disclosure", expanded: Signals.const(Bool.False), on_toggle: state.update(|_| {}), focus_name: Named("disclosure") }, || SignalsUi.empty()),
						SignalsUi.slider(Signals.const(0), { label: "Level", value_of: "", spoken: "", range: Signals.const({ min: 0, max: 1 }), on_input: state.update(|_| {}), focus_name: Named("slider") }),
						SignalsUi.dropdown("One", { label: "Choice", choices: Signals.const(SignalsUi.choices(["One"])), on_change: state.update(|_| {}), focus_name: Named("dropdown") }),
						SignalsUi.segmented("One", { label: "Mode", choices: Signals.const(SignalsUi.choices(["One"])), on_change: state.update(|_| {}), focus_name: Named("segments") }),
						SignalsUi.tabs("One", { label: "Page", choices: SignalsUi.choices(["One"]), on_change: state.update(|_| {}), focus_name: Named("tabs"), page: |_| SignalsUi.empty() }),
						SignalsUi.file_button("Open", { on_files: state.update(|_| {}), focus_name: Named("files") }),
						SignalsUi.list({ label: "Items", focus_name: Named("list") }, SignalsUi.empty()),
						SignalsUi.split({ focus_name: Named("split") }, { primary: SignalsUi.empty(), secondary: SignalsUi.empty() }),
						changes,
					],
				)
			},
		),
	)
	(_, commands, _) = (Program.driver(program).init)([])
	refs = commands.take_last(names.len() * 6)
	names.map_with_index(|_, index| refs.sublist({ start: index * 6, len: 2 })) == names.map(|_| [18, 1])
}

## The text of a field and the edits the user makes to it, as one pair, so
## that text stored as it was typed is not sent back to the field.
edited_text : Signal(ctx, Str), Handler(ctx) -> Signals.Attr(ctx)
edited_text = |value, on_input| Signals.attr_edited({ name: "value", value, event: "input", shown: |sent| sent, on_edit: on_input })

labelled_field : Signals.Tag, Signal(ctx, Str), { focus_name : SignalsUi.FocusName(ctx), label : Signal(ctx, Str), label_placement : SignalsUi.LabelPlacement, on_input : Handler(ctx), placeholder : Signal(ctx, Str), border : SignalsUi.FieldBorder, tint : SignalsUi.Tint, substitutions : SignalsUi.Substitutions, enabled : Signal(ctx, Bool), size : SignalsUi.ControlSize, width : SignalsUi.Length, squeeze : SignalsUi.Squeeze }, [NoSuggestions, Suggesting(Signal(ctx, List(Str)))] -> Elem(ctx)
labelled_field = |name, value, props, suggestions| {
	plan = UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: props.label_placement, frame: Framed({ width: props.width, height: Auto, squeeze: props.squeeze }) })
	labeled = { tag: name, label: props.label, size: props.size, plan, enabled: props.enabled, focus_name: props.focus_name }
	attrs = control_attrs(labeled, 1)
		.append(edited_text(value, props.on_input))
		|> add_set_s("placeholder", props.placeholder, Look.usual.placeholder)
		|> UiAttrs.labelled_field_look(Signals.attr, props)
		|> add_set_s("enabled", props.enabled.map(Look.bool_word), Look.usual.enabled)
	wrap_labeled(
		labeled,
		match suggestions {
			NoSuggestions => attrs
			Suggesting(words) => attrs.append(Signals.attr_s("suggestions", words.map(UiWords.lines)))
		},
	)
}

ChoiceLook(ctx) : {
	choices : Signal(ctx, List(SignalsUi.Choice)),
	on_change : Handler(ctx),
	enabled : Signal(ctx, Bool),
}

## What a control with choices sends, with room for one attribute of its own.
## The host finds the choice for the key, and answers with the key of a pick.
choice_attrs : Labeled(ctx), Signal(ctx, Str), ChoiceLook(ctx) -> List(Signals.Attr(ctx))
choice_attrs = |labeled, selected, props|
	control_attrs(labeled, 3)
		.append(Signals.attr_s("choices", props.choices.map(UiWords.choice_lines)))
		.append(Signals.attr_s("value", selected))
		.append(Signals.on("change", props.on_change))
		|> add_set_s("enabled", props.enabled.map(Look.bool_word), Look.usual.enabled)

FileImageLook(ctx) : { label : Signal(ctx, Str), scaling : Look.ImageScaling, width : SignalsUi.Length, height : SignalsUi.Length, squeeze : SignalsUi.Squeeze }

file_image_look : SignalsUi.FileImageProps(outer), Signal(ctx, SignalsUi.Description) -> FileImageLook(ctx)
file_image_look = |props, description| { label: description.map(Look.image_description_word), scaling: props.scaling, width: props.width, height: props.height, squeeze: props.squeeze }

file_picture : Signal(ctx, [NoFile, Show(Files.File)]), { on_fail : [Ignored, Handled(HandlerOf(ctx, SignalsUi.PictureFailure))], look : FileImageLook(ctx) } -> Elem(ctx)
file_picture = |file, { on_fail, look }| {
	attrs = [Signals.attr_s("file", file.map(UiAttrs.picture_file_word))]
		|> add_set_s("label", look.label, Look.usual.description)
		|> UiAttrs.file_image_static(Signals.attr, look)
	heard = match on_fail {
		Handled(handler) => attrs.append(Signals.on("picture-failed", handler.from_payload_by(Signals.const({}), |_, word| Look.picture_failure(word))))
		Ignored => attrs
	}
	Signals.element("ui-file-image", heard, [])
}

## A constant system style omits the font attribute. Both paths send the
## same attributes when every field differs from its default.
expect {
	props = SignalsUi.TextProps.{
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
	(_, direct, _) = (Program.driver(Signals.program(|| SignalsUi.text("Sample", props))).init)([])
	(_, mapped, _) = (Program.driver(Signals.program(|| SignalsUi.text_s("Sample", Signals.const(props)))).init)([])
	direct == mapped
		and Str.from_utf8_lossy(direct).contains("regular\none.otf\nOne")
		and UiAttrs.add_text_look([], Signals.attr, { ..props, font: SystemFont }).len() + 1 == UiAttrs.add_text_look([], Signals.attr, props).len()
}

## A builder and its `_s` form send the same attributes, here with every prop
## different from its default.
expect {
	sent = |view| {
		(_, commands, _) = (Program.driver(Signals.program(view)).init)([])
		commands
	}
	v = SignalsUi.VStackProps.{ spacing: 3, padding: All(4), align: Fill, distribution: FillEqually, width: Fill, height: Fixed(30), squeeze: Resist }
	h = SignalsUi.HStackProps.{ spacing: 3, padding: All(4), align: Fill, distribution: FillEqually, width: Fill, height: Fixed(30), squeeze: Resist }
	b = SignalsUi.BoxProps.{ fill: Orange, border: Line({ color: Separator, width: 2 }), shadow: DropShadow({}), opacity: 0.5, radius: 3, padding: All(4), width: Fill, height: Fixed(30), squeeze: Resist }
	i = SignalsUi.ImageProps.{ description: Described("Star"), color: Orange, rendering: ThreeColors(Red, Blue), style: Headline, weight: Heavy, scale: Large, width: Fill, height: Fixed(30), squeeze: Resist }
	a = SignalsUi.AssetImageProps.{ description: Described("Map"), scaling: Stretch, width: Fill, height: Fixed(30), squeeze: Resist }
	sent(|| SignalsUi.vstack(v, [])) == sent(|| SignalsUi.vstack_s(Signals.const(v), []))
		and sent(|| SignalsUi.hstack(h, [])) == sent(|| SignalsUi.hstack_s(Signals.const(h), []))
		and sent(|| SignalsUi.box(b, SignalsUi.empty())) == sent(|| SignalsUi.box_s(Signals.const(b), SignalsUi.empty()))
		and sent(|| SignalsUi.image("star", i)) == sent(|| SignalsUi.image_s("star", Signals.const(i)))
		and sent(|| SignalsUi.asset_image("map.png", a)) == sent(|| SignalsUi.asset_image_s("map.png", Signals.const(a)))
}

## Several windows mount under one outer container in declaration order.
expect {
	first = || SignalsUi.window({ title: Signals.const(Title("Directory")), close: Handle(Signals.handle_by(Signals.const({}), |_, _| [])) }, SignalsUi.empty())
	second = || SignalsUi.window({ title: Signals.const(Title("Card")), close: Handle(Signals.handle_by(Signals.const({}), |_, _| [])) }, SignalsUi.empty())
	(_, batch, _) = (Program.driver(Signals.program(|| SignalsUi.windows([first(), second()]))).init)([])
	match Str.from_utf8_lossy(batch).split_on("ui-window") {
		[_, container, one, two] => container.starts_with("s") and one.contains("Directory") and two.contains("Card")
		_ => Bool.False
	}
}

## The default window ignores activation. A handled window listens for it.
expect {
	(_, ordinary, _) = (Program.driver(Signals.program(|| SignalsUi.window({}, SignalsUi.empty()))).init)([])
	(_, handled, _) = (Program.driver(Signals.program(|| SignalsUi.window({ on_activate: Handle(Signals.handle_by(Signals.const({}), |_, _| [])) }, SignalsUi.empty()))).init)([])
	!Str.from_utf8_lossy(ordinary).contains("activate") and Str.from_utf8_lossy(handled).contains("activate")
}

## The default omits the status bar wrapper from the mount batch.
expect {
	(_, batch, _) = (Program.driver(Signals.program(|| SignalsUi.window({}, SignalsUi.text("Page", {})))).init)([])
	!Str.from_utf8_lossy(batch).contains("ui-status-bar")
}

## A window without a backdrop says nothing of one.
expect {
	mounted = |props| Str.from_utf8_lossy((Program.driver(Signals.program(|| SignalsUi.window(props, SignalsUi.text("Page", {})))).init)([]).1)
	!mounted({}).contains("backdrop") and mounted({ backdrop: Backdrop(SignalsUi.empty()) }).contains("ui-backdrop")
}

## A status bar mounts after the page and owns its own element.
expect {
	(_, batch, _) = (Program.driver(Signals.program(|| SignalsUi.window({ status_bar: StatusBar(SignalsUi.text("Status", {})) }, SignalsUi.text("Page", {})))).init)([])
	parts = Str.from_utf8_lossy(batch).split_on("ui-status-bar")
	match parts {
		[before, after] => before.contains("Page") and after.contains("Status")
		_ => Bool.False
	}
}

## A list and an outline have no lines and rows of 16 points or more unless the app
## asks for others, and send nothing for the usual ones. Neither do tiles.
expect {
	batch_of = |page| {
		(_, batch, _) = (Program.driver(Signals.program(page)).init)([])
		Str.from_utf8_lossy(batch)
	}
	usual_ones = [batch_of(|| SignalsUi.list({ label: "Rows" }, SignalsUi.empty())), batch_of(|| SignalsUi.outline({ label: "Tree" }, SignalsUi.empty())), batch_of(|| SignalsUi.tiles({ label: "Tiles", tile_size: { width: 40, height: 20 } }, SignalsUi.empty()))]
	own_tiles = batch_of(|| SignalsUi.tiles({ label: "Tiles", tile_size: { width: 40, height: 20 }, tint: Tinted(Purple), selection_shape: Rounded(6) }, SignalsUi.empty()))
	others = [
		batch_of(|| SignalsUi.list({ label: "Rows", grid: { rows: Solid, columns: Solid, tint: Tinted(Teal) }, min_row_height: 40, tint: Tinted(Purple), selection_shape: Pill }, SignalsUi.empty())),
		batch_of(|| SignalsUi.outline({ label: "Tree", grid: { rows: Solid, columns: Solid, tint: Tinted(Teal) }, min_row_height: 40, stripes: Striped, tint: Tinted(Purple), selection_shape: Pill }, SignalsUi.empty())),
	]
	usual_ones.all(|batch| !batch.contains("grid") and !batch.contains("row-height") and !batch.contains("tint") and !batch.contains("selection-shape") and !batch.contains("stripes"))
		and others.all(|batch| batch.contains("grid") and batch.contains("solid solid") and batch.contains("grid-tint") and batch.contains("teal") and batch.contains("min-row-height") and batch.contains("40") and batch.contains("tint") and batch.contains("purple") and batch.contains("selection-shape") and batch.contains("pill"))
		and own_tiles.contains("selection-shape") and own_tiles.contains("rounded:6")
}

## A list, an outline, tiles and a text area have AppKit's frame and background unless
## the app asks for others, and send nothing for the usual ones.
expect {
	batch_of = |page| {
		(_, batch, _) = (Program.driver(Signals.program(page)).init)([])
		Str.from_utf8_lossy(batch)
	}
	usual_ones = [
		batch_of(|| SignalsUi.list({ label: "Rows" }, SignalsUi.empty())),
		batch_of(|| SignalsUi.outline({ label: "Tree" }, SignalsUi.empty())),
		batch_of(|| SignalsUi.tiles({ label: "Tiles", tile_size: { width: 40, height: 20 } }, SignalsUi.empty())),
		batch_of(|| SignalsUi.text_area("", { label: "Notes", on_input: Signals.does([]) })),
	]
	others = [
		batch_of(|| SignalsUi.list({ label: "Rows", border: NoBorder, background: Clear }, SignalsUi.empty())),
		batch_of(|| SignalsUi.outline({ label: "Tree", border: NoBorder, background: Clear }, SignalsUi.empty())),
		batch_of(|| SignalsUi.tiles({ label: "Tiles", tile_size: { width: 40, height: 20 }, border: NoBorder, background: Clear }, SignalsUi.empty())),
		batch_of(|| SignalsUi.text_area("", { label: "Notes", on_input: Signals.does([]), border: NoBorder, background: Clear })),
	]
	usual_ones.all(|batch| !batch.contains("border") and !batch.contains("background"))
		and others.all(|batch| batch.contains("border") and batch.contains("none") and batch.contains("background") and batch.contains("clear"))
}

## Every field that a person types in takes a tint, and sends nothing for the usual one.
expect {
	batch_of = |field| {
		(_, batch, _) = (Program.driver(Signals.program(|| field)).init)([])
		Str.from_utf8_lossy(batch)
	}
	fields = |tint| [
		SignalsUi.text_field("", { label: "Name", tint, on_input: Signals.does([]) }),
		SignalsUi.caret_field(Signals.const({ text: "", selection: SignalsUi.caret_at(0) }), { label: "Code", tint, on_edit: Signals.handle(|_| []), on_select: Signals.handle(|_| []) }),
		SignalsUi.secure_field("", { label: "Password", tint, on_input: Signals.does([]) }),
		SignalsUi.search_field("", { label: "Search", tint, on_input: Signals.does([]) }),
		SignalsUi.combo_box("", { label: "Fruit", tint, suggestions: Signals.const([]), on_input: Signals.does([]) }),
		SignalsUi.token_field(Signals.const([]), { label: "Tags", tint, on_change: Signals.handle(|_| []) }),
		SignalsUi.text_area("", { label: "Notes", tint, on_input: Signals.does([]) }),
	]
	fields(Standard).map(batch_of).all(|batch| !batch.contains("tint"))
		and fields(Tinted(Purple)).map(batch_of).all(|batch| batch.contains("tint") and batch.contains("purple"))
}

## Every view that macOS may change typed text in can keep it, and code does without being told.
expect {
	batch_of = |field| {
		(_, batch, _) = (Program.driver(Signals.program(|| field)).init)([])
		Str.from_utf8_lossy(batch)
	}
	fields = |substitutions| [
		SignalsUi.text_field("", { label: "Name", substitutions, on_input: Signals.does([]) }),
		SignalsUi.caret_field(Signals.const({ text: "", selection: SignalsUi.caret_at(0) }), { label: "Code", substitutions, on_edit: Signals.handle(|_| []), on_select: Signals.handle(|_| []) }),
		SignalsUi.search_field("", { label: "Search", substitutions, on_input: Signals.does([]) }),
		SignalsUi.combo_box("", { label: "Fruit", substitutions, suggestions: Signals.const([]), on_input: Signals.does([]) }),
		SignalsUi.token_field(Signals.const([]), { label: "Tags", substitutions, on_change: Signals.handle(|_| []) }),
		SignalsUi.text_area("", { label: "Notes", substitutions, on_input: Signals.does([]) }),
		SignalsUi.editable_text("", { substitutions, on_commit: Signals.handle(|_| []) }),
	]
	codes = |substitutions| [
		SignalsUi.text_area("", { label: "Source", design: Monospaced, substitutions, on_input: Signals.does([]) }),
		SignalsUi.editable_text("", { design: Monospaced, substitutions, on_commit: Signals.handle(|_| []) }),
	]
	keeps = |field| batch_of(field).contains("substitutions")
	!fields(Automatic).any(keeps) and !fields(System).any(keeps) and fields(Off).all(keeps)
		and codes(Automatic).all(keeps) and !codes(System).any(keeps)
}

## Listen for a request to sort only when the app handles it.
add_sort_handler : List(Signals.Attr(ctx)), [Ignored, Handled(HandlerOf(ctx, SignalsUi.ColumnSort))] -> List(Signals.Attr(ctx))
add_sort_handler = |attrs, on_sort| match on_sort {
	Ignored => attrs
	Handled(handler) => attrs.append(Signals.on("sort", handler.from_payload_by(Signals.const({}), |_, word|
		UiAttrs.require(UiAttrs.decode_sort_request(word)))))
}

## The attributes that `list` and `paged_list` share.
list_attrs : SignalsUi.ListProps(ctx), Str -> List(Signals.Attr(ctx))
list_attrs = |props, selection|
	[
		Signals.attr_s("label", props.label.map(SignalsUi.label_attr_word)),
		Signals.attr("selection", selection),
	]
		|> add_set_s("filter", props.filter, Look.usual.filter)
		|> add_set_s("sort", props.sort.map(ListWords.sort_word), Look.usual.sort)
		|> UiAttrs.list_static(Signals.attr, props)
		|> UiAttrs.require
		|> add_sort_handler(props.on_sort)
		|> add_handler("deselect", props.on_deselect)
		|> add_focus(props.focus_name)

numbered_row : SignalsUi.TableRow(ctx), List(Signals.Attr(ctx)) -> SignalsUi.TableRow(ctx)
numbered_row = |{ attrs, kids }, numbered| { attrs: attrs.concat(numbered), kids }

## The row that a template described, with what the list adds.
table_row_elem : SignalsUi.TableRow(ctx), [Unselectable, Selectable(Signals.Attr(ctx))] -> Signals.Elem(ctx)
table_row_elem = |{ attrs, kids }, selection|
	Signals.element(
		"ui-row",
		match selection {
			Unselectable => attrs
			Selectable(selected) => attrs.append(selected)
		},
		kids,
	)

## The props of a list that has no sort.
unsorted : SignalsUi.OrderedListProps(ctx) -> SignalsUi.ListProps(ctx)
unsorted = |{ label, columns, column_order, remember, style, stripes, grid, min_row_height, tint, selection_shape, border, background, section_headers, filter, allows_empty_selection, focus_name, opening_height, height, width }| { label, columns, column_order, remember, style, stripes, grid, min_row_height, tint, selection_shape, border, background, section_headers, filter, allows_empty_selection, focus_name, opening_height, height, width }

## What `table_list` and `ordered_list` share. The list keeps the window of its
## view, and `view_of` draws the table's rows in it. `moving` says whether the user
## can drag the rows, and to the lists of which table.
windowed_list = |builder, props, initial_rows, rows, moving, view_of, template| {
	match props.on_deselect {
		Ignored => {}
		Handled(_) => crash "SignalsUi.${builder}: the list keeps its own selection, so use on_change in place of on_deselect"
	}
	Signals.state(
		SignalsUi.ListState.({ window: ListWords.opening_window(initial_rows), meant: [], menus: 0 }),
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
			Signals.element(
				"ui-list",
				[
					Signals.attr_s("label", props.label.lift().map(SignalsUi.label_attr_word)),
					Signals.attr("selection", mode),
					Signals.attr_s("window-start", row_window.map(|w| w.start.to_str())),
					Signals.on("window", list_state.set_value(|before, asked| { ..before, window: UiAttrs.require(UiAttrs.decode_window_range(asked)) })),
				]
					|> add_set_s("filter", props.filter.lift(), Look.usual.filter)
					|> add_set_s("sort", props.sort.lift().map(ListWords.sort_word), Look.usual.sort)
					|> add_moves(moving)
					|> UiAttrs.list_static(Signals.attr, props)
					|> UiAttrs.require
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
add_moves : List(Signals.Attr(ctx)), [Fixed, Movable({ table : U64, handler : HandlerOf(ctx, Signals.Moved(k)) })] -> List(Signals.Attr(ctx))
add_moves = |attrs, moving| match moving {
	Fixed => attrs
	Movable({ table, .. }) => attrs.append(Signals.attr("moves", table.to_str()))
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
			Signals.row_gestures(
				table,
				{
					event: "gesture",
					order: "view-order",
					answer: "gesture-answer",
					read: |word| ListWords.parse_gesture(word) ?? crash "SignalsUi.${builder}: unknown gesture ${Str.inspect(word)}",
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
		|key, value| table_row_elem(template(key, value), Selectable(Signals.attr_s("selected", chosen.select().map(|is| ListWords.selected_word(if (is) Selected else Unselected))))),
	)
	if (items.is_empty()) [rows] else [rows_menu([], opened, items), rows]
}

## The menu that a list has for all its rows. `menus` counts how often it was
## opened, so that the host sees that the rows are known. The items are made for the first.
rows_menu : List(Signals.Attr(ctx)), Signals.Signal(ctx, U64), List(Signals.Elem(ctx)) -> Signals.Elem(ctx)
rows_menu = |attrs, menus, items| {
	opened = menus.map(|count| count > 0)
	Signals.element("ui-menu", attrs.append(Signals.attr_s("asked", menus.map(U64.to_str))), items.map(|item| Signals.when(opened, || item, || SignalsUi.empty())))
}

## The menu for the rows of a `paged_list`. The host names the clicked row by its
## number. While nobody knows yet which rows are selected, there is no menu. A list
## without items keeps nothing for one.
page_menu : SignalsUi.PageSelecting(ctx, q, item) -> List(Signals.Elem(ctx))
page_menu = |{ chosen, menu, .. }| if (menu(Signals.const(RowSet.Rows.of([]))).is_empty()) [] else [
	Signals.state(
		SignalsUi.PageMenu.({ meant: RowSet.Rows.of([]), menus: 0 }),
		|page_state| {
			asks = Signals.on(
				"menu",
				page_state.set_value_by(
					chosen.lift(),
					|before, set, word| {
						row = UiAttrs.require(UiAttrs.decode_menu_row(word))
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
	.append(Signals.attr_s("window-start", page.map(|{ start, .. }| start.to_str())))
	.append(Signals.attr_s("view-rows", page.map(|{ total, .. }| total.to_str())))
	.append(Signals.on("window", on_window.from_payload_by(Signals.const({}), |_, asked| UiAttrs.require(UiAttrs.decode_window_range(asked)))))

## A new marker tells the host that positions now mean other rows.
page_marker = |page| Signals.remount_on(page.map(|{ question, version, .. }| { question, version }), || Signals.element("ui-list-question", [], []))

## A second row with a key would leave the list, and the places of all rows after it
## would be those of their neighbours.
page_rows : List(item), (item -> Str) -> Signals.Rows(item)
page_rows = |rows, key| match Signals.Rows.from_list(rows, key) {
	Ok(keyed) => keyed
	Err(_) => {
		again = rows.fold(
			{ seen: Set.empty(), twice: "" },
			|{ seen, twice }, row| {
				name = key(row)
				if (seen.contains(name)) { seen, twice: name } else { seen: seen.insert(name), twice }
			},
		)
		crash "contract: SignalsUi.paged_list: two rows of a page have the key ${Str.inspect(again.twice)}. Give `key` something that each row has for itself, such as its id in the database."
	}
}

## Listen for each gesture, and answer the last one that is decided. The lines
## of the page go with it, read in the turn that delivers it.
gesture_attrs : SignalsUi.PageSelecting(ctx, q, item), Signals.Signal(ctx, SignalsUi.ListPage(q, item)) -> List(Signals.Attr(ctx))
gesture_attrs = |{ chosen, line, on_gesture, drag_out, .. }, page| [
	Signals.attr_s("gesture-answer", chosen.map(RowSet.answer_word)),
	Signals.on(
		"gesture",
		on_gesture.from_payload_by(
			page,
			|{ question, version, total, start, rows }, word| RowSet.gesture(
				UiAttrs.require(UiAttrs.decode_page_gesture(word)),
				{ question, version, total, start, lines: rows.map(line) },
			),
		),
	),
].concat(
	match drag_out {
		Fixed => []
		DragOut({ name, on_drop }) => [
			Signals.attr_s("drag-out", name.map(FileInternal.drag_name)),
			FileInternal.on_drag_out(on_drop.from_payload_by(chosen, |set, { place, lift }| { dragged: set.dragged(lift), place })),
		]
	},
)

## The shortcut uses the same engine chords as a menu item or key handler.
expect SignalsUi.command_key("l") == Signals.Chord.plain("l").primary()

## Control stays distinct from the primary modifier.
expect SignalsUi.control("a") == Signals.Chord.plain("a").with_ctrl()

## Plain keys carry no modifiers.
expect SignalsUi.plain_key("Escape") == Signals.Chord.plain("Escape")

## Shift and Option keep the chord's key and existing modifiers.
expect SignalsUi.with_alt(SignalsUi.with_shift(SignalsUi.control("x"))) == Signals.Chord.plain("x").with_ctrl().with_shift().with_alt()

## A shortcut mounts one hidden element and one keymap, in chord order.
expect {
	chords = [SignalsUi.command_key("l"), SignalsUi.control("a"), SignalsUi.plain_key("Escape"), SignalsUi.with_shift(SignalsUi.plain_key("x")), SignalsUi.with_alt(SignalsUi.plain_key("x"))]
	program = ProgramCore.program(|| SignalsUi.shortcut(chords, { on_key: Signals.handle(|_| []) }))
	(_, commands, _) = (Program.driver(program).init)([])
	word = "pa----P1:lpaC----1:apa-----6:Escapepa--S--1:xpa-A---1:x"
	# Batch, element 1, no template/path, empty namespace and hints.
	element = ServiceWire.put_str([0, 8, 1, 0, 0, 0].concat(List.repeat(0, 13)), "ui-shortcut").append(0)
	# Property 4 on element 1, followed by one keydown listener. The host hears it for the window.
	prop = ServiceWire.put_str([21, 1, 0, 0, 0, 4], word)
	listener = ServiceWire.put_str([11, 1, 0, 0, 0, 0, 0, 0, 0], "keydown").concat([4, 0, 0, 0, 0])
	commands == element.concat(prop).concat(listener)
}

menu_slot : Str, List(Elem(ctx)) -> Elem(ctx)
menu_slot = |slot, items| Signals.element("ui-menu", [Signals.attr("slot", slot)], items)

## The element that answers one command of a window. It draws nothing. The host takes
## it from the window in front, so a window made from a row can have it. Only `window`
## gives it without evidence that the context is outside all rows.
window_command : SignalsUi.WindowCommand(ctx) -> Elem(ctx)
window_command = |command| match command {
	PasteFiles(props) => Signals.element(
		"ui-paste-files",
		UiAttrs.paste_files_attrs([Signals.on_files(Paste, props.on_files)], Signals.attr, props),
		[],
	)
	PasteText(props) => Signals.element(
		"ui-paste-text",
		[
			Signals.on("paste", props.on_text.from_payload_by(Signals.const({}), |_, words| Ok(words))),
			Signals.on("paste-failed", props.on_text.from_payload_by(Signals.const({}), |_, why| Err(UiAttrs.decode_paste_error(why)))),
		],
		[],
	)
	Edit(answered, props) => {
		attrs = [Signals.attr("command", Look.edit_command_word(answered)), Signals.on("select", props.on_run)]
			|> add_set_s("enabled", props.enabled.map(Look.bool_word), Look.usual.enabled)
		Signals.element(
			"ui-edit-command",
			match props.title {
				StandardTitle => attrs
				Titled(title) => attrs.append(Signals.attr_s("title", title))
			},
			[],
		)
	}
	Shortcut(chords, props) => Signals.element("ui-shortcut", [Signals.on_key({ keymap: Signals.const(Signals.Keymap.prevent(chords)) }, props.on_key)], [])
}

## What a menu item or toolbar button sends, with room for `more`.
command_attrs : SignalsUi.Command(ctx), U64 -> List(Signals.Attr(ctx))
	where [ctx.store : () -> Signals.Reach(ctx, st)]
command_attrs = |command, more|
	List.with_capacity(2 + more)
		.append(Signals.attr_s("title", command.title))
		.append(Signals.on("select", command.on_run))
		|> add_set_s("enabled", command.enabled.map(Look.bool_word), Look.usual.enabled)
		|> UiAttrs.add_set(Signals.attr, "icon", Look.icon_word(command.icon), Look.usual.icon)

add_menu_key : List(Signals.Attr(ctx)), SignalsUi.KeyEquivalent -> List(Signals.Attr(ctx))
	where [ctx.store : () -> Signals.Reach(ctx, st)]
add_menu_key = |attrs, key| match key {
	NoKey => attrs
	Key(chord) => attrs.append(Signals.on_key({ keymap: Signals.const(Signals.Keymap.prevent([chord])) }, Signals.handle(|_| [])))
}

## A declared action emits its title, enabled state, select listener and
## key equivalent. A toggle emits its checked state and change listener.
expect {
	program = Signals.program(
		|| SignalsUi.menu_bar(
			{ file: [SignalsUi.menu_action({ title: "New Note", enabled: Signals.const(Bool.True), on_run: Signals.handle(|_| []), key: Key(SignalsUi.command_key("n")) })] },
			[SignalsUi.menu("Tools", [SignalsUi.menu_separator(), SignalsUi.menu_toggle("Pinned", { enabled: Signals.const(Bool.True), checked: Signals.const(Bool.True), on_toggle: Signals.handle(|_| []) })])],
		),
	)
	(_, commands, _) = (Program.driver(program).init)([])
	batch = Str.from_utf8_lossy(commands)
	batch.contains("ui-menu-bar") and batch.contains("ui-menu-separator")
		and batch.contains("select") and batch.contains("change") and batch.contains("checked")
		and batch.contains("pa----P1:n")
}

## A context menu mounts its content and a menu of the declared items.
expect {
	program = Signals.program(|| SignalsUi.context_menu([SignalsUi.menu_separator()], SignalsUi.text("Target", {})))
	(_, commands, _) = (Program.driver(program).init)([])
	batch = Str.from_utf8_lossy(commands)
	["ui-context-menu", "ui-text", "Target", "ui-menu-separator"].all(|word| batch.contains(word))
}

## An empty menu button still mounts a titled, disabled control with its
## declared appearance and one menu child.
expect {
	program = Signals.program(
		|| SignalsUi.menu_button("Sort", { items: [], enabled: Signals.const(Bool.False), bezel: Borderless, icon: Symbol("arrow.up.arrow.down"), title_display: Hidden, size: Small, width: Fixed(90), squeeze: Resist }),
	)
	(_, commands, _) = (Program.driver(program).init)([])
	batch = Str.from_utf8_lossy(commands)
	menu_tag = Str.from_utf8_lossy(ServiceWire.put_str([], "ui-menu"))
	["ui-menu-button", "title", "Sort", "false", "borderless", "symbol:arrow.up.arrow.down", "hidden", "small", "fixed:90", "resist"].all(|word| batch.contains(word))
		and batch.split_on(menu_tag).len() == 2
}

## A material window sends all three attributes, including a nonstandard title bar.
expect {
	(_, commands, _) = (
		Program.driver(
			Signals.program(|| SignalsUi.window({ appearance: Signals.const({ scheme: Dark, background: Material(HudWindow), title_bar: OverContent }) }, SignalsUi.empty())),
		).init
	)([])
	batch = Str.from_utf8_lossy(commands)
	["scheme", "dark", "background", "hud-window", "title-bar", "over-content"].all(|word| batch.contains(word))
}

## A window's fixed attributes, with those that the app asked for.
window_attrs : List(Signals.Attr(ctx)), { frame : SignalsUi.WindowFrame, close : SignalsUi.WindowClose(ctx), on_state_change : SignalsUi.WindowStateChange(ctx), on_activate : SignalsUi.WindowActivate(ctx), focus_name : SignalsUi.FocusName(ctx) } -> List(Signals.Attr(ctx))
window_attrs = |fixed, { frame, close, on_state_change, on_activate, focus_name }| {
	var $attrs = UiAttrs.require(UiAttrs.window_frame(fixed, Signals.attr, frame))
	match close {
		UseDefaultClose => {}
		Handle(handler) => {
			$attrs = $attrs.append(Signals.on("close-request", handler.from_payload_by(Signals.const({}), |_, word|
				UiAttrs.require(UiAttrs.decode_close_reason(word)))))
		}
	}
	match on_state_change {
		IgnoreState => {}
		Handle(handler) => {
			$attrs = $attrs.append(Signals.on("window-state", handler.from_payload_by(Signals.const({}), |_, word|
				UiAttrs.require(UiAttrs.decode_window_state(word)))))
		}
	}
	match on_activate {
		IgnoreActivate => {}
		Handle(handler) => {
			$attrs = $attrs.append(Signals.on("activate", handler.from_payload_by(Signals.const({}), |_, _| {})))
		}
	}
	add_focus($attrs, focus_name)
}

## Only an explicitly remembered frame adds a name to the mount batch.
expect {
	(_, plain, _) = (Program.driver(Signals.program(|| SignalsUi.window({}, SignalsUi.empty()))).init)([])
	(_, named, _) = (Program.driver(Signals.program(|| SignalsUi.window({ frame: Remember("editor 2") }, SignalsUi.empty()))).init)([])
	!Str.from_utf8_lossy(plain).contains("frame-name") and Str.from_utf8_lossy(named).contains("frame-name") and Str.from_utf8_lossy(named).contains("editor 2")
}

## An opening state is always sent, while observing it is optional.
expect {
	(_, ordinary, _) = (Program.driver(Signals.program(|| SignalsUi.window({}, SignalsUi.empty()))).init)([])
	(_, handled, _) = (
		Program.driver(
			Signals.program(|| SignalsUi.window({ startup: { state: FullScreen }, on_state_change: Handle(Signals.handle_by(Signals.const({}), |_, _| [])) }, SignalsUi.empty())),
		).init
	)([])
	plain = Str.from_utf8_lossy(ordinary)
	custom = Str.from_utf8_lossy(handled)
	plain.contains("startup-state") and plain.contains("normal") and !plain.contains("window-state")
		and custom.contains("window-state") and custom.contains("full-screen")
}

## Only a handled window mounts a close-request listener, and edited defaults to false.
expect {
	(_, ordinary, _) = (Program.driver(Signals.program(|| SignalsUi.window({}, SignalsUi.empty()))).init)([])
	(_, handled, _) = (
		Program.driver(
			Signals.program(|| SignalsUi.window({ close: Handle(Signals.handle_by(Signals.const({}), |_, _| [])), edited: Signals.const(Bool.True) }, SignalsUi.empty())),
		).init
	)([])
	plain = Str.from_utf8_lossy(ordinary)
	custom = Str.from_utf8_lossy(handled)
	!plain.contains("close-request") and plain.contains("false") and custom.contains("close-request") and custom.contains("true")
}

## A window is shown unless the app hides it.
expect {
	(_, shown, _) = (Program.driver(Signals.program(|| SignalsUi.window({}, SignalsUi.empty()))).init)([])
	(_, hidden, _) = (Program.driver(Signals.program(|| SignalsUi.window({ visibility: Signals.const(Hidden) }, SignalsUi.empty()))).init)([])
	Str.from_utf8_lossy(shown).contains("visible") and Str.from_utf8_lossy(hidden).contains("hidden")
}

## The search field sends its name, its text and its edits, and its placeholder
## unless that is empty.
expect {
	words = |props| {
		(_, commands, _) = (Program.driver(Signals.program(|| SignalsUi.toolbar({}, [SignalsUi.toolbar_search("ada", props)]))).init)([])
		Str.from_utf8_lossy(commands)
	}
	usually = words({ label: "Notes", on_input: Signals.handle(|_| []), placeholder: "Search" })
	["ui-toolbar-search", "Notes", "ada", "input", "placeholder", "Search"].all(|word| usually.contains(word))
		and !words({ label: "Notes", on_input: Signals.handle(|_| []), placeholder: "" }).contains("placeholder")
}

## All toolbar items mount in the window. Sharing a menu command adds
## the action and its symbol without installing a second key equivalent.
expect {
	program = Signals.program(
		|| SignalsUi.toolbar(
			{ style: UnifiedCompact, display: IconAndLabel },
			[
				SignalsUi.toolbar_button({ title: "New Note", enabled: Signals.const(Bool.True), on_run: Signals.handle(|_| []), icon: Symbol("plus"), key: Key(SignalsUi.command_key("n")) }, { key: "create" }),
				SignalsUi.toolbar_space(),
				SignalsUi.toolbar_flexible_space(),
				SignalsUi.toolbar_menu("Group", { key: "group", enabled: Signals.const(Bool.True), items: [SignalsUi.menu_action({ title: "By City", enabled: Signals.const(Bool.True), on_run: Signals.handle(|_| []) })] }),
			],
		),
	)
	(_, commands, _) = (Program.driver(program).init)([])
	batch = Str.from_utf8_lossy(commands)
	["ui-toolbar-item", "ui-toolbar-menu", "ui-toolbar-space", "ui-toolbar-flexible-space", "unified-compact", "icon-and-label", "create", "New Note", "symbol:plus", "select", "By City"].all(|word| batch.contains(word))
		and !batch.contains("pa----P1:n")
}
