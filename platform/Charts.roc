import Engine exposing [Elem, Signal]
import Format
import Ui

## Draw an app's own numbers as a chart, with axes and names. VoiceOver reads
## a name and a value for each bar.
##
## A chart is a plain value. Make it with [bars] where the numbers change, and show it with
## [view], which draws it on one `Ui.surface` and follows its size.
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

	## `index` counts from 0. A number is out of range when it is not finite, or further than
	## 1,000,000,000,000,000 from zero. When there are too many values, group them first: a
	## bar for each week, say, and not for each day.
	ChartError : [
		NoLabel,
		TooManySeries({ series : U64, most : U64 }),
		WrongCount({ series : Str, values : U64, categories : U64 }),
		OutOfRange({ series : Str, index : U64 }),
		TooMany({ values : U64, most : U64 }),
	]

	## A chart that [view] can show.
	Chart :: [Bars(BarData)].{
		is_eq : _
	}

	## Bars that stand on zero, side by side in each category. Without categories there are
	## only axes. A chart has room for 8 series and 1,024 bars. More would be thinner than a
	## point on most screens.
	bars : BarData -> Try(Chart, ChartError)
	bars = |data| {
		if data.label.trim().is_empty() {
			return Err(NoLabel)
		}
		if data.series.len() > most_series {
			return Err(TooManySeries({ series: data.series.len(), most: most_series }))
		}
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

	## How a chart writes its numbers. `In(boot.region)` writes them as the user's region does,
	## and those near zero with an exponent, such as `2.5e-10`.
	## `Written` is a function of the app's own, for money or a time.
	Numbers : [In(Format.Region), Written(F64 -> Str)]

	Props(ctx) := {
		numbers : Numbers ?? In(Format.en_us),
		width : Ui.Length ?? Fill,
		height : Ui.Length ?? Fixed(200),
	}

	## Show a chart. A new one is drawn on the same view.
	view : Signal(ctx, Chart), Props(ctx) -> Elem(ctx)
	view = |chart, props| Engine.state(
		no_size,
		|size| {
			drawing = chart.lift().map2(size.signal(), |Chart.(Bars(data)), room| draw(data, { width: room.width.to_f64(), height: room.height.to_f64() }, props.numbers))
			Ui.surface(
				drawing.map(|d| d.marks),
				{
					description: Described({ label: chart.lift().map(|Chart.(Bars(data))| data.label) }),
					regions: drawing.map(|d| d.regions),
					width: props.width,
					height: props.height,
					on_size: Handled(size.set_value(|_, room| room)),
				},
			)
		},
	)
}

no_size : { width : U32, height : U32 }
no_size = { width: 0, height: 0 }

## As many as there are usual colours that a person can tell apart.
most_series : U64
most_series = 8

## A surface has as many parts for VoiceOver.
most_values : U64
most_values = 1024

in_range : F64 -> Bool
in_range = |value| value.is_finite() and value.abs() <= 1e15

# --- The scale ---

## The lines of an axis, at whole steps of 1, 2, 2.5 or 5 times a power of ten.
Axis : { low : F64, high : F64, step : F64, ticks : List(F64) }

