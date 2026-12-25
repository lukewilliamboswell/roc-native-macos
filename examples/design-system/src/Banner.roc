import pf.Engine exposing [Elem]
import pf.Ui

## The colours behind the title of a page, which flow round each other like folds of silk.
Banner := [].{

	## `still` is what stands there without a GPU. The surface over it has the same corners.
	view : { colors : List((Str, Ui.Color)), still : Ui.BoxProps } -> Elem(ctx)
	view = |{ colors, still }| Ui.box(
		{ ..still, padding: Zero, width: Fill, height: Fill },
		Ui.surface(
			Engine.const([]),
			{
				description: Decorative,
				pacing: Engine.const(Ambient),
				shader: Engine.const(Shaders({ composite: Stage(silk), colors })),
				width: Fill,
				height: Fill,
			},
		),
	)
}

## The weights of the four colours add up to one, so no place is ever lighter or darker
## than all of them. The theme checks its texts against each.
silk : Str
silk =
	\\float4 composite(Frame f, Params p) {
	\\    float t = TAU * f.time + 44.0;
	\\    float2 q = float2(f.uv.x * f.aspect * 0.55, f.uv.y * 0.8);
	\\    for (float i = 1.0; i < 4.0; i += 1.0) {
	\\        q.x += 0.42 / i * sin(1.9 * i * q.y + t / (17.0 + 4.0 * i) + 0.7 * i);
	\\        q.y += 0.36 / i * cos(1.5 * i * q.x - t / (23.0 - 2.0 * i) + 1.9 * i);
	\\    }
	\\    float4 w = 0.5 + 0.5 * sin(1.7 * float4(q.x + q.y, q.y - q.x + 1.8, q.x - 0.4 * q.y + 3.6, -q.y - 0.5 * q.x + 5.1));
	\\    w = pow(w, 3.0) + 0.02;
	\\    w /= w.x + w.y + w.z + w.w;
	\\    float4 color = opaque_light(f, w.x * p.one.rgb + w.y * p.two.rgb + w.z * p.three.rgb + w.w * p.four.rgb);
	\\    // Round corners, a quarter of the height.
	\\    float r = 0.25 * f.size.y;
	\\    float2 corner = abs(f.pixel - 0.5 * f.size) - 0.5 * f.size + r;
	\\    return color * saturate(0.5 + r - length(max(corner, 0.0)));
	\\}
