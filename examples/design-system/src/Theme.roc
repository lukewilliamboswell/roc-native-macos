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

	## The strong colours that the groups of a page and the categories take in turn, each as
	## `brand` and `brand_bezel`. A theme without any has the one of its palette everywhere. A group
	## can have a surface of its own too, with the text that goes on it.
	colours : List({ brand : Ui.Color, brand_bezel : Ui.Color, surface : [Shared, Own({ card : Ui.Color, raised : Ui.Color, label : Ui.Color, secondary : Ui.Color, held : Ui.Color })] }),

	## The design of the system’s font in the whole window: in its texts and in its controls.
	design : Ui.Design,

	## The texts, by what they are for. One names a design only to stand out.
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

	## What is behind the sidebar. An inspector shows the ground of the window.
	sidebar : Ui.PaneBackground,

	## The room at the edges of the page, between groups, between a group’s title and its box, between the parts of a group,
	## between the rows of a form, between rows that are only read, between lines that belong together, between controls
	## side by side, and between things side by side that have little to do with each other.
	space : { page : { top : U32, sides : U32, bottom : U32 }, groups : U32, title : U32, parts : U32, rows : U32, details : U32, lines : U32, controls : U32, apart : U32 },

	## The line between two panes that a person can move.
	divider : Ui.Tint,

	## What is around the title of the page.
	header : Ui.BoxProps,

	## Colours that move behind that title, and what stands there without a GPU.
	banner : [NoBanner, Banner({ colors : List((Str, Ui.Color)), still : Ui.BoxProps })],

	## The ground behind the groups of a page, and what is under a page that is a tool of its own, whose texts
	## and lists have no group.
	desk : Ui.BoxProps,
	sheet : Ui.BoxProps,

	## How samples that belong together are held: by AppKit’s group box, by a box of the
	## theme under their title, or by one around both. The box can be no more than a line.
	## With `Barred`, the title is on a bar across the top of the box.
	group : [GroupBox, Titled(Ui.BoxProps), Card(Ui.BoxProps), Barred({ box : Ui.BoxProps, bar : Ui.BoxProps, inside : Ui.BoxProps })],

	## A framed item, and a word in a frame.
	card : Ui.BoxProps,
	tag : Ui.BoxProps,

	## How a field without a bezel draws its text, and the box that gives it an edge.
	## `every` has all fields of a page look like that.
	field : { border : Ui.FieldBorder, box : Ui.BoxProps, every : Bool },

	## How a list, an outline and tiles stand on the page: in AppKit’s frame, or up to
	## the edges of a box of the theme, whose fill is their background too. The tint is that
	## of the selected rows, also in the sidebar, on which AppKit writes in white. Tiles have the tint of `control`,
	## because it is a ring around them. `grid` has the lines between rows, and no row is lower
	## than `least_height`. `selection` is the shape of a selected row or tile. `type` has the texts of
	## a row, in colours of the system, because AppKit turns only those white on a selected row.
	rows : { type : RowType, selection : Ui.SelectionShape, frame : [Native, Framed(Ui.BoxProps)], border : Ui.AreaBorder, background : Ui.Color, grid : Ui.GridLines, tint : Ui.Tint, least_height : U32, padding : Ui.Insets },

	## The size of the controls, the tint of those that show a value, and
	## the tint of the main action and of what is chosen, which have a white title or
	## mark on it. Menus and tokens can leave the accent colour out, and a setting is a
	## switch or a checkbox, because only a checkbox takes a tint. `button` is how a push
	## button is drawn, and `main` how the main action is.
	control : { size : Ui.ControlSize, tint : Ui.Tint, bezel : Ui.Tint, button : Ui.Bezel, main : Ui.Bezel, menu : Ui.Bezel, tokens : Ui.TokenStyle, setting : [Switch, Checkbox] },
}.{

	Name : [System, Studio, Paper, Playful, Sorbet, Retro]

	## In the order of the menu.
	names : List(Name)
	names = [System, Studio, Paper, Playful, Sorbet, Retro]

	named : Name -> Theme
	named = |name| match name {
		System => system
		Studio => studio
		Paper => paper
		Playful => playful
		Sorbet => sorbet
		Retro => retro
	}

	word : Name -> Str
	word = |name| match name {
		System => "System"
		Studio => "Studio"
		Paper => "Paper"
		Playful => "Playful"
		Sorbet => "Sorbet"
		Retro => "Retro"
	}

	## The theme as one group or one category has it: the colours of the theme go round
	## by place, on the title and on the controls that show a value or a choice.
	at : Theme, U64 -> Theme
	at = |theme, place| match theme.colours.get(if (theme.colours.is_empty()) 0 else place % theme.colours.len()) {
		Err(_) => theme
		Ok({ brand, brand_bezel, surface }) => {
			coloured = {
				..theme,
				palette: { ..theme.palette, brand, brand_bezel, symbol: brand },
				type: { ..theme.type, heading: { ..theme.type.heading, color: brand }, number: { ..theme.type.number, color: brand } },
				control: { ..theme.control, tint: Tinted(brand), bezel: Tinted(brand_bezel) },
			}
			match surface {
				Shared => coloured
				Own(own) => Theme.on_surface(coloured, own)
			}
		}
	}

	## The theme on a surface in a colour: the panels, fields and texts are shades of it.
	on_surface : Theme, { card : Ui.Color, raised : Ui.Color, label : Ui.Color, secondary : Ui.Color, held : Ui.Color } -> Theme
	on_surface = |theme, { card, raised, label, secondary, held }| {
		{ heading, subheading, sample, name, body, quiet, note, said, caption, code, .. } = theme.type
		{
			..theme,
			palette: { ..theme.palette, secondary, raised, line: raised, board: { one: card, other: raised } },
			divider: Tinted(raised),
			type: {
				..theme.type,
				heading: { ..heading, color: label },
				subheading: { ..subheading, color: label },
				sample: { ..sample, color: label },
				name: { ..name, color: label },
				body: { ..body, color: label },
				quiet: { ..quiet, color: secondary },
				note: { ..note, color: secondary },
				said: { ..said, color: secondary },
				caption: { ..caption, color: secondary },
				code: { ..code, color: secondary },
			},
			group: match theme.group {
				Card(box) => Card({ ..box, fill: Solid(card) })
				other => other
			},
			card: { ..theme.card, fill: Solid(raised) },
			tag: { ..theme.tag, fill: Solid(raised) },
			field: { ..theme.field, border: NoBorder({ color: label }), box: { ..theme.field.box, fill: Solid(raised) } },
			control: { ..theme.control, button: capsule(raised, label, theme.palette.brand_bezel), main: main_capsule(theme.palette.brand_bezel, held), menu: capsule(raised, label, theme.palette.brand_bezel) },
		}
	}

	from_word : Str -> Try(Name, [UnknownTheme(Str)])
	from_word = |text| names.find_first(|name| Theme.word(name) == text).map_err(|_| UnknownTheme(text))

	## How far the corners of a part without a look of its own are rounded, at most as far as those of a card.
	corner : Theme, U32 -> U32
	corner = |theme, radius| if (radius < theme.card.radius) radius else theme.card.radius

	## The ground of a popover, which stands out from the group that it opens over and has the same texts.
	## It is AppKit’s own in a theme whose sidebar is.
	popover : Theme -> Ui.PaneBackground
	popover = |theme| match theme.sidebar {
		Standard => Standard
		Solid(_) => Solid(theme.palette.raised)
	}

	## A panel whose content reaches its edges. Where parts are pressed into the page, so is the panel.
	panel : Theme -> Ui.BoxProps
	panel = |theme| match theme.group {
		Barred(_) => { ..theme.field.box, padding: All(2), width: Fill }
		_ => { fill: Solid(theme.palette.raised), border: Line({ color: theme.palette.line, width: 1 }), radius: theme.card.radius, padding: Zero, width: Fill }
	}
}

