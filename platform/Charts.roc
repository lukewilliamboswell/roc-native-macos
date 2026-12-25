import Engine exposing [Elem, Signal]
import Format
import Ui

## Draw an app's own numbers as a chart, with axes and names. VoiceOver reads
## a name and a value for each bar and each sample.
##
## A chart is a plain value. Make it with [bars] or [lines] where the numbers change, and show it with
## [view], which draws it on a `Ui.surface`, follows its size and answers the pointer.
Charts := [].{

	## Numbers with a name, one for each category. The `Usual` colours are the system's, in a
	## fixed order whose neighbours differ for any colour vision. `Each` gives every bar a
	## colour of its own, and the legend then shows the name alone. Say in words what a
	## colour means.
	Series := {
		name : Str,
		values : List(F64),
		colors : [Usual, Same(Ui.Color), Each(List(Ui.Color))] ?? Usual,
	}.{
		is_eq : _
	}

	## `label` is the chart's name for VoiceOver, and `categories` are the names under the bars.
	BarData : { label : Str, categories : List(Str), series : List(Series) }

	## One number at a place from left to right. `x` can be a time.
	Sample : { x : F64, y : F64 }

	## A line through samples whose `x` never falls.
	Line := {
		name : Str,
		samples : List(Sample),
		color : [Usual, Same(Ui.Color)] ?? Usual,
	}.{
		is_eq : _
	}

	## `label` is the chart's name for VoiceOver. The titles say what the numbers are, with
	## their unit, below the chart and above it.
	LineData := { label : Str, series : List(Line), x_title : Str ?? "", y_title : Str ?? "" }.{
		is_eq : _
	}

	## `index` counts from 0. A number is out of range when it is not finite, or further than
	## 1,000,000,000,000,000 from zero, and a sample is out of order when its `x` is less than
	## the one before. When there are too many values, group them first: a bar for each week,
	## say, and not for each day. For lines, [reduce] does it.
	ChartError : [
		NoLabel,
		TooManySeries({ series : U64, most : U64 }),
		WrongCount({ series : Str, values : U64, categories : U64 }),
		OutOfRange({ series : Str, index : U64 }),
		OutOfOrder({ series : Str, index : U64 }),
		TooMany({ values : U64, most : U64 }),
	]

	## A chart that [view] can show.
	Chart :: [Bars(BarData), Lines(LineData)].{
		is_eq : _
	}

	## Bars that stand on zero, side by side in each category. Without categories there are
	## only axes. A chart has room for 8 series and 1,024 bars. More would be thinner than a
	## point on most screens.
	bars : BarData -> Try(Chart, ChartError)
	bars = |data| {
		named(data.label, data.series.len())?
		count = data.categories.len()
		total = count * data.series.len()
		if total > most_values {
			return Err(TooMany({ values: total, most: most_values }))
		}
		for one in data.series {
			if one.values.len() != count {
				return Err(WrongCount({ series: one.name, values: one.values.len(), categories: count }))
			}
			match one.values.find_first_index(|value| !in_range(value)) {
				Ok(index) => {
					return Err(OutOfRange({ series: one.name, index }))
				}
				Err(_) => {}
			}
		}
		Ok(Chart.(Bars(data)))
	}

	## Lines on two axes of numbers. The axis at the side covers the lines, and has zero only when
	## they come near it. A chart has room for 8 series and 8,192 samples in all.
	lines : LineData -> Try(Chart, ChartError)
	lines = |data| {
		named(data.label, data.series.len())?
		total = data.series.fold(0, |sum, one| sum + one.samples.len())
		if total > most_samples {
			return Err(TooMany({ values: total, most: most_samples }))
		}
		for one in data.series {
			var $index = 0.U64
			var $before = -1e15.F64
			for { x, y } in one.samples {
				if !(in_range(x) and in_range(y)) {
					return Err(OutOfRange({ series: one.name, index: $index }))
				}
				if x < $before {
					return Err(OutOfOrder({ series: one.name, index: $index }))
				}
				$before = x
				$index = $index + 1
			}
		}
		Ok(Chart.(Lines(data)))
	}

	## Fewer samples that draw the same line. Call it in a job with all samples of a line, in
	## order, and send the page the answer. It keeps the first and the last sample, and the
	## lowest and the highest in each of `columns` equal parts between them, so no peak is
	## lost. That is at most two for each column and two more. A column for each point of the
	## chart's width is enough. Share the columns among several lines, because a chart has
	## room for 8,192 samples in all. A sample that [lines] refuses is kept, and the `index` of
	## the error then counts in the answer.
	reduce : List(Sample), U32 -> List(Sample)
	reduce = |samples, columns| match samples {
		[first, .., last] if samples.len() > columns.to_u64() * 2 => extremes(samples, first, last, columns.max(1).to_f64())
		_ => samples
	}

	## How a chart writes its numbers. `In(boot.region)` writes them as the user's region does,
	## and those near zero with an exponent, such as `2.5e-10`.
	## `Written` is a function of the app's own, for money or a time.
	Numbers : [In(Format.Region), Written(F64 -> Str)]

	## `numbers` writes the values, and `x_numbers` the places of a line's samples.
	## `text_color` is for the names and numbers at the plot, on a ground of the app's own.
	Props(ctx) := {
		numbers : Numbers ?? In(Format.en_us),
		x_numbers : Numbers ?? In(Format.en_us),
		width : Ui.Length ?? Fill,
		height : Ui.Length ?? Fixed(200),
		text_color : Ui.Color ?? SecondaryLabel,
	}

	## Show a chart. A new one is drawn on the same view. The bar or the sample nearest to the
	## pointer says its name and its value.
	view : Signal(ctx, Chart), Props(ctx) -> Elem(ctx)
	view = |chart, props| {
		numbers = { x: props.x_numbers, y: props.numbers }
		Engine.state(
			no_size,
			|size| Engine.derive(
				chart.lift().map2(
					size.signal(),
					|shown, now| {
						room = room_of(now)
						{ shown, room, drawing: draw(shown, room, numbers) }
					},
				),
				# The place of the pointer has a state of its own, so a move draws the readout alone.
				|made| Engine.state(
					Outside,
					|pointer| {
						drawing = made.lift().map(|all| all.drawing)
						pointed = made.lift().map2(pointer.signal(), |{ shown, room, drawing: { plot, .. } }, now| readout(shown, plot, now, room, numbers))
						Ui.overlay(
							{ horizontal: Fill, vertical: Fill, padding: All(0), width: props.width, height: props.height },
							Ui.surface(
								drawing.map(|d| if (props.text_color == SecondaryLabel) d.marks else d.marks.map(|mark| colored(mark, props.text_color))),
								{
									description: Described({ label: made.lift().map(|{ shown, .. }| label_of(shown)), details: drawing.map(|d| d.details) }),
									regions: drawing.map(|d| d.regions),
									width: props.width,
									height: props.height,
									on_size: Handled(size.set_value(|_, now| now).lift().lift()),
									on_hover: Handled(pointer.set_value(|_, now| now)),
								},
							),
							Engine.when(pointed.map(|marks| !marks.is_empty()), || Ui.surface(pointed, { description: Decorative, width: Fill, height: Fill }), Ui.empty),
						)
					},
				),
			),
		)
	}
}

