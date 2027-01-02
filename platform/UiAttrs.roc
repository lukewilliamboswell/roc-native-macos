import FileInternal
import Files
import ListWords
import Look
import UiWords
import time.ClockTime
import time.GregorianDate

## Shared pure wire-attribute assembly, validation, layout planning and host
## event decoding for `TeaUi` and `SignalsUi`.
##
## Attribute names stay polymorphic over `from_quote`, so `SignalsUi` gets
## compile-time `Signals.AttrName` validation while `TeaUi` gets zero-overhead
## `Str`, and both append directly into their own attribute list.
UiAttrs := [].{

	## Typed validation or host-payload errors produced by shared UI helpers.
	Error : [
		ZeroColumnCount,
		ZeroMinWidth,
		EmptyFormGridColumns,
		EmptyPanesRemember,
		EmptySplitRemember,
		PaneMinAboveMax(Str),
		EmptyColumns,
		InvalidColumnKey(Str),
		DuplicateColumnKey(Str),
		EmptyListRemember,
		InvalidTileSize,
		EmptyFrameName,
		InvalidFrameNameCharacter,
		EmptyAlertButtons,
		TooManyAlertButtons(U64),
		MultipleCancelAlertButtons,
		MultipleDefaultButtons,
		UnknownCloseReason(Str),
		UnknownWindowState(Str),
		UnknownSplitCollapse(Str),
		UnknownSortRequest(Str),
		UnknownDiscloseRequest(Str),
		InvalidWholeNumber(Str),
		InvalidHexColor(Str),
		InvalidDate(Str),
		InvalidTime(Str),
		MalformedTextState(Str),
		MalformedTextRange(Str),
		InvalidWindowRange(Str),
		UnknownPageGesture(Str),
		InvalidMenuRow(Str),
	]

	## Format one canonical diagnostic sentence (`Ui.<builder>: ...`).
	explain : Error -> Str
	explain = |err| match err {
		ZeroColumnCount => "Ui.grid: the column count must be positive."
		ZeroMinWidth => "Ui.grid: the minimum column width must be positive."
		EmptyFormGridColumns => "Ui.form_grid: columns must not be empty."
		EmptyPanesRemember => "Ui.panes: remember name must not be empty."
		EmptySplitRemember => "Ui.split: remember name must not be empty."
		PaneMinAboveMax(role) => "Ui.panes: the min width of the ${role} is above its max width."
		EmptyColumns => "Ui.list: expected at least one named column."
		InvalidColumnKey(_) => "Ui.list: column keys must be nonempty and contain no control characters."
		DuplicateColumnKey(key) => "Ui.list: column key \"${key}\" appears more than once."
		EmptyListRemember => "Ui.list: remember needs a nonempty name."
		InvalidTileSize => "Ui.tiles: tile_size width and height must be at least 1."
		EmptyFrameName => "Ui.window: frame name must not be empty"
		InvalidFrameNameCharacter => "Ui.window: frame name must not contain NUL"
		EmptyAlertButtons => "Ui.alert: give the alert at least one button."
		TooManyAlertButtons(count) => "Ui.alert: give the alert at most three buttons (received ${count.to_str()})."
		MultipleCancelAlertButtons => "Ui.alert: choose at most one Cancel button."
		MultipleDefaultButtons => "Ui.alert: choose at most one Default button."
		UnknownCloseReason(word) => "Ui.window: unknown reason to close ${Str.inspect(word)}."
		UnknownWindowState(word) => "Ui.window: unknown window state ${Str.inspect(word)}."
		UnknownSplitCollapse(word) => "Ui.split: unknown collapse state ${Str.inspect(word)}."
		UnknownSortRequest(word) => "Ui.list: unknown sort request ${Str.inspect(word)}."
		UnknownDiscloseRequest(word) => "Ui.outline_row: unknown disclosure request ${Str.inspect(word)}."
		InvalidWholeNumber(word) => "Ui: host sent invalid whole number ${Str.inspect(word)}."
		InvalidHexColor(word) => "Ui.color_well: host sent invalid sRGB colour ${Str.inspect(word)}."
		InvalidDate(word) => "Ui.date_picker: host sent invalid date ${Str.inspect(word)}."
		InvalidTime(word) => "Ui.time_picker: host sent invalid time ${Str.inspect(word)}."
		MalformedTextState(word) => "Ui.caret_field: host sent malformed edit ${Str.inspect(word)}."
		MalformedTextRange(word) => "Ui.caret_field: host sent malformed selection ${Str.inspect(word)}."
		InvalidWindowRange(word) => "Ui.paged_list: invalid window ${Str.inspect(word)}."
		UnknownPageGesture(word) => "Ui.paged_list: unknown gesture ${Str.inspect(word)}."
		InvalidMenuRow(word) => "Ui.paged_list: a menu for the row ${Str.inspect(word)}."
	}

	## Thin boundary helper for builder crash points (all core helpers return `Try`).
	require : Try(v, Error) -> v
	require = |result| match result {
		Ok(value) => value
		Err(err) => crash explain(err)
	}

	# --- Core attribute primitives ---

	## Append an attribute unless its wire word equals the host's usual default.
	add_set : List(a), (name, Str -> a), name, Str, Str -> List(a)
	add_set = |attrs, mk, name, word, usual_word|
		if (word == usual_word) attrs else attrs.append(mk(name, word))

	## Append width, height and squeeze frame attributes when non-default.
	add_frame : List(a), (name, Str -> a), Look.Frame -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	add_frame = |attrs, mk, frame|
		attrs
			|> add_set(mk, "width", Look.length_word(frame.width), Look.usual.length)
			|> add_set(mk, "height", Look.length_word(frame.height), Look.usual.length)
			|> add_set(mk, "squeeze", Look.squeeze_word(frame.squeeze), Look.usual.squeeze)

	## Append spacing, padding and distribution stack attributes when non-default.
	add_stack : List(a), (name, Str -> a), U32, Look.Insets, Look.Distribution -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	add_stack = |attrs, mk, spacing, padding, distribution|
		attrs
			|> add_set(mk, "spacing", spacing.to_str(), Look.usual.spacing)
			|> add_set(mk, "padding", Look.insets_word(padding), Look.usual.padding)
			|> add_set(mk, "distribution", Look.distribution_word(distribution), Look.usual.distribution)

	## Append the opening height and frame attributes of a list, outline or tile grid.
	add_opening : List(a), (name, Str -> a), U32, Look.Length, Look.Length -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	add_opening = |attrs, mk, opening_height, width, height|
		attrs
			|> add_set(mk, "opening-height", opening_height.to_str(), Look.usual.list_height)
			|> add_frame(mk, { width, height, squeeze: Standard })

	## Append the border and background attributes of a scrolling area.
	add_area : List(a), (name, Str -> a), Look.AreaBorder, Look.Color, Str -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	add_area = |attrs, mk, border, background, usual_background|
		attrs
			|> add_set(mk, "border", ListWords.area_border_word(border), Look.usual.area_border)
			|> add_set(mk, "background", Look.color_word(background), usual_background)

	## Append the border and colours of a text entry field when borderless.
	add_field_border : List(a), (name, Str -> a), Look.FieldBorder -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	add_field_border = |attrs, mk, border| match border {
		Bezel => attrs
		NoBorder({ color, background }) =>
			attrs
				|> add_set(mk, "border", "none", Look.usual.field_border)
				|> add_set(mk, "color", Look.color_word(color), Look.usual.color)
				|> add_set(mk, "background", Look.color_word(background), Look.usual.field_background)
	}

	## Append the non-default typography, colour, overflow, alignment, frame and label attributes.
	add_text_look : List(a), (name, Str -> a), Look.TextProps -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	add_text_look = |attrs, mk, props| {
		with_font = match Look.font_presence(props.font) {
			Absent => attrs
			Present(word) => attrs.append(mk("font", word))
		}
		with_font
			|> add_set(mk, "text-style", Look.text_style_word(props.style), Look.usual.text_style)
			|> add_set(mk, "font-size", Look.font_size_word(props.size), Look.usual.font_size)
			|> add_set(mk, "weight", Look.weight_word(props.weight), Look.usual.weight)
			|> add_set(mk, "design", Look.design_word(props.design, props.digits), Look.usual.design)
			|> add_set(mk, "color", Look.color_word(props.color), Look.usual.color)
			|> add_set(mk, "overflow", Look.overflow_word(props.overflow), Look.usual.overflow)
			|> add_set(mk, "text-align", Look.text_align_word(props.align), Look.usual.text_align)
			|> add_frame(mk, { width: props.width, height: props.height, squeeze: props.squeeze })
			|> add_set(mk, "label", props.label, "")
	}

	## Append the layout attributes of a horizontal stack or list row.
	horizontal_attrs : List(a), (name, Str -> a), { spacing : U32, padding : Look.Insets, align : Look.VerticalAlign, distribution : Look.Distribution, width : Look.Length, height : Look.Length, squeeze : Look.Squeeze, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	horizontal_attrs = |attrs, mk, props|
		attrs
			|> add_stack(mk, props.spacing, props.padding, props.distribution)
			|> add_set(mk, "align", Look.vertical_align_word(props.align), Look.usual.align_across)
			|> add_frame(mk, { width: props.width, height: props.height, squeeze: props.squeeze })

	# --- Inline wire codecs ---

	field_bezel_word : [Square, Rounded] -> Str
	field_bezel_word = |bezel| match bezel {
		Square => "square"
		Rounded => "rounded"
	}

	color_well_style_word : Look.ColorWellStyle -> Str
	color_well_style_word = |style| match style {
		Standard => "standard"
		Minimal => "minimal"
		Expanded => "expanded"
	}

	date_picker_style_word : Look.DatePickerStyle -> Str
	date_picker_style_word = |style| match style {
		FieldAndStepper => "field-and-stepper"
		Field => "field"
		Calendar => "calendar"
	}

	time_picker_style_word : [FieldAndStepper, Field, Clock] -> Str
	time_picker_style_word = |style| match style {
		FieldAndStepper => "field-and-stepper"
		Field => "field"
		Clock => "clock"
	}

	time_precision_word : [Minutes, Seconds] -> Str
	time_precision_word = |precision| match precision {
		Minutes => "minutes"
		Seconds => "seconds"
	}

	radio_direction_word : [Vertical, Horizontal] -> Str
	radio_direction_word = |direction| match direction {
		Vertical => "vertical"
		Horizontal => "horizontal"
	}

	overlay_vertical_word : [Top, Center, Bottom, Fill] -> Str
	overlay_vertical_word = |vertical| match vertical {
		Top => "top"
		Center => "center"
		Bottom => "bottom"
		Fill => "fill"
	}

	overlay_sized_by_word : [Background, Foreground] -> Str
	overlay_sized_by_word = |sized_by|
		if (sized_by == Foreground) "foreground" else "background"

	status_icon_word : Look.StatusIcon -> Str
	status_icon_word = |icon| match icon {
		Symbol(symbol) => "symbol:${symbol}"
		Asset(path) => "asset:${path}"
	}

	dock_badge_word : Look.DockBadge -> Str
	dock_badge_word = |badge| match UiWords.dock_badge_word(badge) {
		Absent => "none"
		Word(word) => word
	}

	picture_file_word : [NoFile, Show(Files.File)] -> Str
	picture_file_word = |file| match file {
		NoFile => ""
		Show(shown) => {
			{ token, start, len } = FileInternal.file_ref(shown)
			"${token.to_str()} ${start.to_str()} ${len.to_str()}"
		}
	}

	# --- Containers & pure-look text ---

	vstack : List(a), (name, Str -> a), Look.VStackProps -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	vstack = |attrs, mk, props|
		attrs
			|> add_stack(mk, props.spacing, props.padding, props.distribution)
			|> add_set(mk, "align", Look.horizontal_align_word(props.align), Look.usual.align_down)
			|> add_frame(mk, { width: props.width, height: props.height, squeeze: props.squeeze })
			|> add_set(mk, "visibility", Look.stack_visibility_word(props.visibility), Look.usual.stack_visibility)

	hstack : List(a), (name, Str -> a), Look.HStackProps -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	hstack = |attrs, mk, props|
		horizontal_attrs(attrs, mk, props)
			|> add_set(mk, "visibility", Look.stack_visibility_word(props.visibility), Look.usual.stack_visibility)

	wrap : List(a), (name, Str -> a), Look.WrapProps -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	wrap = |attrs, mk, props|
		attrs
			|> add_set(mk, "spacing-x", props.spacing_x.to_str(), Look.usual.spacing)
			|> add_set(mk, "spacing-y", props.spacing_y.to_str(), Look.usual.spacing)
			|> add_set(mk, "padding", Look.insets_word(props.padding), Look.usual.padding)
			|> add_set(mk, "align", ListWords.wrap_align_word(props.align), Look.usual.align_down)
			|> add_set(mk, "line-align", ListWords.line_align_word(props.line_align), Look.usual.line_align)
			|> add_set(mk, "width", Look.length_word(props.width), Look.usual.length)

	grid : List(a), (name, Str -> a), Look.GridProps -> Try(List(a), Error)
		where [name.from_quote : Str -> Try(name, _)]
	grid = |attrs, mk, props| {
		columns = match ListWords.grid_columns_word(props.columns) {
			Ok(word) => word
			Err(ZeroColumnCount) => return Err(ZeroColumnCount)
			Err(ZeroMinWidth) => return Err(ZeroMinWidth)
		}
		Ok(
			attrs
				|> add_set(mk, "columns", columns, Look.usual.grid_columns)
				|> add_set(mk, "spacing-x", props.spacing_x.to_str(), Look.usual.spacing)
				|> add_set(mk, "spacing-y", props.spacing_y.to_str(), Look.usual.spacing)
				|> add_set(mk, "padding", Look.insets_word(props.padding), Look.usual.padding)
				|> add_set(mk, "width", Look.length_word(props.width), Look.usual.length),
		)
	}

	form_static : List(a), (name, Str -> a), { spacing : U32, padding : Look.Insets, align : Look.HorizontalAlign, width : Look.Length, height : Look.Length, squeeze : Look.Squeeze, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	form_static = |attrs, mk, props|
		attrs
			|> add_stack(mk, props.spacing, props.padding, Gravity)
			|> add_set(mk, "align", Look.horizontal_align_word(props.align), Look.usual.align_down)
			|> add_frame(mk, { width: props.width, height: props.height, squeeze: props.squeeze })

	form_grid : List(a), (name, Str -> a), Look.FormGridProps -> Try(List(a), Error)
		where [name.from_quote : Str -> Try(name, _)]
	form_grid = |attrs, mk, props| {
		columns = match ListWords.columns_placement_word(props.columns) {
			Ok(word) => word
			Err(EmptyFormGridColumns) => return Err(EmptyFormGridColumns)
		}
		Ok(
			attrs
				|> add_set(mk, "columns", columns, Look.usual.form_columns)
				|> add_set(mk, "row-spacing", props.row_spacing.to_str(), Look.usual.spacing)
				|> add_set(mk, "column-spacing", props.column_spacing.to_str(), Look.usual.spacing)
				|> add_set(mk, "baseline", ListWords.baseline_word(props.baseline), Look.usual.baseline)
				|> add_set(mk, "width", Look.length_word(props.width), Look.usual.length),
		)
	}

	box : List(a), (name, Str -> a), Look.BoxProps -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	box = |attrs, mk, props|
		attrs
			|> add_set(mk, "fill", Look.fill_word(props.fill), Look.usual.box_fill)
			|> add_set(mk, "border", Look.border_word(props.border), Look.usual.border)
			|> add_set(mk, "shadow", Look.shadow_word(props.shadow), Look.usual.shadow)
			|> add_set(mk, "opacity", Look.num(props.opacity), Look.usual.opacity)
			|> add_set(mk, "radius", props.radius.to_str(), Look.usual.box_radius)
			|> add_set(mk, "padding", Look.insets_word(props.padding), Look.usual.box_padding)
			|> add_frame(mk, { width: props.width, height: props.height, squeeze: props.squeeze })

	group_box_static : List(a), (name, Str -> a), { padding : Look.Insets, width : Look.Length, height : Look.Length, squeeze : Look.Squeeze, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	group_box_static = |attrs, mk, props|
		attrs
			|> add_set(mk, "padding", Look.insets_word(props.padding), Look.usual.box_padding)
			|> add_frame(mk, { width: props.width, height: props.height, squeeze: props.squeeze })

	panes_remember : List(a), (name, Str -> a), [Forget, Remember(Str)] -> Try(List(a), Error)
		where [name.from_quote : Str -> Try(name, _)]
	panes_remember = |attrs, mk, remember| match remember {
		Forget => Ok(attrs)
		Remember("") => Err(EmptyPanesRemember)
		Remember(name) => Ok(attrs.append(mk("remember", name)))
	}

	side_pane_static : List(a), (name, Str -> a), Str, Look.PaneState, Look.PaneWidth -> Try(List(a), Error)
		where [name.from_quote : Str -> Try(name, _)]
	side_pane_static = |attrs, mk, role, opening, width| {
		base = attrs
			.append(mk("role", role))
			|> add_set(mk, "opening", ListWords.pane_state_word(opening), Look.usual.pane_opening)
		match ListWords.pane_widths(width) {
			Ok(Unset) => Ok(base)
			Ok(Limits({ min, max })) => Ok(base.append(mk("min-width", min)).append(mk("max-width", max)))
			Err(MinAboveMax) => Err(PaneMinAboveMax(role))
		}
	}

	split_static : List(a), (name, Str -> a), { axis : Look.SplitAxis, divider : Look.SplitDivider, opening_primary : U32, min_primary : U32, min_secondary : U32, width : Look.Length, height : Look.Length, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	split_static = |attrs, mk, props|
		attrs
			|> add_set(mk, "axis", ListWords.split_axis_word(props.axis), Look.usual.split_axis)
			|> add_set(mk, "divider", ListWords.split_divider_word(props.divider), Look.usual.divider)
			|> add_set(mk, "opening-primary", props.opening_primary.to_str(), Look.usual.opening_primary)
			|> add_set(mk, "min-primary", props.min_primary.to_str(), Look.usual.min_primary)
			|> add_set(mk, "min-secondary", props.min_secondary.to_str(), Look.usual.min_secondary)
			|> add_frame(mk, { width: props.width, height: props.height, squeeze: Standard })

	split_remember : List(a), (name, Str -> a), [Forget, Remember(Str)] -> Try(List(a), Error)
		where [name.from_quote : Str -> Try(name, _)]
	split_remember = |attrs, mk, remember| match remember {
		Forget => Ok(attrs)
		Remember("") => Err(EmptySplitRemember)
		Remember(name) => Ok(attrs.append(mk("remember", name)))
	}

	scroll : List(a), (name, Str -> a), Look.ScrollProps -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	scroll = |attrs, mk, props|
		attrs
			|> add_stack(mk, props.spacing, props.padding, Gravity)
			|> add_set(mk, "label", props.label, "")
			|> add_set(mk, "axis", ListWords.scroll_axis_word(props.axis), Look.usual.scroll_axis)
			|> add_set(mk, "opening-width", props.opening_width.to_str(), Look.usual.scroll_width)
			|> add_set(mk, "opening-height", props.opening_height.to_str(), Look.usual.scroll_height)
			|> add_frame(mk, { width: props.width, height: props.height, squeeze: Standard })

	overlay : List(a), (name, Str -> a), Look.OverlayProps -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	overlay = |attrs, mk, props|
		attrs
			|> add_set(mk, "horizontal", Look.horizontal_align_word(props.horizontal), Look.usual.overlay_across)
			|> add_set(mk, "sized-by", overlay_sized_by_word(props.sized_by), Look.usual.overlay_size)
			|> add_set(mk, "vertical", overlay_vertical_word(props.vertical), Look.usual.overlay_down)
			|> add_set(mk, "padding", Look.insets_word(props.padding), Look.usual.overlay_padding)
			|> add_frame(mk, { width: props.width, height: props.height, squeeze: props.squeeze })

	editable_text_static : List(a), (name, Str -> a), { background : Look.Color, tint : Look.Tint, substitutions : Look.Substitutions, style : Look.TextStyle, design : Look.Design, digits : Look.Digits, overflow : Look.TextOverflow, align : Look.TextAlign, width : Look.Length, squeeze : Look.Squeeze, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	editable_text_static = |attrs, mk, props| {
		appearance = Look.TextProps.{
			style: props.style,
			design: props.design,
			digits: props.digits,
			overflow: props.overflow,
			align: props.align,
			width: props.width,
			squeeze: props.squeeze,
		}
		attrs
			|> add_set(mk, "background", Look.color_word(props.background), Look.usual.text_background)
			|> add_set(mk, "tint", Look.tint_word(props.tint), Look.usual.tint)
			|> add_set(mk, "substitutions", Look.substitutions_word(props.substitutions, props.design), Look.usual.substitutions)
			|> add_text_look(mk, appearance)
	}

	status_text_static : List(a), (name, Str -> a), Look.StatusTextProps -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	status_text_static = |attrs, mk, props| {
		label = if (props.label.is_empty()) props.text.label else props.label
		attrs
			|> add_set(mk, "announcement", Look.announcement_word(props.announcement), Look.usual.announcement)
			|> add_text_look(mk, { ..props.text, label })
	}

	# --- Lists, outlines & tiles ---

	add_rows : List(a), (name, Str -> a), Look.GridLines, U32, Look.Tint, Look.SelectionShape -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	add_rows = |attrs, mk, grid_lines, min_row_height, tint, selection_shape|
		attrs
			|> add_set(mk, "grid", ListWords.grid_word(grid_lines.rows, grid_lines.columns), Look.usual.grid)
			|> add_set(mk, "grid-tint", Look.tint_word(grid_lines.tint), Look.usual.tint)
			|> add_set(mk, "min-row-height", min_row_height.to_str(), Look.usual.min_row_height)
			|> add_set(mk, "tint", Look.tint_word(tint), Look.usual.tint)
			|> add_set(mk, "selection-shape", ListWords.selection_shape_word(selection_shape), Look.usual.selection_shape)

	add_list_appearance : List(a), (name, Str -> a), Look.Columns, [Fixed, Reorderable], [Forget, Remember(Str)], Look.ListStyle, [Plain, Striped], Look.SectionHeaders -> Try(List(a), Error)
		where [name.from_quote : Str -> Try(name, _)]
	add_list_appearance = |attrs, mk, columns, order, remember, style, stripes, section_headers| {
		wire_columns = match columns {
			OneColumn => OneColumn
			Columns(specs) => Columns(
				specs.map(
					|column| {
						key: column.key,
						heading: column.heading,
						width: column.width,
						min_width: column.min_width,
						max_width: column.max_width,
						align: column.align,
						resize: column.resize,
						sort: column.sort,
					},
				),
			)
		}
		word = match ListWords.columns_word(wire_columns) {
			Ok(encoded) => encoded
			Err(EmptyColumns) => return Err(EmptyColumns)
			Err(InvalidColumnKey(key)) => return Err(InvalidColumnKey(key))
			Err(DuplicateColumnKey(key)) => return Err(DuplicateColumnKey(key))
		}
		saved = match ListWords.remember_word(remember) {
			Ok(name) => name
			Err(EmptyRememberName) => return Err(EmptyListRemember)
		}
		var $attrs = attrs
		if word != "one" {
			$attrs = $attrs.append(mk("columns", word))
		}
		if order != Fixed {
			$attrs = $attrs.append(mk("column-order", ListWords.column_order_word(order)))
		}
		if saved != "forget" {
			$attrs = $attrs.append(mk("remember", saved))
		}
		if style != Inset {
			$attrs = $attrs.append(mk("style", ListWords.style_word(style)))
		}
		if stripes != Plain {
			$attrs = $attrs.append(mk("stripes", ListWords.stripes_word(stripes)))
		}
		if section_headers != Auto {
			$attrs = $attrs.append(mk("section-headers", ListWords.section_headers_word(section_headers)))
		}
		Ok($attrs)
	}

	add_tile_layout : List(a), (name, Str -> a), Look.TileSize, U32, U32, Look.Insets, U32, Look.Length, Look.Length -> Try(List(a), Error)
		where [name.from_quote : Str -> Try(name, _)]
	add_tile_layout = |attrs, mk, size, spacing, line_spacing, padding, opening_height, width, height| {
		word = match ListWords.tile_size_word(size) {
			Ok(encoded) => encoded
			Err(ZeroTileDimension) => return Err(InvalidTileSize)
		}
		Ok(
			attrs
				.append(mk("tile-size", word))
				|> add_set(mk, "spacing", spacing.to_str(), Look.usual.spacing)
				|> add_set(mk, "line-spacing", line_spacing.to_str(), Look.usual.spacing)
				|> add_set(mk, "padding", Look.insets_word(padding), Look.usual.padding)
				|> add_opening(mk, opening_height, width, height),
		)
	}

	list_static : List(a), (name, Str -> a), { allows_empty_selection : Bool, opening_height : U32, width : Look.Length, height : Look.Length, border : Look.AreaBorder, background : Look.Color, columns : Look.Columns, column_order : [Fixed, Reorderable], remember : [Forget, Remember(Str)], style : Look.ListStyle, stripes : [Plain, Striped], section_headers : Look.SectionHeaders, grid : Look.GridLines, min_row_height : U32, tint : Look.Tint, selection_shape : Look.SelectionShape, ..others } -> Try(List(a), Error)
		where [name.from_quote : Str -> Try(name, _)]
	list_static = |attrs, mk, props| {
		with_opening = attrs
			|> add_set(mk, "allows-empty-selection", Look.bool_word(props.allows_empty_selection), Look.usual.allows_empty_selection)
			|> add_opening(mk, props.opening_height, props.width, props.height)
			|> add_area(mk, props.border, props.background, Look.usual.list_background)
		with_appearance = add_list_appearance(with_opening, mk, props.columns, props.column_order, props.remember, props.style, props.stripes, props.section_headers)?
		Ok(add_rows(with_appearance, mk, props.grid, props.min_row_height, props.tint, props.selection_shape))
	}

	outline_static : List(a), (name, Str -> a), { selection : Look.OutlineSelection, allows_empty_selection : Bool, opening_height : U32, width : Look.Length, height : Look.Length, border : Look.AreaBorder, background : Look.Color, columns : Look.Columns, column_order : [Fixed, Reorderable], style : Look.ListStyle, stripes : [Plain, Striped], grid : Look.GridLines, min_row_height : U32, tint : Look.Tint, selection_shape : Look.SelectionShape, ..others } -> Try(List(a), Error)
		where [name.from_quote : Str -> Try(name, _)]
	outline_static = |attrs, mk, props| {
		with_opening = attrs
			|> add_set(mk, "selection", Look.outline_selection_word(props.selection), Look.usual.outline_selection)
			|> add_set(mk, "allows-empty-selection", Look.bool_word(props.allows_empty_selection), Look.usual.allows_empty_selection)
			|> add_opening(mk, props.opening_height, props.width, props.height)
			|> add_area(mk, props.border, props.background, Look.usual.list_background)
		with_appearance = add_list_appearance(with_opening, mk, props.columns, props.column_order, Forget, props.style, props.stripes, Auto)?
		Ok(add_rows(with_appearance, mk, props.grid, props.min_row_height, props.tint, props.selection_shape))
	}

	tiles_static : List(a), (name, Str -> a), { tile_size : Look.TileSize, spacing : U32, line_spacing : U32, padding : Look.Insets, opening_height : U32, width : Look.Length, height : Look.Length, border : Look.AreaBorder, background : Look.Color, tint : Look.Tint, selection_shape : Look.SelectionShape, ..others } -> Try(List(a), Error)
		where [name.from_quote : Str -> Try(name, _)]
	tiles_static = |attrs, mk, props| {
		laid_out = add_tile_layout(attrs, mk, props.tile_size, props.spacing, props.line_spacing, props.padding, props.opening_height, props.width, props.height)?
		Ok(
			laid_out
				|> add_area(mk, props.border, props.background, Look.usual.list_background)
				|> add_set(mk, "tint", Look.tint_word(props.tint), Look.usual.tint)
				|> add_set(mk, "selection-shape", ListWords.selection_shape_word(props.selection_shape), Look.usual.selection_shape),
		)
	}

	# --- Labeled controls & buttons ---

	LabelFrame : [NaturalFrame, Framed(Look.Frame)]

	LabeledPlan : [
		Direct({ inner_frame : LabelFrame }),
		Wrapped({ placement_word : Str, outer_frame : Look.Frame, inner_frame : Look.Frame }),
	]

	labeled_plan : { is_text_area : Bool, placement : Look.LabelPlacement, frame : LabelFrame } -> LabeledPlan
	labeled_plan = |{ is_text_area, placement, frame }| match placement {
		Hidden => Direct({ inner_frame: frame })
		Above | Leading => {
			outer_frame = match frame {
				NaturalFrame => { width: Auto, height: Auto, squeeze: Standard }
				Framed(given) => given
			}
			inner_height = match frame {
				Framed(given) if is_text_area and given.height != Auto => Fill
				_ => Auto
			}
			Wrapped({
				placement_word: if (placement == Above) "above" else "leading",
				outer_frame,
				inner_frame: { width: Fill, height: inner_height, squeeze: Standard },
			})
		}
	}

	add_labeled_inner_frame : List(a), (name, Str -> a), LabeledPlan -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	add_labeled_inner_frame = |attrs, mk, plan| match plan {
		Direct({ inner_frame: NaturalFrame }) => attrs
		Direct({ inner_frame: Framed(frame) }) => add_frame(attrs, mk, frame)
		Wrapped({ inner_frame, .. }) => add_frame(attrs, mk, inner_frame)
	}

	labeled_wrapper_attrs : (name, Str -> a), Str, Look.Frame -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	labeled_wrapper_attrs = |mk, placement_word, outer_frame|
		[]
			|> add_set(mk, "placement", placement_word, Look.usual.placement)
			|> add_frame(mk, outer_frame)

	button_look : List(a), (name, Str -> a), Str, Look.Length, { bezel : Look.Bezel, tint : Look.Tint, icon : Look.Icon, title_display : Look.TitleDisplay, size : Look.ControlSize, width : Look.Length, squeeze : Look.Squeeze, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	button_look = |attrs, mk, role, height, props|
		attrs
			|> add_set(mk, "role", role, Look.usual.role)
			|> add_set(mk, "bezel", Look.bezel_word(props.bezel), Look.usual.button_bezel)
			|> add_set(mk, "tint", Look.tint_word(props.tint), Look.usual.tint)
			|> add_set(mk, "icon", Look.icon_word(props.icon), Look.usual.icon)
			|> add_set(mk, "title-display", Look.title_display_word(props.title_display), Look.usual.title_display)
			|> add_set(mk, "size", Look.control_size_word(props.size), Look.usual.size)
			|> add_frame(mk, { width: props.width, height, squeeze: props.squeeze })

	link_look : List(a), (name, Str -> a), { size : Look.ControlSize, tint : Look.Tint, width : Look.Length, squeeze : Look.Squeeze, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	link_look = |attrs, mk, props|
		attrs
			|> add_set(mk, "size", Look.control_size_word(props.size), Look.usual.size)
			|> add_set(mk, "tint", Look.tint_word(props.tint), Look.usual.tint)
			|> add_frame(mk, { width: props.width, height: Auto, squeeze: props.squeeze })

	file_button_options : List(a), (name, Str -> a), { selection : [SingleFile, MultipleFiles], filters : List(Files.FileFilter), folders : [Refuse, Take], ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	file_button_options = |attrs, mk, props|
		attrs
			|> add_set(mk, "multiple", Look.bool_word(props.selection == MultipleFiles), "false")
			|> add_set(mk, "filters", FileInternal.filter_words(props.filters), "")
			|> add_set(mk, "folders", Look.folders_word(props.folders), "refuse")

	text_field_look : List(a), (name, Str -> a), { bezel : [Square, Rounded], border : Look.FieldBorder, tint : Look.Tint, substitutions : Look.Substitutions, size : Look.ControlSize, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	text_field_look = |attrs, mk, props|
		attrs
			|> add_set(mk, "bezel", field_bezel_word(props.bezel), Look.usual.field_bezel)
			|> add_field_border(mk, props.border)
			|> add_set(mk, "tint", Look.tint_word(props.tint), Look.usual.tint)
			|> add_set(mk, "substitutions", Look.substitutions_word(props.substitutions, Inherited), Look.usual.substitutions)
			|> add_set(mk, "size", Look.control_size_word(props.size), Look.usual.size)

	token_field_look : List(a), (name, Str -> a), { style : Look.TokenStyle, border : Look.FieldBorder, tint : Look.Tint, substitutions : Look.Substitutions, size : Look.ControlSize, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	token_field_look = |attrs, mk, props|
		attrs
			|> add_set(mk, "style", Look.token_style_word(props.style), Look.usual.token_style)
			|> add_field_border(mk, props.border)
			|> add_set(mk, "tint", Look.tint_word(props.tint), Look.usual.tint)
			|> add_set(mk, "substitutions", Look.substitutions_word(props.substitutions, Inherited), Look.usual.substitutions)
			|> add_set(mk, "size", Look.control_size_word(props.size), Look.usual.size)

	labelled_field_look : List(a), (name, Str -> a), { border : Look.FieldBorder, tint : Look.Tint, substitutions : Look.Substitutions, size : Look.ControlSize, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	labelled_field_look = |attrs, mk, props|
		attrs
			|> add_field_border(mk, props.border)
			|> add_set(mk, "tint", Look.tint_word(props.tint), Look.usual.tint)
			|> add_set(mk, "substitutions", Look.substitutions_word(props.substitutions, Inherited), Look.usual.substitutions)
			|> add_set(mk, "size", Look.control_size_word(props.size), Look.usual.size)

	text_area_look : List(a), (name, Str -> a), { design : Look.Design, digits : Look.Digits, color : Look.Color, size : Look.ControlSize, border : Look.AreaBorder, background : Look.Color, tint : Look.Tint, substitutions : Look.Substitutions, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	text_area_look = |attrs, mk, props|
		attrs
			|> add_set(mk, "design", Look.design_word(props.design, props.digits), Look.usual.design)
			|> add_set(mk, "color", Look.color_word(props.color), Look.usual.color)
			|> add_set(mk, "size", Look.control_size_word(props.size), Look.usual.size)
			|> add_area(mk, props.border, props.background, Look.usual.text_background)
			|> add_set(mk, "tint", Look.tint_word(props.tint), Look.usual.tint)
			|> add_set(mk, "substitutions", Look.substitutions_word(props.substitutions, props.design), Look.usual.substitutions)

	checkbox_look : List(a), (name, Str -> a), { size : Look.ControlSize, tint : Look.Tint, title_display : Look.TitleDisplay, width : Look.Length, squeeze : Look.Squeeze, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	checkbox_look = |attrs, mk, props|
		attrs
			|> add_set(mk, "size", Look.control_size_word(props.size), Look.usual.size)
			|> add_set(mk, "tint", Look.tint_word(props.tint), Look.usual.tint)
			|> add_set(mk, "title-display", Look.title_display_word(props.title_display), Look.usual.title_display)
			|> add_frame(mk, { width: props.width, height: Auto, squeeze: props.squeeze })

	aggregate_checkbox_look : List(a), (name, Str -> a), { size : Look.ControlSize, tint : Look.Tint, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	aggregate_checkbox_look = |attrs, mk, props|
		attrs
			|> add_set(mk, "size", Look.control_size_word(props.size), Look.usual.size)
			|> add_set(mk, "tint", Look.tint_word(props.tint), Look.usual.tint)

	slider_look : List(a), (name, Str -> a), { ticks : Look.SliderTicks, tint : Look.Tint, size : Look.ControlSize, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	slider_look = |attrs, mk, props|
		attrs
			|> add_set(mk, "ticks", UiWords.slider_ticks_word(props.ticks), Look.usual.ticks)
			|> add_set(mk, "tint", Look.tint_word(props.tint), Look.usual.tint)
			|> add_set(mk, "size", Look.control_size_word(props.size), Look.usual.size)

	stepper_look : List(a), (name, Str -> a), { ends : Look.StepperEnds, size : Look.ControlSize, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	stepper_look = |attrs, mk, props|
		attrs
			|> add_set(mk, "ends", UiWords.stepper_ends_word(props.ends), Look.usual.stepper_ends)
			|> add_set(mk, "size", Look.control_size_word(props.size), Look.usual.size)

	level_indicator_look : List(a), (name, Str -> a), { style : Look.LevelStyle, tint : Look.Tint, size : Look.ControlSize, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	level_indicator_look = |attrs, mk, props|
		attrs
			|> add_set(mk, "style", UiWords.level_style_word(props.style), Look.usual.level_style)
			|> add_set(mk, "tint", Look.tint_word(props.tint), Look.usual.tint)
			|> add_set(mk, "size", Look.control_size_word(props.size), Look.usual.size)

	color_well_look : List(a), (name, Str -> a), { style : Look.ColorWellStyle, size : Look.ControlSize, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	color_well_look = |attrs, mk, props|
		attrs
			|> add_set(mk, "style", color_well_style_word(props.style), Look.usual.well_style)
			|> add_set(mk, "size", Look.control_size_word(props.size), Look.usual.size)

	date_picker_look : List(a), (name, Str -> a), { style : Look.DatePickerStyle, border : Look.FieldBorder, size : Look.ControlSize, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	date_picker_look = |attrs, mk, props|
		attrs
			|> add_set(mk, "style", date_picker_style_word(props.style), Look.usual.picker_style)
			|> add_field_border(mk, props.border)
			|> add_set(mk, "size", Look.control_size_word(props.size), Look.usual.size)

	time_picker_look : List(a), (name, Str -> a), { style : [FieldAndStepper, Field, Clock], precision : [Minutes, Seconds], border : Look.FieldBorder, size : Look.ControlSize, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	time_picker_look = |attrs, mk, props|
		attrs
			|> add_set(mk, "style", time_picker_style_word(props.style), Look.usual.picker_style)
			|> add_set(mk, "precision", time_precision_word(props.precision), Look.usual.precision)
			|> add_field_border(mk, props.border)
			|> add_set(mk, "size", Look.control_size_word(props.size), Look.usual.size)

	dropdown_look : List(a), (name, Str -> a), { bezel : Look.Bezel, tint : Look.Tint, size : Look.ControlSize, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	dropdown_look = |attrs, mk, props|
		attrs
			|> add_set(mk, "bezel", Look.bezel_word(props.bezel), Look.usual.button_bezel)
			|> add_set(mk, "tint", Look.tint_word(props.tint), Look.usual.tint)
			|> add_set(mk, "size", Look.control_size_word(props.size), Look.usual.size)

	segmented_look : List(a), (name, Str -> a), { tint : Look.Tint, size : Look.ControlSize, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	segmented_look = |attrs, mk, props|
		attrs
			|> add_set(mk, "tint", Look.tint_word(props.tint), Look.usual.tint)
			|> add_set(mk, "size", Look.control_size_word(props.size), Look.usual.size)

	radio_group_look : List(a), (name, Str -> a), { direction : [Vertical, Horizontal], tint : Look.Tint, size : Look.ControlSize, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	radio_group_look = |attrs, mk, props|
		attrs
			|> add_set(mk, "direction", radio_direction_word(props.direction), Look.usual.direction)
			|> add_set(mk, "tint", Look.tint_word(props.tint), Look.usual.tint)
			|> add_set(mk, "size", Look.control_size_word(props.size), Look.usual.size)

	tabs_look : List(a), (name, Str -> a), { tint : Look.Tint, size : Look.ControlSize, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	tabs_look = |attrs, mk, props|
		attrs
			.append(mk("tabs", "true"))
			|> add_set(mk, "tint", Look.tint_word(props.tint), Look.usual.tint)
			|> add_set(mk, "size", Look.control_size_word(props.size), Look.usual.size)

	progress_bar_look : List(a), (name, Str -> a), { size : Look.ControlSize, tint : Look.Tint, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	progress_bar_look = |attrs, mk, props|
		attrs
			|> add_set(mk, "size", Look.control_size_word(props.size), Look.usual.size)
			|> add_set(mk, "tint", Look.tint_word(props.tint), Look.usual.tint)

	progress_spinner_look : List(a), (name, Str -> a), { size : Look.ControlSize, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	progress_spinner_look = |attrs, mk, props|
		attrs
			|> add_set(mk, "size", Look.control_size_word(props.size), Look.usual.size)

	# --- Images, windows, alerts/sheets, menus, toolbars, files, surfaces ---

	image_look : List(a), (name, Str -> a), Look.ImageProps -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	image_look = |attrs, mk, props|
		attrs
			|> add_set(mk, "label", Look.image_description_word(props.description), Look.usual.description)
			|> add_set(mk, "color", Look.symbol_color_word(props.color, props.rendering), Look.usual.color)
			|> add_set(mk, "text-style", Look.text_style_word(props.style), Look.usual.text_style)
			|> add_set(mk, "scale", Look.symbol_scale_word(props.scale, props.weight), Look.usual.symbol_scale)
			|> add_frame(mk, { width: props.width, height: props.height, squeeze: props.squeeze })

	asset_image_look : List(a), (name, Str -> a), Look.AssetImageProps -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	asset_image_look = |attrs, mk, props|
		attrs
			|> add_set(mk, "label", Look.image_description_word(props.description), Look.usual.description)
			|> add_set(mk, "scaling", Look.image_scaling_word(props.scaling), Look.usual.scaling)
			|> add_frame(mk, { width: props.width, height: props.height, squeeze: props.squeeze })

	file_image_static : List(a), (name, Str -> a), { scaling : Look.ImageScaling, width : Look.Length, height : Look.Length, squeeze : Look.Squeeze, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	file_image_static = |attrs, mk, props|
		attrs
			|> add_set(mk, "scaling", Look.image_scaling_word(props.scaling), Look.usual.scaling)
			|> add_frame(mk, { width: props.width, height: props.height, squeeze: props.squeeze })

	window_startup : List(a), (name, Str -> a), Look.WindowStartup, Look.WindowResizing -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	window_startup = |attrs, mk, startup, resizing|
		attrs
			.append(mk("startup-position", UiWords.encode_window_startup_pos(startup.position)))
			.append(mk("startup-size", UiWords.encode_window_startup_size(startup.size)))
			.append(mk("startup-state", UiWords.encode_window_state(startup.state)))
			.append(mk("resizing", UiWords.encode_window_resizing(resizing)))

	window_frame : List(a), (name, Str -> a), Look.WindowFrame -> Try(List(a), Error)
		where [name.from_quote : Str -> Try(name, _)]
	window_frame = |attrs, mk, frame| match Look.encode_frame_name(frame) {
		Ok(Absent) => Ok(attrs)
		Ok(Name(name)) => Ok(attrs.append(mk("frame-name", name)))
		Err(EmptyFrameName) => Err(EmptyFrameName)
		Err(InvalidFrameNameCharacter) => Err(InvalidFrameNameCharacter)
	}

	windows_with : (name, Str -> a), Bool -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	windows_with = |mk, quit_on_last_close|
		add_set([], mk, "quit-on-last-close", Look.bool_word(quit_on_last_close), "true")

	check_alert_role_counts : U64, U64, U64 -> Try({}, Error)
	check_alert_role_counts = |count, cancels, defaults|
		if count == 0 {
			Err(EmptyAlertButtons)
		} else if count > 3 {
			Err(TooManyAlertButtons(count))
		} else if cancels > 1 {
			Err(MultipleCancelAlertButtons)
		} else if defaults > 1 {
			Err(MultipleDefaultButtons)
		} else {
			Ok({})
		}

	alert_static : List(a), (name, Str -> a), { style : Look.AlertStyle, suppression : Look.AlertSuppression, suppressed : Bool, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	alert_static = |attrs, mk, props|
		attrs
			|> add_set(mk, "style", UiWords.alert_style_word(props.style), Look.usual.alert_style)
			|> add_set(mk, "suppression", Look.alert_suppression_word(props.suppression), Look.usual.suppression)
			|> add_set(mk, "suppressed", Look.bool_word(props.suppressed), Look.usual.suppressed)

	alert_button_role : List(a), (name, Str -> a), Look.AlertButtonRole -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	alert_button_role = |attrs, mk, role|
		add_set(attrs, mk, "role", UiWords.alert_role_word(role), Look.usual.role)

	popover_static : List(a), (name, Str -> a), { edge : Look.PopoverEdge, behavior : Look.PopoverBehavior, background : Look.PaneBackground, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	popover_static = |attrs, mk, props|
		attrs
			|> add_set(mk, "edge", Look.popover_edge_word(props.edge), Look.usual.popover_edge)
			|> add_set(mk, "behavior", Look.popover_behavior_word(props.behavior), Look.usual.popover_behavior)
			|> add_set(mk, "background", Look.pane_background_word(props.background), Look.usual.pane_background)

	toolbar : List(a), (name, Str -> a), Look.ToolbarProps -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	toolbar = |attrs, mk, props|
		attrs
			|> add_set(mk, "style", UiWords.encode_toolbar_style(props.style), Look.usual.toolbar_style)
			|> add_set(mk, "display", UiWords.encode_toolbar_display(props.display), Look.usual.toolbar_display)
			|> add_set(mk, "id", props.id, Look.usual.toolbar_id)
			|> add_set(mk, "customizable", Look.bool_word(props.customizable), Look.usual.toolbar_customizable)

	paste_files_attrs : List(a), (name, Str -> a), { folders : [Refuse, Take], pictures : [Skip, Take], ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	paste_files_attrs = |attrs, mk, props|
		attrs
			|> add_set(mk, "folders", Look.folders_word(props.folders), "refuse")
			|> add_set(mk, "pictures", Look.pictures_word(props.pictures), "skip")

	drop_zone_static : List(a), (name, Str -> a), { filters : List(Files.FileFilter), folders : [Refuse, Take], padding : Look.Insets, radius : U32, outline : Look.DropOutline, width : Look.Length, height : Look.Length, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	drop_zone_static = |attrs, mk, props|
		attrs
			|> add_set(mk, "filters", FileInternal.filter_words(props.filters), "")
			|> add_set(mk, "folders", Look.folders_word(props.folders), "refuse")
			|> add_set(mk, "padding", Look.insets_word(props.padding), Look.usual.drop_padding)
			|> add_set(mk, "radius", props.radius.to_str(), Look.usual.drop_radius)
			|> add_set(mk, "outline", Look.drop_outline_word(props.outline), Look.usual.drop_outline)
			|> add_frame(mk, { width: props.width, height: props.height, squeeze: Standard })

	drag_source_frame : List(a), (name, Str -> a), { width : Look.Length, height : Look.Length, ..others } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	drag_source_frame = |attrs, mk, props|
		add_frame(attrs, mk, { width: props.width, height: props.height, squeeze: Standard })

	# --- Host payload decoders ---

	decode_close_reason : Str -> Try(Look.CloseReason, Error)
	decode_close_reason = |word| match UiWords.decode_close_reason(word) {
		Ok(reason) => Ok(reason)
		Err(UnknownCloseReason(bad)) => Err(UnknownCloseReason(bad))
	}

	decode_window_state : Str -> Try(Look.WindowState, Error)
	decode_window_state = |word| match Look.decode_window_state(word) {
		Ok(state) => Ok(state)
		Err(UnknownWindowState(bad)) => Err(UnknownWindowState(bad))
	}

	decode_split_collapse : Str -> Try(Look.SplitCollapse, Error)
	decode_split_collapse = |word| match ListWords.parse_split_collapse(word) {
		Ok(state) => Ok(state)
		Err(BadSplitCollapse(bad)) => Err(UnknownSplitCollapse(bad))
	}

	decode_sort_request : Str -> Try(Look.ColumnSort, Error)
	decode_sort_request = |word| match ListWords.parse_sort_event(word) {
		Ok(sort) => Ok(sort)
		Err(BadSortEvent(bad)) => Err(UnknownSortRequest(bad))
	}

	decode_disclose_request : Str -> Try(Look.DiscloseRequest, Error)
	decode_disclose_request = |word| match ListWords.parse_disclose(word) {
		Ok(request) => Ok(request)
		Err(BadDiscloseEvent(bad)) => Err(UnknownDiscloseRequest(bad))
	}

	decode_whole_number : Str -> Try(I64, Error)
	decode_whole_number = |word| match UiWords.parse_whole_number(word) {
		Ok(number) => Ok(number)
		Err(InvalidWholeNumber(bad)) => Err(InvalidWholeNumber(bad))
	}

	decode_hex_color : Str -> Try(U32, Error)
	decode_hex_color = |word| match UiWords.parse_hex6(word) {
		Ok(color) => Ok(color)
		Err(_) => Err(InvalidHexColor(word))
	}

	decode_date : Str -> Try(GregorianDate, Error)
	decode_date = |word| match GregorianDate.parse(word) {
		Ok(date) => Ok(date)
		Err(_) => Err(InvalidDate(word))
	}

	decode_time : Str -> Try(ClockTime, Error)
	decode_time = |word| match ClockTime.parse(word) {
		Ok(time) => Ok(time)
		Err(_) => Err(InvalidTime(word))
	}

	decode_text_state : Str -> Try(Look.TextState, Error)
	decode_text_state = |word| match UiWords.parse_text_state(word) {
		Ok(state) => Ok(state)
		Err(InvalidTextState(bad)) => Err(MalformedTextState(bad))
	}

	decode_text_range : Str -> Try(Look.TextRange, Error)
	decode_text_range = |word| match UiWords.parse_text_range(word) {
		Ok(range) => Ok(range)
		Err(InvalidTextRange(bad)) => Err(MalformedTextRange(bad))
	}

	decode_window_range : Str -> Try(Look.Window, Error)
	decode_window_range = |word| match ListWords.window_of(word) {
		Ok(window) => Ok(window)
		Err(BadWindow) => Err(InvalidWindowRange(word))
	}

	decode_page_gesture : Str -> Try({ asked : Look.AskedGesture, row : [Row(U64), NoRow] }, Error)
	decode_page_gesture = |word| match ListWords.parse_page_gesture(word) {
		Ok(gesture) => Ok(gesture)
		Err(BadGesture(bad)) => Err(UnknownPageGesture(bad))
	}

	decode_menu_row : Str -> Try(U64, Error)
	decode_menu_row = |word| match U64.from_str(word) {
		Ok(row) => Ok(row)
		Err(_) => Err(InvalidMenuRow(word))
	}

	decode_checked_word : Str -> Bool
	decode_checked_word = |word| word == "true"

	decode_paste_error : Str -> [TooLarge, Unavailable]
	decode_paste_error = |why| if (why == "too-large") TooLarge else Unavailable

	decode_hover_word : Str -> Bool
	decode_hover_word = |word| word == "enter"
}

pair : Str, Str -> (Str, Str)
pair = |name, value| (name, value)

# --- Default-elision & non-default pair tests ---

## Default vstack props emit no wire attributes, also for explicit Visible.
expect (UiAttrs.vstack([], pair, {}), UiAttrs.vstack([], pair, { visibility: Visible })) == ([], [])

## Non-default vstack props emit each attribute in order.
expect UiAttrs.vstack([], pair, { spacing: 12, padding: All(4), align: Fill, distribution: FillEqually, width: Fill, height: Fixed(30), squeeze: Resist, visibility: Hidden })
	== [("spacing", "12"), ("padding", "4 4 4 4"), ("distribution", "fill-equally"), ("align", "fill"), ("width", "fill"), ("height", "fixed:30"), ("squeeze", "resist"), ("visibility", "hidden")]

## Default hstack props emit no wire attributes, also for explicit Visible.
expect (UiAttrs.hstack([], pair, {}), UiAttrs.hstack([], pair, { visibility: Visible })) == ([], [])

## A hidden hstack appends visibility after the shared horizontal layout attributes.
expect UiAttrs.hstack([], pair, { spacing: 6, visibility: Hidden }) == [("spacing", "6"), ("visibility", "hidden")]

## Shared horizontal layout emits stack, alignment, and frame attributes.
expect UiAttrs.horizontal_attrs([], pair, { spacing: 6, padding: Axes({ horizontal: 8, vertical: 2 }), align: FirstBaseline, distribution: FillEqually, width: Fill, height: Auto, squeeze: Yield })
	== [("spacing", "6"), ("padding", "2 8 2 8"), ("distribution", "fill-equally"), ("align", "first-baseline"), ("width", "fill"), ("squeeze", "yield")]

## Default wrap props emit only non-default fill width.
expect UiAttrs.wrap([], pair, {}) == [("width", "fill")]

## Non-default wrap props emit spacing, padding, alignment, and omit Auto width.
expect UiAttrs.wrap([], pair, { spacing_x: 4, spacing_y: 12, padding: All(2), align: Center, line_align: FirstBaseline, width: Auto })
	== [("spacing-x", "4"), ("spacing-y", "12"), ("padding", "2 2 2 2"), ("align", "center"), ("line-align", "first-baseline")]

## Default grid props emit only non-default fill width.
expect UiAttrs.grid([], pair, {}) == Ok([("width", "fill")])

## Non-default grid props emit columns, spacing, and padding.
expect UiAttrs.grid([], pair, { columns: FixedColumns(3), spacing_x: 10, spacing_y: 14, padding: All(6), width: Auto })
	== Ok([("columns", "fixed:3"), ("spacing-x", "10"), ("spacing-y", "14"), ("padding", "6 6 6 6")])

## Default form props emit no wire attributes.
expect UiAttrs.form_static([], pair, { spacing: 8, padding: Zero, align: Leading, width: Auto, height: Auto, squeeze: Standard }) == []

## Default form_grid props emit no wire attributes.
expect UiAttrs.form_grid([], pair, {}) == Ok([])

## Non-default form_grid props emit columns, spacing, baseline, and width.
expect UiAttrs.form_grid([], pair, { columns: [Leading, Fill], row_spacing: 4, column_spacing: 12, baseline: LastBaseline, width: Fill })
	== Ok([("columns", "leading fill"), ("row-spacing", "4"), ("column-spacing", "12"), ("baseline", "last-baseline"), ("width", "fill")])

## Default box props emit no wire attributes.
expect UiAttrs.box([], pair, {}) == []

## Non-default box props emit fill, border, shadow, opacity, radius, padding, and frame.
expect UiAttrs.box([], pair, { fill: Orange, border: Line({ color: Separator, width: 2 }), shadow: DropShadow({}), opacity: 0.5, radius: 4, padding: All(8), width: Fill, height: Fixed(40), squeeze: Resist })
	== [("fill", "orange"), ("border", "line:2:separator"), ("shadow", "drop:8 0 2 0.25:adaptive:000000:000000"), ("opacity", "0.5"), ("radius", "4"), ("padding", "8 8 8 8"), ("width", "fill"), ("height", "fixed:40"), ("squeeze", "resist")]

## Default group_box props emit no wire attributes.
expect UiAttrs.group_box_static([], pair, { padding: All(12), width: Auto, height: Auto, squeeze: Standard }) == []

## Default scroll props emit width and minimum opening height.
expect UiAttrs.scroll([], pair, {}) == [("width", "fill"), ("height", "at-least:80")]

## Non-default scroll props emit stack, label, axis, opening dimensions, and height.
expect UiAttrs.scroll([], pair, { label: "Feed", axis: Both, opening_width: 400, opening_height: 300, width: Auto, height: Fill, spacing: 4, padding: All(2) })
	== [("spacing", "4"), ("padding", "2 2 2 2"), ("label", "Feed"), ("axis", "both"), ("opening-width", "400"), ("opening-height", "300"), ("height", "fill")]

## Default overlay props emit only non-default fill width.
expect UiAttrs.overlay([], pair, {}) == [("width", "fill")]

## Non-default overlay props emit alignment, sizing, padding, and frame.
expect UiAttrs.overlay([], pair, { horizontal: Leading, vertical: Top, sized_by: Foreground, padding: Zero, width: Fill, height: Fixed(20), squeeze: Yield })
	== [("horizontal", "leading"), ("sized-by", "foreground"), ("vertical", "top"), ("padding", "0 0 0 0"), ("width", "fill"), ("height", "fixed:20"), ("squeeze", "yield")]

## Default text look props emit no wire attributes.
expect UiAttrs.add_text_look([], pair, Look.TextProps.{}) == []

## Non-default text look props emit all twelve typography, layout, and label attributes.
expect UiAttrs.add_text_look([], pair, { label: "Count", style: Headline, size: Fixed(16), weight: Bold, digits: Monospaced, font: PackagedFont({ asset: "one.otf", family: "One" }), color: Red, overflow: Wrap, align: Center, width: Fill, height: Fixed(22), squeeze: Yield }).len() == 12

## Default toolbar props emit no wire attributes.
expect UiAttrs.toolbar([], pair, {}) == []

## Non-default toolbar props emit style, display, id, and customizable flags.
expect UiAttrs.toolbar([], pair, { style: UnifiedCompact, display: IconAndLabel, id: "main-bar", customizable: Bool.True })
	== [("style", "unified-compact"), ("display", "icon-and-label"), ("id", "main-bar"), ("customizable", "true")]

## Default quit_on_last_close omits the attribute.
expect UiAttrs.windows_with(pair, Bool.True) == []

## Disabling quit_on_last_close emits false.
expect UiAttrs.windows_with(pair, Bool.False) == [("quit-on-last-close", "false")]

## Default popover props emit no wire attributes.
expect UiAttrs.popover_static([], pair, { edge: Below, behavior: Transient, background: Standard }) == []

## Non-default popover props emit edge, behavior, and background.
expect UiAttrs.popover_static([], pair, { edge: Trailing, behavior: Semitransient, background: Solid(TextBackground) })
	== [("edge", "trailing"), ("behavior", "semitransient"), ("background", "solid:text-background")]

## Default drop_zone props emit only non-default fill width.
expect UiAttrs.drop_zone_static([], pair, { filters: [], folders: Refuse, padding: All(16), radius: 10, outline: Always, width: Fill, height: Auto }) == [("width", "fill")]

## Non-default drop_zone props emit filters, folders, padding, radius, outline, and height.
expect UiAttrs.drop_zone_static([], pair, { filters: ["png"], folders: Take, padding: All(8), radius: 4, outline: WhileDragging, width: Auto, height: Fixed(80) })
	== [("filters", ".png"), ("folders", "take"), ("padding", "8 8 8 8"), ("radius", "4"), ("outline", "while-dragging"), ("height", "fixed:80")]

## Default paste_files props emit no wire attributes.
expect UiAttrs.paste_files_attrs([], pair, { folders: Refuse, pictures: Skip }) == []

## Opting into folders and pictures on paste emits both attributes.
expect UiAttrs.paste_files_attrs([], pair, { folders: Take, pictures: Take }) == [("folders", "take"), ("pictures", "take")]

## Default button look props emit no wire attributes.
expect UiAttrs.button_look([], pair, "normal", Auto, { bezel: Push, tint: Standard, icon: NoIcon, title_display: Visible, size: Regular, width: Auto, squeeze: Standard }) == []

## Non-default button look props emit role, bezel, tint, icon, title display, size, and frame.
expect UiAttrs.button_look([], pair, "default", Fixed(24), { bezel: Borderless, tint: Tinted(Blue), icon: Symbol("plus"), title_display: Hidden, size: Small, width: Fixed(80), squeeze: Resist })
	== [("role", "default"), ("bezel", "borderless"), ("tint", "blue"), ("icon", "symbol:plus"), ("title-display", "hidden"), ("size", "small"), ("width", "fixed:80"), ("height", "fixed:24"), ("squeeze", "resist")]

## Default outline props emit only non-default frame and style attributes.
expect UiAttrs.outline_static([], pair, { selection: SelectOne, allows_empty_selection: Bool.True, opening_height: 320, width: FillAtLeast(240), height: AtLeast(120), border: Bezel, background: ControlBackground, columns: OneColumn, column_order: Fixed, style: Automatic, stripes: Plain, grid: {}, min_row_height: 16, tint: Standard, selection_shape: Automatic })
	== Ok([("width", "fill-at-least:240"), ("height", "at-least:120"), ("style", "automatic")])

## Non-default outline props emit selection, chrome, column order, grid, tint, and selection shape.
expect UiAttrs.outline_static([], pair, { selection: SelectMany, allows_empty_selection: Bool.False, opening_height: 200, width: Fill, height: Fill, border: NoBorder, background: Clear, columns: OneColumn, column_order: Reorderable, style: FullWidth, stripes: Striped, grid: { rows: Solid }, min_row_height: 28, tint: Tinted(Purple), selection_shape: Pill })
	== Ok([
		("selection", "many"),
		("allows-empty-selection", "false"),
		("opening-height", "200"),
		("width", "fill"),
		("height", "fill"),
		("border", "none"),
		("background", "clear"),
		("column-order", "reorderable"),
		("style", "full-width"),
		("stripes", "striped"),
		("grid", "solid none"),
		("min-row-height", "28"),
		("tint", "purple"),
		("selection-shape", "pill"),
	])

# --- Inline codec tests ---

## Field bezel variants map to their wire words.
expect [Square, Rounded].map(UiAttrs.field_bezel_word) == ["square", "rounded"]

## Color well style variants map to their wire words.
expect [Standard, Minimal, Expanded].map(UiAttrs.color_well_style_word) == ["standard", "minimal", "expanded"]

## Date picker style variants map to their wire words.
expect [FieldAndStepper, Field, Calendar].map(UiAttrs.date_picker_style_word) == ["field-and-stepper", "field", "calendar"]

## Time picker style variants map to their wire words.
expect [FieldAndStepper, Field, Clock].map(UiAttrs.time_picker_style_word) == ["field-and-stepper", "field", "clock"]

## Time precision variants map to their wire words.
expect [Minutes, Seconds].map(UiAttrs.time_precision_word) == ["minutes", "seconds"]

## Radio direction variants map to their wire words.
expect [Vertical, Horizontal].map(UiAttrs.radio_direction_word) == ["vertical", "horizontal"]

## Overlay vertical alignment variants map to their wire words.
expect [Top, Center, Bottom, Fill].map(UiAttrs.overlay_vertical_word) == ["top", "center", "bottom", "fill"]

## Overlay sizing variants map to their wire words.
expect [Background, Foreground].map(UiAttrs.overlay_sized_by_word) == ["background", "foreground"]

## Status icon variants carry their symbol or asset prefix.
expect [Symbol("star"), Asset("icon.png")].map(UiAttrs.status_icon_word) == ["symbol:star", "asset:icon.png"]

## Dock badge variants encode absent badges as none and labels with text prefix.
expect [NoBadge, Badge("3")].map(UiAttrs.dock_badge_word) == ["none", "text:3"]

## Checked payload decodes only "true" as Bool.True.
expect UiAttrs.decode_checked_word("true") and !UiAttrs.decode_checked_word("false")

## Paste error payload distinguishes too-large from other failures.
expect UiAttrs.decode_paste_error("too-large") == TooLarge and UiAttrs.decode_paste_error("other") == Unavailable

## Hover payload decodes only "enter" as Bool.True.
expect UiAttrs.decode_hover_word("enter") and !UiAttrs.decode_hover_word("leave")

# --- LabeledPlan matrix tests ---

## Hidden label placement with a natural frame stays direct with no extra frame.
expect UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: Hidden, frame: NaturalFrame }) == Direct({ inner_frame: NaturalFrame })

## Hidden label placement on a text area keeps the caller's explicit frame.
expect UiAttrs.labeled_plan({ is_text_area: Bool.True, placement: Hidden, frame: Framed({ width: Fixed(200), height: Fixed(80), squeeze: Standard }) })
	== Direct({ inner_frame: Framed({ width: Fixed(200), height: Fixed(80), squeeze: Standard }) })

## Above placement with a natural frame wraps with auto outer frame and fill inner width.
expect UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: Above, frame: NaturalFrame })
	== Wrapped({ placement_word: "above", outer_frame: { width: Auto, height: Auto, squeeze: Standard }, inner_frame: { width: Fill, height: Auto, squeeze: Standard } })

## Leading placement on a single-line field moves the caller's frame to the wrapper.
expect UiAttrs.labeled_plan({ is_text_area: Bool.False, placement: Leading, frame: Framed({ width: Fixed(200), height: Fixed(80), squeeze: Yield }) })
	== Wrapped({ placement_word: "leading", outer_frame: { width: Fixed(200), height: Fixed(80), squeeze: Yield }, inner_frame: { width: Fill, height: Auto, squeeze: Standard } })

## Above placement on a text area with fixed height fills the wrapper height.
expect UiAttrs.labeled_plan({ is_text_area: Bool.True, placement: Above, frame: Framed({ width: Fixed(280), height: Fixed(100), squeeze: Standard }) })
	== Wrapped({ placement_word: "above", outer_frame: { width: Fixed(280), height: Fixed(100), squeeze: Standard }, inner_frame: { width: Fill, height: Fill, squeeze: Standard } })

## Leading placement on a text area with Auto height keeps the inner height Auto.
expect UiAttrs.labeled_plan({ is_text_area: Bool.True, placement: Leading, frame: Framed({ width: Fixed(280), height: Auto, squeeze: Standard }) })
	== Wrapped({ placement_word: "leading", outer_frame: { width: Fixed(280), height: Auto, squeeze: Standard }, inner_frame: { width: Fill, height: Auto, squeeze: Standard } })

## Wrapper attributes emit non-default placement and outer frame.
expect UiAttrs.labeled_wrapper_attrs(pair, "above", { width: Fixed(280), height: Fixed(100), squeeze: Standard })
	== [("placement", "above"), ("width", "fixed:280"), ("height", "fixed:100")]

## Default leading placement and Auto outer frame emit no wrapper attributes.
expect UiAttrs.labeled_wrapper_attrs(pair, "leading", { width: Auto, height: Auto, squeeze: Standard }) == []

## Direct natural frame adds no inner frame attributes.
expect UiAttrs.add_labeled_inner_frame([], pair, Direct({ inner_frame: NaturalFrame })) == []

## Wrapped plan inner frame emits its fill width and height attributes.
expect UiAttrs.add_labeled_inner_frame([], pair, Wrapped({ placement_word: "above", outer_frame: { width: Auto, height: Auto, squeeze: Standard }, inner_frame: { width: Fill, height: Fill, squeeze: Standard } }))
	== [("width", "fill"), ("height", "fill")]

# --- Negative tests covering every UiAttrs.Error variant ---

## Fixed grid rejects a zero column count.
expect UiAttrs.grid([], pair, { columns: FixedColumns(0) }) == Err(ZeroColumnCount)

## Auto-fill grid rejects a zero minimum width.
expect UiAttrs.grid([], pair, { columns: AutoFill({ min_width: 0 }) }) == Err(ZeroMinWidth)

## Form grid rejects an empty column placement list.
expect UiAttrs.form_grid([], pair, { columns: [] }) == Err(EmptyFormGridColumns)

## Panes reject an empty remember name.
expect UiAttrs.panes_remember([], pair, Remember("")) == Err(EmptyPanesRemember)

## Split rejects an empty remember name.
expect UiAttrs.split_remember([], pair, Remember("")) == Err(EmptySplitRemember)

## Side pane rejects a minimum width above its maximum width.
expect UiAttrs.side_pane_static([], pair, "sidebar", Shown, Between({ min: 300, max: 200 })) == Err(PaneMinAboveMax("sidebar"))

## List rejects an empty explicit column list.
expect UiAttrs.add_list_appearance([], pair, Columns([]), Fixed, Forget, Inset, Plain, Auto) == Err(EmptyColumns)

## List rejects an empty column key.
expect UiAttrs.add_list_appearance([], pair, Columns([{ key: "", heading: "Name" }]), Fixed, Forget, Inset, Plain, Auto) == Err(InvalidColumnKey(""))

## List rejects duplicate column keys.
expect UiAttrs.add_list_appearance([], pair, Columns([{ key: "a", heading: "A" }, { key: "a", heading: "B" }]), Fixed, Forget, Inset, Plain, Auto) == Err(DuplicateColumnKey("a"))

## List rejects an empty remember name.
expect UiAttrs.add_list_appearance([], pair, OneColumn, Fixed, Remember(""), Inset, Plain, Auto) == Err(EmptyListRemember)

## Tiles reject a zero tile dimension.
expect UiAttrs.add_tile_layout([], pair, { width: 0, height: 10 }, 8, 8, Zero, 320, FillAtLeast(240), AtLeast(120)) == Err(InvalidTileSize)

## Window frame rejects an empty remember name.
expect UiAttrs.window_frame([], pair, Remember("")) == Err(EmptyFrameName)

## Window frame rejects a remember name containing NUL.
expect UiAttrs.window_frame([], pair, Remember("a\u(0000)b")) == Err(InvalidFrameNameCharacter)

## Alert rejects an empty button list.
expect UiAttrs.check_alert_role_counts(0, 0, 0) == Err(EmptyAlertButtons)

## Alert rejects more than three buttons.
expect UiAttrs.check_alert_role_counts(4, 0, 0) == Err(TooManyAlertButtons(4))

## Alert rejects more than one Cancel button.
expect UiAttrs.check_alert_role_counts(2, 2, 0) == Err(MultipleCancelAlertButtons)

## Alert rejects more than one Default button.
expect UiAttrs.check_alert_role_counts(2, 0, 2) == Err(MultipleDefaultButtons)

## Alert accepts up to three buttons with at most one Cancel and one Default.
expect UiAttrs.check_alert_role_counts(3, 1, 1) == Ok({})

## Window close reason decoder rejects unknown words.
expect UiAttrs.decode_close_reason("bogus") == Err(UnknownCloseReason("bogus"))

## Window state decoder rejects unknown words.
expect UiAttrs.decode_window_state("maximized") == Err(UnknownWindowState("maximized"))

## Split collapse decoder rejects unknown words.
expect UiAttrs.decode_split_collapse("sideways") == Err(UnknownSplitCollapse("sideways"))

## Column sort request decoder rejects malformed payloads.
expect UiAttrs.decode_sort_request("bad") == Err(UnknownSortRequest("bad"))

## Disclosure request decoder rejects malformed payloads.
expect UiAttrs.decode_disclose_request("bad") == Err(UnknownDiscloseRequest("bad"))

## Whole number decoder rejects non-numeric text.
expect UiAttrs.decode_whole_number("abc") == Err(InvalidWholeNumber("abc"))

## Hex color decoder rejects invalid hex text.
expect UiAttrs.decode_hex_color("nothex") == Err(InvalidHexColor("nothex"))

## Date decoder rejects out-of-range dates.
expect UiAttrs.decode_date("2024-99-99") == Err(InvalidDate("2024-99-99"))

## Time decoder rejects out-of-range times.
expect UiAttrs.decode_time("25:99") == Err(InvalidTime("25:99"))

## Text state decoder rejects malformed edit payloads.
expect UiAttrs.decode_text_state("bad") == Err(MalformedTextState("bad"))

## Text range decoder rejects malformed selection payloads.
expect UiAttrs.decode_text_range("bad") == Err(MalformedTextRange("bad"))

## Paged list window range decoder rejects malformed ranges.
expect UiAttrs.decode_window_range("bad") == Err(InvalidWindowRange("bad"))

## Paged list gesture decoder rejects unknown gestures.
expect UiAttrs.decode_page_gesture("bad") == Err(UnknownPageGesture("bad"))

## Context menu row decoder rejects non-numeric row indices.
expect UiAttrs.decode_menu_row("nan") == Err(InvalidMenuRow("nan"))

# --- Canonical explain strings (Stops.roc exact matches) ---

## Empty frame name explanation matches the canonical message.
expect UiAttrs.explain(EmptyFrameName) == "Ui.window: frame name must not be empty"

## NUL frame name explanation matches the canonical message.
expect UiAttrs.explain(InvalidFrameNameCharacter) == "Ui.window: frame name must not contain NUL"

## Multiple Default buttons explanation matches the canonical message.
expect UiAttrs.explain(MultipleDefaultButtons) == "Ui.alert: choose at most one Default button."
