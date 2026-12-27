app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import logic.Bands
import logic.Palette
import logic.Runs
import logic.View
import star.Bench
import star.Star

sizes = [250, 500, 1000, 2000, 4000, 8000]

## Vary only the number of cells, keeping the band width and limit fixed.
## The coalescer uses alternating colours so it must emit every run.
target = Star.suite([
	Bench.workload({
		name: "render a band",
		cases: sizes,
		setup: band,
		run: render_band,
		max_growth: Linear,
	}),
	Bench.workload({
		name: "coalesce a row",
		cases: sizes,
		setup: pixels,
		run: coalesce,
		max_growth: Linear,
	}),
])

band : U64 -> Bands.Band
band = |size| {
	view = { ..View.home, cx: -0.77, cy: 0.15, span: 0.00001, width: 250, height: 32, limit: 100 }
	{ index: 0, top: 0, rows: (size // 250).to_u32_wrap(), view: View.data(view) }
}

render_band : Bands.Band -> List(U8)
render_band = |b| Runs.pack(Runs.patches(Bands.render(b)))

pixels : U64 -> List(U32)
pixels = |size| (0.U64).until(size).map(|i| (i % 2).to_u32_wrap() + 1).collect()

coalesce : List(U32) -> Runs.RowRuns
coalesce = |counts| Runs.of(counts, { y: 0, limit: 100, palette_size: Palette.size })

## Validate setup and output size at both endpoints, outside the timer.
expect [250, 8000].all(
	|size| {
		b = band(size)
		rows = Bands.render(b)
		pixel_count = rows.fold(0.U64, |sum, row| sum + row.runs.fold(0.U64, |width, run| width + run.width.to_u64()))
		rows.len() == b.rows.to_u64() and pixel_count == size and Runs.unpack(render_band(b)) == Runs.patches(rows) and coalesce(pixels(size)).runs.len() == size
	},
)