RowType : { heading : Ui.TextProps, quiet : Ui.TextProps, caption : Ui.TextProps, code : Ui.TextProps }

## Quiet text in AppKit’s own grey, which is lighter on a selected row too.
usual_rows : RowType
usual_rows = {
	heading: { style: Headline },
	quiet: { color: SecondaryLabel, squeeze: Yield },
	caption: { style: Caption1 },
	code: { color: SecondaryLabel, design: Monospaced },
}

## Quiet text that is smaller instead of grey. On a selection in the colour of a theme AppKit’s
## white grey has too little contrast, and full white has enough on every one.
small_rows : RowType
small_rows = {
	..usual_rows,
	quiet: { style: Subheadline, squeeze: Yield },
	code: { style: Subheadline, design: Monospaced },
}

## A title that stands on the ground of the window.
plain_header : Ui.BoxProps
plain_header = { fill: Clear, radius: 0, padding: Zero, width: Fill }

## A page on the ground of the window, with a line in this colour where it passes under the toolbar.
ruled_desk : Ui.Color -> Ui.BoxProps
ruled_desk = |line| { ..plain_desk, border: Sides({ colors: All(line), widths: { top: 1 } }) }

## A page on the ground of the window, which has a line of its own under the toolbar.
plain_desk : Ui.BoxProps
plain_desk = { fill: Clear, radius: 0, padding: Zero, width: Fill, height: Fill }

## AppKit’s own look. It follows the accent colour and every setting of the person.
system : Theme
system = {
	palette: { secondary: SecondaryLabel, line: Separator, raised: TextBackground, brand: Purple, brand_bezel: Purple, danger: Red, symbol: Accent, board: { one: ControlBackground, other: WindowBackground } },
	colours: [],
	design: Inherited,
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
	sidebar: Standard,
	divider: Standard,
	space: { page: { top: 20, sides: 20, bottom: 20 }, groups: 16, title: 6, parts: 12, rows: 12, details: 8, lines: 6, controls: 12, apart: 20 },
	header: { ..plain_header, padding: Each({ bottom: 6 }) },
	banner: NoBanner,
	desk: plain_desk,
	sheet: plain_desk,
	group: GroupBox,
	card: { border: Line({ color: Separator, width: 1 }) },
	tag: { radius: 10, padding: Axes({ horizontal: 10, vertical: 3 }), border: Line({ color: Separator, width: 1 }) },
	field: { border: NoBorder({ color: Adaptive({ light: 0x1a3359, dark: 0xbfd9ff }) }), box: { fill: Solid(Adaptive({ light: 0xd6e6ff, dark: 0x1a3359 })), radius: 8, padding: Each({ top: 6, leading: 10, bottom: 6, trailing: 10 }) }, every: Bool.False },
	rows: { type: usual_rows, selection: Automatic, frame: Native, border: Bezel, background: ControlBackground, grid: {}, tint: Standard, least_height: 16, padding: Axes({ horizontal: 4, vertical: 4 }) },
	control: { size: Regular, tint: Standard, bezel: Standard, button: Push, main: Push, menu: Push, tokens: Standard, setting: Switch },
}

