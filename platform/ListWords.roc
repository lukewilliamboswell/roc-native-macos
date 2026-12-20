import Engine

## Wire values for collection builders and their event handlers.
ListWords :: [].{

	## Initial window for a table list before its viewport is measured.
	first_window : Engine.Window
	first_window = { start: 0, count: 100 }

	## Encode a window request as two unsigned decimal numbers.
	window_word : Engine.Window -> Str
	window_word = |{ start, count }| "${start.to_str()} ${count.to_str()}"

	## Read exactly two unsigned decimal numbers with a positive count.
	window_of : Str -> Try(Engine.Window, [BadWindow])
	window_of = |word| {
		if word.count_utf8_bytes() > 41 {
			return Err(BadWindow)
		}
		match Str.split_on(word, " ") {
			[start, count] if decimal(start) and decimal(count) =>
				match (U64.from_str(start), U64.from_str(count)) {
					(Ok(s), Ok(c)) if c > 0 => Ok({ start: s, count: c })
					_ => Err(BadWindow)
				}
			_ => Err(BadWindow)
		}
	}

	## A split arranges its panes across the window or from top to bottom.
	split_axis_word : [SideBySide, Stacked] -> Str
	split_axis_word = |axis| match axis {
		SideBySide => "side-by-side"
		Stacked => "stacked"
	}

	## Encode the native divider style.
	split_divider_word : [Thin, Thick, PaneSplitter] -> Str
	split_divider_word = |divider| match divider {
		Thin => "thin"
		Thick => "thick"
		PaneSplitter => "pane-splitter"
	}

	## The same word travels in the collapsed attribute and the collapse event.
	split_collapse_word : [Expanded, FirstCollapsed, SecondCollapsed] -> Str
	split_collapse_word = |collapsed| match collapsed {
		Expanded => "expanded"
		FirstCollapsed => "first"
		SecondCollapsed => "second"
	}

	## Refuse an unknown word and retain it for the diagnostic.
	parse_split_collapse : Str -> Try([Expanded, FirstCollapsed, SecondCollapsed], [BadSplitCollapse(Str)])
	parse_split_collapse = |word| match word {
		"expanded" => Ok(Expanded)
		"first" => Ok(FirstCollapsed)
		"second" => Ok(SecondCollapsed)
		_ => Err(BadSplitCollapse(word))
	}

	## Encode a cell's placement within its column.
	column_placement_word : [Leading, Center, Trailing, Fill] -> Str
	column_placement_word = |placement| match placement {
		Leading => "leading"
		Center => "center"
		Trailing => "trailing"
		Fill => "fill"
	}

	## Encode a nonempty list of placements, in column order.
	columns_placement_word : List([Leading, Center, Trailing, Fill]) -> Try(Str, [EmptyFormGridColumns])
	columns_placement_word = |columns|
		if (columns.is_empty()) Err(EmptyFormGridColumns) else Ok(Str.join_with(columns.map(column_placement_word), " "))

	## Decode the nonempty list of placements, rejecting unknown words.
	parse_columns_placement : Str -> Try(List([Leading, Center, Trailing, Fill]), [EmptyFormGridColumns, BadColumnPlacement(Str)])
	parse_columns_placement = |word| {
		if word.is_empty() {
			return Err(EmptyFormGridColumns)
		}
		var $columns = []
		for part in Str.split_on(word, " ") {
			placement = match part {
				"leading" => Leading
				"center" => Center
				"trailing" => Trailing
				"fill" => Fill
				_ => return Err(BadColumnPlacement(part))
			}
			$columns = $columns.append(placement)
		}
		Ok($columns)
	}

	## Encode how text baselines in each row line up.
	baseline_word : [FirstBaseline, LastBaseline, Unaligned] -> Str
	baseline_word = |baseline| match baseline {
		FirstBaseline => "first-baseline"
		LastBaseline => "last-baseline"
		Unaligned => "unaligned"
	}

	## Decode the row's baseline alignment.
	parse_baseline : Str -> Try([FirstBaseline, LastBaseline, Unaligned], [BadGridBaseline(Str)])
	parse_baseline = |word| match word {
		"first-baseline" => Ok(FirstBaseline)
		"last-baseline" => Ok(LastBaseline)
		"unaligned" => Ok(Unaligned)
		_ => Err(BadGridBaseline(word))
	}
}

decimal : Str -> Bool
decimal = |word| !word.is_empty() and word.to_utf8().all(|byte| byte >= '0' and byte <= '9')

expect ListWords.window_of("40 120") == Ok({ start: 40, count: 120 })
expect ListWords.window_of(ListWords.window_word({ start: 18446744073709551615, count: 18446744073709551615 })) == Ok({ start: 18446744073709551615, count: 18446744073709551615 })
expect ["", "40", "40 0", "-1 10", "40 12 0", " 40 12", "+40 12", "40 1_2", "40 １２", "18446744073709551616 1"].all(|word| ListWords.window_of(word) == Err(BadWindow))

## Every event value agrees with the corresponding split attribute.
expect [Expanded, FirstCollapsed, SecondCollapsed].all(|value| ListWords.parse_split_collapse(ListWords.split_collapse_word(value)) == Ok(value))

## An unknown value must never silently expand a pane.
expect ListWords.parse_split_collapse("left") == Err(BadSplitCollapse("left"))