## The largest drawing of a surface that keeps a picture, on a Retina screen.
room_of : { width : U32, height : U32 } -> Room
room_of = |{ width, height }| { width: width.to_f64().min(8192), height: height.to_f64().min(8192) }

label_of : Charts.Chart -> Str
label_of = |chart| match chart {
	Charts.Chart.(Bars(data)) => data.label
	Charts.Chart.(Lines(data)) => data.label
}

named : Str, U64 -> Try({}, [NoLabel, TooManySeries({ series : U64, most : U64 })])
named = |label, series|
	if label.trim().is_empty() {
		Err(NoLabel)
	} else if series > most_series {
		Err(TooManySeries({ series, most: most_series }))
	} else {
		Ok({})
	}

no_size : { width : U32, height : U32 }
no_size = { width: 0, height: 0 }

## As many as there are usual colours that a person can tell apart.
most_series : U64
most_series = 8

## A surface has as many parts for VoiceOver.
most_values : U64
most_values = 1024

## As many samples as a person may step through with VoiceOver. More have a summary.
most_parts : U64
most_parts = 256

## One for each point of the widest chart, and an eighth of what a surface draws.
most_samples : U64
most_samples = 8192

in_range : F64 -> Bool
in_range = |value| value.is_finite() and value.abs() <= 1e15

# --- The scale ---

## The lines of an axis, at whole steps of 1, 2, 2.5 or 5 times a power of ten.
Axis : { low : F64, high : F64, step : F64, ticks : List(F64) }

## From the last line at or below the lowest number to the first at or above the highest, with about
## `spaces` between them. The steps are those of ChartCore in roc-native-windows.
axis : { low : F64, high : F64 }, U64 -> Axis
axis = |{ low, high }, spaces| {
	(from, to) = spread({ low, high }, FromZero)
	step = nice_step((to - from) / spaces.max(1).to_f64())
	first = floor(from / step)
	last = (0 - floor(0 - to / step)).max(first + 1)
	lines = floor_index(last - first) + 1
	{ low: first * step, high: last * step, step, ticks: (0.U64).until(lines).fold([], |all, i| all.append((first + i.to_f64()) * step)) }
}

## Whether numbers are further apart than the rounding of a calculation puts equal ones.
## A step between closer ones could be too small to count with.
differ : { low : F64, high : F64 } -> Bool
differ = |{ low, high }| high - low > 1e-12 * low.abs().max(high.abs())

## The numbers that an axis covers, which always differ. Equal ones reach from zero, or have
## some room around them, and more of it around a large number, so that there are steps to count.
spread : { low : F64, high : F64 }, [FromZero, Around] -> (F64, F64)
spread = |{ low, high }, equal| match equal {
	_ if differ({ low, high }) => (low, high)
	FromZero => if (high > 0) (0, high) else if (low < 0) (low, 0) else (0, 1)
	Around => {
		room = (0.5.F64).max(1e-11 * low.abs().max(high.abs()))
		(low - room, high + room)
	}
}

nice_step : F64 -> F64
nice_step = |least| {
	var $power = 1.F64
	while $power * 10 <= least {
		$power = $power * 10
	}
	while $power > least and $power > 1e-300 {
		$power = $power / 10
	}
	power = $power
	[1.F64, 2, 2.5, 5].map(|part| part * power).find_first(|step| step >= least) ?? 10 * power
}

floor : F64 -> F64
floor = |value| value.floor_to_i64_try().map_ok(|whole| whole.to_f64()) ?? value

floor_index : F64 -> U64
floor_index = |value| (value.floor_to_i64_try() ?? 0).max(0).to_u64_wrap()

expect axis({ low: 0, high: 87 }, 5) == { low: 0, high: 100, step: 20, ticks: [0, 20, 40, 60, 80, 100] }
expect axis({ low: -3, high: 9 }, 5) == { low: -5, high: 10, step: 2.5, ticks: [-5, -2.5, 0, 2.5, 5, 7.5, 10] }
expect axis({ low: 0, high: 0 }, 2).ticks == [0, 0.5, 1]
expect axis({ low: 5, high: 5 }, 5).low == 0
expect axis({ low: -1e15, high: 1e15 }, 4).ticks.len() == 5
expect axis({ low: 0, high: 5e-324 }, 4).ticks.len() < 20
expect axis({ low: 0.11, high: 0.11000000000000001 }, 4).low == 0
expect axis({ low: 5, high: 5.0000000001 }, 4).ticks.len() < 10

## An axis always has a height, and covers its numbers up to rounding.
expect {
	next_to = |value| (value, value * 1.0000000000000002)
	pairs = [
		(0, 0),
		(7, 7),
		(-7, -7),
		(1e15, 1e15),
		(-1e15, -1e15),
		(1e-300, 1e-300),
		(5e-324, 5e-324),
		(-5e-324, 5e-324),
		(1e-310, 2e-310),
		(-1e15, 1e15),
		(1e15 - 1, 1e15),
		(0.11, 0.1 * 1.1),
		next_to(0.3),
		next_to(1e15 / 3),
		next_to(1e-20),
		(-0.3 * 1.0000000000000002, -0.3),
		(1, 1.000000000001),
		(1, 1.0000000000011),
		(-1e-300, 1e15),
	]
	pairs.all(
		|(low, high)| [1, 2, 4, 12].all(
			|spaces| {
				made = axis({ low, high }, spaces)
				room = made.high - made.low
				room.is_finite() and room > 0 and ((high - made.low) / room).is_finite() and made.low - low <= room * 1e-3 and high - made.high <= room * 1e-3 and made.ticks.len() >= 2 and made.ticks.len() < 40
			},
		),
	)
}

