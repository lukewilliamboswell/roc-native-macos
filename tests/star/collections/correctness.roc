app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import GestureCases
import pf.ListWords
import star.Fuzz
import star.Star

target = Star.suite([
	Fuzz.target_with!({
		name: "gestures-agree",
		generator: {
			events: Fuzz.list({ kind: Fuzz.u8, a: Fuzz.u64_in(0, 1023), b: Fuzz.u64_in(0, 1023) }.Fuzz, 12),
			page: { start: Fuzz.u64_in(0, 12), count: Fuzz.u64_in(0, 12) }.Fuzz,
		}.Fuzz,
		test!: |session| {
			wrong = GestureCases.agree!(session)
			if (wrong.is_empty()) Fuzz.keep else crash Str.join_with(wrong, "\n")
		},
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "a-drag-from-a-heading", revision: "1", make: || { events: [{ kind: 8, a: 9, b: 0 }, { kind: 12, a: 0, b: 0 }], page: { start: 3, count: 6 } } }),
		],
	}),
	Fuzz.target_with({
		name: "column-words",
		generator: Fuzz.map2(Fuzz.str, Fuzz.u64, |heading, width| { heading, width: (width % 4294967296).to_u32_wrap() }),
		test: |{ heading, width }|
			if (valid_column_words(heading, width)) Fuzz.keep else crash "A column failed to round trip, clamp widths or reject invalid input",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "escapes-and-unicode", revision: "1", make: || { heading: "\\t\té\n𐊛\r\\n\\", width: 0 } }),
			Fuzz.example({ name: "empty-heading", revision: "1", make: || { heading: "", width: 4294967295 } }),
		],
	}),
	Fuzz.target_with({
		name: "sort-words",
		generator: Fuzz.str,
		test: |key| if (valid_sort_words(key)) Fuzz.keep else crash "A sort key changed or an invalid sort event was accepted",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "spaces-and-punctuation", revision: "1", make: || " city: (nearby)! " }),
			Fuzz.example({ name: "newline", revision: "1", make: || "two\nlines" }),
			Fuzz.example({ name: "empty", revision: "1", make: || "" }),
		],
	}),
	Fuzz.target_with({
		name: "window-words",
		generator: Fuzz.map2(Fuzz.u64, Fuzz.u64, |start, count| { start, count }),
		test: |window|
			if (valid(window)) Fuzz.keep else crash "A window failed to round trip or a malformed word was accepted",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "first-window", revision: "1", make: || ListWords.opening_window(100) }),
			Fuzz.example({ name: "zero-count", revision: "1", make: || { start: 0, count: 0 } }),
		],
	}),
	Fuzz.target_with({
		name: "editing-words",
		generator: Fuzz.str,
		test: |word| if (valid_editing_mode(word)) Fuzz.keep else crash "An editing mode changed or an unknown mode was accepted",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "editable", revision: "1", make: || "editable" }),
			Fuzz.example({ name: "locked", revision: "1", make: || "locked" }),
			Fuzz.example({ name: "case", revision: "1", make: || "Editable" }),
			Fuzz.example({ name: "trailing-space", revision: "1", make: || "locked " }),
			Fuzz.example({ name: "missing", revision: "1", make: || "" }),
		],
	}),
	Fuzz.target_with({
		name: "tile-words",
		generator: Fuzz.map2(Fuzz.u64, Fuzz.u64, |w, h| { width: w.to_u32_wrap(), height: h.to_u32_wrap() }),
		test: |size| if (valid_tile(size)) Fuzz.keep else crash "A tile size failed to round trip or accepted a zero dimension",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "minimum", revision: "1", make: || { width: 1, height: 1 } }),
			Fuzz.example({ name: "maximum", revision: "1", make: || { width: 4294967295, height: 4294967295 } }),
			Fuzz.example({ name: "no-width", revision: "1", make: || { width: 0, height: 1 } }),
			Fuzz.example({ name: "no-height", revision: "1", make: || { width: 1, height: 0 } }),
		],
	}),
	Fuzz.target_with({
		name: "disclosure-words",
		generator: Fuzz.str,
		test: |word| if (valid_disclosure(word)) Fuzz.keep else crash "Outline state and disclosure requests must be distinct",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "leaf", revision: "1", make: || "leaf" }),
			Fuzz.example({ name: "collapsed", revision: "1", make: || "collapsed" }),
			Fuzz.example({ name: "expanded", revision: "1", make: || "expanded" }),
			Fuzz.example({ name: "expand", revision: "1", make: || "expand" }),
			Fuzz.example({ name: "collapse", revision: "1", make: || "collapse" }),
			Fuzz.example({ name: "extra-space", revision: "1", make: || "expand " }),
			Fuzz.example({ name: "wrong-case", revision: "1", make: || "Leaf" }),
		],
	}),
	Fuzz.target_with({
		name: "kind-words",
		generator: Fuzz.str,
		test: |word| if (valid_kind_words(word)) Fuzz.keep else crash "A row kind or section header policy changed meaning",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "item", revision: "1", make: || "item" }),
			Fuzz.example({ name: "section", revision: "1", make: || "section" }),
			Fuzz.example({ name: "auto", revision: "1", make: || "auto" }),
			Fuzz.example({ name: "floating", revision: "1", make: || "floating" }),
			Fuzz.example({ name: "scrolling", revision: "1", make: || "scrolling" }),
			Fuzz.example({ name: "wrong-case", revision: "1", make: || "Section" }),
			Fuzz.example({ name: "trailing-space", revision: "1", make: || "floating " }),
		],
	}),
	Fuzz.target_with({
		name: "selected-words",
		generator: Fuzz.str,
		test: |word| if (valid_selected(word)) Fuzz.keep else crash "A row selection word changed meaning",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "selected", revision: "1", make: || "true" }),
			Fuzz.example({ name: "unselected", revision: "1", make: || "false" }),
			Fuzz.example({ name: "wrong-case", revision: "1", make: || "True" }),
		],
	}),
	Fuzz.target_with({
		name: "select-change-words",
		generator: Fuzz.str,
		test: |word| if (valid_select_change(word)) Fuzz.keep else crash "A selection change or mode changed meaning",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "replaced", revision: "1", make: || "replaced" }),
			Fuzz.example({ name: "added", revision: "1", make: || "added" }),
			Fuzz.example({ name: "removed", revision: "1", make: || "removed" }),
			Fuzz.example({ name: "wrong-case", revision: "1", make: || "Added" }),
			Fuzz.example({ name: "trailing-space", revision: "1", make: || "removed " }),
		],
	}),
	Fuzz.target_with({
		name: "range-words",
		generator: Fuzz.list({ start: Fuzz.u8, count: Fuzz.u8_in(1, 40) }.Fuzz, 12),
		test: |runs| if (valid_ranges(runs)) Fuzz.keep else crash "A selection range changed, or a run past the last row was accepted",
		show: Str.inspect,
		examples: [Fuzz.example({ name: "first-row", revision: "1", make: || [{ start: 0, count: 1 }] })],
	}),
	Fuzz.target_with({
		name: "scroll-words",
		generator: Fuzz.str,
		test: |word| if (valid_scroll(word)) Fuzz.keep else crash "A scroll axis changed meaning",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "vertical", revision: "1", make: || "vertical" }),
			Fuzz.example({ name: "horizontal", revision: "1", make: || "horizontal" }),
			Fuzz.example({ name: "both", revision: "1", make: || "both" }),
			Fuzz.example({ name: "wrong-case", revision: "1", make: || "Both" }),
		],
	}),
	Fuzz.target_with({
		name: "split-words",
		generator: Fuzz.str,
		test: |word| if (valid_split(word)) Fuzz.keep else crash "A split word changed meaning",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "expanded", revision: "1", make: || "expanded" }),
			Fuzz.example({ name: "primary-hidden", revision: "1", make: || "first" }),
			Fuzz.example({ name: "secondary-hidden", revision: "1", make: || "second" }),
			Fuzz.example({ name: "trailing-space", revision: "1", make: || "second " }),
		],
	}),
	Fuzz.target_with({
		name: "form-grid-words",
		generator: Fuzz.map2(Fuzz.list(Fuzz.u8, 32), Fuzz.str, |columns, noise| { columns, noise }),
		test: |{ columns, noise }|
			if (valid_grid(columns, noise)) Fuzz.keep else crash "A form grid spelling changed meaning",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "no-columns", revision: "1", make: || { columns: [], noise: "" } }),
			Fuzz.example({ name: "all-placements", revision: "1", make: || { columns: [2, 0, 1, 3], noise: "unknown" } }),
		],
	}),
	Fuzz.target_with({
		name: "flow-words",
		generator: Fuzz.map(Fuzz.u64, |n| (n % 4294967296).to_u32_try() ?? 0),
		test: |count| if (valid_flow(count)) Fuzz.keep else crash "A flow word changed meaning",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "zero", revision: "1", make: || 0 }),
			Fuzz.example({ name: "one", revision: "1", make: || 1 }),
			Fuzz.example({ name: "largest", revision: "1", make: || 4294967295 }),
		],
	}),

])