## From the last line at or below the lowest number to the first at or above the highest, with about
## `spaces` between them. The steps are those of ChartCore in roc-native-windows.
axis : { low : F64, high : F64 }, U64 -> Axis
axis = |{ low, high }, spaces| {
	# Equal numbers still need some height.
	(from, to) = if (high > low) (low, high) else if (high > 0) (0, high) else if (low < 0) (low, 0) else (0, 1)
	step = nice_step((to - from) / spaces.max(1).to_f64())
	first = floor(from / step)
	last = 0 - floor(0 - to / step)
	lines = floor_index(last - first) + 1
	{ low: first * step, high: last * step, step, ticks: (0.U64).until(lines).fold([], |all, i| all.append((first + i.to_f64()) * step)) }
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

## Writes the numbers at the lines of an axis with this step.
line_text : Charts.Numbers, F64 -> (F64 -> Str)
line_text = |numbers, step| match numbers {
	Written(write) => write
	In(region) => {
		wanted = places(step)
		if (step - floor(step / 1e-9 + 0.5) * 1e-9).abs() > 1e-6 * step {
			power = power_of(step)
			|value| with_power(value, power, region)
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

expect [1.F64, 2.5, 0.5, 0.025, 20000].map(places) == [0, 1, 1, 3, 0]
expect [0.1.F64 + 0.2, -1234.5, 1e15, 600000000.123, 0, -0.00000025].map(value_text(In(Format.en_us))) == ["0.3", "-1,234.5", "1,000,000,000,000,000", "600,000,000.123", "0", "-2.5e-7"]
expect [0.01.F64 / 3, 0.0012345678901234567, 0.02 / 3, -0.01 / 3].map(value_text(In(Format.en_us))) == ["0.003333333", "0.001234568", "0.006666667", "-0.003333333"]
expect [-1e15.F64, -999999999999.25, 1e15 / 3].map(value_text(In(Format.en_us))) == ["-1,000,000,000,000,000", "-999,999,999,999.25", "333,333,333,333,333.3"]
expect axis({ low: 0, high: 0.003 }, 12).ticks.map(line_text(In(Format.en_us), 0.00025)).drop_first(8) == ["0.00200", "0.00225", "0.00250", "0.00275", "0.00300"]
expect axis({ low: 0, high: 0.0007 }, 5).ticks.map(line_text(In(Format.en_us), 0.0002)) == ["0.0000", "0.0002", "0.0004", "0.0006", "0.0008"]
expect axis({ low: 0, high: 1e-9 }, 4).ticks.map(line_text(In(Format.en_us), 2.5e-10)) == ["0", "2.5e-10", "5e-10", "7.5e-10", "10e-10"]
expect axis({ low: 0, high: 0.004 }, 4).ticks.map(line_text(In(Format.en_us), 0.001)) == ["0.000", "0.001", "0.002", "0.003", "0.004"]

# --- The drawing ---

Drawing : { marks : List(Ui.Mark), regions : List(Ui.Region) }

text_size : F64
text_size = 11

## About how wide a text is. The chart leaves this room, and the host cuts what is wider.
room_for : Str -> F64
room_for = |text| text.to_utf8().fold(0, |room, byte| room + (if (byte >= 224) 12 else if (byte < 128 or byte >= 192) 7 else 0))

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

draw : Charts.BarData, { width : F64, height : F64 }, Charts.Numbers -> Drawing
draw = |data, place_for_it, numbers| {
	# The largest drawing of a surface that keeps a picture, on a Retina screen.
	width = place_for_it.width.min(8192)
	height = place_for_it.height.min(8192)
	count = data.categories.len()
	top = if (data.series.len() > 1) 28 else 8
	bottom = height - (if (count > 0) 20 else 8)
	if width < 1 or bottom - top < least_height {
		return { marks: [], regions: [] }
	}

	range = data.series.fold({ low: 0, high: 0 }, |all, one| one.values.fold(all, |{ low, high }, value| { low: low.min(value), high: high.max(value) }))
	scale = axis(range, floor_index((bottom - top) / 40).max(2).min(12))
	place = |value| bottom - (value - scale.low) / (scale.high - scale.low) * (bottom - top)
	names = scale.ticks.map(line_text(numbers, scale.step))
	left = (widest(names) + 8).min(width / 3)
	right = width - 4

	lines = scale.ticks.map(
		|tick| {
			# The middle of a point, so that the line is sharp.
			y = floor(place(tick)) + 0.5
			Stroke(Polyline([{ x: left, y }, { x: right, y }]), { color: if (tick == 0) TertiaryLabel else Separator, width: Value(1) })
		},
	)
	line_names = scale.ticks.map2(names, |tick, text| written({ text, at: { x: left - 6, y: place(tick) }, design: MonospacedDigits, anchor: Right, max_width: AtMost(left - 6) }))

	step = (right - left) / count.max(1).to_f64()
	shown = bars_in(data, { left, step, place })
	write = value_text(numbers)
	{
		marks: lines
			.concat(shown.map(|bar| Fill(bar_shape(bar.area, bar.value), bar.color)))
			.concat(line_names)
			.concat(category_names(data.categories, { left, step, width, y: bottom + 4 }))
			.concat(legend(data.series, { left, right })),
		regions: shown.map(|bar| { key: bar.key, label: bar.name, value: Value(write(bar.value)), area: bar.area }),
	}
}

Bar : { key : Str, name : Str, value : F64, color : Ui.Color, area : Ui.Area }

bars_in : Charts.BarData, { left : F64, step : F64, place : F64 -> F64 } -> List(Bar)
bars_in = |data, { left, step, place }| {
	many = data.series.len().max(1).to_f64()
	# A bar is 24 points wide at most, and 2 points from its neighbour while there is room for that.
	gap = if (step / many > 6) 2 else 0
	thick = ((step * 0.8 - gap * (many - 1)) / many).max(0.5).min(24)
	group = thick * many + gap * (many - 1)
	zero = place(0)
	data.categories.map_with_index(
		|category, i| data.series.map_with_index(
			|one, s| {
				value = one.values.get(i) ?? 0
				y = place(value)
				{
					key: "${i.to_str()} ${s.to_str()}",
					name: if (many > 1) "${category}, ${one.name}" else category,
					value,
					color: match one.colors {
						Usual => usual_color(s)
						Same(color) => color
						Each(colors) => colors.get(i) ?? usual_color(s)
					},
					area: { x: left + step * (i.to_f64() + 0.5) - group / 2 + s.to_f64() * (thick + gap), y: y.min(zero), width: thick, height: (y - zero).abs() },
				}
			},
		),
	).join()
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

## The names under the bars. Where they don't all fit, every second, third or later one is shown,
## and none that the edge of the chart would cut.
category_names : List(Str), { left : F64, step : F64, width : F64, y : F64 } -> List(Ui.Mark)
category_names = |categories, { left, step, width, y }| {
	every = 1 + floor_index((widest(categories) + 6).min(64) / step - 0.001)
	room = step * every.to_f64() - 6
	categories.map_with_index(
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

## A square of its colour and a name for each series, when there is more than one.
legend : List(Charts.Series), { left : F64, right : F64 } -> List(Ui.Mark)
legend = |series, { left, right }| {
	if series.len() < 2 {
		return []
	}
	step = ((right - left) / series.len().to_f64()).min(widest(series.map(|one| one.name)) + 32)
	series.map_with_index(
		|one, i| {
			x = left + step * i.to_f64()
			square = |color| [
				Fill(Rect({ x, y: 5, width: 10, height: 10 }), color),
				written({ text: one.name, at: { x: x + 15, y: 10 }, anchor: Left, max_width: AtMost(step - 21) }),
			]
			match one.colors {
				Usual => square(usual_color(i))
				Same(color) => square(color)
				Each(_) => [written({ text: one.name, at: { x, y: 10 }, anchor: Left, max_width: AtMost(step - 6) })]
			}
		},
	).join()
}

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
expect category_names((0.U64).until(100).map(|day| "Day ${day.to_str()}").collect(), { left: 20, step: 5, width: 524, y: 0 }).map(
	|mark| match mark {
		Text({ text, .. }) => text
		_ => ""
	},
) == ["Day 0", "Day 10", "Day 20", "Day 30", "Day 40", "Day 50", "Day 60", "Day 70", "Day 80", "Day 90"]

expect Charts.bars({ label: "A", categories: ["a", "b"], series: [{ name: "x", values: [1] }] }) == Err(WrongCount({ series: "x", values: 1, categories: 2 }))
expect Charts.bars({ label: "A", categories: ["a", "b"], series: [{ name: "x", values: [1, 0 / 0] }] }) == Err(OutOfRange({ series: "x", index: 1 }))
expect Charts.bars({ label: "A", categories: List.repeat("a", 513), series: List.repeat({ name: "x", values: [] }, 2) }) == Err(TooMany({ values: 1026, most: 1024 }))

## The foot of a bar is at zero, also below it, and equal numbers have equal bars.
expect {
	place = |value| 100 - value
	bars_in({ label: "", categories: ["a", "b"], series: [{ name: "x", values: [10, -10] }] }, { left: 0, step: 40, place }).map(|bar| (bar.name, bar.area)) == [
		("a", { x: 8, y: 90, width: 24, height: 10 }),
		("b", { x: 48, y: 100, width: 24, height: 10 }),
	]
}

## A place that is too small shows nothing.
expect draw({ label: "", categories: ["a"], series: [{ name: "x", values: [1] }] }, { width: 100, height: 60 }, In(Format.en_us)).marks == []
expect Charts.bars({ label: " ", categories: [], series: [] }) == Err(NoLabel)
expect Charts.bars({ label: "A", categories: [], series: List.repeat({ name: "x", values: [] }, 9) }) == Err(TooManySeries({ series: 9, most: 8 }))

## Long names stay within what a drawing can hold.
expect {
	name = Str.repeat("名", 200)
	texts = draw({ label: "", categories: List.repeat(name, 128), series: List.repeat({ name, values: List.repeat(1, 128) }, 8) }, { width: 9000, height: 9000 }, Written(|_| name)).marks.map(
		|mark| match mark {
			Text({ text, .. }) => text.count_utf8_bytes()
			_ => 0
		},
	)
	texts.fold(0, U64.plus) < 65_536 - 8 * 1024
}