## A tool for pictures and sound: dark first, dense, with small text in quiet greys
## so that one bright colour finds the eye.
studio : Theme
studio = {
	quiet = Ui.TextProps.{ style: Subheadline, color: of(studio_shades.secondary) }
	{
		palette: { secondary: of(studio_shades.secondary), line: of(studio_shades.line), raised: of(studio_shades.raised), brand: of(studio_shades.brand), brand_bezel: of(studio_shades.bezel), danger: of(studio_shades.danger), symbol: of(studio_shades.brand), board: { one: of(studio_shades.panel), other: of(studio_shades.raised) } },
		colours: [],
		design: Inherited,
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
		sidebar: Solid(of(studio_shades.sidebar)),
		divider: Tinted(of(studio_shades.line)),
		space: { page: { top: 20, sides: 20, bottom: 20 }, groups: 14, title: 6, parts: 10, rows: 8, details: 6, lines: 5, controls: 8, apart: 16 },
		header: plain_header,
		banner: NoBanner,
		desk: ruled_desk(of(studio_shades.line)),
		sheet: plain_desk,
		group: Titled({ fill: Solid(of(studio_shades.panel)), border: Line({ color: of(studio_shades.line), width: 1 }), radius: 6, padding: All(12), width: Fill }),
		card: { fill: Solid(of(studio_shades.raised)), border: Line({ color: of(studio_shades.line), width: 1 }), radius: 4, padding: Axes({ horizontal: 10, vertical: 6 }) },
		tag: { fill: Solid(of(studio_shades.raised)), radius: 4, padding: Axes({ horizontal: 8, vertical: 3 }) },
		field: { border: NoBorder({ color: of(studio_shades.label) }), box: { fill: Solid(of(studio_shades.raised)), border: Line({ color: of(studio_shades.line), width: 1 }), radius: 4, padding: Axes({ horizontal: 8, vertical: 4 }) }, every: Bool.True },
		rows: {
			type: small_rows,
			selection: Automatic,
			frame: Framed({ fill: Solid(of(studio_shades.panel)), border: Line({ color: of(studio_shades.line), width: 1 }), radius: 6, padding: Zero, width: Fill, height: Fill }),
			border: NoBorder,
			background: of(studio_shades.panel),
			grid: {},
			tint: Tinted(of(studio_shades.bezel)),
			least_height: 22,
			padding: Axes({ horizontal: 4, vertical: 2 }),
		},
		control: { size: Small, tint: Tinted(of(studio_shades.brand)), bezel: Tinted(of(studio_shades.bezel)), button: Push, main: Push, menu: FlexiblePush, tokens: PlainSquared, setting: Checkbox },
	}
}

## A page to read and to write on: warm paper, titles in a serif, and thin lines where other
## themes have a box. One red ink marks what is chosen. In the dark it is the same page by a lamp.
paper : Theme
paper = {
	line = |widths| Ui.BoxProps.{ fill: Clear, radius: 0, border: Sides({ colors: All(of(paper_shades.line)), widths }) }
	quiet = Ui.TextProps.{ color: of(paper_shades.secondary) }
	{
		palette: { secondary: of(paper_shades.secondary), line: of(paper_shades.line), raised: of(paper_shades.raised), brand: of(paper_shades.brand), brand_bezel: of(paper_shades.bezel), danger: of(paper_shades.danger), symbol: of(paper_shades.secondary), board: { one: of(paper_shades.ground), other: of(paper_shades.raised) } },
		colours: [],
		design: Serif,
		type: {
			title: { size: Fixed(30), color: of(paper_shades.label) },
			summary: { ..quiet, style: Title3, overflow: Wrap, width: Fill },
			heading: { style: Title2, color: of(paper_shades.label) },
			subheading: { style: Title2, color: of(paper_shades.label) },
			sample: { style: Title2, color: of(paper_shades.label) },
			name: { size: Fixed(14), weight: Semibold, color: of(paper_shades.label) },
			body: { color: of(paper_shades.label) },
			quiet,
			note: { ..quiet, size: Fixed(14), overflow: Wrap, width: Fill },
			said: quiet,
			caption: { ..quiet, style: Subheadline },
			number: { size: Fixed(14), digits: Monospaced, color: of(paper_shades.label) },
			code: { ..quiet, style: Subheadline, design: Monospaced },
		},
		window: Solid(of(paper_shades.ground)),
		sidebar: Solid(of(paper_shades.sidebar)),
		divider: Tinted(of(paper_shades.line)),
		space: { page: { top: 28, sides: 40, bottom: 28 }, groups: 32, title: 8, parts: 16, rows: 14, details: 10, lines: 9, controls: 14, apart: 28 },
		header: plain_header,
		banner: NoBanner,
		desk: ruled_desk(of(paper_shades.line)),
		sheet: plain_desk,
		group: Titled({ ..line({ top: 1 }), padding: Each({ top: 16 }), width: Fill }),
		card: { fill: Clear, border: Line({ color: of(paper_shades.line), width: 1 }), radius: 2, padding: Axes({ horizontal: 14, vertical: 10 }) },
		tag: { ..line({ bottom: 1 }), padding: Axes({ horizontal: 2, vertical: 4 }) },
		field: { border: NoBorder({ color: of(paper_shades.label) }), box: { ..line({ bottom: 1 }), padding: Axes({ horizontal: 2, vertical: 4 }) }, every: Bool.True },
		rows: {
			type: small_rows,
			selection: Automatic,
			frame: Native,
			border: NoBorder,
			background: of(paper_shades.ground),
			grid: { rows: Solid },
			tint: Tinted(of(paper_shades.bezel)),
			least_height: 30,
			padding: Axes({ horizontal: 4, vertical: 6 }),
		},
		control: { size: Regular, tint: Tinted(of(paper_shades.brand)), bezel: Tinted(of(paper_shades.bezel)), button: Push, main: Push, menu: FlexiblePush, tokens: PlainSquared, setting: Checkbox },
	}
}