# --- Numbers ---

## The places after the separator that whole multiples of this step need.
places : F64 -> U8
places = |step| {
	var $places = 0.U8
	var $scaled = step
	while $places < 9 and ($scaled - floor($scaled + 0.5)).abs() > 1e-6 * $scaled {
		$places = $places + 1
		$scaled = $scaled * 10
	}
	$places
}

## A number as [Format.decimal] writes it. A Dec has 18 places, so one near zero with more
## digits than that is rounded to 12 first.
decimal : F64, [Exactly(U8), UpTo(U8)], Format.Region -> Str
decimal = |value, shown, region| {
	exact = match Dec.from_str(value.to_str()) {
		Ok(same) => Ok(same)
		Err(_) => (value * 1e12 + 0.5).floor_to_i64_try().map_ok(|whole| whole.to_dec() / 1_000_000_000_000)
	}
	match exact {
		Ok(number) => Format.decimal(number, shown, region)
		Err(_) => value.to_str()
	}
}

## A number near zero, as so many times ten to the power of minus `power`.
with_power : F64, U64, Format.Region -> Str
with_power = |value, power, region|
	if value == 0 {
		"0"
	} else {
		"${decimal((0.U64).until(power).fold(value, |scaled, _| scaled * 10), UpTo(9), region)}e-${power.to_str()}"
	}

## The power that brings this number, which is not zero, to 1 or more.
power_of : F64 -> U64
power_of = |value| {
	var $power = 0.U64
	var $scaled = value.abs()
	while $scaled < 0.9999999999 and $power < 324 {
		$scaled = $scaled * 10
		$power = $power + 1
	}
	$power
}

## Writes the numbers at the lines of an axis.
line_text : Charts.Numbers, Axis -> (F64 -> Str)
line_text = |numbers, { low, high, step, .. }| match numbers {
	Written(write) => write
	In(region) => {
		wanted = places(step)
		if (step - floor(step / 1e-9 + 0.5) * 1e-9).abs() > 1e-6 * step {
			# The largest number decides, so that a small step between large numbers adds no digits before the separator.
			power = power_of(low.abs().max(high.abs()))
			|value| if (power == 0) decimal(value, UpTo(9), region) else with_power(value, power, region)
		} else {
			|value| decimal(value, Exactly(wanted), region)
		}
	}
}

value_text : Charts.Numbers -> (F64 -> Str)
value_text = |numbers| match numbers {
	Written(write) => write
	In(region) => |value| if (value.abs() < 1e-6) with_power(value, power_of(value), region) else decimal(value, UpTo(9), region)
}

line_texts : F64, U64 -> List(Str)
line_texts = |high, spaces| {
	made = axis({ low: 0, high }, spaces)
	made.ticks.map(line_text(In(Format.en_us), made))
}

expect {
	made = axis({ low: 5, high: 5.0000000001 }, 4)
	made.ticks.map(line_text(In(Format.en_us), made)).all(|text| text.count_utf8_bytes() <= 11)
}

expect [1.F64, 2.5, 0.5, 0.025, 20000].map(places) == [0, 1, 1, 3, 0]
expect [0.1.F64 + 0.2, -1234.5, 1e15, 600000000.123, 0, -0.00000025].map(value_text(In(Format.en_us))) == ["0.3", "-1,234.5", "1,000,000,000,000,000", "600,000,000.123", "0", "-2.5e-7"]
expect [0.01.F64 / 3, 0.0012345678901234567, 0.02 / 3, -0.01 / 3].map(value_text(In(Format.en_us))) == ["0.003333333", "0.001234568", "0.006666667", "-0.003333333"]
expect [-1e15.F64, -999999999999.25, 1e15 / 3].map(value_text(In(Format.en_us))) == ["-1,000,000,000,000,000", "-999,999,999,999.25", "333,333,333,333,333.3"]
expect line_texts(0.003, 12).drop_first(8) == ["0.00200", "0.00225", "0.00250", "0.00275", "0.00300"]
expect line_texts(0.0007, 5) == ["0.0000", "0.0002", "0.0004", "0.0006", "0.0008"]
expect line_texts(1e-9, 4) == ["0", "0.25e-9", "0.5e-9", "0.75e-9", "1e-9"]
expect line_texts(0.004, 4) == ["0.000", "0.001", "0.002", "0.003", "0.004"]

# --- The drawing ---

Drawing : { marks : List(Ui.Mark), regions : List(Ui.Region), details : [NoDetails, Details(Str)], plot : [NoPlot, Plot(Plot)] }

nothing : Drawing
nothing = { marks: [], regions: [], details: NoDetails, plot: NoPlot }

draw : Charts.Chart, Room, { x : Charts.Numbers, y : Charts.Numbers } -> Drawing
draw = |chart, room, numbers| match chart {
	Charts.Chart.(Bars(data)) => draw_bars(data, room, numbers.y)
	Charts.Chart.(Lines(data)) => draw_lines(data, room, numbers)
}

## Where the numbers of a chart are on its surface. `x` is what the sides stand for, and `y` the
## bottom and the top.
Plot : { left : F64, right : F64, top : F64, bottom : F64, x : (F64, F64), y : (F64, F64) }

across : Plot, F64 -> F64
across = |{ left, right, x: (from, to), .. }, value| left + (value - from) * (right - left) / (to - from)

place : Plot, F64 -> F64
place = |{ top, bottom, y: (low, high), .. }, value| bottom - (value - low) * (bottom - top) / (high - low)

text_size : F64
text_size = 11

## About how wide a text is. The chart leaves this room, and the host cuts what is wider.
room_for : Str -> F64
room_for = |text| text.to_utf8().fold(0, |room, byte| room + (if (byte >= 224) 12 else if (byte < 128 or byte >= 192) 7 else 0))

colored : Ui.Mark, Ui.Color -> Ui.Mark
colored = |mark, color| match mark {
	Text(text) => Text({ ..text, color })
	other => other
}

## A text in the look of all names and numbers of a chart. The host cuts it to its room, and
## this first to what could have some, because each byte counts for a drawing.
written : Ui.SceneText -> Ui.Mark
written = |text| {
	room = match text.max_width {
		AtMost(width) => floor_index(width) * 4
		Unbounded => most_bytes
	}
	Text({ ..text, text: cut(text.text, room.min(most_bytes)), color: SecondaryLabel, size: text_size })
}

