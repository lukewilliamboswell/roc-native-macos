app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import logic.Bands
import logic.Escape
import logic.Palette
import logic.Runs
import logic.View
import star.Fuzz
import star.Star

target = Star.suite([band_partition, zoom_point, invalid_zoom, escape_count, run_coverage, saved_view, stored_text])

## Each row is assigned exactly once, and each requested job is nonempty.
band_partition = Fuzz.target_with({
	name: "band-partition",
	generator: { height: Fuzz.u64_in(0, 4096), bands: Fuzz.u64_in(0, 64) }.Fuzz,
	test: |input| {
		height = (input.height % 4097).to_u32_wrap()
		bands = (input.bands % 65).to_u32_wrap()
		parts = Bands.split({ height, bands, view: View.home })
		var $top = 0.U32
		var $index = 0.U32
		for part in parts {
			if part.top != $top or part.rows == 0 or part.index != $index {
				crash "Bands.split skipped or repeated a row."
			}
			$top = $top + part.rows
			$index = $index + 1
		}
		if ($top == height and $index == bands.max(1).min(height)) Fuzz.keep else crash "Bands.split returned the wrong number of rows or bands."
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "zero-height", revision: "1", make: || { height: 0, bands: 12 } }),
		Fuzz.example({ name: "zero-bands", revision: "1", make: || { height: 3, bands: 0 } }),
		Fuzz.example({ name: "clamped-bands", revision: "1", make: || { height: 3, bands: 7 } }),
		Fuzz.example({ name: "remainder", revision: "1", make: || { height: 151, bands: 8 } }),
	],
})

fraction = |n| (n % 1001).to_f64() / 1000 - 0.5

## Across the plot, zoom keeps the point under the pointer fixed. Undoing
## that zoom returns to the same view within the specified tolerance.
zoom_point = Fuzz.target_with({
	name: "zoom-point",
	generator: { x: Fuzz.u64_in(0, 1000), y: Fuzz.u64_in(0, 1000), z: Fuzz.u64_in(0, 32), f: Fuzz.u64_in(0, 10_000) }.Fuzz,
	test: |input| {
		span = View.home.span / (2.F64).pow((input.z % 33).to_f64())
		view = { ..View.home, span }
		factor = 1 + (input.f % 10001).to_f64() / 100
		at = { nx: fraction(input.x), ny: fraction(input.y) }
		zoomed = match View.zoom_at(view, { nx: at.nx, ny: at.ny, factor }) {
			Ok(next) => {
				if View.is_too_deep(next) {
					crash "A zoom below the floor was accepted."
				}
				next
			}
			Err(TooDeep) => {
				if View.is_too_deep({ ..view, span: span / factor }) {
					return Fuzz.keep
				}
				crash "A finite zoom above the floor was refused."
			}
			Err(InvalidInput) => crash "A finite zoom was called invalid."
		}
		old = View.point(view, at)
		new = View.point(zoomed, at)
		restored = View.zoom_at(zoomed, { nx: at.nx, ny: at.ny, factor: 1 / factor }) ?? crash "The reciprocal zoom was refused."
		if near(old.cr, new.cr) and near(old.ci, new.ci) and near(view.cx, restored.cx) and near(view.cy, restored.cy) and near(view.span, restored.span) {
			Fuzz.keep
		} else {
			crash "Zoom moved the point under the pointer."
		}
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "off-centre", revision: "1", make: || { x: 997, y: 37, z: 2, f: 534 } })],
})

near : F64, F64 -> Bool
near = |a, b| (a - b).abs() < 1e-6

## Invalid factors and pointer locations return a typed error.
invalid_zoom = Fuzz.target_with({
	name: "invalid-zoom",
	generator: Fuzz.u64,
	test: |bits| {
		nan = F64.from_bits(0x7FF8000000000000)
		infinity = F64.from_bits(0x7FF0000000000000)
		invalid = View.zoom_at(View.home, { factor: -(bits.to_f64()), nx: 0, ny: 0 })
		bad_factor = View.zoom_at(View.home, { factor: nan, nx: 0, ny: 0 })
		bad_point = View.zoom_at(View.home, { factor: 2, nx: 0, ny: infinity })
		if (invalid == Err(InvalidInput) and bad_factor == Err(InvalidInput) and bad_point == Err(InvalidInput)) Fuzz.keep else crash "Non-finite or nonpositive zoom input was accepted."
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "zero-factor", revision: "1", make: || 0.U64 })],
})