## A friendly tool to learn with or to plan a trip: round letters, soft cards and four strong
## colours that take turns, so that a person finds a group again by its colour. The title of
## the page has the only gradient. In the dark it is an evening sky.
playful : Theme
playful = {
	plain = Ui.TextProps.{ color: of(playful_shades.label) }
	quiet = { ..plain, color: of(playful_shades.secondary) }
	{ violet, .. } = playful_colours
	{
		palette: { secondary: of(playful_shades.secondary), line: of(playful_shades.line), raised: of(playful_shades.raised), brand: of(violet.brand), brand_bezel: of(violet.bezel), danger: of(playful_shades.danger), symbol: of(violet.brand), board: { one: of(playful_shades.card), other: of(playful_shades.raised) } },
		colours: [playful_colours.violet, playful_colours.raspberry, playful_colours.blue, playful_colours.green].map(|{ brand, bezel }| { brand: of(brand), brand_bezel: of(bezel), surface: Shared }),
		design: Rounded,
		type: {
			title: { ..plain, size: Fixed(30), weight: Bold },
			summary: { ..quiet, size: Fixed(14), overflow: Wrap, width: Fill },
			heading: { ..plain, style: Title3, weight: Bold },
			subheading: { ..plain, style: Title3, weight: Semibold },
			sample: { ..plain, style: Title3 },
			name: { ..plain, size: Fixed(14), weight: Semibold },
			body: plain,
			quiet,
			note: { ..quiet, overflow: Wrap, width: Fill },
			said: quiet,
			caption: { ..quiet, style: Subheadline },
			number: { ..plain, size: Fixed(15), weight: Semibold, digits: Monospaced },
			code: { ..quiet, style: Subheadline, design: Monospaced },
		},
		window: Solid(of(playful_shades.ground)),
		sidebar: Solid(of(playful_shades.sidebar)),
		divider: Tinted(of(playful_shades.line)),
		space: { page: { top: 16, sides: 24, bottom: 28 }, groups: 18, title: 8, parts: 14, rows: 14, details: 10, lines: 10, controls: 14, apart: 24 },
		header: { fill: Clear, radius: 20, padding: Axes({ horizontal: 20, vertical: 16 }), width: Fill },
		banner: Banner({
			colors: [("one", of(playful_shades.dawn)), ("two", of(playful_shades.dusk)), ("three", of(playful_shades.noon)), ("four", of(playful_shades.sky))],
			still: { fill: Gradient({ colors: [of(playful_shades.dawn), of(playful_shades.dusk)], direction: ToTrailing }), radius: 20 },
		}),
		desk: ruled_desk(of(playful_shades.line)),
		sheet: plain_desk,
		group: Card({ fill: Solid(of(playful_shades.card)), shadow: DropShadow({ blur: 14, down: 4, opacity: 0.12 }), radius: 18, padding: All(18), width: Fill }),
		rows: {
			type: small_rows,
			selection: Rounded(10),
			frame: Framed({ fill: Solid(of(playful_shades.card)), shadow: DropShadow({ blur: 14, down: 4, opacity: 0.12 }), radius: 18, padding: All(8), width: Fill, height: Fill }),
			border: NoBorder,
			background: of(playful_shades.card),
			grid: {},
			tint: Tinted(of(violet.bezel)),
			least_height: 32,
			padding: Axes({ horizontal: 4, vertical: 4 }),
		},
		card: { fill: Solid(of(playful_shades.raised)), radius: 14, padding: Axes({ horizontal: 14, vertical: 10 }) },
		tag: { fill: Solid(of(playful_shades.raised)), radius: 14, padding: Axes({ horizontal: 14, vertical: 6 }) },
		field: { border: NoBorder({ color: of(playful_shades.label) }), box: { fill: Solid(of(playful_shades.raised)), radius: 12, padding: Axes({ horizontal: 12, vertical: 7 }) }, every: Bool.True },
		control: { size: Large, tint: Tinted(of(violet.brand)), bezel: Tinted(of(violet.bezel)), button: Push, main: Push, menu: FlexiblePush, tokens: PlainSquared, setting: Checkbox },
	}
}