## The names of three lines have room above each other.
least_height : F64
least_height = 40

most_bytes : U64
most_bytes = 512

## The start of a text, in whole characters.
cut : Str, U64 -> Str
cut = |text, most| {
	if text.count_utf8_bytes() <= most {
		return text
	}
	bytes = text.to_utf8()
	var $end = most
	while $end > 0 and (bytes.get($end) ?? 0) // 64 == 2 {
		$end = $end - 1
	}
	"${Str.from_utf8(bytes.take_first($end)) ?? ""}…"
}

expect cut("abcdef", 6) == "abcdef" and cut("abcdef", 3) == "abc…"
expect cut("aéé", 4) == "aé…" and cut("éé", 1) == "…"

widest : List(Str) -> F64
widest = |texts| texts.fold(0, |most, text| most.max(room_for(text)))

## What charts have in common: the lines of the axis with their numbers, the legend, and the room
## that is left. `above` and `below` are the heights that the chart itself needs there.
Frame : { grid : List(Ui.Mark), numbers : List(Ui.Mark), legend : List(Ui.Mark), plot : Plot }

frame : { series : List(Named), above : F64, below : F64, x : (F64, F64), low : F64, high : F64, numbers : Charts.Numbers }, Room -> Try(Frame, [NoRoom])
frame = |{ series, above, below, x, low, high, numbers }, { width, height }| {
	top = above + (if (series.len() > 1) 28 else 8)
	bottom = height - below
	if width < 1 or bottom - top < least_height {
		return Err(NoRoom)
	}
	scale = axis({ low, high }, floor_index((bottom - top) / 40).max(2).min(12))
	if !(scale.high > scale.low) {
		return Err(NoRoom)
	}
	names = scale.ticks.map(line_text(numbers, scale))
	left = (widest(names) + 8).min(width / 3)
	right = width - 4
	plot = { left, right, top, bottom, x, y: (scale.low, scale.high) }
	Ok({
		grid: scale.ticks.map(
			|tick| {
				# The middle of a point, so that the line is sharp.
				y = floor(place(plot, tick)) + 0.5
				Stroke(Polyline([{ x: left, y }, { x: right, y }]), { color: if (tick == 0) TertiaryLabel else Separator, width: Value(1) })
			},
		),
		numbers: scale.ticks.map2(names, |tick, text| written({ text, at: { x: left - 6, y: place(plot, tick) }, digits: Monospaced, anchor: Right, max_width: AtMost(left - 6) })),
		legend: legend(series, { left, right }),
		plot,
	})
}

Room : { width : F64, height : F64 }

draw_bars : Charts.BarData, Room, Charts.Numbers -> Drawing
draw_bars = |data, room, numbers| {
	count = data.categories.len()
	range = data.series.fold({ low: 0, high: 0 }, |all, one| one.values.fold(all, |{ low, high }, value| { low: low.min(value), high: high.max(value) }))
	series = data.series.map_with_index(
		|one, i| match one.colors {
			Usual => { name: one.name, color: Color(usual_color(i)) }
			Same(color) => { name: one.name, color: Color(color) }
			Each(_) => { name: one.name, color: Many }
		},
	)
	match frame({ series, above: 0, below: if (count > 0) 20 else 8, x: (0, count.max(1).to_f64()), low: range.low, high: range.high, numbers }, room) {
		Err(NoRoom) => nothing
		Ok({ grid, numbers: beside, legend: key, plot }) => {
			shown = data.categories.map_with_index(|_, i| data.series.map_with_index(|_, s| bar_at(data, plot, i, s))).join()
			write = value_text(numbers)
			{
				marks: grid
					.concat(shown.map(|bar| Fill(bar_shape(bar.area, bar.value), bar.color)))
					.concat(beside)
					.concat(names_below(data.categories, { left: plot.left, step: across(plot, 1) - plot.left, width: room.width, y: plot.bottom + 4, most: 64 }))
					.concat(key),
				regions: shown.map(|bar| { key: bar.key, label: bar.name, value: Value(write(bar.value)), area: bar.area }),
				details: NoDetails,
				plot: Plot(plot),
			}
		}
	}
}

Bar : { key : Str, name : Str, value : F64, color : Ui.Color, area : Ui.Area }

## How the bars of a category stand, in points.
Group : { step : F64, thick : F64, gap : F64, width : F64 }

group_of : Charts.BarData, Plot -> Group
group_of = |data, plot| {
	many = data.series.len().max(1).to_f64()
	step = across(plot, 1) - plot.left
	# A bar is 24 points wide at most, and 2 points from its neighbour while there is room for that.
	gap = if (step / many > 6) 2 else 0
	thick = ((step * 0.8 - gap * (many - 1)) / many).max(0.5).min(24)
	{ step, thick, gap, width: thick * many + gap * (many - 1) }
}

bar_at : Charts.BarData, Plot, U64, U64 -> Bar
bar_at = |data, plot, i, s| {
	{ step, thick, gap, width } = group_of(data, plot)
	one = data.series.get(s) ?? { name: "", values: [] }
	category = data.categories.get(i) ?? ""
	value = one.values.get(i) ?? 0
	zero = place(plot, 0)
	y = place(plot, value)
	{
		key: "${i.to_str()} ${s.to_str()}",
		name: if (data.series.len() > 1) "${category}, ${one.name}" else category,
		value,
		color: match one.colors {
			Usual => usual_color(s)
			Same(color) => color
			Each(colors) => colors.get(i) ?? usual_color(s)
		},
		area: { x: plot.left + step * (i.to_f64() + 0.5) - width / 2 + s.to_f64() * (thick + gap), y: y.min(zero), width: thick, height: (y - zero).abs() },
	}
}

## The corners at the end that shows the value are round, and the foot is square.
bar_shape : Ui.Area, F64 -> Ui.Shape
bar_shape = |area, value| {
	r = (4.F64).min(area.height).min(area.width / 2)
	if r < 2 {
		return Rect(area)
	}
	left = area.x
	right = area.x + area.width
	(foot, end, inward) = if (value >= 0) (area.y + area.height, area.y, r) else (area.y, area.y + area.height, 0 - r)
	Path([
		MoveTo({ x: left, y: foot }),
		LineTo({ x: left, y: end + inward }),
		QuadTo({ x: left, y: end }, { x: left + r, y: end }),
		LineTo({ x: right - r, y: end }),
		QuadTo({ x: right, y: end }, { x: right, y: end + inward }),
		LineTo({ x: right, y: foot }),
		Close,
	])
}

