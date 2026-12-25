import Palette

## Compress one row into adjacent stretches of the same colour. The
## page can draw each stretch with a single rectangle.
Runs := [].{
	Run : { x : U32, width : U32, palette_index : U8 }
	RowRuns : { y : U32, runs : List(Run) }

	## Merge adjacent pixels with the same palette index. Width counts
	## cells rather than recording the right endpoint.
	of : List(U32), { y : U32, limit : U32, palette_size : U8 } -> RowRuns
	of = |counts, { y, limit, palette_size }| {
		if counts.is_empty() {
			return { y, runs: [] }
		}
		var $runs = List.with_capacity(counts.len())
		var $x = 0.U32
		var $start = 0.U32
		var $color = Palette.index(counts.first() ?? 0, limit, palette_size)
		for count in counts {
			color = Palette.index(count, limit, palette_size)
			if color != $color {
				$runs = $runs.append({ x: $start, width: $x - $start, palette_index: $color })
				$start = $x
				$color = color
			}
			$x = $x + 1
		}
		{ y, runs: $runs.append({ x: $start, width: $x - $start, palette_index: $color }) }
	}
	Patch : { x : U32, y : U32, width : U32, height : U32, palette_index : U8 }

	## Merge runs with matching spans and colours in consecutive rows.
	## Together the rectangles cover every point, so nothing under them shows.
	patches : List(RowRuns) -> List(Patch)
	patches = |rows| {
		var $complete = []
		var $active = []
		for row in rows {
			var $next = List.with_capacity(row.runs.len())
			var $at = 0.U64
			for run in row.runs {
				var $patch = { x: run.x, y: row.y, width: run.width, height: 1.U32, palette_index: run.palette_index }
				while $at < $active.len() {
					previous = $active.get($at) ?? crash "A patch index escaped the active row."
					if previous.x > run.x {
						break
					}
					$at = $at + 1
					if previous.x == run.x and previous.y + previous.height == row.y and previous.width == run.width and previous.palette_index == run.palette_index {
						$patch = { ..previous, height: previous.height + 1 }
						break
					}
					$complete = $complete.append(previous)
				}
				$next = $next.append($patch)
			}
			for previous in $active.drop_first($at) {
				$complete = $complete.append(previous)
			}
			$active = $next
		}
		$complete.concat($active)
	}

	## The app's band grid fits in seven bytes per rectangle: two
	## little-endian 16-bit horizontal fields and three 8-bit fields.
	## The worker sends the rectangles together as one byte string.
	pack : List(Patch) -> List(U8)
	pack = |rects| {
		var $bytes = List.with_capacity(rects.len() * 7)
		for r in rects {
			$bytes = $bytes
				.append(r.x.to_u8_wrap()).append(r.x.shr_zf_wrap(8).to_u8_wrap())
				.append(r.width.to_u8_wrap()).append(r.width.shr_zf_wrap(8).to_u8_wrap())
				.append(r.y.to_u8_wrap()).append(r.height.to_u8_wrap()).append(r.palette_index)
		}
		$bytes
	}

	## Recover the exact rectangle coordinates sent by a band worker.
	unpack : List(U8) -> List(Patch)
	unpack = |bytes| Runs.map_packed(bytes, |patch| patch)

	## Convert packed rectangles directly to the caller's representation.
	map_packed : List(U8), (Patch -> a) -> List(a)
	map_packed = |bytes, convert| {
		if bytes.len() % 7 != 0 {
			crash "The band answer contains a partial rectangle."
		}
		count = bytes.len() // 7
		var $patches = List.with_capacity(count)
		var $i = 0.U64
		while $i < count {
			match bytes.sublist({ start: $i * 7, len: 7 }) {
				[x0, x1, w0, w1, y, h, color] => {
					$patches = $patches.append(
						convert({
							x: x0.to_u32() + x1.to_u32() * 256,
							width: w0.to_u32() + w1.to_u32() * 256,
							y: y.to_u32(),
							height: h.to_u32(),
							palette_index: color,
						}),
					)
				}
				_ => crash "A worker rectangle has fewer than seven bytes."
			}
			$i = $i + 1
		}
		$patches
	}

}

## Keep the last run, including when it is the only pixel of its colour.
expect Runs.of([100, 100, 1], { y: 7, limit: 100, palette_size: 18 }) == { y: 7, runs: [{ x: 0, width: 2, palette_index: 0 }, { x: 2, width: 1, palette_index: 2 }] }

## Do not create an empty run for an empty row.
expect Runs.of([], { y: 2, limit: 100, palette_size: 18 }) == { y: 2, runs: [] }

## Adjacent spans merge only while their position, width and colour agree.
## A missing row cannot be bridged.
expect {
	palette_size = 18.U8
	limit = 100.U32
	bands = [
		Runs.of([1, 1, 100, 2], { y: 4, limit, palette_size }),
		Runs.of([1, 1, 100, 1], { y: 5, limit, palette_size }),
		Runs.of([1, 1, 100, 1], { y: 7, limit, palette_size }),
	]
	patches = Runs.patches(bands)
	patches.sort_by(|p| p.y * 4 + p.x) == [
		{ x: 0, y: 4, width: 2, height: 2, palette_index: 2 },
		{ x: 2, y: 4, width: 1, height: 2, palette_index: 0 },
		{ x: 3, y: 4, width: 1, height: 1, palette_index: 3 },
		{ x: 3, y: 5, width: 1, height: 1, palette_index: 2 },
		{ x: 0, y: 7, width: 2, height: 1, palette_index: 2 },
		{ x: 2, y: 7, width: 1, height: 1, palette_index: 0 },
		{ x: 3, y: 7, width: 1, height: 1, palette_index: 2 },
	]
}

## Wide runs and their columns use both horizontal bytes on the wire.
expect {
	patches = [
		{ x: 0, y: 90, width: 320, height: 10, palette_index: 2 },
		{ x: 319, y: 199, width: 1, height: 1, palette_index: 17 },
	]
	Runs.unpack(Runs.pack(patches)) == patches
}