## A soft place for recipes or a diary: every group is a scoop in a pastel of its own on warm cream,
## with text in a dark shade of the same hue. Everything is a pill or a big curve, and nothing has a line
## or a shadow. In the dark the scoops are the same hues, deep and muted.
sorbet : Theme
sorbet = {
	plain = Ui.TextProps.{ color: of(sorbet_shades.label) }
	quiet = { ..plain, color: of(sorbet_shades.secondary) }
	{ peach, mint, sky, butter, lilac } = sorbet_scoops
	{
		palette: { secondary: of(sorbet_shades.secondary), line: of(sorbet_shades.line), raised: of(sorbet_shades.plate), brand: of(peach.brand), brand_bezel: of(peach.bezel), danger: of(sorbet_shades.danger), symbol: of(peach.brand), board: { one: of(sorbet_shades.plate), other: of(sorbet_shades.line) } },
		colours: [peach, mint, sky, butter, lilac].map(
			|scoop| {
				{ brand, bezel, card, raised, label, secondary } = scoop
				{ brand: of(brand), brand_bezel: of(bezel), surface: Own({ card: of(card), raised: of(raised), label: of(label), secondary: of(secondary), held: of(held(scoop)) }) }
			},
		),
		design: Rounded,
		type: {
			title: { ..plain, size: Fixed(34), weight: Medium },
			summary: { ..quiet, size: Fixed(15), overflow: Wrap, width: Fill },
			heading: { ..plain, style: Title3, weight: Medium },
			subheading: { ..plain, style: Title3, weight: Medium },
			sample: { ..plain, style: Title3 },
			name: { ..plain, size: Fixed(14), weight: Medium },
			body: plain,
			quiet,
			note: { ..quiet, overflow: Wrap, width: Fill },
			said: quiet,
			caption: { ..quiet, style: Subheadline },
			number: { ..plain, size: Fixed(15), weight: Medium, digits: Monospaced },
			code: { ..quiet, style: Subheadline, design: Monospaced },
		},
		window: Solid(of(sorbet_shades.ground)),
		sidebar: Solid(of(sorbet_shades.sidebar)),
		divider: Tinted(of(sorbet_shades.line)),
		space: { page: { top: 24, sides: 32, bottom: 32 }, groups: 20, title: 8, parts: 16, rows: 14, details: 10, lines: 10, controls: 14, apart: 28 },
		header: plain_header,
		banner: NoBanner,
		desk: ruled_desk(of(sorbet_shades.line)),
		sheet: plain_desk,
		group: Card({ fill: Solid(of(sorbet_shades.well)), radius: 30, padding: All(24), width: Fill }),
		rows: {
			type: small_rows,
			selection: Pill,
			frame: Framed({ fill: Solid(of(sorbet_shades.plate)), radius: 30, padding: All(14), width: Fill, height: Fill }),
			border: NoBorder,
			background: of(sorbet_shades.plate),
			grid: {},
			tint: Tinted(of(peach.bezel)),
			least_height: 34,
			padding: Axes({ horizontal: 6, vertical: 4 }),
		},
		card: { fill: Solid(of(sorbet_shades.plate)), radius: 18, padding: Axes({ horizontal: 18, vertical: 12 }) },
		tag: { fill: Solid(of(sorbet_shades.plate)), radius: 15, padding: Axes({ horizontal: 16, vertical: 7 }) },
		field: { border: NoBorder({ color: of(sorbet_shades.label) }), box: { fill: Solid(of(sorbet_shades.plate)), radius: 18, padding: Axes({ horizontal: 16, vertical: 8 }) }, every: Bool.True },
		control: { size: Large, tint: Tinted(of(peach.brand)), bezel: Tinted(of(peach.bezel)), button: capsule(of(sorbet_shades.line), of(sorbet_shades.label), of(peach.bezel)), main: main_capsule(of(peach.bezel), of(held(peach))), menu: capsule(of(sorbet_shades.line), of(sorbet_shades.label), of(peach.bezel)), tokens: PlainSquared, setting: Switch },
	}
}

## A push button with round ends. It fills with the strong colour of its group while it is held.
capsule : Ui.Color, Ui.Color, Ui.Color -> Ui.Bezel
capsule = |fill, color, strong| Face({ fill: Solid(fill), radius: 99, color, pressed: Look({ fill: Solid(strong), border: NoBorder, color: white }) })

## The main button. AppKit's way to show a press makes it lighter in a dark window, where the white
## title would lose contrast, so it gets deeper there too.
main_capsule : Ui.Color, Ui.Color -> Ui.Bezel
main_capsule = |fill, while_held| capsule(fill, white, while_held)

white : Ui.Color
white = Adaptive({ light: 0xFFFFFF, dark: 0xFFFFFF })

