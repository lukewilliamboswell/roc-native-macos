## Translate native control attributes and events at the edge of the page.
UiWords :: [].{

	## Progress when the total amount of work may be unknown.
	Progress : [Idle, Indeterminate, Determinate({ completed : U64, total : U64 })]

	## Short text beside the app's Dock icon, or no badge.
	DockBadge : [NoBadge, Badge(Str)]

	## Clear an empty badge and keep the literal label separate from the wire prefix.
	dock_badge_word : DockBadge -> [Absent, Word(Str)]
	dock_badge_word = |badge| match badge {
		NoBadge => Absent
		Badge(text) => {
			label = text.replace_each("\u(0000)", "")
			if (label.is_empty()) Absent else Word("text:${label}")
		}
	}

	## Keep the numerator within the range and use a nonzero denominator.
	dock_progress_word : Progress -> Str
	dock_progress_word = |progress| match progress {
		Idle => "idle"
		Indeterminate => "indeterminate"
		Determinate({ completed, total }) => {
			if (total == 0) "determinate 0 1" else "determinate ${completed.min(total).to_str()} ${total.to_str()}"
		}
	}

	## Decode only the Dock progress wire grammar, with ASCII decimal counts.
	parse_dock_progress_word : Str -> Try(Progress, [BadProgressWord(Str)])
	parse_dock_progress_word = |word| match word.split_on(" ") {
		["idle"] => Ok(Idle)
		["indeterminate"] => Ok(Indeterminate)
		["determinate", c, t] if decimal_word(c) and decimal_word(t) => {
			completed = U64.from_str(c) ? |_| BadProgressWord(word)
			total = U64.from_str(t) ? |_| BadProgressWord(word)
			if (total > 0 and completed <= total) Ok(Determinate({ completed, total })) else Err(BadProgressWord(word))
		}
		_ => Err(BadProgressWord(word))
	}

	decimal_word : Str -> Bool
	decimal_word = |word| !word.is_empty() and word.to_utf8().all(|byte| byte >= '0' and byte <= '9')

	## Alert styles choose the native icon and emphasis.
	AlertStyle : [Informational, Warning, Critical]

	## Cancel is the Escape action. Destructive adds AppKit's destructive emphasis.
	AlertButtonRole : [Normal, Cancel, Destructive]

	## The style attribute on a mounted alert.
	alert_style_word : AlertStyle -> Str
	alert_style_word = |style| match style {
		Informational => "informational"
		Warning => "warning"
		Critical => "critical"
	}

	## Read a style word without treating an unknown style as informational.
	alert_style : Str -> Try(AlertStyle, [UnknownAlertStyle(Str)])
	alert_style = |word| match word {
		"informational" => Ok(Informational)
		"warning" => Ok(Warning)
		"critical" => Ok(Critical)
		_ => Err(UnknownAlertStyle(word))
	}

	## The role attribute on one alert button.
	alert_role_word : AlertButtonRole -> Str
	alert_role_word = |role| match role {
		Normal => "normal"
		Cancel => "cancel"
		Destructive => "destructive"
	}

	## Read a button role, retaining the word if the host cannot recognise it.
	alert_role : Str -> Try(AlertButtonRole, [UnknownAlertRole(Str)])
	alert_role = |word| match word {
		"normal" => Ok(Normal)
		"cancel" => Ok(Cancel)
		"destructive" => Ok(Destructive)
		_ => Err(UnknownAlertRole(word))
	}

	## An alert must have an answer, and at most one Escape action.
	validate_alert_roles : List(AlertButtonRole) -> Try({}, [EmptyButtons, TooManyButtons(U64), MultipleCancelButtons])
	validate_alert_roles = |roles| {
		if roles.is_empty() {
			return Err(EmptyButtons)
		}
		if roles.len() > 3 {
			return Err(TooManyButtons(roles.len()))
		}
		if roles.keep_if(|role| role == Cancel).len() > 1 {
			return Err(MultipleCancelButtons)
		}
		Ok({})
	}

	## The bold and italic traits requested from a packaged font file.
	FontFace : [Regular, Bold, Italic, BoldItalic]

	## The font file inside assets/ and the family and face it must contain.
	PackagedFontProps := {
		asset : Str,
		family : Str,
		face : FontFace ?? Regular,
	}.{
		is_eq : _
	}

	## Encode a face and its asset and family, one per line.
	encode_packaged_font : PackagedFontProps -> Try(Str, [EmptyAsset, EmptyFamily, InvalidFontFieldCharacter, PathTraversal])
	encode_packaged_font = |props| {
		validate_font_fields(props.asset, props.family)?
		word = match props.face {
			Regular => "regular"
			Bold => "bold"
			Italic => "italic"
			BoldItalic => "bold-italic"
		}
		Ok("${word}\n${props.asset}\n${props.family}")
	}

	## Read the attribute, retaining the source text of malformed values.
	decode_packaged_font : Str -> Try(PackagedFontProps, [MalformedFontAttr(Str), UnknownFontFace(Str)])
	decode_packaged_font = |value| match value.split_on("\n") {
		[word, asset, family] => {
			face = match word {
				"regular" => Regular
				"bold" => Bold
				"italic" => Italic
				"bold-italic" => BoldItalic
				_ => return Err(UnknownFontFace(word))
			}
			props = PackagedFontProps.{ asset, family, face }
			validate_font_fields(asset, family) ? |_| MalformedFontAttr(value)
			Ok(props)
		}
		_ => Err(MalformedFontAttr(value))
	}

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

	## Six lowercase hexadecimal digits; a value above 0xffffff keeps its low 24 bits.
	hex6 : U32 -> Str
	hex6 = |value| {
		alphabet = "0123456789abcdef".to_utf8()
		nibbles = [0x100000.U32, 0x10000, 0x1000, 0x100, 0x10, 1].map(|place| ((value // place) % 16).to_u64())
		Str.from_utf8(nibbles.map(|n| alphabet.get(n) ?? '0')) ?? crash "UiWords.hex6: hex digits are UTF-8"
	}

	## Six ASCII hexadecimal digits (either case) give an alpha-free sRGB colour.
	parse_hex6 : Str -> Try(U32, [InvalidHex6(Str)])
	parse_hex6 = |word| {
		bytes = word.to_utf8()
		if bytes.len() != 6 {
			return Err(InvalidHex6(word))
		}
		var $rgb = 0.U32
		for byte in bytes {
			digit = match byte {
				b if b >= '0' and b <= '9' => b - '0'
				b if b >= 'a' and b <= 'f' => b - 'a' + 10
				b if b >= 'A' and b <= 'F' => b - 'A' + 10
				_ => return Err(InvalidHex6(word))
			}
			$rgb = $rgb * 16 + digit.to_u32()
		}
		Ok($rgb)
	}
}

validate_font_fields : Str, Str -> Try({}, [EmptyAsset, EmptyFamily, InvalidFontFieldCharacter, PathTraversal])
validate_font_fields = |asset, family| {
	if asset.is_empty() {
		return Err(EmptyAsset)
	}
	if family.is_empty() {
		return Err(EmptyFamily)
	}
	if invalid_font_field(asset) or invalid_font_field(family) {
		return Err(InvalidFontFieldCharacter)
	}
	if asset.split_on("/").contains("..") {
		return Err(PathTraversal)
	}
	Ok({})
}

invalid_font_field : Str -> Bool
invalid_font_field = |value| value.to_utf8().any(|byte| byte == 0 or byte == 10 or byte == 13)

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

## Every alert style has one exact spelling on the wire.
expect [Informational, Warning, Critical].all(|style| UiWords.alert_style(UiWords.alert_style_word(style)) == Ok(style))
	and UiWords.alert_style("Warning") == Err(UnknownAlertStyle("Warning"))

## Only a button with role Cancel answers Escape.
expect [Normal, Cancel, Destructive].all(|role| UiWords.alert_role(UiWords.alert_role_word(role)) == Ok(role))
	and UiWords.alert_role("default") == Err(UnknownAlertRole("default"))

## Invalid counts take precedence over duplicate cancellation roles.
expect UiWords.validate_alert_roles([Normal]) == Ok({})
	and UiWords.validate_alert_roles([]) == Err(EmptyButtons)
	and UiWords.validate_alert_roles([Normal, Cancel, Destructive, Cancel]) == Err(TooManyButtons(4))
	and UiWords.validate_alert_roles([Cancel, Cancel]) == Err(MultipleCancelButtons)

## Parse black, white and mixed-case sRGB colours, and write only the low 24 bits.
expect UiWords.parse_hex6("000000") == Ok(0)
	and UiWords.parse_hex6("FFFFFF") == Ok(0xffffff)
	and UiWords.parse_hex6("12aBeF") == Ok(0x12abef)
	and UiWords.hex6(0xff12abef) == "12abef"

## Refuse prefixes, wrong lengths, signs, spaces, non-hex ASCII and non-ASCII digits.
expect ["", "+12345", "12345", "1234567", "#ff9500", "0xff00", "ab cd0", "00gg00", "０012"].all(|word|
	UiWords.parse_hex6(word) == Err(InvalidHex6(word)))

## An empty or NUL-only label clears the badge. Literal text keeps its prefix.
expect UiWords.dock_badge_word(NoBadge) == Absent
	and UiWords.dock_badge_word(Badge("")) == Absent
	and UiWords.dock_badge_word(Badge("\u(0000)")) == Absent
	and UiWords.dock_badge_word(Badge("none")) == Word("text:none")
	and UiWords.dock_badge_word(Badge("🍵\u(0000)茶")) == Word("text:🍵茶")

## A zero total gives an empty bar, and completing too much gives a full bar.
expect UiWords.dock_progress_word(Determinate({ completed: 50, total: 0 })) == "determinate 0 1"
	and UiWords.dock_progress_word(Determinate({ completed: 50, total: 40 })) == "determinate 40 40"
	and UiWords.parse_dock_progress_word("determinate 0 18446744073709551615") == Ok(Determinate({ completed: 0, total: 18446744073709551615 }))

## Invalid formatting, out-of-range pairs and overflowing counts name the rejected word.
expect ["Idle", "busy", "indeterminate ", "determinate 0 0", "determinate 3 1", "determinate  0 1", "determinate +0 1", "determinate 0 18446744073709551616"].all(
	|word| UiWords.parse_dock_progress_word(word) == Err(BadProgressWord(word)),
)

## A declared path and family survive the wire unchanged for every face.
expect [Regular, Bold, Italic, BoldItalic].all(
	|face| {
		props = UiWords.PackagedFontProps.{ asset: "fonts/Plex.ttf", family: "IBM Plex Mono", face }
		match UiWords.encode_packaged_font(props) {
			Ok(value) => UiWords.decode_packaged_font(value) == Ok(props)
			Err(_) => Bool.False
		}
	},
)

## Decode preserves the error details for malformed values and unknown faces.
expect UiWords.decode_packaged_font("medium\nPlex.ttf\nIBM Plex Mono") == Err(UnknownFontFace("medium"))
	and UiWords.decode_packaged_font("regular\nPlex.ttf") == Err(MalformedFontAttr("regular\nPlex.ttf"))
	and UiWords.decode_packaged_font("regular\n../Plex.ttf\nIBM Plex Mono") == Err(MalformedFontAttr("regular\n../Plex.ttf\nIBM Plex Mono"))
