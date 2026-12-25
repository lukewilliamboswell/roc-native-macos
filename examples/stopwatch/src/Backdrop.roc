import pf.Engine exposing [Elem, Signal]
import pf.Ui

## Folds of coloured light behind the whole window. They drift, and flow while a clock runs.
Backdrop := [].{

	# tag::backdrop[]
	## `flow` is how long a clock has run, in seconds. Because it only grows, the folds
	## never jump: they go faster while a clock runs, and slow down where they are.
	view : Signal(ctx, F64) -> Elem(ctx)
	view = |flow| Ui.surface(
		Engine.const([]),
		{
			description: Decorative,
			background: Engine.const(Backdrop.shade(deep)),
			pacing: Engine.const(Ambient),
			shader: flow.map(
				|seconds| Shaders({
					composite: Stage(folds),
					colors: [("deep", Backdrop.shade(deep)), ("first", Backdrop.shade(first)), ("second", Backdrop.shade(second)), ("third", Backdrop.shade(third))],
					params: [("flow", Value(seconds))],
				}),
			),
			height: Fill,
		},
	)

	# end::backdrop[]
	## A part of the page that lets the backdrop through.
	card : Elem(ctx) -> Elem(ctx)
	card = |content| Ui.overlay(
		{ sized_by: Foreground, vertical: Fill, padding: Axes({ horizontal: 14, vertical: 10 }) },
		Ui.box({ fill: Solid(Backdrop.shade(glass)), opacity: 0.5, radius: 12, width: Fill, height: Fill }, Ui.empty()),
		content,
	)

	label : Ui.Color
	label = Backdrop.shade(ink)

	secondary : Ui.Color
	secondary = Backdrop.shade(quiet)

	shade : Shade -> Ui.Color
	shade = |{ light, dark }| Adaptive({ light, dark })
}

Shade : { light : U32, dark : U32 }

deep : Shade
deep = { light: 0xE9EFFF, dark: 0x0A0F24 }

first : Shade
first = { light: 0xA9CCFF, dark: 0x173C86 }

second : Shade
second = { light: 0xD5BBFF, dark: 0x54287E }

third : Shade
third = { light: 0xA6EBDB, dark: 0x0C5A5E }

glass : Shade
glass = { light: 0xFFFFFF, dark: 0x05081A }

ink : Shade
ink = { light: 0x121733, dark: 0xF4F6FF }

quiet : Shade
quiet = { light: 0x363E62, dark: 0xBCC6E6 }

# tag::folds[]
## Each mix has some of the light of both colours, so no place is ever lighter or darker
## than all four. The texts are checked against these.
folds : Str
folds =
	\\float4 composite(Frame f, Params p) {
	\\    float t = 0.16 * f.time + 0.5 * p.flow;
	\\    float2 q = float2(f.uv.x * f.aspect, f.uv.y) * 1.15 + float2(0.0, 0.3);
	\\    for (float i = 1.0; i < 5.0; i += 1.0) {
	\\        q.x += 0.52 / i * sin(1.7 * i * q.y + 0.61 * t + 1.3 * i);
	\\        q.y += 0.44 / i * cos(1.4 * i * q.x - 0.47 * t + 0.8 * i);
	\\    }
	\\    float3 light = p.deep.rgb;
	\\    light = mix(light, p.first.rgb, 0.9 * smoothstep(-0.2, 1.0, sin(1.9 * q.x + 0.6 * q.y)));
	\\    light = mix(light, p.second.rgb, 0.75 * smoothstep(0.0, 1.0, sin(1.6 * q.y - 1.1 * q.x + 2.2)));
	\\    light = mix(light, p.third.rgb, 0.8 * smoothstep(0.25, 1.0, sin(1.3 * q.x + 1.9 * q.y + 4.0)));
	\\    // A shadow along the folds.
	\\    light = mix(light, p.deep.rgb, 0.45 * smoothstep(0.1, 1.0, sin(3.4 * q.x - 2.6 * q.y + 1.0)));
	\\    return opaque_light(f, light);
	\\}

# end::folds[]

## Every text can be read on every colour of the backdrop, and on each under a card.
expect {
	grounds = [deep, first, second, third, glass]
	readable = |text, ground| contrast(text.light, ground.light) >= 4.6 and contrast(text.dark, ground.dark) >= 4.6
	[ink, quiet].all(|text| grounds.all(|ground| readable(text, ground)))
}

## How far apart two colours are in brightness, as the Web Content Accessibility
## Guidelines count it.
contrast : U32, U32 -> F64
contrast = |one, other| {
	(a, b) = (luminance(one), luminance(other))
	(a.max(b) + 0.05) / (a.min(b) + 0.05)
}

luminance : U32 -> F64
luminance = |rgb| {
	light = |shift, share| {
		channel = (rgb // shift % 256).to_f64() / 255
		share * (if (channel <= 0.04045) channel / 12.92 else ((channel + 0.055) / 1.055).pow(2.4))
	}
	light(65536, 0.2126) + light(256, 0.7152) + light(1, 0.0722)
}