## A desktop of the nineties: square silver panels on teal, each with a bar for its title, and edges
## that catch the light from the top left. In the dark it is the same decade at night, with neon on deep purple.
retro : Theme
retro = {
	{ light, shade, .. } = retro_shades
	edges = |above, below, width| Sides({ colors: Each({ top: of(above), leading: of(above), bottom: of(below), trailing: of(below) }), widths: { top: width, leading: width, bottom: width, trailing: width } })
	raised = Ui.BoxProps.{ fill: Solid(of(retro_shades.panel)), border: edges(light, shade, 2), radius: 0 }
	sunken = Ui.BoxProps.{ fill: Solid(of(retro_shades.field)), border: edges(shade, light, 2), radius: 0 }
	face = |fill, title| Ui.ButtonFace.{ fill: Solid(of(fill)), border: edges(light, shade, 2), radius: 0, color: of(title), pressed: Look({ fill: Solid(of(fill)), border: edges(shade, light, 2), color: of(title) }) }
	plain = Ui.TextProps.{ color: of(retro_shades.label) }
	quiet = { ..plain, color: of(retro_shades.secondary) }
	{
		palette: { secondary: of(retro_shades.secondary), line: of(shade), raised: of(retro_shades.raised), brand: of(retro_shades.brand), brand_bezel: of(retro_shades.bezel), danger: of(retro_shades.danger), symbol: of(retro_shades.brand), board: { one: of(retro_shades.field), other: of(retro_shades.raised) } },
		colours: [],
		design: Inherited,
		type: {
			title: { style: Title1, weight: Heavy, color: of(retro_shades.on_bar) },
			summary: { weight: Medium, color: of(retro_shades.on_bar), overflow: Wrap, width: Fill },
			heading: { size: Fixed(12), weight: Bold, color: of(retro_shades.on_bar) },
			subheading: { ..plain, style: Title3, weight: Bold },
			sample: { ..plain, style: Title3 },
			name: { ..plain, weight: Bold },
			body: plain,
			quiet,
			note: { ..quiet, overflow: Wrap, width: Fill },
			said: quiet,
			caption: { ..quiet, style: Subheadline },
			number: { size: Fixed(12), weight: Bold, design: Monospaced, color: of(retro_shades.brand) },
			code: { ..quiet, style: Subheadline, design: Monospaced },
		},
		window: Solid(of(retro_shades.panel)),
		sidebar: Solid(of(retro_shades.panel)),
		divider: Tinted(of(shade)),
		space: { page: { top: 14, sides: 14, bottom: 18 }, groups: 14, title: 0, parts: 10, rows: 8, details: 6, lines: 5, controls: 8, apart: 16 },
		header: { fill: Gradient({ colors: [of(retro_shades.dawn), of(retro_shades.dusk)], direction: ToTrailing }), border: edges(light, shade, 2), radius: 0, padding: Axes({ horizontal: 14, vertical: 10 }), width: Fill },
		banner: NoBanner,
		desk: { fill: Gradient({ colors: [of(retro_shades.desk), of(retro_shades.desk_below)] }), border: edges(shade, light, 2), radius: 0, padding: All(2), width: Fill, height: Fill },
		sheet: { ..raised, padding: All(12), width: Fill, height: Fill },
		group: Barred({
			box: { ..raised, shadow: DropShadow({ blur: 0, down: 4, across: 4, opacity: 0.35 }), padding: All(4), width: Fill },
			bar: { fill: Solid(of(retro_shades.bar)), radius: 0, padding: Axes({ horizontal: 8, vertical: 3 }), width: Fill },
			inside: { fill: Clear, radius: 0, padding: All(10), width: Fill },
		}),
		card: { ..raised, padding: Axes({ horizontal: 10, vertical: 6 }) },
		tag: { fill: Solid(of(retro_shades.tag)), border: Line({ color: of(retro_shades.shade), width: 1 }), radius: 0, padding: Axes({ horizontal: 8, vertical: 3 }) },
		field: { border: NoBorder({ color: of(retro_shades.label) }), box: { ..sunken, padding: Axes({ horizontal: 8, vertical: 5 }) }, every: Bool.True },
		rows: {
			type: small_rows,
			selection: Square,
			frame: Framed({ ..sunken, padding: All(2), width: Fill, height: Fill }),
			border: NoBorder,
			background: of(retro_shades.field),
			grid: {},
			tint: Tinted(of(retro_shades.bezel)),
			least_height: 22,
			padding: Axes({ horizontal: 4, vertical: 2 }),
		},
		control: { size: Regular, tint: Tinted(of(retro_shades.brand)), bezel: Tinted(of(retro_shades.bezel)), button: Face(face(retro_shades.panel, retro_shades.label)), main: Face(face(retro_shades.bezel, retro_shades.on_bar)), menu: Face(face(retro_shades.panel, retro_shades.label)), tokens: PlainSquared, setting: Checkbox },
	}
}

## One colour for a light window and one for a dark one.
Shade : { light : U32, dark : U32 }

of : Shade -> Ui.Color
of = |shade| Adaptive(shade)

## The ground of the window, a panel on it and what stands on the panel are three
## clear steps: up from near black in a dark window, and a white panel on grey in a light one.
studio_shades : { ground : Shade, sidebar : Shade, panel : Shade, raised : Shade, line : Shade, label : Shade, secondary : Shade, brand : Shade, bezel : Shade, danger : Shade }
studio_shades = {
	ground: { light: 0xE6E7EB, dark: 0x17171A },
	sidebar: { light: 0xF1F1F4, dark: 0x1F1F23 },
	panel: { light: 0xFCFCFD, dark: 0x232327 },
	raised: { light: 0xEDEEF1, dark: 0x323238 },
	line: { light: 0xCFD0D6, dark: 0x3F3F47 },
	label: { light: 0x1C1C1F, dark: 0xEDEDF0 },
	secondary: { light: 0x55565E, dark: 0xA9A9B2 },
	brand: { light: 0x00756A, dark: 0x2FD6C3 },
	bezel: { light: 0x00756A, dark: 0x0A8074 },
	danger: { light: 0xC4281C, dark: 0xFF7369 },
}

## The light ground is nearly white, for a whole day of work, and ink, serif and lines carry the
## look. The dark ground is brown, not grey, and the text on it cream.
paper_shades : { ground : Shade, sidebar : Shade, raised : Shade, line : Shade, label : Shade, secondary : Shade, brand : Shade, bezel : Shade, danger : Shade }
paper_shades = {
	ground: { light: 0xFBF9F4, dark: 0x211B16 },
	sidebar: { light: 0xF2EEE4, dark: 0x1A1511 },
	raised: { light: 0xF4F0E7, dark: 0x2E261F },
	line: { light: 0xDCD4C5, dark: 0x4D4134 },
	label: { light: 0x2B2420, dark: 0xEFE4D2 },
	secondary: { light: 0x6B5E52, dark: 0xB5A48F },
	brand: { light: 0x8C2F24, dark: 0xE8957F },
	bezel: { light: 0x8C2F24, dark: 0xB04F40 },
	danger: { light: 0xC2102F, dark: 0xFF7383 },
}