valid = |{ start, count }| {
	positive_window = { start, count: if (count == 0) 1 else count }
	word = ListWords.window_word(positive_window)
	ListWords.window_of(word) == Ok(positive_window)
		and ListWords.window_of("${start.to_str()} 0") == Err(BadWindow)
		and ["", "40", "40 0", "-1 10", "40 12 0", " 40 12", "4x 12", "40 1\t", "40 １２", "${word}x"].all(|bad| ListWords.window_of(bad) == Err(BadWindow))
}

expect valid(ListWords.opening_window(100)) and ListWords.opening_window(64) == { start: 0, count: 64 }
expect valid({ start: 0, count: 0 })

## Check the exact native spellings, including unrecognised event payloads.
valid_split = |word| {
	decoded = match word {
		"expanded" => Ok(Expanded)
		"first" => Ok(FirstCollapsed)
		"second" => Ok(SecondCollapsed)
		_ => Err(BadSplitCollapse(word))
	}
	ListWords.parse_split_collapse(word) == decoded
		and [Expanded, FirstCollapsed, SecondCollapsed].all(|value| ListWords.parse_split_collapse(ListWords.split_collapse_word(value)) == Ok(value))
		and [SideBySide, Stacked].map(ListWords.split_axis_word) == ["side-by-side", "stacked"]
		and [Thin, Thick, PaneSplitter].map(ListWords.split_divider_word) == ["thin", "thick", "pane-splitter"]
}

