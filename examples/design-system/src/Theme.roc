import logic.Palette
import pf.Ui

## The looks that the gallery can have. A theme is a value: it holds the props that
## the pages pass to the builders, so a page says what a text is for and the theme
## says how that looks. To add a theme, add its name and its record here.
Theme := {
	## The colours of text on a group, of the lines, and of what a sign says. `raised`
	## is the ground of a panel that stands out, `brand` the one colour of the app’s own, and
	## `board` has the two of a chequered sheet.
	palette : { secondary : Ui.Color, line : Ui.Color, raised : Ui.Color, brand : Ui.Color, brand_bezel : Ui.Color, danger : Ui.Color, symbol : Ui.Color, board : { one : Ui.Color, other : Ui.Color } },

	## The texts, by what they are for.
	type : {
		title : Ui.TextProps,
		summary : Ui.TextProps,
		heading : Ui.TextProps,
		subheading : Ui.TextProps,
		sample : Ui.TextProps,
		name : Ui.TextProps,
		body : Ui.TextProps,
		quiet : Ui.TextProps,
		note : Ui.TextProps,
		said : Ui.TextProps,
		caption : Ui.TextProps,
		number : Ui.TextProps,
		code : Ui.TextProps,
	},

	## The ground of the window, behind its title bar and status bar too.
	window : Ui.WindowBackground,

	## The room between groups, between the parts of a group, between the rows of a
	## form, between rows that are only read, between lines that belong together, and between controls side by side.
	space : { groups : U32, parts : U32, rows : U32, details : U32, lines : U32, controls : U32 },

	## How samples that belong together are held: by AppKit’s group box, or by a box
	## of the theme under their title.
	group : [GroupBox, Panel(Ui.BoxProps)],

	## A framed item, and a word in a frame.
	card : Ui.BoxProps,
	tag : Ui.BoxProps,

	## How a field without a bezel draws its text, and the box that gives it an edge.
	field : { border : Ui.FieldBorder, box : Ui.BoxProps },

	## The size of the controls, the tint of those that show a value, and
	## the tint of the main action and of what is chosen, which have a white title or
	## mark on it. Menus and tokens can leave the accent colour out, and a setting is a
	## switch or a checkbox, because only a checkbox takes a tint.
	control : { size : Ui.ControlSize, tint : Ui.Tint, bezel : Ui.Tint, menu : Ui.Bezel, tokens : Ui.TokenStyle, setting : [Switch, Checkbox] },
}.{

	Name : [System, Studio]

	## In the order of the menu.
	names : List(Name)
	names = [System, Studio]

	named : Name -> Theme
	named = |name| match name {
		System => system
		Studio => studio
	}

	word : Name -> Str
	word = |name| match name {
		System => "System"
		Studio => "Studio"
	}

	from_word : Str -> Try(Name, [UnknownTheme(Str)])
	from_word = |text| names.find_first(|name| Theme.word(name) == text).map_err(|_| UnknownTheme(text))

	## Text in the row of a list is the same in every theme, so that rows cost as
	## little as they can while a person scrolls. It has the system’s colours,
	## because AppKit turns only those white on a selected row.
	in_row : { heading : Ui.TextProps, quiet : Ui.TextProps, caption : Ui.TextProps, code : Ui.TextProps }
	in_row = {
		heading: { style: Headline },
		quiet: { color: SecondaryLabel, squeeze: Yield },
		caption: { style: Caption1 },
		code: { color: SecondaryLabel, design: Monospaced },
	}

	## A sample of a colour, whose edge shows on any ground.
	swatch : Ui.Color -> Ui.BoxProps
	swatch = |fill| { fill: Solid(fill), border: Line({ color: Separator, width: 1 }), radius: 5, padding: Zero }
}

## AppKit’s own look. It follows the accent colour and every setting of the person.
system : Theme
system = {
	palette: { secondary: SecondaryLabel, line: Separator, raised: TextBackground, brand: Purple, brand_bezel: Purple, danger: Red, symbol: Accent, board: { one: ControlBackground, other: UnderPageBackground } },
	type: {
		title: { style: LargeTitle, weight: Bold },
		summary: { color: SecondaryLabel, overflow: Wrap, width: Fill },
		heading: { style: Headline },
		subheading: { style: Title3 },
		sample: { style: Title3 },
		name: { style: Headline },
		body: {},
		quiet: { color: SecondaryLabel },
		note: { style: Callout, color: SecondaryLabel, overflow: Wrap, width: Fill },
		said: { style: Subheadline, color: SecondaryLabel },
		caption: { style: Caption1, color: SecondaryLabel },
		number: { digits: Monospaced },
		code: { style: Caption1, design: Monospaced, color: SecondaryLabel },
	},
	window: Opaque,
	space: { groups: 16, parts: 12, rows: 12, details: 8, lines: 6, controls: 12 },
	group: GroupBox,
	card: { border: Line({ color: Separator, width: 1 }) },
	tag: { radius: 10, padding: Axes({ horizontal: 10, vertical: 3 }), border: Line({ color: Separator, width: 1 }) },
	field: { border: NoBorder({ color: Adaptive({ light: 0x1a3359, dark: 0xbfd9ff }) }), box: { fill: Solid(Adaptive({ light: 0xd6e6ff, dark: 0x1a3359 })), radius: 8, padding: Each({ top: 6, leading: 10, bottom: 6, trailing: 10 }) } },
	control: { size: Regular, tint: Standard, bezel: Standard, menu: Push, tokens: Standard, setting: Switch },
}