## Lavender under white cards, and in the dark a deep violet. The title stands on a mixture of `dawn`, `dusk`, `noon` and `sky`.
playful_shades : { ground : Shade, sidebar : Shade, card : Shade, raised : Shade, dawn : Shade, dusk : Shade, noon : Shade, sky : Shade, line : Shade, label : Shade, secondary : Shade, danger : Shade }
playful_shades = {
	ground: { light: 0xF4F1FE, dark: 0x1A1536 },
	sidebar: { light: 0xE9E3FC, dark: 0x140F2C },
	card: { light: 0xFFFFFF, dark: 0x2A2352 },
	raised: { light: 0xEEE9FC, dark: 0x382F6A },
	dawn: { light: 0xDCCFFF, dark: 0x3D2C86 },
	dusk: { light: 0xFFCADF, dark: 0x702A5E },
	noon: { light: 0xFFE0C4, dark: 0x1D4583 },
	sky: { light: 0xC6E1FF, dark: 0x5033A0 },
	line: { light: 0xD9D0F3, dark: 0x4A4084 },
	label: { light: 0x241C45, dark: 0xF3EFFF },
	secondary: { light: 0x5D5480, dark: 0xBDB3E0 },
	danger: { light: 0xC4281C, dark: 0xFF8A80 },
}

## Silver, teal and navy, with purple for values. At night the panels are deep purple on a dark teal, the bars violet,
## and cyan and magenta glow. `light` and `shade` are the two edges of a panel, and what stands on a bar has the colour `on_bar`.
retro_shades : { desk : Shade, desk_below : Shade, panel : Shade, raised : Shade, field : Shade, light : Shade, shade : Shade, bar : Shade, on_bar : Shade, dawn : Shade, dusk : Shade, tag : Shade, label : Shade, secondary : Shade, brand : Shade, bezel : Shade, danger : Shade }
retro_shades = {
	desk: { light: 0x008080, dark: 0x0A3A46 },
	desk_below: { light: 0x005C6E, dark: 0x071C2C },
	panel: { light: 0xC6C6C6, dark: 0x261A40 },
	raised: { light: 0xF0F0F0, dark: 0x34245A },
	field: { light: 0xFFFFFF, dark: 0x120A22 },
	light: { light: 0xFFFFFF, dark: 0x6E57A8 },
	shade: { light: 0x6E6E6E, dark: 0x05020C },
	bar: { light: 0x000080, dark: 0x5A1FA8 },
	on_bar: { light: 0xFFFFFF, dark: 0xFFFFFF },
	dawn: { light: 0x000080, dark: 0x5A1FA8 },
	dusk: { light: 0x800080, dark: 0xA8187E },
	tag: { light: 0xFFF7A8, dark: 0x3F2A70 },
	label: { light: 0x101018, dark: 0xF0EAFF },
	secondary: { light: 0x44444E, dark: 0xB9ABDC },
	brand: { light: 0x800080, dark: 0x3DE8F5 },
	bezel: { light: 0x000080, dark: 0xCC2498 },
	danger: { light: 0x960000, dark: 0xFF7C9C },
}

## `bezel` is for white titles, so in the dark it is deeper than `brand`, which is for text and signs.
playful_colours : { violet : Ink, raspberry : Ink, blue : Ink, green : Ink }
playful_colours = {
	violet: { brand: { light: 0x6A3FD0, dark: 0xBBA6FF }, bezel: { light: 0x6A3FD0, dark: 0x7F5AE6 } },
	raspberry: { brand: { light: 0xC2255C, dark: 0xFF95B8 }, bezel: { light: 0xC2255C, dark: 0xD23C72 } },
	blue: { brand: { light: 0x0A6CB0, dark: 0x7CC8FF }, bezel: { light: 0x0A6CB0, dark: 0x1579BE } },
	green: { brand: { light: 0x00784A, dark: 0x6FE3A6 }, bezel: { light: 0x00784A, dark: 0x138552 } },
}

Ink : { brand : Shade, bezel : Shade }

## `plate` is under lists, which hold every colour, and `well` in fields that stand on no scoop.
sorbet_shades : { ground : Shade, sidebar : Shade, plate : Shade, well : Shade, line : Shade, label : Shade, secondary : Shade, danger : Shade }
sorbet_shades = {
	ground: { light: 0xFFF8EC, dark: 0x1B1512 },
	sidebar: { light: 0xFAEBD7, dark: 0x15100D },
	plate: { light: 0xFFFDF8, dark: 0x2A211C },
	well: { light: 0xF7E8D2, dark: 0x352A23 },
	line: { light: 0xF0DFC6, dark: 0x4A3B31 },
	label: { light: 0x47372C, dark: 0xF8EBDD },
	secondary: { light: 0x74604F, dark: 0xCDB8A4 },
	danger: { light: 0xB3261A, dark: 0xFFAFA2 },
}

