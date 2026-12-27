## A person's own colours: a short list in the order that they gave it, with
## the steps that Undo takes back and the text that keeps it between launches.
Palette := [].{

	## A colour is `0xRRGGBB`.
	Color : { name : Str, rgb : U32 }

	Colors : List({ key : U64, row : Color })

	## A palette stays short enough to look at, and each change writes all of it.
	most : U64
	most = 24

	starting : Colors
	starting = [
		{ key: 1, row: { name: "Harbour", rgb: 0x1F5F8B } },
		{ key: 2, row: { name: "Sand", rgb: 0xE8D5B0 } },
		{ key: 3, row: { name: "Signal", rgb: 0xD9480F } },
	]

	## Put a colour like another one after the last, and answer its key.
	added : Colors, U32 -> { colors : Colors, key : U64 }
	added = |colors, rgb| {
		key = colors.fold(0.U64, |largest, held| largest.max(held.key)) + 1
		{ colors: colors.append({ key, row: { name: "Colour ${key.to_str()}", rgb } }), key }
	}

	## A name is one line, and a blank one changes nothing.
	renamed : Colors, U64, Str -> Colors
	renamed = |colors, key, typed| {
		name = Str.join_with(typed.split_on("\n"), " ").trim()
		if (name.is_empty()) colors else colors.map(|held| if (held.key == key) { ..held, row: { ..held.row, name } } else held)
	}

	recoloured : Colors, U64, U32 -> Colors
	recoloured = |colors, key, rgb| colors.map(|held| if (held.key == key) { ..held, row: { ..held.row, rgb } } else held)

	## What the app read, and the lines that it can't show: those that are no
	## colour, such as one of a later version, and those that are too many.
	Kept : { colors : Colors, others : List(Str) }

	## One line for each colour: six digits, a space and the name. The other lines
	## go back as they were, so that a change never loses them.
	to_text : Kept -> Str
	to_text = |{ colors, others }| Str.join_with(colors.map(|{ row, .. }| "${hex(row.rgb)} ${row.name}").concat(others), "\n")

	from_text : Str -> Kept
	from_text = |text| text.split_on("\n").drop_if(Str.is_empty).fold(
		{ colors: [], others: [] },
		|{ colors, others }, line| match parse_line(line) {
			Ok(row) if colors.len() < Palette.most => { colors: colors.append({ key: colors.len() + 1, row }), others }
			_ => { colors, others: others.append(line) }
		},
	)

	## "#1F5F8B", as other design tools write it.
	web : U32 -> Str
	web = |rgb| "#${hex(rgb)}"

	## How far apart two colours are in brightness, from 1 to 21, as the Web
	## Content Accessibility Guidelines count it.
	contrast : U32, U32 -> F64
	contrast = |one, other| {
		(a, b) = (luminance(one), luminance(other))
		(a.max(b) + 0.05) / (a.min(b) + 0.05)
	}

	## What a contrast is enough for, by the same guidelines.
	verdict : F64 -> Str
	verdict = |ratio| if (ratio >= 4.5) "Readable as text" else if (ratio >= 3) "For large text and symbols" else "Too faint for text"

	## A ratio with one digit, cut off and not rounded, so that 4.49 isn't 4.5.
	ratio_text : F64 -> Str
	ratio_text = |ratio| {
		tenths = (ratio * 10).to_u64_wrap()
		"${(tenths // 10).to_str()}.${(tenths % 10).to_str()}"
	}

	## What a step changed, for the Edit menu, and the colours before it.
	Step : { what : Str, key : U64, colors : Colors }

	## The steps that can be taken back, and those that can be made again. While a
	## person drags in the colour panel, each colour belongs to the same step.
	History := { undo : List(Step), redo : List(Step), is_picking : Bool }.{
		is_eq : _

		none : History
		none = { undo: [], redo: [], is_picking: Bool.False }

		## Keep the colours as they were before a step.
		add : History, Step -> History
		add = |{ undo, is_picking, .. }, step| {
			goes_on = is_picking and undo.last().map_ok(|{ what, key, .. }| what == step.what and key == step.key) ?? Bool.False
			{ undo: if (goes_on) undo else undo.append(step).take_last(50), redo: [], is_picking: step.what == "Change Colour" }
		}

		## The next colour is a step of its own.
		settled : History -> History
		settled = |history| { ..history, is_picking: Bool.False }

		## Answer the colours as they were, and which one the step was about.
		undone : History, Colors -> Try({ history : History, colors : Colors, key : U64 }, [Nothing])
		undone = |{ undo, redo, .. }, now| {
			step = undo.last() ? |_| Nothing
			Ok({ history: { undo: undo.drop_last(1), redo: redo.append({ ..step, colors: now }), is_picking: Bool.False }, colors: step.colors, key: step.key })
		}

		redone : History, Colors -> Try({ history : History, colors : Colors, key : U64 }, [Nothing])
		redone = |{ undo, redo, .. }, now| {
			step = redo.last() ? |_| Nothing
			Ok({ history: { undo: undo.append({ ..step, colors: now }), redo: redo.drop_last(1), is_picking: Bool.False }, colors: step.colors, key: step.key })
		}
	}
}