## The names below a chart. Where they don't all fit, every second, third or later one is shown,
## and none that the edge of the chart would cut. One with room for `most` may be cut.
names_below : List(Str), { left : F64, step : F64, width : F64, y : F64, most : F64 } -> List(Ui.Mark)
names_below = |names, { left, step, width, y, most }| {
	every = 1 + floor_index((widest(names) + 6).min(most) / step - 0.001)
	room = step * every.to_f64() - 6
	names.map_with_index(
		|text, i| {
			x = left + step * (i.to_f64() + 0.5)
			here = room.min(2 * x.min(width - x))
			if i % every == 0 and (every == 1 or here >= room.min(room_for(text))) {
				[written({ text, at: { x, y }, anchor: Top, max_width: AtMost(here) })]
			} else {
				[]
			}
		},
	).join()
}

Named : { name : Str, color : [Many, Color(Ui.Color)] }

## A square of its colour and a name for each series, when there is more than one.
legend : List(Named), { left : F64, right : F64 } -> List(Ui.Mark)
legend = |series, { left, right }| {
	if series.len() < 2 {
		return []
	}
	step = ((right - left) / series.len().to_f64()).min(widest(series.map(|one| one.name)) + 32)
	series.map_with_index(
		|{ name, color }, i| {
			x = left + step * i.to_f64()
			match color {
				Color(one) => [
					Fill(Rect({ x, y: 5, width: 10, height: 10 }), one),
					written({ text: name, at: { x: x + 15, y: 10 }, anchor: Left, max_width: AtMost(step - 21) }),
				]
				Many => [written({ text: name, at: { x, y: 10 }, anchor: Left, max_width: AtMost(step - 6) })]
			}
		},
	).join()
}

# --- Lines ---

draw_lines : Charts.LineData, Room, { x : Charts.Numbers, y : Charts.Numbers } -> Drawing
draw_lines = |data, room, numbers| {
	all = data.series.map(|one| one.samples).join()
	y = range_of(all.map(|sample| sample.y))
	x = spread(range_of(all.map(|sample| sample.x)), Around)
	series = data.series.map_with_index(|one, i| { name: one.name, color: Color(line_color(one, i)) })
	x_title = title(data.x_title, |text| { text, at: { x: room.width / 2, y: room.height - 9 }, max_width: AtMost(room.width - 8) })
	y_title = title(data.y_title, |text| { text, at: { x: 2, y: if (series.len() > 1) 30 else 10 }, anchor: Left, max_width: AtMost(room.width - 8) })
	above = if (y_title.is_empty()) 0 else 20
	below = (if (all.is_empty()) 8 else 20) + (if (x_title.is_empty()) 0 else 18)
	match frame({ series, above, below, x, low: y.low, high: y.high, numbers: numbers.y }, room) {
		Err(NoRoom) => nothing
		Ok({ grid, numbers: beside, legend: key, plot }) => {
			point = |sample| { x: across(plot, sample.x), y: place(plot, sample.y) }
			{
				marks: grid
					.concat(data.series.map_with_index(|one, i| line_mark(one.samples.map(point), line_color(one, i))).join())
					.concat(beside)
					.concat(if (all.is_empty()) [] else places_below(plot, room.width, numbers.x))
					.concat(key)
					.concat(x_title)
					.concat(y_title),
				regions: if (all.len() <= most_parts) samples_in(data, point, numbers) else [],
				details: details(data, if (all.len() <= most_parts) [] else data.series.map(|one| summary(one, numbers))),
				plot: Plot(plot),
			}
		}
	}
}

range_of : List(F64) -> { low : F64, high : F64 }
range_of = |values| match values {
	[] => { low: 0, high: 0 }
	[first, ..] => values.fold({ low: first, high: first }, |{ low, high }, value| { low: low.min(value), high: high.max(value) })
}

line_color : Charts.Line, U64 -> Ui.Color
line_color = |line, index| match line.color {
	Usual => usual_color(index)
	Same(color) => color
}

title : Str, (Str -> Ui.SceneText) -> List(Ui.Mark)
title = |text, at| if (text.is_empty()) [] else [written(at(text))]

## A line, or a dot where one sample is all there is.
line_mark : List(Ui.Point), Ui.Color -> List(Ui.Mark)
line_mark = |points, color| match points {
	[] => []
	[{ x, y }] => [Fill(Oval({ x: x - 3, y: y - 3, width: 6, height: 6 }), color)]
	_ => [Stroke(Polyline(points), { color, width: Value(2) })]
}

## The numbers below the lines, at whole steps, with about 80 points for each.
places_below : Plot, F64, Charts.Numbers -> List(Ui.Mark)
places_below = |plot, width, numbers| {
	(from, to) = plot.x
	scale = axis({ low: from, high: to }, floor_index((plot.right - plot.left) / 80).max(2).min(24))
	ticks = scale.ticks.keep_if(|tick| tick >= from - scale.step * 1e-6 and tick <= to + scale.step * 1e-6)
	step = scale.step / (to - from) * (plot.right - plot.left)
	first = across(plot, ticks.first() ?? from)
	names_below(ticks.map(line_text(numbers, scale)), { left: first - step / 2, step, width, y: plot.bottom + 4, most: width })
}

## A part for VoiceOver around each sample.
samples_in : Charts.LineData, (Charts.Sample -> Ui.Point), { x : Charts.Numbers, y : Charts.Numbers } -> List(Ui.Region)
samples_in = |data, point, numbers| {
	write_x = value_text(numbers.x)
	write_y = value_text(numbers.y)
	data.series.map_with_index(
		|one, s| one.samples.map_with_index(
			|sample, i| {
				{ x, y } = point(sample)
				{
					key: "${i.to_str()} ${s.to_str()}",
					label: if (data.series.len() > 1) "${write_x(sample.x)}, ${one.name}" else write_x(sample.x),
					value: Value(write_y(sample.y)),
					area: { x: x - 4, y: y - 4, width: 8, height: 8 },
				}
			},
		),
	).join()
}

