import Escape
import Palette
import Runs
import View

## Plan independent horizontal strips of a view. Each worker computes
## one strip and hands its rows to Runs for colour coalescing.
Bands := [].{
	Band : { index : U32, top : U32, rows : U32, view : View.Data }

	## Divide the height evenly with any extra rows at the beginning.
	## No band is empty, so every planned job has a row to draw.
	split : { height : U32, bands : U32, view : View } -> List(Band)
	split = |{ height, bands, view }| {
		if height == 0 {
			return []
		}
		count = bands.max(1).min(height)
		data = View.data(view)
		base = height // count
		extra = height % count
		var $result = List.with_capacity(count.to_u64())
		var $top = 0.U32
		for index in (0.U32).until(count) {
			rows = base + (if (index < extra) 1 else 0)
			$result = $result.append({ index, top: $top, rows, view: data })
			$top = $top + rows
		}
		$result
	}

	## Sample at pixel centres and return compact, UI-independent rows.
	render : Band -> List(Runs.RowRuns)
	render = |{ top, rows, view, .. }| {
		step = view.span / view.width.to_f64()
		left = view.cx - view.span / 2
		above = view.cy + step * view.height.to_f64() / 2
		var $result = List.with_capacity(rows.to_u64())
		for y in top.until(top + rows) {
			ci = above - (y.to_f64() + 0.5) * step
			var $counts = List.with_capacity(view.width.to_u64())
			# TODO(range-loop)
			var $x = 0.U32
			while $x < view.width {
				cr = left + ($x.to_f64() + 0.5) * step
				$counts = $counts.append(Escape.count({ cr, ci, limit: view.limit }))
				$x = $x + 1
			}
			$result = $result.append(Runs.of($counts, { y, limit: view.limit, palette_size: Palette.size }))
		}
		$result
	}
}

## A split with a remainder retains every row.
expect Bands.split({ height: 5, bands: 2, view: View.home }).map(|b| (b.top, b.rows)) == [(0, 3), (3, 2)]

## A height of zero produces no jobs. Extra jobs are capped at the height.
expect Bands.split({ height: 0, bands: 2, view: View.home }).is_empty() and Bands.split({ height: 2, bands: 9, view: View.home }).map(|b| b.rows) == [1, 1]