parse_line : Str -> Try(Palette.Color, [NoColor])
parse_line = |line| {
	{ before, after } = line.split_first(" ") ? |_| NoColor
	rgb = parse_hex(before)?
	if (after.trim().is_empty()) Err(NoColor) else Ok({ name: after, rgb })
}

hex : U32 -> Str
hex = |rgb| {
	digit = |shift| {
		value = ((rgb // shift) % 16).to_u8_wrap()
		if (value < 10) '0' + value else 'A' + value - 10
	}
	Str.from_utf8([digit(0x100000), digit(0x10000), digit(0x1000), digit(0x100), digit(0x10), digit(1)]) ?? ""
}

parse_hex : Str -> Try(U32, [NoColor])
parse_hex = |text| {
	bytes = text.to_utf8()
	if bytes.len() != 6 {
		return Err(NoColor)
	}
	var $value = 0.U32
	for byte in bytes {
		digit = if (byte >= '0' and byte <= '9') byte - '0' else if (byte >= 'A' and byte <= 'F') byte - 'A' + 10 else return Err(NoColor)
		$value = $value * 16 + digit.to_u32()
	}
	Ok($value)
}

## The light of a colour in sRGB, from 0 for black to 1 for white.
luminance : U32 -> F64
luminance = |rgb| {
	light = |shift| {
		part = ((rgb // shift) % 256).to_f64() / 255
		if (part <= 0.04045) part / 12.92 else ((part + 0.055) / 1.055).pow(2.4)
	}
	0.2126 * light(0x10000) + 0.7152 * light(0x100) + 0.0722 * light(1)
}

## Keeping a palette and reading it again gives the same one.
expect Palette.from_text(Palette.to_text({ colors: Palette.starting, others: [] })) == { colors: Palette.starting, others: [] }

expect Palette.from_text("") == { colors: [], others: [] }

## A line that is no colour is not shown, and is kept.
expect {
	kept = Palette.from_text("1F5F8B Deep sea\nzz\n12345 Short\nD9480F \n000000 Ink")
	kept.colors.map(|{ row, .. }| row) == [{ name: "Deep sea", rgb: 0x1F5F8B }, { name: "Ink", rgb: 0 }] and kept.others == ["zz", "12345 Short", "D9480F "]
}

## So are the colours that are too many.
expect {
	text = Str.join_with(List.repeat("000000 Ink", 30), "\n")
	kept = Palette.from_text(text)
	kept.colors.len() == Palette.most and kept.others.len() == 6 and Palette.to_text(kept) == text
}

expect {
	{ colors, key } = Palette.added(Palette.starting, 0xFFFFFF)
	key == 4 and Palette.renamed(colors, 4, " Sea\nfoam ").last() == Ok({ key: 4, row: { name: "Sea foam", rgb: 0xFFFFFF } }) and Palette.renamed(colors, 4, "  ") == colors
}

expect Palette.web(0x01ABEF) == "#01ABEF"

expect Palette.ratio_text(Palette.contrast(0, 0xFFFFFF)) == "21.0" and Palette.ratio_text(Palette.contrast(0x808080, 0x808080)) == "1.0"

expect Palette.verdict(Palette.contrast(0x767676, 0xFFFFFF)) == "Readable as text" and Palette.verdict(Palette.contrast(0x777777, 0xFFFFFF)) == "For large text and symbols"

## Undo takes back all colours of one drag at once, and Redo makes them again.
## Colours that a person picked one after the other are steps of their own.
expect {
	recolour = |{ history, colors }, rgb| { history: history.add({ what: "Change Colour", key: 1, colors }), colors: Palette.recoloured(colors, 1, rgb) }
	start = { history: Palette.History.none, colors: Palette.starting }
	taken_back = |at| at.history.undone(at.colors).map_ok(|{ history, colors, .. }| { history, colors }) ?? start
	dragged = recolour(recolour(start, 1), 2)
	back = taken_back(dragged)
	picked = recolour({ ..dragged, history: dragged.history.settled() }, 3)
	back.colors == Palette.starting and back.history.undone(back.colors).is_err() and back.history.redone(back.colors).map_ok(|{ colors, .. }| colors) == Ok(dragged.colors) and taken_back(picked).colors == dragged.colors
}