## The titles for VoiceOver, with the units, and then the summaries.
details : Charts.LineData, List(Str) -> [NoDetails, Details(Str)]
details = |{ x_title, y_title, .. }, summaries| {
	sideways = if (x_title.is_empty()) [] else ["Horizontal axis: ${x_title}."]
	up = if (y_title.is_empty()) [] else ["Vertical axis: ${y_title}."]
	match sideways.concat(up).concat(summaries) {
		[] => NoDetails
		sentences => Details(Str.join_with(sentences, " "))
	}
}

## For VoiceOver, when there are too many samples to step through.
summary : Charts.Line, { x : Charts.Numbers, y : Charts.Numbers } -> Str
summary = |{ name, samples, .. }, numbers| match samples {
	[] => "${name}: nothing."
	[first, ..] => {
		write_x = value_text(numbers.x)
		write_y = value_text(numbers.y)
		say = |{ x, y }| "${write_y(y)} at ${write_x(x)}"
		lowest = samples.fold(first, |least, one| if (one.y < least.y) one else least)
		highest = samples.fold(first, |most, one| if (one.y > most.y) one else most)
		"${name}: first ${say(first)}, last ${say(samples.last() ?? first)}, lowest ${say(lowest)}, highest ${say(highest)}."
	}
}

## One pass. A sample that [Charts.lines] refuses is kept, so that it is reported, and for one
## out of order also the sample before.
extremes : List(Charts.Sample), Charts.Sample, Charts.Sample, F64 -> List(Charts.Sample)
extremes = |samples, first, last, columns| {
	column_of = |x| floor_index((x - first.x) / (last.x - first.x) * columns).min(floor_index(columns) - 1)
	var $kept = [first]
	var $column = 0.U64
	var $held = Empty
	var $before = first
	for sample in samples.drop_first(1).drop_last(1) {
		column = column_of(sample.x)
		if !(in_range(sample.x) and in_range(sample.y)) {
			$kept = keep($kept, $held).append(sample)
			$held = Empty
		} else if sample.x < $before.x {
			$kept = keep($kept, $held).append($before).append(sample)
			$held = Empty
			$before = sample
		} else {
			$before = sample
			if column != $column {
				$kept = keep($kept, $held)
				$held = Empty
				$column = column
			}
			$held = match $held {
				Empty => One(sample)
				One(one) => if (sample.y >= one.y) Rising(one, sample) else Falling(one, sample)
				Rising(low, high) => if (sample.y > high.y) Rising(low, sample) else if (sample.y < low.y) Falling(high, sample) else $held
				Falling(high, low) => if (sample.y > high.y) Rising(low, sample) else if (sample.y < low.y) Falling(high, sample) else $held
			}
		}
	}
	kept = keep($kept, $held)
	(if (last.x < $before.x) kept.append($before) else kept).append(last)
}

## The lowest and the highest sample of a column so far, the earlier one first.
Held : [Empty, One(Charts.Sample), Rising(Charts.Sample, Charts.Sample), Falling(Charts.Sample, Charts.Sample)]

keep : List(Charts.Sample), Held -> List(Charts.Sample)
keep = |kept, held| match held {
	Empty => kept
	One(one) => kept.append(one)
	Rising(one, two) => kept.append(one).append(two)
	Falling(one, two) => kept.append(one).append(two)
}

# --- The readout ---

## The bar or the sample that is nearest to the pointer, marked, with its name and its value in a
## box above it. Its cost doesn't depend on how much the chart shows.
readout : Charts.Chart, [NoPlot, Plot(Plot)], Ui.SurfaceHover, Room, { x : Charts.Numbers, y : Charts.Numbers } -> List(Ui.Mark)
readout = |chart, plot, pointer, room, numbers| match (plot, pointer) {
	(Plot(on), Over(at)) if at.x >= on.left and at.x <= on.right and at.y >= on.top and at.y <= on.bottom => match chart {
		Charts.Chart.(Bars(data)) if !data.categories.is_empty() and !data.series.is_empty() => {
			bar = bar_under(data, on, at.x)
			[Stroke(bar_shape(bar.area, bar.value), { color: Label, width: Value(1) })].concat(
				box({ x: bar.area.x + bar.area.width / 2, y: bar.area.y }, { name: bar.name, value: value_text(numbers.y)(bar.value) }, room),
			)
		}
		Charts.Chart.(Lines(data)) => match sample_near(data, on, at) {
			Err(Nothing) => []
			Ok((s, sample)) => {
				{ name, color } = { name: (data.series.get(s) ?? { name: "", samples: [] }).name, color: line_color(data.series.get(s) ?? { name: "", samples: [] }, s) }
				center = { x: across(on, sample.x), y: place(on, sample.y) }
				at_x = value_text(numbers.x)(sample.x)
				[
					Fill(Oval({ x: center.x - 5, y: center.y - 5, width: 10, height: 10 }), WindowBackground),
					Fill(Oval({ x: center.x - 4, y: center.y - 4, width: 8, height: 8 }), color),
				].concat(box({ x: center.x, y: center.y - 4 }, { name: if (data.series.len() > 1) "${at_x}, ${name}" else at_x, value: value_text(numbers.y)(sample.y) }, room))
			}
		}
		_ => []
	}
	_ => []
}

bar_under : Charts.BarData, Plot, F64 -> Bar
bar_under = |data, plot, x| {
	{ step, thick, gap, width } = group_of(data, plot)
	i = floor_index((x - plot.left) / step).min(data.categories.len() - 1)
	first = plot.left + step * (i.to_f64() + 0.5) - width / 2
	bar_at(data, plot, i, floor_index((x - first + gap / 2) / (thick + gap)).min(data.series.len() - 1))
}

## Of the samples nearest to this place on each line from left to right, the one that is nearest
## in all.
sample_near : Charts.LineData, Plot, Ui.Point -> Try((U64, Charts.Sample), [Nothing])
sample_near = |data, plot, at| {
	(from, to) = plot.x
	x = from + (at.x - plot.left) / (plot.right - plot.left) * (to - from)
	away = |{ x: over, y: up }| {
		(dx, dy) = (across(plot, over) - at.x, place(plot, up) - at.y)
		dx * dx + dy * dy
	}
	var $best = Err(Nothing)
	var $least = 0.F64
	var $s = 0.U64
	for { samples, .. } in data.series {
		after = first_from(samples, x)
		for one in samples.sublist({ start: if (after > 0) after - 1 else 0, len: 2 }) {
			if $best == Err(Nothing) or away(one) < $least {
				$best = Ok(($s, one))
				$least = away(one)
			}
		}
		$s = $s + 1
	}
	$best
}

