## The host sees labels and positions. Only the page knows the keys.
UiWords :: [].{

	## Keep the value an app stores separate from the words it shows.
	Choice : { key : Str, label : Str }

	## A repeated key selects the first matching choice.
	choice_index : List(Choice), Str -> [Index(U64), NotFound]
	choice_index = |items, key| {
		var $index = 0
		for item in items {
			if item.key == key {
				return Index($index)
			}
			$index = $index + 1
		}
		NotFound
	}

	## Resolve a zero-based selection against the original list.
	choice_key_at : List(Choice), U64 -> Try(Str, [IndexOutOfBounds({ index : U64, count : U64 })])
	choice_key_at = |items, index| match items.get(index) {
		Ok(item) => Ok(item.key)
		Err(_) => Err(IndexOutOfBounds({ index, count: items.len() }))
	}

	## A missing selection has its own word, leaving zero for the first item.
	choice_value_word : List(Choice), Str -> Str
	choice_value_word = |items, key| match choice_index(items, key) {
		Index(index) => index.to_str()
		NotFound => "none"
	}

	## Each label takes one line. The caller omits the attribute for no items
	## so an empty string can still represent a single blank label.
	choice_labels_word : List(Choice) -> Str
	choice_labels_word = |items|
		Str.join_with(items.map(|item| single_line(item.label)), "\n")

	## A combo box offers nonempty suggestions, each on its own line.
	## An empty word clears the native menu.
	lines : List(Str) -> Str
	lines = |suggestions| Str.join_with(suggestions.drop_if(Str.is_empty).map(single_line), "\n")

	## Read an ASCII decimal index from a selection event.
	choice_key : List(Choice), Str -> Try(Str, [BadChoiceIndex])
	choice_key = |items, word| {
		if !digits(word) {
			return Err(BadChoiceIndex)
		}
		index = U64.from_str(word) ? |_| BadChoiceIndex
		choice_key_at(items, index).map_err(|_| BadChoiceIndex)
	}

	## Native whole-number events carry signed decimal digits.
	parse_whole_number : Str -> Try(I64, [InvalidWholeNumber(Str)])
	parse_whole_number = |word| {
		if !digits(word.drop_prefix("-")) {
			return Err(InvalidWholeNumber(word))
		}
		I64.from_str(word).map_err(|_| InvalidWholeNumber(word))
	}
}

single_line : Str -> Str
single_line = |text| text.replace_each("\n", " ").replace_each("\r", " ")

digits : Str -> Bool
digits = |word| !word.is_empty() and word.to_utf8().all(|c| c >= '0' and c <= '9')

## An empty control has no selectable index.
expect UiWords.choice_value_word([], "") == "none" and UiWords.choice_key_at([], 0) == Err(IndexOutOfBounds({ index: 0, count: 0 }))

## Duplicate keys select the first item. Duplicate titles keep their own keys.
expect {
	items = [{ key: "one", label: "Same" }, { key: "two", label: "Same" }, { key: "one", label: "Last" }]
	UiWords.choice_index(items, "one") == Index(0)
		and UiWords.choice_value_word(items, "two") == "1"
		and UiWords.choice_value_word(items, "Same") == "none"
		and UiWords.choice_labels_word(items) == "Same\nSame\nLast"
		and UiWords.choice_key(items, "1") == Ok("two")
		and UiWords.choice_key_at(items, 3) == Err(IndexOutOfBounds({ index: 3, count: 3 }))
}

## Newlines inside a label do not introduce extra items.
expect UiWords.choice_labels_word([{ key: "x", label: "a\nb\rc" }, { key: "y", label: "" }]) == "a b c\n"

## A selection event must name an available index.
expect ["", "none", "1", "-0", "+0", "0_0", "1.0", "18446744073709551616"].all(|word|
	UiWords.choice_key([{ key: "", label: "" }], word) == Err(BadChoiceIndex))

## Both ends of the signed range survive the round trip.
expect [-9223372036854775808, -1, 0, 1, 9223372036854775807].all(|n| UiWords.parse_whole_number(n.to_str()) == Ok(n))

## Refuse overflow, separators, non-decimal digits and fractional text.
expect ["", "-", "--1", "+1", " 3", "1_2", "0xff", "１２", "nan", "1.5", "9223372036854775808", "-9223372036854775809"].all(|word|
	UiWords.parse_whole_number(word) == Err(InvalidWholeNumber(word)))

## Empty suggestions do not create blank lines or trailing separators.
expect UiWords.lines([]) == "" and UiWords.lines(["", ""]) == "" and UiWords.lines(["", "Paris", "", "Oslo", ""]) == "Paris\nOslo"

## Suggestions keep their order, duplicates and spaces. Each CR or LF becomes one space.
expect UiWords.lines(["North\nBeach", "City\r\nCentre", "東京", "東京", " "]) == "North Beach\nCity  Centre\n東京\n東京\n "