sorbet_scoops : { peach : Scoop, mint : Scoop, sky : Scoop, butter : Scoop, lilac : Scoop }
sorbet_scoops = {
	peach: { card: { light: 0xFFDDCB, dark: 0x402619 }, raised: { light: 0xFFF0E7, dark: 0x5A3726 }, label: { light: 0x5E2A14, dark: 0xFFE6D9 }, secondary: { light: 0x84452B, dark: 0xE8BFA9 }, brand: { light: 0xA8401E, dark: 0xFFB596 }, bezel: { light: 0xB04A28, dark: 0xBF5732 } },
	mint: { card: { light: 0xCDEFDC, dark: 0x163125 }, raised: { light: 0xE8F9F0, dark: 0x234A39 }, label: { light: 0x12412D, dark: 0xDBF6E7 }, secondary: { light: 0x2B6349, dark: 0xAAD6BF }, brand: { light: 0x17704E, dark: 0x93E2BC }, bezel: { light: 0x1C7551, dark: 0x24855D } },
	sky: { card: { light: 0xD0E6FA, dark: 0x192E46 }, raised: { light: 0xEAF4FD, dark: 0x284463 }, label: { light: 0x15395C, dark: 0xDEEEFD }, secondary: { light: 0x335D85, dark: 0xAECCE9 }, brand: { light: 0x1F639F, dark: 0x9CCBF7 }, bezel: { light: 0x28699F, dark: 0x317ABA } },
	butter: { card: { light: 0xFDEBB0, dark: 0x372B10 }, raised: { light: 0xFFF7DC, dark: 0x4D3E1B }, label: { light: 0x4D3A06, dark: 0xFFF2CC }, secondary: { light: 0x735710, dark: 0xDBC88F }, brand: { light: 0x8A5600, dark: 0xF1D070 }, bezel: { light: 0x964F00, dark: 0xB2620A } },
	lilac: { card: { light: 0xE6DBF9, dark: 0x31264A }, raised: { light: 0xF4EFFD, dark: 0x453663 }, label: { light: 0x3E2A63, dark: 0xEDE5FC }, secondary: { light: 0x634C92, dark: 0xC8B8E8 }, brand: { light: 0x6D4BB0, dark: 0xCDB8F9 }, bezel: { light: 0x7352B5, dark: 0x8662CD } },
}

Scoop : { card : Shade, raised : Shade, label : Shade, secondary : Shade, brand : Shade, bezel : Shade }

held : Scoop -> Shade
held = |{ label, raised, .. }| { light: label.light, dark: raised.dark }

## Whether every text can be read on every ground in light and dark.
can_read : List(Shade), List(Shade) -> Bool
can_read = |texts, grounds| texts.all(
	|text| grounds.all(|ground| Palette.contrast(text.light, ground.light) >= 4.5 and Palette.contrast(text.dark, ground.dark) >= 4.5),
)

expect {
	{ ground, panel, raised, label, secondary, brand, danger, .. } = studio_shades
	can_read([label, secondary, brand, danger], [ground, panel]) and can_read([label, secondary], [raised])
}

expect {
	{ ground, raised, label, secondary, brand, danger, .. } = paper_shades
	can_read([label, secondary, brand, danger], [ground, raised])
}

expect {
	{ ground, sidebar, card, raised, dawn, dusk, noon, sky, label, secondary, danger, .. } = playful_shades
	{ violet, raspberry, blue, green } = playful_colours
	can_read([label, secondary], [ground, sidebar, card, raised, dawn, dusk, noon, sky]) and can_read([danger], [card]) and can_read([violet, raspberry, blue, green].map(|ink| ink.brand), [card, raised, ground])
}

expect {
	{ ground, sidebar, plate, well, line, label, secondary, danger } = sorbet_shades
	{ peach, mint, sky, butter, lilac } = sorbet_scoops
	can_read([label], [line]) and can_read([label, secondary, danger], [ground, sidebar, plate, well]) and [peach, mint, sky, butter, lilac].all(
		|scoop| can_read([scoop.label, scoop.secondary, scoop.brand], [scoop.card, scoop.raised]) and can_read([danger], [scoop.card]) and can_read([scoop.brand], [sidebar, plate]) and can_read([{ light: 0xFFFFFF, dark: 0xFFFFFF }], [held(scoop)]),
	)
}

expect {
	{ panel, raised, field, bar, on_bar, dawn, dusk, tag, label, secondary, brand, danger, .. } = retro_shades
	can_read([label, secondary], [panel, raised, field, tag]) and can_read([brand, danger], [panel, field]) and can_read([on_bar], [bar, dawn, dusk])
}

## AppKit writes a white title on the bezel in both looks, and the bezel stands out from what it is on.
expect {
	{ violet, raspberry, blue, green } = playful_colours
	{ peach, mint, sky, butter, lilac } = sorbet_scoops
	bezels = [(studio_shades.bezel, studio_shades.panel), (paper_shades.bezel, paper_shades.ground), (retro_shades.bezel, retro_shades.panel)].concat([violet, raspberry, blue, green].map(|ink| (ink.bezel, playful_shades.card))).concat([peach, mint, sky, butter, lilac].map(|scoop| (scoop.bezel, scoop.card)))
	bezels.all(
		|(bezel, back)| can_read([{ light: 0xFFFFFF, dark: 0xFFFFFF }], [bezel]) and Palette.contrast(bezel.light, back.light) >= 3 and Palette.contrast(bezel.dark, back.dark) >= 3,
	)
}

## Every text on a selected row is white, except in AppKit’s own look. So the check of the bezels holds for it.
expect Theme.names.all(
	|name| {
		{ type, .. } = Theme.named(name).rows
		name == System or [type.heading, type.quiet, type.caption, type.code].all(|text| text.color == Label)
	},
)

expect Theme.names.all(|name| Theme.from_word(Theme.word(name)) == Ok(name)) and Theme.from_word("Neon") == Err(UnknownTheme("Neon"))
