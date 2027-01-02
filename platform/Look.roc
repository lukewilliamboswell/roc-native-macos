import UiWords
import engine.Engine as Upstream
import time.GregorianDate

## Shared pure look, layout, input and drawing value types and their wire
## encoders for both `SignalsUi` and `TeaUi`.
##
## No type in this module references a reactive context, `Signal`, `Handler`,
## or `Elem`. Every wire attribute word and default value is defined here once
## so both frontends speak the exact same host protocol.
Look := [].{

	# --- Shared input & list types ---

	## Facts captured for one click: modifiers and optional link details.
	Click : Upstream.Click

	## A pointer's state when dispatched.
	Pointer : Upstream.Pointer

	## A gesture on a selectable list or table.
	Gesture : Upstream.Gesture

	## A list gesture paired with its sequence number and view order.
	AskedGesture : Upstream.AskedGesture

	## The visible row range of a windowed list or tile grid.
	Window : Upstream.Window

	## A native key and the chord the rendered keymap heard.
	Key : { key : Str, code : Str, ctrl : Bool, alt : Bool, shift : Bool, meta : Bool, repeat : Bool, composing : Bool, heard : KeyChord }

	## A key with exact modifiers, shared by TEA and Signals.
	Chord : KeyChord

	## The chord of Command and `key` (a lower-case letter, or a key name
	## such as `"Enter"`).
	command_key : Str -> Chord
	command_key = |key| KeyChord.plain(key).primary()

	## The chord of `key` with no modifiers, such as `"Escape"`.
	plain_key : Str -> Chord
	plain_key = |key| KeyChord.plain(key)

	## The chord of Control and `key`.
	control : Str -> Chord
	control = |key| KeyChord.plain(key).with_ctrl()

	## Add Shift to a chord.
	with_shift : Chord -> Chord
	with_shift = |chord| chord.with_shift()

	## Add Option (Alt) to a chord.
	with_alt : Chord -> Chord
	with_alt = |chord| chord.with_alt()

	## A command can have a native menu key equivalent.
	KeyEquivalent : [NoKey, Key(Chord)]

	## A pre-encoded drawing scene. Build once when marks change so high-frequency
	## viewport (`space`) changes do not re-serialize unchanged marks.
	Scene :: Str.{
		is_eq : _
	}

	## Encode marks into a reusable [Scene] without retaining the raw mark list.
	scene : List(Mark) -> Scene
	scene = |marks| Scene.(Look.scene_text(marks))

	## Recover the wire encoding of a [Scene].
	encoded_scene : Scene -> Str
	encoded_scene = |Scene.(wire)| wire

	# --- Window types & codecs ---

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

	## The opening position of a window.
	WindowPosition : UiWords.WindowPosition

	## The opening content size of a window.
	WindowSize : UiWords.WindowSize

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

	## Encode whether a window is resizable.
	encode_window_resizing = UiWords.encode_window_resizing

	## Encode whether a window is visible or hidden.
	encode_window_visibility = UiWords.encode_window_visibility

	## Decode the reason a window close was requested.
	decode_close_reason = UiWords.decode_close_reason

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

	## Hide a stack from layout and interaction without removing its children.
	StackVisibility : [Visible, Hidden]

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
		visibility : StackVisibility ?? Visible,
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
		visibility : StackVisibility ?? Visible,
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

	## Side by side, or the primary pane above the secondary pane.
	SplitAxis : [SideBySide, Stacked]

	## The native divider's thickness and appearance.
	SplitDivider : [Thin, Thick, PaneSplitter]

	## Both panes visible, the primary hidden or the secondary hidden.
	SplitCollapse : [Expanded, FirstCollapsed, SecondCollapsed]

	## Whether a side pane is shown in a window that has nothing remembered.
	PaneState : [Shown, Collapsed]

	## The widths that a person can drag a pane to. `Standard` leaves them to
	## AppKit, and `Between` gives them in points.
	PaneWidth : [Standard, Between({ min : U32, max : U32 })]

	## What is behind a side pane, up to the top of the window. `Standard` is AppKit's
	## own: a material for a sidebar, and the window's background for an inspector.
	PaneBackground : [Standard, Solid(Color)]

	## The direction an area scrolls. Content lays out top to bottom for
	## `Vertical` and `Both`, and leading to trailing for `Horizontal`.
	ScrollAxis : [Vertical, Horizontal, Both]

	## A scroll area. It opens `opening_height` points high (the window opens
	## to fit it) and from then on the window decides its height, within
	## `height`. A window holding a scroll area or a list stops growing to
	## fit its content: the scroll area takes the slack. `opening_width` is
	## the preferred starting width for `Horizontal` and `Both`.
	ScrollProps := {
		label : Str ?? "",
		axis : ScrollAxis ?? Vertical,
		opening_width : U32 ?? 320,
		opening_height : U32 ?? 240,
		height : Length ?? AtLeast(80),
		width : Length ?? Fill,
		spacing : U32 ?? 8,
		padding : Insets ?? Zero,
	}

	# --- Lists & outlines ---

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
	ColumnSort : [Unsorted, Ascending(Str), Descending(Str)]

	## Whether columns can be reordered by the user.
	ColumnOrder : [Fixed, Reorderable]

	## Whether column widths and order are remembered under a name.
	ColumnRemember : [Forget, Remember(Str)]

	## Whether alternating rows are shaded.
	RowStripes : [Plain, Striped]

	## Whether a section header stays pinned while its section scrolls.
	## `Auto` floats in `list` and scrolls in the others.
	SectionHeaders : [Auto, Floating, Scrolling]

	## Whether a row in a list is an item or a section header.
	RowKind : [Item, SectionHeader]

	## Whether the app has selected this row.
	RowSelection : [Selected, Unselected]

	## Whether a row has children and shows them.
	Disclosure : [Leaf, Collapsed, Expanded]

	## Which change the user requested with the triangle or arrow keys.
	DiscloseRequest : [Expand, Collapse]

	## The size in points of each tile in a grid. Both dimensions must be positive.
	TileSize : { width : U32, height : U32 }

	## Whether a label can be edited in place.
	EditingMode : [Editable, Locked]

	# --- Text ---

	## Text defaults to the system's `Body` style and `Label` colour. It shows
	## an ellipsis at the end if it exceeds the available width.
	TextProps := {
		label : Str ?? "",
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

	## Whether a status text is announced when it changes, and how urgently.
	Announcement : [Quiet, Polite, Assertive]

	## How soon a spoken announcement is presented.
	Politeness : [Polite, Assertive]

	## A status text announces changes politely by default and uses ordinary text styling.
	StatusTextProps := {
		label : Str ?? "",
		announcement : Announcement ?? Polite,
		text : TextProps ?? {},
	}

	## An announcement's sequence number identifies the event. Give repeated
	## messages fresh numbers, and use empty text to start silently.
	AnnouncementEvent := {
		seq : U64,
		text : Str,
		politeness : Politeness ?? Polite,
	}

	## Encode the face, asset and family after checking them for invalid fields.
	encode_packaged_font = UiWords.encode_packaged_font

	## Read a packaged font attribute without crashing on malformed input.
	decode_packaged_font = UiWords.decode_packaged_font

	# --- Controls ---

	## How prominently the window presents an alert.
	AlertStyle : UiWords.AlertStyle

	## Default answers Return. Cancel answers Escape. Destructive warns of a change that cannot be undone.
	AlertButtonRole : UiWords.AlertButtonRole

	## Whether an alert shows AppKit's suppression checkbox and its label.
	AlertSuppression : [NoSuppression, DefaultLabel, Label(Str)]

	## The app controls whether its window is asking the question.
	AlertPresentation : [Presented, Dismissed]

	## Check a list of alert buttons before passing it to `alert`.
	validate_alert_buttons : List({ role : AlertButtonRole, ..others }) -> Try(List({ role : AlertButtonRole, ..others }), [EmptyButtons, TooManyButtons(U64), MultipleCancelButtons, MultipleDefaultButtons])
	validate_alert_buttons = |buttons| {
		UiWords.validate_alert_roles(buttons.map(|answer| answer.role))?
		Ok(buttons)
	}

	## Whether the sheet is attached to its owner window or waiting to attach.
	SheetPresentation : [Presented, Dismissed]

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

	## The bezel style of a single-line text field.
	FieldBezel : [Square, Rounded]

	## How a token is drawn (NSTokenField.TokenStyle). `Standard` and `Squared` have
	## a fill in a light form of the accent colour. `PlainSquared` has none.
	TokenStyle : [Standard, Squared, PlainSquared]

	## An undirected range of Unicode scalar offsets. Equal endpoints mark a caret.
	TextRange : UiWords.TextRange

	## Place an insertion point before the scalar at `offset`.
	caret_at : U64 -> TextRange
	caret_at = |offset| UiWords.TextRange.{ start: offset, end: offset }

	## The field's text and selection, updated together after an edit.
	TextState : UiWords.TextState

	## What an aggregate checkbox shows.
	CheckState : UiWords.CheckState

	## Derive the aggregate state. An empty list is unchecked.
	check_state : List(Bool) -> CheckState
	check_state = UiWords.check_state

	## The marks along a slider: none, some that only show where the thumb is, or
	## some that it stops at. The number counts both ends, so `Ticks(11)` marks
	## every ten from 0 to 100. Below two there are none.
	SliderTicks : UiWords.SliderTicks

	## What a stepper does at an end of its range.
	StepperEnds : UiWords.StepperEnds

	## Draw a continuous or discrete capacity bar, stars, or a relevancy bar.
	LevelStyle : UiWords.LevelStyle

	## The first value drawn in the warning or critical colour.
	LevelThreshold : UiWords.LevelThreshold

	## Standard opens the colour panel, Minimal opens a popover of swatches,
	## and Expanded offers both.
	ColorWellStyle : [Standard, Minimal, Expanded]

	## An inclusive date bound, or the corresponding edge of the picker range.
	DateLimit : [NoLimit, Limit(GregorianDate)]

	## A date field with an optional stepper, or a month calendar.
	DatePickerStyle : [FieldAndStepper, Field, Calendar]

	## The precision of a time picker.
	TimePrecision : [Minutes, Seconds]

	## The style of a time picker.
	TimePickerStyle : [FieldAndStepper, Field, Clock]

	## A dropdown item, segment, tab or radio button stores `key` and shows `label`. Labels
	## can repeat. Keys must differ, because a pick sends one: of two choices with
	## the same key the first is shown as selected, and the app says so on stderr.
	Choice : UiWords.Choice

	## Use each title as its own key, as in `Ui.choices(["Low", "High"])`.
	choices : List(Str) -> List(Choice)
	choices = |titles| titles.map(|label| { key: label, label })

	## The layout direction of a radio group.
	RadioDirection : [Vertical, Horizontal]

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

	## Why a file is not shown. `NotAPicture`: macOS reads no picture in it. PDF and SVG
	## files are none here. `TooLarge`: it has more than 256 MiB or 268 million pixels.
	## `Unreadable`: it changed or went since the app got it, or its volume did.
	PictureFailure : [NotAPicture, TooLarge, Unreadable]

	## A task at rest, working toward an unknown total, or counting completed units.
	## A zero total draws as 0/1 and completed units stop at the total.
	Progress : UiWords.Progress

	## Short text displayed beside the app's Dock icon, or no badge.
	DockBadge : UiWords.DockBadge

	## A command of the standard Edit menu that an app can answer.
	EditCommand : [Undo, Redo, Cut, Copy, Delete]

	## Whether a paste handler accepts folders as well as files.
	PasteFolders : [Refuse, Take]

	## Whether a paste handler accepts pictures as well as files.
	PastePictures : [Skip, Take]

	## Whether a file picker accepts one file or several.
	FileSelection : [SingleFile, MultipleFiles]

	## What a status item draws: an SF Symbol by name, or an image from
	## `assets/`. Both are drawn in the one colour of the menu bar, and of an
	## image only its transparency counts.
	StatusIcon : [Symbol(Str), Asset(Str)]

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

	## The window toolbar's placement, item display, optional identifier, and user customization.
	ToolbarProps := {
		style : ToolbarStyle ?? Automatic,
		display : ToolbarDisplay ?? Standard,
		id : Str ?? "",
		customizable : Bool ?? Bool.False,
	}

	## A stable, nonempty key unique among buttons and menus in this toolbar.
	ToolbarButtonProps := { key : Str }

	## When a drop zone has an outline: `Always`, dashed until files are over
	## the zone, or only `WhileDragging` them over it, for a zone around content
	## that has a look of its own.
	DropOutline : [Always, WhileDragging]

	## The preferred edge of the anchor. AppKit can choose a different
	## edge when the popover would not fit there.
	PopoverEdge : [Above, Below, Leading, Trailing]

	## Whether to present the popover beside its anchor.
	PopoverPresentation : [Presented, Dismissed]

	## How AppKit dismisses a popover automatically (`NSPopover.Behavior`).
	PopoverBehavior : [Transient, Semitransient, ApplicationDefined]

	## Whether an outline accepts no selection, one selected row, or multiple selected rows.
	OutlineSelection : [Unselectable, SelectOne, SelectMany]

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

	## How two segments of an outline meet, and how its ends are finished.
	Join : [RoundJoin, MiterJoin, BevelJoin]

	## How the ends of an open outline are finished.
	Cap : [RoundCap, ButtCap, SquareCap]

	## Whether lengths and sizes follow the scene's transform or stay points on screen.
	Scaling : [Constant, WithScene]

	## A solid line, or one drawn in runs of `on`, `off`, `on`, … lengths, in
	## the pen's units, starting `phase` along the pattern.
	Dash : [Solid, Dashed({ lengths : List(F64), phase : F64 })]

	## How a shape's outline is drawn. `scaling` says whether `width` and the
	## dash lengths follow the scene's transform or stay points on screen.
	## A width below 0 draws as 0, so nothing.
	Pen := {
		color : Color,
		width : Number,
		join : Join ?? RoundJoin,
		cap : Cap ?? RoundCap,
		dash : Dash ?? Solid,
		scaling : Scaling ?? WithScene,
	}.{
		is_eq : _
	}

	## A small fixed marker figure drawn at one point.
	SymbolKind : [Circle, Square, Diamond, TriangleUp, TriangleDown, Cross, Plus]

	## `at` moves with the transform. `size` is the figure's width: points on
	## screen with `Constant`, scene units with `WithScene`.
	SymbolProps := {
		at : Point,
		size : F64 ?? 6,
		kind : SymbolKind ?? Circle,
		fill : [NoFill, Fill(Color)] ?? Fill(Label),
		stroke : [NoStroke, Stroke(Pen)] ?? NoStroke,
		scaling : Scaling ?? Constant,
	}.{
		is_eq : _
	}

	## What `validate_dash` reports for an invalid dash pattern.
	DashError : [EmptyDash, TooManyDashLengths, NegativeDashLength, NonFiniteDash, ZeroDashSum]

	## What `validate_scene` reports for a scene that breaks host bounds.
	SceneError : [
		InvalidDash(DashError),
		NegativeClipSize,
		NonFiniteClip,
		NegativeSymbolSize,
		NonFiniteSymbol,
		SaveDepthExceeded,
		UnmatchedRestore,
		UnclosedSaveWithClip,
		ClipAfterNonAxisAlignedTransform,
	]

	## Check dash invariants: 1..16 finite non-negative lengths, positive finite
	## sum, and finite phase.
	validate_dash : Dash -> Try({}, DashError)
	validate_dash = |dash| match dash {
		Solid => Ok({})
		Dashed({ lengths, phase }) => {
			if lengths.is_empty() {
				return Err(EmptyDash)
			}
			if lengths.len() > 16 {
				return Err(TooManyDashLengths)
			}
			if !phase.is_finite() {
				return Err(NonFiniteDash)
			}
			var $sum = 0.0
			for length in lengths {
				if !length.is_finite() {
					return Err(NonFiniteDash)
				}
				if length < 0 {
					return Err(NegativeDashLength)
				}
				$sum = $sum + length
			}
			if !$sum.is_finite() {
				return Err(NonFiniteDash)
			}
			if $sum <= 0 {
				return Err(ZeroDashSum)
			}
			Ok({})
		}
	}

	## Check scene invariants: dash bounds, balanced `Save`/`Restore` (depth <= 64),
	## non-negative clip and symbol dimensions, and no `Clip` after `Rotate` or
	## non-axis-aligned `Matrix` in the same `Save` frame.
	validate_scene : List(Mark) -> Try({}, SceneError)
	validate_scene = |marks| {
		var $non_axis = [Bool.False]
		var $clip_in_frame = [Bool.False]
		for mark in marks {
			match mark {
				Stroke(_, pen) => validate_dash(pen.dash) ? |err| InvalidDash(err)
				Symbol(props) => {
					if !props.at.x.is_finite() or !props.at.y.is_finite() or !props.size.is_finite() {
						return Err(NonFiniteSymbol)
					}
					if props.size < 0 {
						return Err(NegativeSymbolSize)
					}
					match props.stroke {
						NoStroke => {}
						Stroke(pen) => validate_dash(pen.dash) ? |err| InvalidDash(err)
					}
				}
				Clip({ x, y, width, height }) => {
					if !x.is_finite() or !y.is_finite() or !width.is_finite() or !height.is_finite() {
						return Err(NonFiniteClip)
					}
					if width < 0 or height < 0 {
						return Err(NegativeClipSize)
					}
					current_non_axis = match $non_axis.last() {
						Ok(flag) => flag
						Err(_) => crash "Look.validate_scene: frame stack unexpectedly empty"
					}
					if current_non_axis {
						return Err(ClipAfterNonAxisAlignedTransform)
					}
					$clip_in_frame = $clip_in_frame.drop_last(1).append(Bool.True)
				}
				Save => {
					depth = $non_axis.len()
					if depth > 64 {
						return Err(SaveDepthExceeded)
					}
					current_non_axis = match $non_axis.last() {
						Ok(flag) => flag
						Err(_) => crash "Look.validate_scene: frame stack unexpectedly empty"
					}
					$non_axis = $non_axis.append(current_non_axis)
					$clip_in_frame = $clip_in_frame.append(Bool.False)
				}
				Restore => {
					if $non_axis.len() <= 1 {
						return Err(UnmatchedRestore)
					}
					$non_axis = $non_axis.drop_last(1)
					$clip_in_frame = $clip_in_frame.drop_last(1)
				}
				Rotate(_) => {
					$non_axis = $non_axis.drop_last(1).append(Bool.True)
				}
				Matrix({ b, c, .. }) => {
					if b != 0 or c != 0 {
						$non_axis = $non_axis.drop_last(1).append(Bool.True)
					}
				}
				Fill(_, _) | FillEvenOdd(_, _) | Text(_) | Translate(_, _) | Scale(_, _) | Opacity(_) => {}
			}
		}
		if $non_axis.len() > 1 and $clip_in_frame.drop_first(1).any(|active| active) {
			return Err(UnclosedSaveWithClip)
		}
		Ok({})
	}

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
	## `Fill`, `FillEvenOdd`, and `Stroke` draw a shape, `Symbol` a fixed marker
	## figure, and `Text` a line of text; `Clip` restricts drawing to an
	## axis-aligned rectangle until the matching `Restore`; `Translate`, `Rotate`
	## (radians, clockwise), `Scale` and `Matrix` (`x' = a x + c y + tx`, `y' = b x + d y
	## + ty`) move what is drawn after them, and `Opacity` multiplies its
	## opacity; `Save` keeps the current transform, clip and opacity, and the
	## matching `Restore` returns to them.
	Mark : [
		Fill(Shape, Color),
		FillEvenOdd(Shape, Color),
		Stroke(Shape, Pen),
		Clip(Area),
		Symbol(SymbolProps),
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

	# --- Wire helpers & default attribute words ---

	## An element's frame props.
	Frame : { width : Length, height : Length, squeeze : Squeeze }

	## Whether an attribute is omitted or sent with its wire value.
	AttrValue : [Absent, Present(Str)]

	font_presence = |font| match font {
		SystemFont => Absent
		PackagedFont(props) => match encode_packaged_font(props) {
			Ok(word) => Present(word)
			Err(EmptyAsset) => crash "text: give the packaged font a path inside assets/."
			Err(EmptyFamily) => crash "text: give the packaged font a family name."
			Err(InvalidFontFieldCharacter) => crash "text: a packaged font path or family cannot contain CR, LF or NUL."
			Err(PathTraversal) => crash "text: a packaged font path cannot contain a .. segment."
		}
	}

	## An announcement setting as its wire word.
	announcement_word : Announcement -> Str
	announcement_word = |level| match level {
		Quiet => "quiet"
		Polite => "polite"
		Assertive => "assertive"
	}

	## A politeness level as its wire word.
	politeness_word : Politeness -> Str
	politeness_word = |level| match level {
		Polite => "polite"
		Assertive => "assertive"
	}

	stack_visibility_word : StackVisibility -> Str
	stack_visibility_word = |visibility| match visibility {
		Visible => usual.stack_visibility
		Hidden => "hidden"
	}

	stack_visibility_value : StackVisibility -> [Absent, Present(Str)]
	stack_visibility_value = |visibility| match visibility {
		Visible => Absent
		Hidden => Present(stack_visibility_word(Hidden))
	}

	vstack_values : VStackProps -> List([Absent, Present(Str)])
	vstack_values = |p| [
		Present(p.spacing.to_str()),
		Present(insets_word(p.padding)),
		stack_placement_value(Across(p.align), p.distribution),
		Present(length_word(p.width)),
		Present(length_word(p.height)),
		Present(squeeze_word(p.squeeze)),
		stack_visibility_value(p.visibility),
	]

	hstack_values : HStackProps -> List([Absent, Present(Str)])
	hstack_values = |p| [
		Present(p.spacing.to_str()),
		Present(insets_word(p.padding)),
		stack_placement_value(Down(p.align), p.distribution),
		Present(length_word(p.width)),
		Present(length_word(p.height)),
		Present(squeeze_word(p.squeeze)),
		stack_visibility_value(p.visibility),
	]

	stack_placement_value : [Across(HorizontalAlign), Down(VerticalAlign)], Distribution -> [Absent, Present(Str)]
	stack_placement_value = |align, distribution| {
		(word, default_align) = match align {
			Across(across) => (horizontal_align_word(across), usual.align_down)
			Down(down) => (vertical_align_word(down), usual.align_across)
		}
		if word == default_align and distribution == Gravity {
			Absent
		} else {
			Present("${word} ${distribution_word(distribution)}")
		}
	}

	box_values : BoxProps -> List([Absent, Present(Str)])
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

	image_values : ImageProps -> List([Absent, Present(Str)])
	image_values = |p| [
		Present(image_description_word(p.description)),
		Present(symbol_color_word(p.color, p.rendering)),
		Present(text_style_word(p.style)),
		Present(symbol_scale_word(p.scale, p.weight)),
		Present(length_word(p.width)),
		Present(length_word(p.height)),
		Present(squeeze_word(p.squeeze)),
	]

	asset_image_values : AssetImageProps -> List([Absent, Present(Str)])
	asset_image_values = |p| [
		Present(image_description_word(p.description)),
		Present(image_scaling_word(p.scaling)),
		Present(length_word(p.width)),
		Present(length_word(p.height)),
		Present(squeeze_word(p.squeeze)),
	]

	present_unless : Str, Str -> [Absent, Present(Str)]
	present_unless = |word, usual_word| if (word == usual_word) Absent else Present(word)

	text_values : TextProps -> List([Absent, Present(Str)])
	text_values = |p| [
		present_unless(text_style_word(p.style), usual.text_style),
		present_unless(font_size_word(p.size), usual.font_size),
		present_unless(weight_word(p.weight), usual.weight),
		present_unless(design_word(p.design, p.digits), usual.design),
		present_unless(color_word(p.color), usual.color),
		present_unless(overflow_word(p.overflow), usual.overflow),
		present_unless(text_align_word(p.align), usual.text_align),
		font_presence(p.font),
		present_unless(length_word(p.width), usual.length),
		present_unless(length_word(p.height), usual.length),
		present_unless(squeeze_word(p.squeeze), usual.squeeze),
		present_unless(p.label, ""),
	]

	## What the host takes for an attribute that a view doesn't have. Each is the
	## default of docs/ui.adoc, and the screen "Defaults" of tests/apps/builders
	## holds the host to it.
	usual = {
		pane_opening: "shown",
		pane_background: "standard",
		length: "auto",
		squeeze: "standard",
		stack_visibility: "visible",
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
		toolbar_id: "",
		toolbar_customizable: "false",
		always_enabled: "false",
		represented_url: "",
		alert_style: "informational",
		suppression: "false",
		suppressed: "false",
		sheet_resizable: "false",
		allows_empty_selection: "true",
		outline_selection: "one",
		detail: "",
		popover_edge: "below",
		popover_behavior: "transient",
		regions: "",
		space: "points",
		background: "clear",
		pacing: "on-demand",
		trail: "none",
		reset: "0",
		shader: "",
	}

	pane_background_word : PaneBackground -> Str
	pane_background_word = |background| match background {
		Standard => "standard"
		Solid(color) => "solid:${color_word(color)}"
	}

	token_style_word : TokenStyle -> Str
	token_style_word = |style| match style {
		Standard => "standard"
		Squared => "squared"
		PlainSquared => "plain-squared"
	}

	date_limit_word : DateLimit -> Str
	date_limit_word = |limit| match limit {
		NoLimit => "none"
		Limit(date) => date.to_text()
	}

	pictures_word : [Skip, Take] -> Str
	pictures_word = |pictures| match pictures {
		Skip => "skip"
		Take => "take"
	}

	drop_outline_word : DropOutline -> Str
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

	length_word : Length -> Str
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

	squeeze_word : Squeeze -> Str
	squeeze_word = |squeeze|
		match squeeze {
			Standard => "standard"
			Yield => "yield"
			Resist => "resist"
		}

	## Top, leading, bottom and trailing, in points.
	insets_word : Insets -> Str
	insets_word = |insets| {
		word = |top, leading, bottom, trailing| Str.join_with([top.to_str(), leading.to_str(), bottom.to_str(), trailing.to_str()], " ")
		match insets {
			Zero => "0 0 0 0"
			All(points) => word(points, points, points, points)
			Axes({ horizontal, vertical }) => word(vertical, horizontal, vertical, horizontal)
			Each({ top, leading, bottom, trailing }) => word(top, leading, bottom, trailing)
		}
	}

	horizontal_align_word : HorizontalAlign -> Str
	horizontal_align_word = |align|
		match align {
			Leading => "leading"
			Center => "center"
			Trailing => "trailing"
			Fill => "fill"
		}

	vertical_align_word : VerticalAlign -> Str
	vertical_align_word = |align|
		match align {
			Top => "top"
			Center => "center"
			Bottom => "bottom"
			FirstBaseline => "first-baseline"
			Fill => "fill"
		}

	distribution_word : Distribution -> Str
	distribution_word = |distribution|
		match distribution {
			Gravity => "gravity"
			Fill => "fill"
			FillEqually => "fill-equally"
			FillProportionally => "fill-proportionally"
			EqualSpacing => "equal-spacing"
			EqualCentering => "equal-centering"
		}

	text_style_word : TextStyle -> Str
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

	font_size_word : FontSize -> Str
	font_size_word = |size|
		match size {
			Standard => "standard"
			Fixed(points) => points.to_str()
		}

	weight_word : Weight -> Str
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
	design_word : Design, Digits -> Str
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

	overflow_word : TextOverflow -> Str
	overflow_word = |overflow|
		match overflow {
			Clip => "clip"
			TruncateHead => "truncate-head"
			TruncateMiddle => "truncate-middle"
			TruncateTail => "truncate-tail"
			Wrap => "wrap"
			WrapUpTo(lines) => "wrap:${lines.to_str()}"
		}

	text_align_word : TextAlign -> Str
	text_align_word = |align|
		match align {
			Natural => "natural"
			Leading => "leading"
			Center => "center"
			Trailing => "trailing"
			Justified => "justified"
		}

	tint_word : Tint -> Str
	tint_word = |tint| match tint {
		Standard => "standard"
		Tinted(color) => color_word(color)
	}

	## The design is the view's own. One that comes from a `font` is a look and says nothing of the text.
	substitutions_word : Substitutions, Design -> Str
	substitutions_word = |substitutions, design| match (substitutions, design) {
		(Off, _) | (Automatic, Monospaced) => "off"
		(System, _) | (Automatic, _) => "system"
	}

	color_word : Color -> Str
	color_word = UiWords.encode_color

	control_size_word : ControlSize -> Str
	control_size_word = |size|
		match size {
			Mini => "mini"
			Small => "small"
			Regular => "regular"
			Large => "large"
		}

	bezel_word : Bezel -> Str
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

	face_word : { fill : FaceFill, border : Border, color : Color } -> Str
	face_word = |{ fill, border, color }| {
		filled = match fill {
			Solid(plain) => color_word(plain)
			Gradient(colors) => fill_word(Gradient(colors))
		}
		"${filled};${border_word(border)};${color_word(color)}"
	}

	role_word : ButtonRole -> Str
	role_word = |role|
		match role {
			Normal => "normal"
			Default => "default"
			Cancel => "cancel"
			Destructive => "destructive"
		}

	icon_word : Icon -> Str
	icon_word = |icon|
		match icon {
			NoIcon => "none"
			Symbol(name) => "symbol:${name}"
		}

	title_display_word : TitleDisplay -> Str
	title_display_word = |display|
		match display {
			Visible => "visible"
			Hidden => "hidden"
		}

	border_word : Border -> Str
	border_word = |border|
		match border {
			NoBorder => "none"
			Line({ color, width }) => "line:${width.to_str()}:${color_word(color)}"
			Dashed({ color, width }) => "dashed:${width.to_str()}:${color_word(color)}"
			Sides({ colors: All(color), widths }) => "sides:${insets_word(Each(widths))}:${color_word(color)}"
			Sides({ colors: Each({ top, leading, bottom, trailing }), widths }) => "sides:${insets_word(Each(widths))}:${Str.join_with([top, leading, bottom, trailing].map(color_word), ",")}"
		}

	fill_word : BoxFill -> Str
	fill_word = |fill|
		match fill {
			Solid(color) => color_word(color)
			Material(material) => "material:${encode_window_background(Material(material))}"
			MaterialBehindWindow(material) => "material-behind-window:${encode_window_background(Material(material))}"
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

	gradient_direction_word : GradientDirection -> Str
	gradient_direction_word = |direction|
		match direction {
			ToBottom => "to-bottom"
			ToTrailing => "to-trailing"
			ToBottomTrailing => "to-bottom-trailing"
			ToTopTrailing => "to-top-trailing"
		}

	## The blur, the offset across and down, the opacity and the colour.
	shadow_word : Shadow -> Str
	shadow_word = |shadow|
		match shadow {
			NoShadow => "none"
			DropShadow({ blur, across, down, opacity, color }) => "drop:${blur.to_str()} ${across.to_str()} ${down.to_str()} ${num(opacity)}:${color_word(color)}"
		}

	## The scale of a symbol, and after a colon a weight in place of the style's.
	symbol_scale_word : SymbolScale, Weight -> Str
	symbol_scale_word = |scale, weight| {
		word = match scale {
			Small => "small"
			Medium => "medium"
			Large => "large"
		}
		if (weight == Standard) word else "${word}:${weight_word(weight)}"
	}

	## All the colours of a symbol in one word. The colours of its layers follow
	## `palette:` in their order, with a space between them.
	symbol_color_word : Color, SymbolRendering -> Str
	symbol_color_word = |color, rendering|
		match rendering {
			Monochrome => color_word(color)
			Hierarchical => "hierarchical:${color_word(color)}"
			TwoColors(behind) => "palette:${color_word(color)} ${color_word(behind)}"
			ThreeColors(second, third) => "palette:${color_word(color)} ${color_word(second)} ${color_word(third)}"
			Multicolor => "multicolor"
		}

	image_description_word : Description -> Str
	image_description_word = |description|
		match description {
			Decorative => ""
			Described(text) => text
		}

	picture_failure : Str -> PictureFailure
	picture_failure = |word| match word {
		"not-a-picture" => NotAPicture
		"too-large" => TooLarge
		"unreadable" => Unreadable
		_ => crash "file_image: the host sent an unknown failure ${Str.inspect(word)}"
	}

	image_scaling_word : ImageScaling -> Str
	image_scaling_word = |scaling|
		match scaling {
			Fit => "fit"
			Fill => "fill"
			Stretch => "stretch"
			Original => "original"
		}

	space_word : Space -> Str
	space_word = |space|
		match space {
			Points => "points"
			Fit({ x, y, width, height }) => "fit ${num(x)} ${num(y)} ${num(width)} ${num(height)}"
		}

	pacing_word : Pacing -> Str
	pacing_word = |pacing|
		match pacing {
			OnDemand => "on-demand"
			Display => "display"
			Ambient => "ambient"
		}

	trail_word : Trail -> Str
	trail_word = |trail|
		match trail {
			NoTrail => "none"
			Trail({ half_life_ms, zoom, turn, shift }) => "trail ${num(half_life_ms)} ${num(zoom)} ${num(turn)} ${num(shift.x)} ${num(shift.y)}"
		}

	## A stage's source, or empty for none.
	shader_source : Shader, ShaderStage -> Str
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
	shader_params_text : Shader -> Str
	shader_params_text = |shader|
		match shader {
			NoShader => ""
			Shaders({ params, .. }) => Str.join_with(params.map(|(name, number)| "${name} ${number_word(number)}"), "\n")
		}

	shader_colors_text : Shader -> Str
	shader_colors_text = |shader|
		match shader {
			NoShader => ""
			Shaders({ colors, .. }) => Str.join_with(colors.map(|(name, color)| "${name} ${color_word(color)}"), "\n")
		}

	## The `shader` event's payload: `none`, `running`, `fallback`, or `failed`
	## and then one `STAGE LINE COLUMN MESSAGE` a line.
	shader_status : Str -> ShaderStatus
	shader_status = |word|
		match word.split_on("\n") {
			["running"] => Running
			["fallback"] => Fallback
			["failed", .. as lines] => Failed(lines.map(shader_error))
			_ => NoShader
		}

	## The host writes these words, so any others are a bug in it.
	surface_pointer : Str -> SurfacePointer
	surface_pointer = |words|
		match words.split_on(" ") {
			["press", x, y] => Press({ at: point_of(x, y) })
			["drag", from_x, from_y, by_x, by_y, x, y] => Drag({ from: point_of(from_x, from_y), by: point_of(by_x, by_y), at: point_of(x, y) })
			["release", "click", x, y] => Release({ at: point_of(x, y), after: Click })
			["release", "drag", x, y] => Release({ at: point_of(x, y), after: Drag })
			["release", "interruption", x, y] => Release({ at: point_of(x, y), after: Interruption })
			_ => crash "the host sent \"${words}\" for the pointer on a surface"
		}

	surface_scroll : Str -> SurfaceScroll
	surface_scroll = |words|
		match words.split_on(" ") {
			["points", by_x, by_y, x, y] => { by: point_of(by_x, by_y), at: point_of(x, y), unit: Points }
			["lines", by_x, by_y, x, y] => { by: point_of(by_x, by_y), at: point_of(x, y), unit: Lines }
			_ => crash "the host sent \"${words}\" for a scroll on a surface"
		}

	surface_zoom : Str -> SurfaceZoom
	surface_zoom = |words|
		match words.split_on(" ") {
			[factor, x, y] => { factor: host_number(factor), at: point_of(x, y) }
			_ => crash "the host sent \"${words}\" for a pinch on a surface"
		}

	surface_hover : Str -> SurfaceHover
	surface_hover = |words|
		match words.split_on(" ") {
			["outside"] => Outside
			["over", x, y] => Over(point_of(x, y))
			_ => crash "the host sent \"${words}\" for the pointer on a surface"
		}

	point_of : Str, Str -> Point
	point_of = |x, y| { x: host_number(x), y: host_number(y) }

	host_number : Str -> F64
	host_number = |word|
		match F64.from_str(word) {
			Ok(n) => n
			Err(_) => crash "the host sent \"${word}\" for a number"
		}

	shader_error : Str -> ShaderError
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
	region_line : Region -> Str
	region_line = |{ key, label, value, area }| {
		field = match value {
			NoValue => ""
			Value(text) => "=${region_field(text)}"
		}
		"${region_field(key)}\t${region_field(label)}\t${field}\t${area_words(area)}"
	}

	region_field : Str -> Str
	region_field = |text| if (!text.to_utf8().any(|byte| byte < 32 or byte == 92)) text else text.replace_each("\\", "\\\\").replace_each("\t", "\\t").replace_each("\n", "\\n").replace_each("\r", "\\r")

	scene_text : List(Mark) -> Str
	scene_text = |marks| Str.join_with(marks.map(mark_line), "\n")

	mark_line : Mark -> Str
	mark_line = |mark|
		match mark {
			Fill(shape, color) => "fill ${color_word(color)} ${shape_words(shape)}"
			FillEvenOdd(shape, color) => "fill-evenodd ${color_word(color)} ${shape_words(shape)}"
			Stroke(shape, pen) => {
				mods = pen_modifier_words(pen)
				if mods.is_empty() {
					"stroke ${color_word(pen.color)} ${number_word(pen.width)} ${shape_words(shape)}"
				} else {
					"stroke ${color_word(pen.color)} ${number_word(pen.width)} ${mods} ${shape_words(shape)}"
				}
			}
			Clip(area) => "clip ${area_words(area)}"
			Symbol(props) => {
				symbol_fill_word = match props.fill {
					NoFill => "none"
					Fill(color) => color_word(color)
				}
				symbol_scaling_word = match props.scaling {
					Constant => ""
					WithScene => " scaling=with-scene"
				}
				symbol_stroke_word = match props.stroke {
					NoStroke => "none"
					Stroke(pen) => {
						mods = pen_modifier_words(pen)
						if mods.is_empty() {
							"stroke ${color_word(pen.color)} ${number_word(pen.width)}"
						} else {
							"stroke ${color_word(pen.color)} ${number_word(pen.width)} ${mods}"
						}
					}
				}
				"symbol ${symbol_kind_word(props.kind)} ${point_words(props.at)} ${num(props.size)} ${symbol_fill_word}${symbol_scaling_word} ${symbol_stroke_word}"
			}
			Text(text) => text_line(text)
			Save => "save"
			Restore => "restore"
			Translate(x, y) => "translate ${number_word(x)} ${number_word(y)}"
			Rotate(angle) => "rotate ${number_word(angle)}"
			Scale(x, y) => "scale ${number_word(x)} ${number_word(y)}"
			Matrix({ a, b, c, d, tx, ty }) => "matrix ${nums([a, b, c, d, tx, ty])}"
			Opacity(amount) => "opacity ${number_word(amount)}"
		}

	pen_modifier_words : Pen -> Str
	pen_modifier_words = |pen| {
		var $parts = []
		match pen.join {
			RoundJoin => {}
			MiterJoin => {
				$parts = $parts.append("join=miter")
			}
			BevelJoin => {
				$parts = $parts.append("join=bevel")
			}
		}
		match pen.cap {
			RoundCap => {}
			ButtCap => {
				$parts = $parts.append("cap=butt")
			}
			SquareCap => {
				$parts = $parts.append("cap=square")
			}
		}
		match pen.dash {
			Solid => {}
			Dashed({ lengths, phase }) => {
				$parts = $parts.append("dash=${num(phase)}:${Str.join_with(lengths.map(num), ",")}")
			}
		}
		match pen.scaling {
			WithScene => {}
			Constant => {
				$parts = $parts.append("scaling=constant")
			}
		}
		Str.join_with($parts, " ")
	}

	symbol_kind_word : SymbolKind -> Str
	symbol_kind_word = |kind| match kind {
		Circle => "circle"
		Square => "square"
		Diamond => "diamond"
		TriangleUp => "triangle-up"
		TriangleDown => "triangle-down"
		Cross => "cross"
		Plus => "plus"
	}

	scene_design_word : SceneDesign, Digits -> Str
	scene_design_word = |design, digits|
		match (design, digits) {
			(Proportional, Standard) => "proportional"
			(Proportional, Monospaced) => "monospaced-digits"
			(Rounded, _) => design_word(Rounded, digits)
			(Serif, _) => design_word(Serif, digits)
			(Monospaced, _) => "monospaced"
		}

	## The text is the rest of the line, so it may have spaces but no line end.
	text_line : SceneText -> Str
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

	anchor_word : TextAnchor -> Str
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

	shape_words : Shape -> Str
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

	segment_words : Segment -> Str
	segment_words = |segment|
		match segment {
			MoveTo(p) => "M ${point_words(p)}"
			LineTo(p) => "L ${point_words(p)}"
			QuadTo(c, p) => "Q ${point_words(c)} ${point_words(p)}"
			CurveTo(c1, c2, p) => "C ${point_words(c1)} ${point_words(c2)} ${point_words(p)}"
			Close => "Z"
		}

	area_words : Area -> Str
	area_words = |{ x, y, width, height }| "${num(x)} ${num(y)} ${num(width)} ${num(height)}"

	point_words : Point -> Str
	point_words = |{ x, y }| "${num(x)} ${num(y)}"

	points_words : List(Point) -> Str
	points_words = |points| Str.join_with(points.map(point_words), " ")

	## A constant, `@source:scale:offset`, or `@source[index]:scale:offset`.
	number_word : Number -> Str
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

	popover_presentation_word : PopoverPresentation -> Str
	popover_presentation_word = |state| match state {
		Presented => "presented"
		Dismissed => "dismissed"
	}

	popover_edge_word : PopoverEdge -> Str
	popover_edge_word = |edge| match edge {
		Above => "above"
		Below => "below"
		Leading => "leading"
		Trailing => "trailing"
	}

	popover_behavior_word : PopoverBehavior -> Str
	popover_behavior_word = |behavior| match behavior {
		Transient => "transient"
		Semitransient => "semitransient"
		ApplicationDefined => "application-defined"
	}

	alert_suppression_word : AlertSuppression -> Str
	alert_suppression_word = |suppression| match suppression {
		NoSuppression => "false"
		DefaultLabel => "true"
		Label(text) => text
	}

	outline_selection_word : OutlineSelection -> Str
	outline_selection_word = |selection| match selection {
		Unselectable => "none"
		SelectOne => "one"
		SelectMany => "many"
	}

	edit_command_word : EditCommand -> Str
	edit_command_word = |command| match command {
		Undo => "undo"
		Redo => "redo"
		Copy => "copy"
		Cut => "cut"
		Delete => "delete"
	}
}

KeyChord :: { key : Str, ctrl : Bool, alt : Bool, shift : Bool, meta : Bool, is_primary : Bool }.{
	is_eq : _

	## A chord for `key` with no modifiers, such as `"Escape"`.
	plain : Str -> KeyChord
	plain = |key| { key, ctrl: Bool.False, alt: Bool.False, shift: Bool.False, meta: Bool.False, is_primary: Bool.False }

	## A chord for Command (primary) and `key`.
	command : Str -> KeyChord
	command = |key| plain(key).primary()

	## Mark the chord with the platform's primary shortcut modifier (Command on macOS).
	primary : KeyChord -> KeyChord
	primary = |c| { ..c, is_primary: Bool.True }

	## Add Shift to a chord.
	with_shift : KeyChord -> KeyChord
	with_shift = |c| { ..c, shift: Bool.True }

	## Add Control to a chord.
	with_ctrl : KeyChord -> KeyChord
	with_ctrl = |c| { ..c, ctrl: Bool.True }

	## Add Option (Alt) to a chord.
	with_alt : KeyChord -> KeyChord
	with_alt = |c| { ..c, alt: Bool.True }

	## Add Meta (Command) to a chord.
	with_meta : KeyChord -> KeyChord
	with_meta = |c| { ..c, meta: Bool.True }

	## Convert this chord into roc-signals' opaque `Engine.Chord`.
	to_signals : KeyChord -> Upstream.Chord
	to_signals = |c| {
		var $chord = Upstream.Chord.plain(c.key)
		if c.ctrl {
			$chord = $chord.with_ctrl()
		}
		if c.alt {
			$chord = $chord.with_alt()
		}
		if c.shift {
			$chord = $chord.with_shift()
		}
		if c.meta {
			$chord = $chord.with_meta()
		}
		if c.is_primary {
			$chord = $chord.primary()
		}
		$chord
	}

	## Encode prevented chords as a Protocol 28 `keymap-down` string:
	## `(p|k)(a|o)(C|-)(A|-)(S|-)(M|-)(P|-)<utf8_len>:<key>`.
	keymap_word : List(KeyChord) -> Str
	keymap_word = |chords| Str.join_with(chords.map(encode_chord), "")

	## Encode a single prevented chord for a menu item's key equivalent.
	menu_keymap_word : KeyChord -> Str
	menu_keymap_word = encode_chord
}

encode_chord : KeyChord -> Str
encode_chord = |KeyChord.({ key, ctrl, alt, shift, meta, is_primary })| {
	ctrl_flag = if (ctrl) "C" else "-"
	alt_flag = if (alt) "A" else "-"
	shift_flag = if (shift) "S" else "-"
	meta_flag = if (meta) "M" else "-"
	primary_flag = if (is_primary) "P" else "-"
	"pa${ctrl_flag}${alt_flag}${shift_flag}${meta_flag}${primary_flag}${key.count_utf8_bytes().to_str()}:${key}"
}

# --- Pure Look tests ---

## Chord helpers and Protocol 28 keymap encoding.
expect Look.command_key("l").to_signals() == Upstream.Chord.plain("l").primary()
expect Look.control("a").to_signals() == Upstream.Chord.plain("a").with_ctrl()
expect Look.plain_key("Escape").to_signals() == Upstream.Chord.plain("Escape")
expect Look.with_alt(Look.with_shift(Look.control("x"))).to_signals() == Upstream.Chord.plain("x").with_ctrl().with_shift().with_alt()
expect Look.Chord.keymap_word([Look.command_key("l"), Look.control("a"), Look.plain_key("Escape"), Look.with_shift(Look.plain_key("x")), Look.with_alt(Look.plain_key("x"))]) == "pa----P1:lpaC----1:apa-----6:Escapepa--S--1:xpa-A---1:x"
expect Look.Chord.keymap_word([Look.plain_key("ArrowUp"), Look.command_key("0")]) == "pa-----7:ArrowUppa----P1:0"
expect Look.Chord.menu_keymap_word(Look.command_key("n")) == "pa----P1:n"

## Alert button role validation accepts 1-3 buttons with at most one Cancel and one Default.
expect {
	check = |roles| Look.validate_alert_buttons(roles.map(|role| { role, title: "Btn" })).map_ok(List.len)
	check([Normal]) == Ok(1)
		and check([Destructive, Default, Cancel]) == Ok(3)
		and check([]) == Err(EmptyButtons)
		and check([Normal, Normal, Normal, Normal]) == Err(TooManyButtons(4))
		and check([Cancel, Destructive, Cancel]) == Err(MultipleCancelButtons)
		and check([Default, Normal, Default]) == Err(MultipleDefaultButtons)
}

## Popover behavior variants map to their wire words.
expect [Transient, Semitransient, ApplicationDefined].map(Look.popover_behavior_word) == ["transient", "semitransient", "application-defined"]

## Alert suppression variants map to their wire words or custom label.
expect [NoSuppression, DefaultLabel, Label("Don’t ask again")].map(Look.alert_suppression_word) == ["false", "true", "Don’t ask again"]

## Outline selection variants map to their wire words.
expect [Unselectable, SelectOne, SelectMany].map(Look.outline_selection_word) == ["none", "one", "many"]

## Announcement wire words.
expect [Quiet, Polite, Assertive].map(Look.announcement_word) == ["quiet", "polite", "assertive"]
expect [Polite, Assertive].map(Look.politeness_word) == ["polite", "assertive"]

## Pane background wire words.
expect [Standard, Solid(TextBackground), Solid(Adaptive({ light: 0xf1e7d0, dark: 0x211a13 }))].map(Look.pane_background_word) == ["standard", "solid:text-background", "solid:adaptive:f1e7d0:211a13"]

## Accessible labels.
expect ["", " ", "\t\r\n", "\u(00A0)", "\u(200E)", "\u(200F)"].all(|raw| Look.accessible_label(raw) == Unnamed)
	and ["  音量 🎵  ", "\u(200B)"].all(|raw| Look.accessible_label(raw) == Named(raw))
expect ["", " \t", "\u(200E)\u(200F)", "  音量 🎵  ", "\u(200B)"].map(Look.label_attr_word) == ["", "", "", "  音量 🎵  ", "\u(200B)"]

## Token style, design, tint, substitutions, bezel, shadow, box, symbols.
expect [Standard, Squared, PlainSquared].map(Look.token_style_word) == ["standard", "squared", "plain-squared"]
expect [Inherited, Proportional, Rounded, Serif, Monospaced].map(|design| [Standard, Monospaced].map(|digits| Look.design_word(design, digits)))
	== [["inherited", "monospaced-digits"], ["proportional", "proportional-monospaced-digits"], ["rounded", "rounded-monospaced-digits"], ["serif", "serif-monospaced-digits"], ["monospaced", "monospaced"]]
expect [Standard, Tinted(Purple), Tinted(Adaptive({ light: 0x1a3359, dark: 0xbfd9ff }))].map(Look.tint_word) == ["standard", "purple", "adaptive:1a3359:bfd9ff"]
expect [Automatic, System, Off].map(|choice| [Inherited, Serif, Monospaced].map(|design| Look.substitutions_word(choice, design)))
	== [["system", "system", "off"], ["system", "system", "system"], ["off", "off", "off"]]
expect Look.bezel_word(Help) == "help"
expect Look.bezel_word(Face({ fill: Solid(Pink), radius: 99 })) == "face;99;pink;none;label"
	and Look.bezel_word(Face({ fill: Gradient({ colors: [Blue, Purple] }), border: Line({ color: Red, width: 1 }), pressed: Look({ fill: Solid(Blue), border: NoBorder, color: Yellow }) })) == "face;8;gradient:to-bottom:blue,purple;line:1:red;label;blue;none;yellow"
expect Look.shadow_word(NoShadow) == "none"
	and Look.shadow_word(DropShadow({})) == "drop:8 0 2 0.25:adaptive:000000:000000"
	and Look.shadow_word(DropShadow({ blur: 12, across: -3, down: 4, opacity: 0.5, color: Accent })) == "drop:12 -3 4 0.5:accent"
	and Look.border_word(Sides({ colors: All(Separator), widths: { bottom: 1, leading: 3 } })) == "sides:0 3 1 0:separator"
	and Look.border_word(Sides({ colors: Each({ top: Red, leading: Blue, bottom: Label, trailing: Separator }), widths: { top: 2, bottom: 1 } })) == "sides:2 0 1 0:red,blue,label,separator"
expect Look.box_values({}).keep_if(|value| value == Absent).len() == 2
	and Look.box_values({ shadow: DropShadow({}), opacity: 0.5 }).all(|value| value != Absent)
	and Look.num(1) == Look.usual.opacity
expect Look.symbol_scale_word(Medium, Standard) == "medium" and Look.symbol_scale_word(Large, Bold) == "large:bold"
expect [Monochrome, Hierarchical, TwoColors(Red), ThreeColors(Accent, Adaptive({ light: 0x112233, dark: 0xffffff })), Multicolor].map(|rendering| Look.symbol_color_word(Label, rendering))
	== ["label", "hierarchical:label", "palette:label red", "palette:label accent adaptive:112233:ffffff", "multicolor"]

## Drawing surface codecs.
expect Look.shader_colors_text(Shaders({ colors: [("deep", Adaptive({ light: 0xFFFFFF, dark: 0x0A0F24 })), ("glow", Accent)] })) == "deep adaptive:ffffff:0a0f24\nglow accent"
expect Look.surface_hover("over 1.5 -2.0") == Over({ x: 1.5, y: -2 }) and Look.surface_hover("outside") == Outside
expect Look.surface_pointer("press -1.5 2.5e-05") == Press({ at: { x: -1.5, y: 0.000025 } })
	and Look.surface_pointer("drag 1.0 2.0 3.0 4.0 5.0 6.0") == Drag({ from: { x: 1, y: 2 }, by: { x: 3, y: 4 }, at: { x: 5, y: 6 } })
	and Look.surface_pointer("release interruption 1.0 1e+16") == Release({ at: { x: 1, y: 1e16 }, after: Interruption })
expect Look.surface_scroll("lines 0.0 -3.0 1.0 2.0") == { by: { x: 0, y: -3 }, at: { x: 1, y: 2 }, unit: Lines }
	and Look.surface_zoom("1.5 1.0 2.0") == { factor: 1.5, at: { x: 1, y: 2 } }
expect Look.regions_text([{ key: "a\tb", label: "c\\n", value: Value("é\r\n"), area: { x: -1, y: 0, width: 2.5, height: 3 } }]) == "a\\tb\tc\\\\n\t=é\\r\\n\t-1 0 2.5 3"
expect {
	one = { key: "a", label: "A", value: NoValue, area: { x: 0, y: 0, width: 0, height: 0 } }
	Look.regions_text([]) == ""
		and Look.regions_text([one, { ..one, key: "b", value: Value("") }]) == "a\tA\t\t0 0 0 0\nb\tA\t=\t0 0 0 0"
}
expect Look.image_description_word(Decorative) == ""
	and Look.image_description_word(Described("Done")) == "Done"
	and Look.image_description_word(Described("")) == ""
expect [Fit, Fill, Stretch, Original].map(Look.image_scaling_word) == ["fit", "fill", "stretch", "original"]
expect [Presented, Dismissed].map(Look.popover_presentation_word) == ["presented", "dismissed"]
expect [Above, Below, Leading, Trailing].map(Look.popover_edge_word) == ["above", "below", "leading", "trailing"]

## Packaged font codec.
expect Look.encode_packaged_font({ asset: "fonts/IBMPlexMono-Medium.ttf", family: "IBM Plex Mono" }) == Ok("regular\nfonts/IBMPlexMono-Medium.ttf\nIBM Plex Mono")
expect Look.encode_packaged_font({ asset: "", family: "Plex" }) == Err(EmptyAsset)
	and Look.encode_packaged_font({ asset: "Plex.ttf", family: "" }) == Err(EmptyFamily)
	and Look.encode_packaged_font({ asset: "fonts/../Plex.ttf", family: "Plex" }) == Err(PathTraversal)

## Window & toolbar codecs.
expect [Normal, Minimized, Zoomed, FullScreen].all(|state| Look.decode_window_state(Look.encode_window_state(state)) == Ok(state))
expect Look.decode_window_state("maximized") == Err(UnknownWindowState("maximized"))
expect Look.decode_window_title(Look.encode_window_title(Title("app"))) == Ok(Title("app"))
	and Look.decode_window_title("bare") == Err(MalformedWindowTitle("bare"))
expect Look.decode_window_bounds(Look.encode_window_bounds(Constrained({ width: Points(480) }))) == Ok(Constrained({ width: Points(480) }))
	and Look.decode_window_bounds("1,2,3") == Err(MalformedWindowBounds("1,2,3"))
expect Look.decode_window_startup_pos(Look.encode_window_startup_pos(At({ x: -80, y: 12 }))) == Ok(At({ x: -80, y: 12 }))
	and Look.decode_window_startup_size(Look.encode_window_startup_size(Size({ width: 520, height: 640 }))) == Ok(Size({ width: 520, height: 640 }))
expect [FollowSystem, Dark].map(Look.encode_window_scheme) == ["system", "dark"]
	and [FollowSystem, Dark].all(|value| Look.decode_window_scheme(Look.encode_window_scheme(value)) == Ok(value))
expect [Opaque, Material(Selection)].map(Look.encode_window_background) == ["opaque", "selection"]
	and [Opaque, Material(Selection)].all(|value| Look.decode_window_background(Look.encode_window_background(value)) == Ok(value))
expect [Standard, OverContent].map(Look.encode_window_title_bar) == ["standard", "over-content"]
	and [Standard, OverContent].all(|value| Look.decode_window_title_bar(Look.encode_window_title_bar(value)) == Ok(value))
expect [Automatic, Unified, UnifiedCompact, Expanded].map(Look.encode_toolbar_style) == ["automatic", "unified", "unified-compact", "expanded"]
	and [Automatic, Unified, UnifiedCompact, Expanded].all(|tag| Look.decode_toolbar_style(Look.encode_toolbar_style(tag)) == Ok(tag))
expect [Standard, IconOnly, IconAndLabel, LabelOnly].map(Look.encode_toolbar_display) == ["standard", "icon-only", "icon-and-label", "label-only"]
	and [Standard, IconOnly, IconAndLabel, LabelOnly].all(|tag| Look.decode_toolbar_display(Look.encode_toolbar_display(tag)) == Ok(tag))
expect Look.caret_at(0) == Look.TextRange.{ start: 0, end: 0 }
	and Look.caret_at(5) == Look.TextRange.{ start: 5, end: 5 }
expect Look.choices(["Low", "High"]) == [{ key: "Low", label: "Low" }, { key: "High", label: "High" }]
expect Look.check_state([]) == Unchecked
	and Look.check_state([Bool.True, Bool.False]) == Mixed
	and Look.check_state([Bool.True, Bool.True]) == Checked
expect [Undo, Redo, Cut, Copy, Delete].map(Look.edit_command_word) == ["undo", "redo", "cut", "copy", "delete"]

## Each fill of a box in its grammar. A colour has the same word however it is given.
expect {
	fills : List(BoxFill)
	fills = [
		TextBackground,
		Solid(TextBackground),
		Adaptive({ light: 0x24404b, dark: 0xF0F0F0 }),
		Material(HudWindow),
		MaterialBehindWindow(Sidebar),
		Gradient({ colors: [Blue, Adaptive({ light: 0x24404b, dark: 0xF0F0F0 }), Clear] }),
		Gradient({ colors: [], direction: ToTopTrailing }),
	]
	fills.map(Look.fill_word)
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

## A text can't add a mark of its own, whatever is in it.
expect {
	plain : Mark
	plain = Text({ text: "Two  words", at: { x: 1, y: 2.5 } })
	hostile : Mark
	hostile = Text({ text: "é\nsave\t\r", at: { x: 0, y: 0 }, color: Red, size: 9, weight: Bold, digits: Monospaced, anchor: BottomRight, max_width: AtMost(40) })
	rooms : List(Mark)
	rooms = [-3, 0.0 / 0, 0, 2e7].map(|width| Text({ text: "", at: { x: 0, y: 0 }, max_width: AtMost(width) }))
	empty : Mark
	empty = Text({ text: "", at: { x: 0, y: 0 } })
	Look.scene_text([plain, hostile, empty]) == "text 1 2.5 11 any regular proportional center label Two  words\ntext 0 0 9 40 bold monospaced-digits bottom-right red é save  \ntext 0 0 11 any regular proportional center label "
		and Look.scene_text(rooms).split_on("\n").map(|line| line.split_on(" ").get(4)) == [Ok("0"), Ok("0"), Ok("0"), Ok("1000000")]
}

## A scene's marks in their grammar.
expect {
	scene : List(Mark)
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
	actual = Look.scene_text(scene)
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

## Stroke modifiers omit defaults, and fill-evenodd, clip and symbol encode cleanly.
expect {
	scene : List(Mark)
	scene = [
		Stroke(Polyline([{ x: 0, y: 0 }, { x: 10, y: 0 }]), { color: Blue, width: Value(1.5) }),
		Stroke(Polyline([{ x: 0, y: 0 }, { x: 10, y: 0 }]), { color: Blue, width: Value(1.5), join: MiterJoin, cap: ButtCap, dash: Dashed({ lengths: [5, 3], phase: 0 }), scaling: Constant }),
		Stroke(Rect({ x: 0, y: 0, width: 10, height: 10 }), { color: Red, width: Value(2), join: BevelJoin, cap: SquareCap }),
		FillEvenOdd(Path([MoveTo({ x: 0, y: 0 }), LineTo({ x: 10, y: 0 }), LineTo({ x: 10, y: 10 }), Close]), Green),
		Save,
		Clip({ x: 1, y: 2, width: 30, height: 40 }),
		Symbol({ at: { x: 5, y: 6 } }),
		Symbol({ at: { x: 5, y: 6 }, size: 10, kind: Diamond, fill: NoFill, stroke: Stroke({ color: Blue, width: Value(1), dash: Dashed({ lengths: [2, 1], phase: 0.5 }) }), scaling: WithScene }),
		Restore,
	]
	actual = Look.scene_text(scene)
	expected =
		\\stroke blue 1.5 line 2 0 0 10 0
		\\stroke blue 1.5 join=miter cap=butt dash=0:5,3 scaling=constant line 2 0 0 10 0
		\\stroke red 2 join=bevel cap=square rect 0 0 10 10
		\\fill-evenodd green path 4 M 0 0 L 10 0 L 10 10 Z
		\\save
		\\clip 1 2 30 40
		\\symbol circle 5 6 6 label none
		\\symbol diamond 5 6 10 none scaling=with-scene stroke blue 1 dash=0.5:2,1
		\\restore
	actual == expected
}

## Dash and scene validation enforce bounds before the host sees a scene.
expect {
	Look.validate_dash(Solid) == Ok({})
		and Look.validate_dash(Dashed({ lengths: [5, 3], phase: 0 })) == Ok({})
		and Look.validate_dash(Dashed({ lengths: [], phase: 0 })) == Err(EmptyDash)
		and Look.validate_dash(Dashed({ lengths: List.repeat(1.0, 17), phase: 0 })) == Err(TooManyDashLengths)
		and Look.validate_dash(Dashed({ lengths: [1, -1], phase: 0 })) == Err(NegativeDashLength)
		and Look.validate_dash(Dashed({ lengths: [0, 0], phase: 0 })) == Err(ZeroDashSum)
		and Look.validate_dash(Dashed({ lengths: [1], phase: 0.0 / 0 })) == Err(NonFiniteDash)
		and Look.validate_scene([Save, Rotate(Value(0.5)), Restore, Clip({ x: 0, y: 0, width: 10, height: 10 })]) == Ok({})
		and Look.validate_scene([Rotate(Value(0.5)), Clip({ x: 0, y: 0, width: 10, height: 10 })]) == Err(ClipAfterNonAxisAlignedTransform)
		and Look.validate_scene([Save, Matrix({ a: 1, b: 0.1, c: 0, d: 1, tx: 0, ty: 0 }), Clip({ x: 0, y: 0, width: 10, height: 10 }), Restore]) == Err(ClipAfterNonAxisAlignedTransform)
		and Look.validate_scene([Save, Clip({ x: 0, y: 0, width: 10, height: 10 })]) == Err(UnclosedSaveWithClip)
		and Look.validate_scene([Restore]) == Err(UnmatchedRestore)
		and Look.validate_scene(List.repeat(Save, 65).concat(List.repeat(Restore, 65))) == Err(SaveDepthExceeded)
}

## A surface's space, pacing and trail in their grammar.
expect {
	actual = "${Look.space_word(Points)}|${Look.space_word(Fit({ x: -10, y: 2.5, width: 400, height: 300 }))}|${Look.pacing_word(Display)}|${Look.pacing_word(Ambient)}|${Look.trail_word(NoTrail)}|${Look.trail_word(Trail({ half_life_ms: 300, zoom: 1.25, turn: 0, shift: { x: 100, y: -2 } }))}"
	actual == "points|fit -10 2.5 400 300|display|ambient|none|trail 300 1.25 0 100 -2"
}

## A surface's shaders in their attributes, and its status read back.
expect {
	shader : Shader
	shader = Shaders({ warp: Stage("float4 warp(Frame f, Params p) { return sample(f, f.uv); }"), params: [("zoom", Value(1.5)), ("push", Source({ source: "audio.bass", scale: 0.2, offset: 1 }))] })
	attrs = (Look.shader_source(shader, Warp), Look.shader_source(shader, Composite), Look.shader_params_text(shader), Look.shader_params_text(NoShader))
	statuses = ["none", "running", "fallback", "failed\nwarp 3 12 use of undeclared identifier 'x'\ncomposite 0 0 too long"].map(Look.shader_status)
	attrs == ("float4 warp(Frame f, Params p) { return sample(f, f.uv); }", "", "zoom 1.5\npush @audio.bass:0.2:1", "")
		and statuses
			== [
				NoShader,
				Running,
				Fallback,
				Failed([{ stage: Warp, line: 3, column: 12, message: "use of undeclared identifier 'x'" }, { stage: Composite, line: 0, column: 0, message: "too long" }]),
			]
}

## Every `Length` reaches the host in its grammar.
expect {
	cases : List(Length)
	cases = [Auto, Fill, FillAtLeast(240), FillAtMost(520), Fixed(36), AtLeast(220), AtMost(400), Between({ min: 80, max: 200 })]
	actual = Str.join_with(cases.map(Look.length_word), "\n")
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
	cases : List(Insets)
	cases = [Zero, All(12), Axes({ horizontal: 8, vertical: 2 }), Each({ top: 4 }), Each({ leading: 1, trailing: 3 })]
	actual = Str.join_with(cases.map(Look.insets_word), "\n")
	expected =
		\\0 0 0 0
		\\12 12 12 12
		\\2 8 2 8
		\\4 0 0 0
		\\0 1 0 3
	actual == expected
}

expect {
	varied = Look.VStackProps.{ align: Trailing, distribution: FillEqually, visibility: Hidden }
	(Look.vstack_values(varied), Look.vstack_values({}))
		== (
			[Present("8"), Present("0 0 0 0"), Present("trailing fill-equally"), Present("auto"), Present("auto"), Present("standard"), Present("hidden")],
			[Present("8"), Present("0 0 0 0"), Absent, Present("auto"), Present("auto"), Present("standard"), Absent],
		)
}

expect {
	varied = Look.HStackProps.{ align: FirstBaseline, distribution: EqualSpacing, visibility: Hidden }
	(Look.hstack_values(varied), Look.hstack_values({}))
		== (
			[Present("8"), Present("0 0 0 0"), Present("first-baseline equal-spacing"), Present("auto"), Present("auto"), Present("standard"), Present("hidden")],
			[Present("8"), Present("0 0 0 0"), Absent, Present("auto"), Present("auto"), Present("standard"), Absent],
		)
}

## Colours: semantic words, and adaptive pairs as six hex digits each.
expect {
	cases : List(Color)
	cases = [Label, SecondaryLabel, SelectedContentBackground, Red, Clear, Adaptive({ light: 0x24404b, dark: 0xF0F0F0 }), Adaptive({ light: 0, dark: 0x0a0b0c })]
	actual = Str.join_with(cases.map(Look.color_word), "\n")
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
		\\${Look.text_style_word(LargeTitle)} ${Look.text_style_word(Caption2)} ${Look.text_style_word(Title1)}
		\\${Look.font_size_word(Standard)} ${Look.font_size_word(Fixed(36))}
		\\${Look.overflow_word(WrapUpTo(2))} ${Look.overflow_word(TruncateMiddle)}
		\\${Look.border_word(NoBorder)} ${Look.border_word(Line({ color: Separator, width: 1 }))} ${Look.border_word(Dashed({ color: Accent, width: 2 }))}
		\\${Look.icon_word(NoIcon)} ${Look.icon_word(Symbol("trash"))}
		\\${Look.distribution_word(FillEqually)} ${Look.vertical_align_word(FirstBaseline)} ${Look.bezel_word(AccessoryBar)}
	expected =
		\\large-title caption2 title1
		\\standard 36
		\\wrap:2 truncate-middle
		\\none line:1:separator dashed:2:accent
		\\none symbol:trash
		\\fill-equally first-baseline accessory-bar
	actual == expected
}
