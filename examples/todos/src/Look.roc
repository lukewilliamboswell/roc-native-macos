## How To-Do looks: an index card. Blue ink on a white card, a red line under the
## heading and pale lines under the tasks. In a dark window the card is the
## colour of a night sky, and the ink is light.
##
## Everything native stays native: the checkboxes, the filter, the title bar, how
## a row is selected and edited. An app gets a look of its own from a few choices
## that it keeps to everywhere, and here they are:
## 1. One ground. The window is the card, so nothing on it needs a frame.
## 2. Few colours, each with one meaning. Ink is what is still to do, pencil is what
##    is done or can wait, the pen is what you can press, and red is what is late.
## 3. Lines and space part what belongs apart.
## `main.roc` names these values and no colour, so this is the one file to change for
## another look. See the manual's "Window appearance".
import pf.Ui

## A colour for light windows and one for dark ones, as 0xRRGGBB.
Shade : { light : U32, dark : U32 }

shades : { card : Shade, margin : Shade, ink : Shade, pencil : Shade, pen : Shade, stamp : Shade, late : Shade, line : Shade }
shades = {
	card: { light: 0xFCFDFF, dark: 0x181C2C },
	margin: { light: 0xE0626B, dark: 0xD9666F },
	ink: { light: 0x1F2650, dark: 0xE6EAF9 },
	pencil: { light: 0x59627F, dark: 0xA6B0CE },
	pen: { light: 0x4149C4, dark: 0xA9B1FF },
	stamp: { light: 0x5A62E0, dark: 0x6068E2 },
	late: { light: 0xB3202C, dark: 0xFF9296 },
	line: { light: 0xC9D6EF, dark: 0x36405E },
}

## macOS chooses between the two when the window turns dark.
of : Shade -> Ui.Color
of = |shade| Adaptive(shade)

## How far everything stands from the sides of the card. The lines go to its edges.
side = 20.U32

Look := [].{

	## The card reaches the edges of the window, under the title too.
	window : Ui.WindowAppearance
	window = { background: Solid(of(shades.card)), title_bar: OverContent }

	## The parts of the card, from edge to edge. The least width leaves room for the
	## draft, the filter and the footer in the smallest window.
	page : Ui.VStackProps
	page = { spacing: 0, align: Fill, width: AtLeast(440), height: Fill }

	## The part above the list. The line under it is where a scrolled task goes out of sight.
	above_list : Ui.BoxProps
	above_list = { fill: Clear, radius: 0, border: Sides({ colors: All(of(shades.line)), widths: { bottom: 1 } }), padding: Axes({ horizontal: side, vertical: 12 }) }

	title : Ui.TextProps
	title = { style: LargeTitle, weight: Bold, color: of(shades.ink) }

	## The red line under the heading, which stands clear of the title bar.
	heading : Ui.BoxProps
	heading = { fill: Clear, radius: 0, border: Sides({ colors: All(of(shades.margin)), widths: { bottom: 2 } }), padding: Each({ top: 40, leading: side, trailing: side, bottom: 10 }) }

	## You write a new task on the first line of the card, where a frame around the
	## field would be one box in another.
	first_line : Ui.BoxProps
	first_line = { fill: Clear, radius: 0, border: Sides({ colors: All(of(shades.line)), widths: { bottom: 1 } }), padding: Axes({ horizontal: side, vertical: 9 }) }

	## The placeholder gets a faint form of the ink.
	field : Ui.FieldBorder
	field = NoBorder({ color: of(shades.ink) })

	## A button without a surface is a word in the colour of the pen.
	pen : Ui.Tint
	pen = Tinted(of(shades.pen))

	## Controls with a surface, selected rows and the caret have a blue on which white can be read.
	## With a lighter one macOS would make a selected row darker than the controls.
	stamp : Ui.Tint
	stamp = Tinted(of(shades.stamp))

	## The line under the list.
	footer : Ui.BoxProps
	footer = { fill: Clear, radius: 0, border: Sides({ colors: All(of(shades.line)), widths: { top: 1 } }), padding: Axes({ horizontal: side, vertical: 10 }) }

	## The list lies on the card: no frame and no ground of its own, and a line under
	## each task.
	card : Ui.Color
	card = of(shades.card)

	## Pale blue, as on ruled paper. macOS makes it stronger for who asks for more contrast.
	lines : Ui.GridLines
	lines = { rows: Solid, tint: Tinted(of(shades.line)) }

	## AppKit adds the rest to the sides of a row, so that the checkboxes are in line.
	row : Ui.Insets
	row = Axes({ horizontal: side - 12, vertical: 8 })

	## A finished task fades to pencil, and its checkbox says the same without colour.
	task : [Open, Done] -> Ui.Color
	task = |state| of(if (state == Done) shades.pencil else shades.ink)

	## A date in pencil, or in red once it has passed. The text says "Overdue" too.
	due : [InTime, Late] -> Ui.TextProps
	due = |state| { style: Subheadline, color: of(if (state == Late) shades.late else shades.pencil) }

	## Counts and hints.
	quiet : Ui.TextProps
	quiet = { style: Subheadline, digits: Monospaced, color: of(shades.pencil) }

	## A line below the list or in place of it that comes and goes.
	notice : Ui.Insets
	notice = Each({ leading: side, trailing: side, bottom: 12 })

	## What went wrong.
	trouble : Ui.TextProps
	trouble = { color: of(shades.late), overflow: Wrap }

	details_title : Ui.TextProps
	details_title = { style: Headline, color: of(shades.ink), overflow: Wrap }

	## An empty card has the same ground as a full one, so nothing moves when the
	## first task arrives.
	empty_symbol : Ui.ImageProps
	empty_symbol = { style: LargeTitle, color: of(shades.pen) }

	empty_title : Ui.TextProps
	empty_title = { style: Title3, weight: Semibold, color: of(shades.ink) }
}

## The light of a colour, from 0 for black to 1 for white, and how far apart two
## colours are, from 1 to 21, as the Web Content Accessibility Guidelines count them.
light : U32 -> F64
light = |rgb| {
	part = |shift| {
		share = ((rgb // shift) % 256).to_f64() / 255
		if (share <= 0.04045) share / 12.92 else ((share + 0.055) / 1.055).pow(2.4)
	}
	0.2126 * part(0x10000) + 0.7152 * part(0x100) + 0.0722 * part(1)
}

contrast : U32, U32 -> F64
contrast = |one, other| {
	(a, b) = (light(one), light(other))
	(a.max(b) + 0.05) / (a.min(b) + 0.05)
}

## Whoever changes a colour hears of it here when a text gets too faint to read.
expect {
	{ card, ink, pencil, pen, late, stamp, .. } = shades
	white = 0xFFFFFF
	[ink, pencil, pen, late].all(|text| contrast(text.light, card.light) >= 4.5 and contrast(text.dark, card.dark) >= 4.5)
		and contrast(white, stamp.light) >= 4.5 and contrast(white, stamp.dark) >= 4.5
}
