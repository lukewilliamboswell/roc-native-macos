## Read damaged palettes and take back random steps. The logic modules have the
## checks with a fixed input, and perf.roc measures growth.
app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import logic.Palette
import star.Fuzz
import star.Star

target = Star.suite([keeps_every_line, takes_back])

## Whatever is stored, the app writes back every line that it read, and reads the
## same again.
keeps_every_line = Fuzz.target_with({
	name: "keeps-every-line",
	generator: Fuzz.list(Fuzz.str, 40),
	test: |lines| {
		text = Str.join_with(lines, "\n")
		kept = Palette.from_text(text)
		wrote = Palette.to_text(kept)
		count = |stored| stored.split_on("\n").drop_if(Str.is_empty).len()
		if (count(wrote) == count(text) and kept.colors.len() <= Palette.most and Palette.from_text(wrote) == kept) Fuzz.keep else crash "A stored line was lost or changed."
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "color-between", revision: "1", make: || ["1F5F8B Harbour", "later: gradient", "E8D5B0 Sand"] }),
		Fuzz.example({ name: "too-many", revision: "1", make: || List.repeat("000000 Ink", 30) }),
		Fuzz.example({ name: "nearly-a-color", revision: "1", make: || ["1F5F8B", "1f5f8b Small", "1F5F8B  ", " 1F5F8B Late"] }),
	],
})

## Undo as often as there were steps gives the palette from before them, and Redo
## as often gives the last one again. Each number is a step: add, rename or recolour.
takes_back = Fuzz.target_with({
	name: "takes-back",
	generator: Fuzz.list(Fuzz.u8, 40),
	test: |numbers| {
		start = { history: Palette.History.none, colors: Palette.starting }
		last = numbers.fold(start, step)
		count = last.history.undo.len()
		back = (0.U64).until(count).fold(last, |now, _| moved(now.history.undone(now.colors)) ?? crash "A step is missing.")
		again = (0.U64).until(count).fold(back, |now, _| moved(now.history.redone(now.colors)) ?? crash "A step can't be made again.")
		if (back.colors == start.colors and again.colors == last.colors and moved(back.history.undone(back.colors)).is_err()) Fuzz.keep else crash "Undo and Redo don't lead back."
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "each-step", revision: "1", make: || [0, 1, 2, 5, 8, 3] })],
})

step : { history : Palette.History, colors : Palette.Colors }, U8 -> { history : Palette.History, colors : Palette.Colors }
step = |{ history, colors }, number| {
	key = (number % 5).to_u64() + 1
	keep = |what, next| { history: history.add({ what, key, colors }).settled(), colors: next }
	match number % 3 {
		0 => keep("Add Colour", Palette.added(colors, number.to_u32()).colors)
		1 => keep("Rename Colour", Palette.renamed(colors, key, number.to_str()))
		_ => keep("Change Colour", Palette.recoloured(colors, key, number.to_u32()))
	}
}

moved = |result| result.map_ok(|{ history, colors, .. }| { history, colors })