## The two axes, three divider styles and all collapse states have distinct words.
expect ["expanded", "first", "second", "second ", "", "FIRST"].all(valid_split)

valid_grid = |raw, noise| {
	columns = raw.map(
		|value| match value % 4 {
			0 => Leading
			1 => Center
			2 => Trailing
			_ => Fill
		},
	)
	column_words_hold = match ListWords.columns_placement_word(columns) {
		Ok(word) =>
			!columns.is_empty() and Str.split_on(word, " ").len() == columns.len() and ListWords.parse_columns_placement(word) == Ok(columns)
		Err(EmptyFormGridColumns) => columns.is_empty()
	}
	baselines = [FirstBaseline, LastBaseline, Unaligned]
	column_words_hold
		and [Leading, Center, Trailing, Fill].map(ListWords.column_placement_word) == ["leading", "center", "trailing", "fill"]
		and baselines.map(ListWords.baseline_word) == ["first-baseline", "last-baseline", "unaligned"]
		and baselines.all(|baseline| ListWords.parse_baseline(ListWords.baseline_word(baseline)) == Ok(baseline))
		and ListWords.parse_baseline("?${noise}") == Err(BadGridBaseline("?${noise}"))
		and ListWords.parse_columns_placement("") == Err(EmptyFormGridColumns)
		and ListWords.parse_columns_placement("trailing  leading") == Err(BadColumnPlacement(""))
		and ListWords.parse_columns_placement("leading ?${noise}").is_err()
}