## The index of the first sample at or after `x`, found by halves.
first_from : List(Charts.Sample), F64 -> U64
first_from = |samples, x| {
	var $low = 0.U64
	var $high = samples.len()
	while $low < $high {
		middle = $low + ($high - $low) // 2
		if (samples.get(middle) ?? { x, y: 0 }).x < x {
			$low = middle + 1
		} else {
			$high = middle
		}
	}
	$low
}

## A box over this place, or under it where there is no room above, and always inside the chart.
box : Ui.Point, { name : Str, value : Str }, Room -> List(Ui.Mark)
box = |at, { name, value }, room| {
	width = (room_for(name).max(room_for(value)) + 20).min(room.width - 2)
	height = 38
	x = floor((at.x - width / 2).min(room.width - width - 1).max(1)) + 0.5
	y = floor(if (at.y - height - 8 >= 0) at.y - height - 8 else (at.y + 16).min(room.height - height - 1)) + 0.5
	shape = round_rect({ x, y, width, height })
	line = |text, down, look| Text(Ui.SceneText.{ text: cut(text, most_bytes), at: { x: x + 8, y: y + down }, color: look.color, weight: look.weight, size: text_size, digits: Monospaced, anchor: Left, max_width: AtMost(width - 16) })
	[
		Fill(shape, ControlBackground),
		Stroke(shape, { color: Separator, width: Value(1) }),
		line(value, 11, { color: Label, weight: Semibold }),
		line(name, 26, { color: SecondaryLabel, weight: Regular }),
	]
}

round_rect : Ui.Area -> Ui.Shape
round_rect = |{ x, y, width, height }| {
	(right, bottom, r) = (x + width, y + height, 5)
	Path([
		MoveTo({ x: x + r, y }),
		LineTo({ x: right - r, y }),
		QuadTo({ x: right, y }, { x: right, y: y + r }),
		LineTo({ x: right, y: bottom - r }),
		QuadTo({ x: right, y: bottom }, { x: right - r, y: bottom }),
		LineTo({ x: x + r, y: bottom }),
		QuadTo({ x, y: bottom }, { x, y: bottom - r }),
		LineTo({ x, y: y + r }),
		QuadTo({ x, y }, { x: x + r, y }),
		Close,
	])
}

# --- Colours ---

## The system's own colours, which follow a dark window and Increase Contrast. Pairs that look
## alike to some people, such as red and green or blue and purple, are not neighbours.
usual_color : U64 -> Ui.Color
usual_color = |index| match index {
	0 => Blue
	1 => Orange
	2 => Purple
	3 => Green
	4 => Indigo
	5 => Red
	6 => Cyan
	_ => Gray
}

## No name is cut at the right edge, where the last bar is.
expect names_below((0.U64).until(100).map(|day| "Day ${day.to_str()}").collect(), { left: 20, step: 5, width: 524, y: 0, most: 64 }).map(
	|mark| match mark {
		Text({ text, .. }) => text
		_ => ""
	},
) == ["Day 0", "Day 10", "Day 20", "Day 30", "Day 40", "Day 50", "Day 60", "Day 70", "Day 80", "Day 90"]

expect Charts.bars({ label: "A", categories: ["a", "b"], series: [{ name: "x", values: [1] }] }) == Err(WrongCount({ series: "x", values: 1, categories: 2 }))
expect Charts.bars({ label: "A", categories: ["a", "b"], series: [{ name: "x", values: [1, 0 / 0] }] }) == Err(OutOfRange({ series: "x", index: 1 }))
expect Charts.bars({ label: "A", categories: List.repeat("a", 513), series: List.repeat({ name: "x", values: [] }, 2) }) == Err(TooMany({ values: 1026, most: 1024 }))

two_bars : Charts.BarData
two_bars = { label: "", categories: ["a", "b"], series: [{ name: "x", values: [10, -10] }] }

## 40 points for each category, and one for each number.
a_plot : Plot
a_plot = { left: 0, right: 80, top: 0, bottom: 200, x: (0, 2), y: (-100, 100) }

## The foot of a bar is at zero, also below it, and equal numbers have equal bars.
expect [bar_at(two_bars, a_plot, 0, 0), bar_at(two_bars, a_plot, 1, 0)].map(|bar| (bar.name, bar.area)) == [
	("a", { x: 8, y: 90, width: 24, height: 10 }),
	("b", { x: 48, y: 100, width: 24, height: 10 }),
]

## Every place across a chart belongs to the nearest bar.
expect [0.F64, 39, 41, 80].map(|x| bar_under(two_bars, a_plot, x).name) == ["a", "a", "b", "b"]
expect {
	four : Charts.BarData
	four = { label: "", categories: ["a", "b"], series: [{ name: "x", values: [1, 2] }, { name: "y", values: [3, 4] }] }
	[0.F64, 19, 21, 40.1, 80].map(|x| bar_under(four, a_plot, x).name) == ["a, x", "a, x", "a, y", "b, x", "b, y"]
}

## Of each line the samples beside the pointer count, and of these the nearest.
expect {
	near = |series, x, y| sample_near({ label: "", series: series.map(|samples| Charts.Line.{ name: "", samples }) }, a_plot, { x, y })
	low = [{ x: 0, y: 0 }, { x: 1, y: 0 }, { x: 2, y: 0 }]
	high = [{ x: 1, y: 80 }]
	near([], 5, 5) == Err(Nothing)
		and near([[]], 5, 5) == Err(Nothing)
		and near([low], 0, 0) == Ok((0, { x: 0, y: 0 }))
		and near([low], 25, 0) == Ok((0, { x: 1, y: 0 }))
		and near([low], 80, 0) == Ok((0, { x: 2, y: 0 }))
		and near([low, high], 42, 30) == Ok((1, { x: 1, y: 80 }))
		and near([low, high], 42, 90) == Ok((0, { x: 1, y: 0 }))
}
expect (0.U64).until(6).map(|i| first_from([{ x: 1, y: 0 }, { x: 3, y: 0 }, { x: 3, y: 0 }, { x: 5, y: 0 }], i.to_f64())).collect() == [0, 0, 1, 1, 3, 3]