## A tool for pictures and sound: dark first, dense, with small text in quiet greys
## so that one bright colour finds the eye.
studio : Theme
studio = {
	quiet = Ui.TextProps.{ style: Subheadline, color: of(studio_shades.secondary) }
	{
		palette: { secondary: of(studio_shades.secondary), line: of(studio_shades.line), raised: of(studio_shades.raised), brand: of(studio_shades.brand), brand_bezel: of(studio_shades.bezel), danger: of(studio_shades.danger), symbol: of(studio_shades.brand), board: { one: of(studio_shades.panel), other: of(studio_shades.raised) } },
		type: {
			title: { style: Title2, weight: Semibold, color: of(studio_shades.label) },
			summary: { ..quiet, overflow: Wrap, width: Fill },
			heading: { style: Subheadline, weight: Semibold, color: of(studio_shades.label) },
			subheading: { style: Headline, color: of(studio_shades.label) },
			sample: { style: Title3, color: of(studio_shades.label) },
			name: { style: Subheadline, weight: Semibold, color: of(studio_shades.label) },
			body: { style: Subheadline, color: of(studio_shades.label) },
			quiet,
			note: { ..quiet, overflow: Wrap, width: Fill },
			said: quiet,
			caption: { style: Caption2, color: of(studio_shades.secondary) },
			number: { style: Subheadline, design: Monospaced, color: of(studio_shades.brand) },
			code: { style: Caption2, design: Monospaced, color: of(studio_shades.secondary) },
		},
		window: Solid(of(studio_shades.ground)),
		space: { groups: 14, parts: 10, rows: 8, details: 6, lines: 5, controls: 8 },
		group: Panel({ fill: Solid(of(studio_shades.panel)), border: Line({ color: of(studio_shades.line), width: 1 }), radius: 6, padding: All(12), width: Fill }),
		card: { fill: Solid(of(studio_shades.raised)), border: Line({ color: of(studio_shades.line), width: 1 }), radius: 4, padding: Axes({ horizontal: 10, vertical: 6 }) },
		tag: { fill: Solid(of(studio_shades.raised)), radius: 4, padding: Axes({ horizontal: 8, vertical: 3 }) },
		field: { border: NoBorder({ color: of(studio_shades.label) }), box: { fill: Solid(of(studio_shades.raised)), border: Line({ color: of(studio_shades.line), width: 1 }), radius: 4, padding: Axes({ horizontal: 8, vertical: 4 }) } },
		control: { size: Small, tint: Tinted(of(studio_shades.brand)), bezel: Tinted(of(studio_shades.bezel)), menu: FlexiblePush, tokens: PlainSquared, setting: Checkbox },
	}
}

## One colour for a light window and one for a dark one.
Shade : { light : U32, dark : U32 }

of : Shade -> Ui.Color
of = |shade| Adaptive(shade)

## The ground of the window, a panel on it and what stands on the panel are three
## clear steps: up from near black in a dark window, and a white panel on grey in a light one.
studio_shades : { ground : Shade, panel : Shade, raised : Shade, line : Shade, label : Shade, secondary : Shade, brand : Shade, bezel : Shade, danger : Shade }
studio_shades = {
	ground: { light: 0xE6E7EB, dark: 0x17171A },
	panel: { light: 0xFCFCFD, dark: 0x232327 },
	raised: { light: 0xEDEEF1, dark: 0x323238 },
	line: { light: 0xCFD0D6, dark: 0x3F3F47 },
	label: { light: 0x1C1C1F, dark: 0xEDEDF0 },
	secondary: { light: 0x55565E, dark: 0xA9A9B2 },
	brand: { light: 0x00756A, dark: 0x2FD6C3 },
	bezel: { light: 0x00756A, dark: 0x0A8074 },
	danger: { light: 0xC4281C, dark: 0xFF7369 },
}

## Whether every text can be read on every ground in light and dark.
can_read : List(Shade), List(Shade) -> Bool
can_read = |texts, grounds| texts.all(
	|text| grounds.all(|ground| Palette.contrast(text.light, ground.light) >= 4.5 and Palette.contrast(text.dark, ground.dark) >= 4.5),
)

expect {
	{ ground, panel, raised, label, secondary, brand, danger, .. } = studio_shades
	can_read([label, secondary, brand, danger], [ground, panel]) and can_read([label, secondary], [raised])
}

## AppKit writes a white title on the bezel in both looks, and the bezel stands out from the panel.
expect {
	{ panel, bezel, .. } = studio_shades
	can_read([{ light: 0xFFFFFF, dark: 0xFFFFFF }], [bezel]) and Palette.contrast(bezel.light, panel.light) >= 3 and Palette.contrast(bezel.dark, panel.dark) >= 3
}

expect Theme.names.all(|name| Theme.from_word(Theme.word(name)) == Ok(name)) and Theme.from_word("Neon") == Err(UnknownTheme("Neon"))