## Always obey the budget. The outside escapes at once and the origin
## remains inside for any positive limit.
escape_count = Fuzz.target_with({
	name: "escape-count",
	generator: { r: Fuzz.u64_in(0, 1000), i: Fuzz.u64_in(0, 1000), limit: Fuzz.u64_in(0, 1200) }.Fuzz,
	test: |input| {
		cr = 6 * fraction(input.r)
		ci = 6 * fraction(input.i)
		limit = (input.limit % 1201).to_u32_wrap()
		n = Escape.count({ cr, ci, limit })
		if n > limit or (limit > 0 and cr * cr + ci * ci > 4 and n != 1) or Escape.count({ cr: 0, ci: 0, limit }) != limit {
			crash "An escape count violated the iteration budget or radius."
		}
		Fuzz.keep
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "outside", revision: "1", make: || { r: 0, i: 1000, limit: 250 } })],
})

## Runs have no gaps, overlap or adjacent entries of the same colour.
## Expanding every run returns the palette index of each original pixel.
run_coverage = Fuzz.target_with({
	name: "run-coverage",
	generator: { counts: Fuzz.list(Fuzz.u64_in(0, 160), 128), ramp: Fuzz.u8_in(0, 40) }.Fuzz,
	test: |input| {
		counts = input.counts.map(|n| (n % 161).to_u32_wrap())
		limit = 100
		row = Runs.of(counts, { y: 13, limit, palette_size: input.ramp })
		var $expanded = []
		var $prev = First
		for run in row.runs {
			if run.x.to_u64() != $expanded.len() or run.width == 0 or run.width.to_u64() > counts.len() or $prev == Color(run.palette_index) {
				crash "A palette run overlapped, left a gap or could be merged."
			}
			$expanded = $expanded.concat(List.repeat(run.palette_index, run.width.to_u64()))
			$prev = Color(run.palette_index)
		}
		if (row.y == 13 and $expanded == counts.map(|n| Palette.index(n, limit, input.ramp))) Fuzz.keep else crash "Expanding the runs did not recover the pixels."
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "runs-at-both-ends", revision: "1", make: || { counts: [33, 33, 1, 7, 100, 100, 120], ramp: Palette.size } }),
		Fuzz.example({ name: "empty-row", revision: "1", make: || { counts: [], ramp: Palette.size } }),
	],
})

## The persisted view retains its coordinates even near the precision floor.
saved_view = Fuzz.target_with({
	name: "saved-view",
	generator: { x: Fuzz.u64, y: Fuzz.u64, zoom: Fuzz.u64_in(0, 36), detail: Fuzz.u8 }.Fuzz,
	test: |input| {
		view = {
			..View.home,
			cx: (input.x % 1000000007).to_f64() / 1000000007 - 0.5,
			cy: (input.y % 1000000007).to_f64() / 1000000007 - 0.5,
			span: View.home.span / (2.F64).pow((input.zoom % 37).to_f64()),
			limit: View.details.get(input.detail.to_u64() % View.details.len()) ?? View.home.limit,
		}
		if (View.decode(View.encode(view)) == Ok(view)) Fuzz.keep else crash "Storage changed a saved view: ${View.encode(view)}"
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "near-floor", revision: "1", make: || { x: 73928374, y: 183343329, zoom: 36, detail: 3 } })],
})

## Arbitrary text and corrupt headers never panic. Any valid decoded view
## also survives normalisation, and non-finite values are always refused.
stored_text = Fuzz.target_with({
	name: "stored-text",
	generator: Fuzz.str,
	test: |text| {
		if View.decode("1;${text};nan;inf;320;200;250") != Err(BadView) {
			crash "Non-finite storage was accepted."
		}
		match View.decode(text) {
			Err(BadView) => Fuzz.keep
			Ok(view) => if (View.decode(View.encode(view)) == Ok(view)) Fuzz.keep else crash "Decoded storage was unstable."
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "malformed", revision: "1", make: || "1;0;320;not a view" }),
		Fuzz.example({ name: "non-finite", revision: "1", make: || "1;0;0;1e999;320;200;250" }),
		Fuzz.example({ name: "out-of-range", revision: "1", make: || "1;7;0;3.4;320;200;250" }),
	],
})