expect valid_grid([], "")
expect valid_grid([2, 0, 1, 3], "unknown")

valid_flow : U32 -> Bool
valid_flow = |count| {
	fixed = ListWords.grid_columns_word(FixedColumns(count))
	auto = ListWords.grid_columns_word(AutoFill({ min_width: count }))
	valid_columns = if count == 0 {
		fixed == Err(ZeroColumnCount) and auto == Err(ZeroMinWidth)
	} else {
		(ListWords.parse_grid_columns(fixed ?? "") == Ok(FixedColumns(count)))
			and (ListWords.parse_grid_columns(auto ?? "") == Ok(AutoFill({ min_width: count })))
	}
	valid_columns
		and [Leading, Center, Trailing].map(ListWords.wrap_align_word) == ["leading", "center", "trailing"]
		and [Leading, Center, Trailing].all(|value| ListWords.parse_wrap_align(ListWords.wrap_align_word(value)) == Ok(value))
		and ListWords.parse_wrap_align("center ") == Err(BadWrapAlign("center "))
		and ["fixed:0", "auto-fill:0", "fixed:+1", "fixed:4294967296", "fixed:", "auto_fill:2", "auto-fill:1:2"]
			.all(|word| ListWords.parse_grid_columns(word) == Err(BadGridColumns(word)))
}

expect [0, 1, 8, 220, 4294967295].all(valid_flow)

valid_scroll = |word| {
	decoded = match word {
		"vertical" => Ok(Vertical)
		"horizontal" => Ok(Horizontal)
		"both" => Ok(Both)
		_ => Err(BadScrollAxis(word))
	}
	ListWords.parse_scroll_axis(word) == decoded
		and [Vertical, Horizontal, Both].all(|axis| ListWords.parse_scroll_axis(ListWords.scroll_axis_word(axis)) == Ok(axis))
}

expect ["vertical", "horizontal", "both", "", "BOTH", "both "].all(valid_scroll)

valid_selected : Str -> Bool
valid_selected = |word| match word {
	"true" => ListWords.selected_word(Selected) == word and ListWords.parse_selected_word(word) == Ok(Selected)
	"false" => ListWords.selected_word(Unselected) == word and ListWords.parse_selected_word(word) == Ok(Unselected)
	_ => ListWords.parse_selected_word(word) == Err(BadSelectionWord(word))
}

valid_column_words : Str, U32 -> Bool
valid_column_words = |heading, width| {
	first : ListWords.Column
	first = { key: "name", heading, width, min_width: 0, max_width: AtMost(20), align: Center, resize: Locked, sort: Sortable }
	second = { ..first, key: "café", min_width: 40, max_width: AtMost(20), align: Trailing, resize: Resizable, sort: Unsortable }
	third = { ..first, key: "cafe\u(0301)", min_width: 25, max_width: Unbounded, align: Leading }
	items = [first, second, third]
	expected = [
		{ ..first, width: U32.min(U32.max(width, 1), 20), min_width: 1 },
		{ ..second, width: 40, max_width: AtMost(40) },
		{ ..third, width: U32.max(width, 25) },
	]
	word = ListWords.columns_word(Columns(items)) ?? ""
	ListWords.parse_columns(word) == Ok(Columns(expected))
		and ListWords.columns_word(OneColumn) == Ok("one")
		and ListWords.parse_columns("one") == Ok(OneColumn)
		and ListWords.columns_word(Columns([])) == Err(EmptyColumns)
		and ListWords.columns_word(Columns([first, first])) == Err(DuplicateColumnKey("name"))
		and ["", "two\tfields", "two\nlines", "two\rlines", "control\u(0085)"].all(
			|key| ListWords.columns_word(Columns([{ ..first, key }])) == Err(InvalidColumnKey(key)),
		)
		and ListWords.remember_word(Remember("")) == Err(EmptyRememberName)
		and ListWords.parse_columns("many\na\t10\t1\tunbounded\tleading\tresizable\tsortable\tbad\\q") == Err(BadColumns)
}

