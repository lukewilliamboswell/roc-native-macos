## Compute per-lap splits and mark their extremes.
Laps := [].{

	## Extremes are meaningful when at least two splits differ.
	Mark : [Fastest, Slowest, Ordinary]

	## A recorded lap with a stable number, total and split.
	Lap := { number : U64, at_ms : U64, split_ms : U64, mark : Mark }.{
		is_eq : _
	}

	## Number laps in capture order, then show the latest first. Clamp the
	## difference if a sample repeats or goes backwards.
	splits : List(U64) -> List(Lap)
	splits = |times| {
		timed = times.map_with_index(
			|at_ms, index| {
				previous = if (index == 0) 0 else times.get(index - 1) ?? 0
				{ number: index + 1, at_ms, split_ms: if (at_ms > previous) at_ms - previous else 0 }
			},
		)
		intervals = timed.map(|lap| lap.split_ms)
		fastest = intervals.min() ?? 0
		slowest = intervals.max() ?? 0
		timed.map(
			|lap| {
				mark = if fastest == slowest {
					Ordinary
				} else if lap.split_ms == fastest {
					Fastest
				} else if lap.split_ms == slowest {
					Slowest
				} else {
					Ordinary
				}
				Lap.{ number: lap.number, at_ms: lap.at_ms, split_ms: lap.split_ms, mark }
			},
		).sort_by(|lap| 18446744073709551615 - lap.number)
	}

}

## Read splits newest first and label the extremes by their own times.
expect Laps.splits([1000, 2500, 3100]) == [
	Laps.Lap.{ number: 3, at_ms: 3100, split_ms: 600, mark: Fastest },
	Laps.Lap.{ number: 2, at_ms: 2500, split_ms: 1500, mark: Slowest },
	Laps.Lap.{ number: 1, at_ms: 1000, split_ms: 1000, mark: Ordinary },
]

## A backwards or duplicate timestamp cannot produce a negative split.
expect Laps.splits([400, 200, 200]).map(|lap| lap.split_ms) == [0, 0, 400]

## Equal splits, including a lone lap, never earn competing labels.
expect Laps.splits([100, 200]).map(|lap| lap.mark) == [Ordinary, Ordinary] and Laps.splits([100]).map(|lap| lap.mark) == [Ordinary]
