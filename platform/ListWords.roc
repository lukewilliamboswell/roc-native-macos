import Engine

## Window values shared by list builders and their event handlers.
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
}

decimal : Str -> Bool
decimal = |word| !word.is_empty() and word.to_utf8().all(|byte| byte >= '0' and byte <= '9')

expect ListWords.window_of("40 120") == Ok({ start: 40, count: 120 })
expect ListWords.window_of(ListWords.window_word({ start: 18446744073709551615, count: 18446744073709551615 })) == Ok({ start: 18446744073709551615, count: 18446744073709551615 })
expect ["", "40", "40 0", "-1 10", "40 12 0", " 40 12", "+40 12", "40 1_2", "40 １２", "18446744073709551616 1"].all(|word| ListWords.window_of(word) == Err(BadWindow))