expect valid_column_words("⋆\t\r\n\\", 21)

valid_sort_words : Str -> Bool
valid_sort_words = |key| {
	ascending = "ascending ${key}"
	descending = "descending ${key}"
	round_trip = if key.is_empty() or key.contains("\n") {
		ListWords.parse_sort_event(ascending) == Err(BadSortEvent(ascending))
			and ListWords.parse_sort_event(descending) == Err(BadSortEvent(descending))
	} else {
		ListWords.sort_word(Ascending(key)) == "ascending:${key}"
			and ListWords.sort_word(Descending(key)) == "descending:${key}"
			and ListWords.parse_sort_event(ListWords.sort_word(Ascending(key)).replace_first(":", " ")) == Ok(Ascending(key))
			and ListWords.parse_sort_event(ListWords.sort_word(Descending(key)).replace_first(":", " ")) == Ok(Descending(key))
	}
	round_trip and ListWords.sort_word(Unsorted) == "none"
		and ["", "none", "ascending ", "descending ", "decending name", "ascending:city", "ascending two\nlines"].all(
			|bad| ListWords.parse_sort_event(bad) == Err(BadSortEvent(bad)),
		)
}

expect ["", "city", "work: city?", " company ", "two\nlines", "e\u(0301)"].all(valid_sort_words)

valid_ranges : List({ start : U8, count : U8 }) -> Bool
valid_ranges = |sample| {
	runs = sample.map(|run| { start: run.start.to_u64(), count: run.count.to_u64() })
	last = runs.fold(0, |most, run| U64.max(most, run.start + run.count))
	odd = runs.keep_if(|{ start, .. }| start % 2 == 1)
	even = runs.keep_if(|{ start, .. }| start % 2 == 0)
	each = [Replaced(runs), Changed({ added: odd, removed: even })].all(
		|change| {
			word = ListWords.row_ranges_word({ total: 300, change })
			short = ListWords.row_ranges_word({ total: U64.max(last, 1) - 1, change })
			if runs.is_empty() and change != Replaced([]) {
				ListWords.parse_row_ranges(word).is_err()
			} else {
				ListWords.parse_row_ranges(word) == Ok({ total: 300, change })
					and (runs.is_empty() or ListWords.parse_row_ranges(short).is_err())
			}
		},
	)
	each and ["", "replaced", "replaced x", "changed 3", "replaced 3\n", "3\n0 1", "added 3\n0 1", "changed 3\n0 1", "changed 3\nreplaced 0 1", "replaced 3\nadded 0 1", "replaced 3\n0 0", "changed 3\nremoved 0", "changed 3\nadded 0 1\n", "replaced x\n0 1", "replaced 3\n3 1"].all(
		|bad| ListWords.parse_row_ranges(bad) == Err(BadRowRanges(bad)),
	)
}

## Each gesture of a `table_list` reads back as it was written, and a text in
## any other form is refused.
valid_gestures : U64, U64, U64 -> Bool
valid_gestures = |number, order, place| {
	by = place.to_i64_wrap()
	[Only(place), Toggle(place), ToggleAlone(place), ToggleFocus, Extend(place), Drag({ from: place, to: number }), Drag({ from: number, to: place }), Everything, Nothing, Step({ by, extend: Bool.False }), Step({ by: 0 - by, extend: Bool.True }), Activate(Focus), Activate(At(place))].all(
		|gesture| ListWords.parse_gesture(ListWords.gesture_word({ number, order, gesture })) == Ok({ number, order, gesture }),
	)
}

expect valid_gestures(1, 0, 0) and valid_gestures(U64.highest, 7, 99_999)

expect ["", "1", "1 2", "1 2 only", "1 2 only x", "1 2 only 03", "1 2 only 3 4", "1 2 drag 3", "1 2 drag 3 04", "1 2 everything 3", "1 2 step", "1 2 step +1", "-1 2 only 3", "1  2 only 3", "1 2 Only 3"].all(
	|bad| ListWords.parse_gesture(bad) == Err(BadGesture(bad)),
)