## The box stays inside the chart.
expect [{ x: 0, y: 0 }, { x: 200, y: 100 }, { x: 100, y: 40 }].all(
	|at| box(at, { name: "A long name of a bar", value: "1,000" }, { width: 200, height: 100 }).all(
		|mark| match mark {
			Fill(Path(steps), _) => steps.all(
				|step| match step {
					MoveTo({ x, y }) | LineTo({ x, y }) | QuadTo(_, { x, y }) => x >= 0 and x <= 200 and y >= 0 and y <= 100
					_ => Bool.True
				},
			)
			_ => Bool.True
		},
	),
)

## A place that is too small shows nothing.
expect draw_bars({ label: "", categories: ["a"], series: [{ name: "x", values: [1] }] }, { width: 100, height: 60 }, In(Format.en_us)).marks == []
expect Charts.bars({ label: " ", categories: [], series: [] }) == Err(NoLabel)
expect Charts.bars({ label: "A", categories: [], series: List.repeat({ name: "x", values: [] }, 9) }) == Err(TooManySeries({ series: 9, most: 8 }))

## Long names stay within what a drawing can hold.
expect {
	name = Str.repeat("名", 200)
	texts = draw_bars({ label: "", categories: List.repeat(name, 128), series: List.repeat({ name, values: List.repeat(1, 128) }, 8) }, { width: 9000, height: 9000 }, Written(|_| name)).marks.map(
		|mark| match mark {
			Text({ text, .. }) => text.count_utf8_bytes()
			_ => 0
		},
	)
	texts.fold(0, U64.plus) < 65_536 - 8 * 1024
}

samples_of : List(F64) -> List(Charts.Sample)
samples_of = |values| values.map_with_index(|y, i| { x: i.to_f64(), y })

## Each column keeps its lowest and its highest sample in their order, and no peak is lost.
expect Charts.reduce(samples_of([0, 1, 9, 2, 3, 4, -5, 4, 4, 6]), 2).map(|sample| sample.y) == [0, 1, 9, 4, -5, 6]
expect Charts.reduce(samples_of([5, 1]), 1) == samples_of([5, 1])
expect Charts.reduce([], 0) == []
expect Charts.reduce(samples_of([1, 2, 3, 4]), 0).map(|sample| sample.y) == [1, 2, 3, 4]
expect Charts.reduce(samples_of(List.repeat(7, 100)), 10).len() <= 22
expect Charts.reduce(List.repeat({ x: 3, y: 1 }, 100), 10).len() <= 22

## A number that a chart can't show is not hidden by the fewer samples.
expect Charts.lines({ label: "A", series: [{ name: "x", samples: Charts.reduce(samples_of([1, 2, 0 / 0, 3, 4, 5, 6]), 2) }] }) == Err(OutOfRange({ series: "x", index: 2 }))

## Nor is one out of order.
expect [[0, 1, 2, 3, 2.9, 4, 5, 6, 7], [0, 1, 2, 3, 4, 5, 6, 7, 6.9], [9, 1, 2, 3, 4, 5, 6]].all(
	|places_across| match Charts.lines({ label: "A", series: [{ name: "x", samples: Charts.reduce(places_across.map(|x| { x, y: 0 }), 1) }] }) {
		Err(OutOfOrder(_)) => Bool.True
		_ => Bool.False
	},
)

## Values that only rounding sets apart make a level line at a place that is a number.
expect {
	drawn = draw_lines({ label: "", series: [{ name: "x", samples: samples_of([0.11, 0.11000000000000001]) }], y_title: "Volts" }, { width: 104, height: 128 }, { x: In(Format.en_us), y: In(Format.en_us) })
	drawn.details == Details("Vertical axis: Volts.") and drawn.marks.any(
		|mark| match mark {
			Stroke(Polyline([one, two]), { width: Value(2), .. }) => one.y.is_finite() and (one.y - two.y).abs() < 1e-6
			_ => Bool.False
		},
	)
}

expect Charts.lines({ label: "A", series: [{ name: "x", samples: [{ x: 1, y: 0 }, { x: 1, y: 5 }, { x: 0, y: 0 }] }] }) == Err(OutOfOrder({ series: "x", index: 2 }))
expect Charts.lines({ label: "A", series: [{ name: "x", samples: List.repeat({ x: 1, y: 0 }, 8193) }] }) == Err(TooMany({ values: 8193, most: 8192 }))
expect summary({ name: "Load", samples: samples_of([2, 7, -1, 3]) }, { x: In(Format.en_us), y: In(Format.en_us) }) == "Load: first 2 at 0, last 3 at 3, lowest -1 at 2, highest 7 at 1."

## One sample is a dot in the middle.
expect {
	drawn = draw_lines({ label: "", series: [{ name: "x", samples: [{ x: 5, y: 5 }] }] }, { width: 104, height: 128 }, { x: Written(|_| ""), y: Written(|_| "") })
	drawn.marks.keep_if(
		|mark| match mark {
			Fill(Oval(_), _) => Bool.True
			_ => Bool.False
		},
	) == [Fill(Oval({ x: 51, y: 5, width: 6, height: 6 }), Blue)]
}

## Times in milliseconds that are close together or alone stay inside the chart, with a
## number below where there is room for one.
expect [[1.766e12], [1.766e12, 1.766e12 + 1], [1.5e12 + 60000], [1e15 - 1000, 1e15], [1.8e12 - 1], [-1e15], [0], [0, 0], [3, 3.0000000000000004]].all(
	|places_across| [100, 400, 8192].all(
		|width| {
			made = draw_lines({ label: "", series: [{ name: "x", samples: places_across.map(|x| { x, y: 1 }) }] }, { width, height: 128 }, { x: In(Format.en_us), y: In(Format.en_us) })
			below = made.marks.keep_if(
				|mark| match mark {
					Text({ anchor: Top, .. }) => Bool.True
					_ => Bool.False
				},
			)
			(width < 400 or !below.is_empty()) and made.marks.all(
				|mark| match mark {
					Text({ at, .. }) => at.x >= 0 and at.x <= width - 3.99
					Stroke(Polyline(points), _) => points.all(|{ x, .. }| x >= 0 and x <= width)
					Fill(Oval(area), _) => area.x >= 0 and area.x + area.width <= width
					_ => Bool.False
				},
			)
		},
	),
)