valid_select_change : Str -> Bool
valid_select_change = |word| {
	expected = match word {
		"replaced" => Ok(Replaced)
		"added" => Ok(Added)
		"removed" => Ok(Removed)
		_ => Err(BadSelectChange(word))
	}
	ListWords.parse_select_change(word) == expected
		and ListWords.selection_mode_word(One) == "one"
		and ListWords.selection_mode_word(Many({})) == "many"
}

valid_editing_mode : Str -> Bool
valid_editing_mode = |word| {
	expected = match word {
		"editable" => Ok(Editable)
		"locked" => Ok(Locked)
		_ => Err(BadEditingMode(word))
	}
	ListWords.editing_mode_word(Editable) == "editable" and ListWords.editing_mode_word(Locked) == "locked" and
		[Editable, Locked].all(|mode| ListWords.parse_editing_mode(ListWords.editing_mode_word(mode)) == Ok(mode)) and
			ListWords.parse_editing_mode(word) == expected
}

valid_kind_words : Str -> Bool
valid_kind_words = |word| {
	kind = match word {
		"item" => Ok(Item)
		"section" => Ok(SectionHeader)
		_ => Err(BadRowKind(word))
	}
	policy = match word {
		"auto" => Ok(Auto)
		"floating" => Ok(Floating)
		"scrolling" => Ok(Scrolling)
		_ => Err(BadSectionHeaders(word))
	}
	round_trips = [Item, SectionHeader].all(|row_kind| ListWords.parse_row_kind(ListWords.row_kind_word(row_kind)) == Ok(row_kind)) and
		[Auto, Floating, Scrolling].all(|section_headers| ListWords.parse_section_headers(ListWords.section_headers_word(section_headers)) == Ok(section_headers))
	round_trips and ListWords.parse_row_kind(word) == kind and ListWords.parse_section_headers(word) == policy
}

valid_tile : ListWords.TileSize -> Bool
valid_tile = |size| {
	word = "${size.width.to_str()} ${size.height.to_str()}"
	if size.width == 0 or size.height == 0 {
		ListWords.tile_size_word(size) == Err(ZeroTileDimension) and ListWords.parse_tile_size(word) == Err(BadTileSize(word))
	} else {
		ListWords.tile_size_word(size) == Ok(word) and ListWords.parse_tile_size(word) == Ok(size)
	}
}

expect [0, 1, 64, 4294967295].all(|width| [0, 1, 72, 4294967295].all(|height| valid_tile({ width, height })))
expect ["", "12", "0 1", "1 0", "2 -3", "-1 2", "+4 3", "1 2 3", "1.0 2", "1  2", " 1 2", "1 2 ", "1\t2", "4294967296 1", "1 4294967296"].all(|word| ListWords.parse_tile_size(word) == Err(BadTileSize(word)))

valid_disclosure : Str -> Bool
valid_disclosure = |word| {
	state = match word {
		"leaf" => ListWords.disclosure_word(Leaf) == word and ListWords.parse_disclosure(word) == Ok(Leaf)
		"collapsed" => ListWords.disclosure_word(Collapsed) == word and ListWords.parse_disclosure(word) == Ok(Collapsed)
		"expanded" => ListWords.disclosure_word(Expanded) == word and ListWords.parse_disclosure(word) == Ok(Expanded)
		_ => ListWords.parse_disclosure(word) == Err(BadDisclosure(word))
	}
	request = match word {
		"expand" => ListWords.disclose_word(Expand) == word and ListWords.parse_disclose(word) == Ok(Expand)
		"collapse" => ListWords.disclose_word(Collapse) == word and ListWords.parse_disclose(word) == Ok(Collapse)
		_ => ListWords.parse_disclose(word) == Err(BadDiscloseEvent(word))
	}
	state and request
}

expect ["leaf", "collapsed", "expanded", "expand", "collapse", "expanded ", "Expand", ""].all(valid_disclosure)
