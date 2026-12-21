import pf.Engine exposing [Elem, Signal]
import pf.Ui
import logic.Scene

## Draw a `Scene.Drawing` on a display-paced surface. Its `audio.*`
## sources read the host's measurements on each frame. Roc supplies a
## new scene when the preset changes and resets the trail when the
## audio session generation changes.
##
## Pass lyrics to the foreground of `Ui.overlay`, outside the surface.
## That keeps the words out of the trail and available to VoiceOver.
## For the drawing inputs and shader status, see the Ui reference.
## https://lukewilliamboswell.github.io/roc-native-macos/ui.html#drawing
Visual := [].{

	## How tall the visualization is when the window opens.
	height : U32
	height = 332

	## The lyrics and the scene each have their own derived signals.
	view : Elem(ctx), Elem(ctx), Ui.Length -> Elem(ctx)
	view = |background, words, extent|
		Ui.overlay(
			{ vertical: Bottom, padding: All(14), height: extent },
			background,
			words,
		)

	## The drawing surface. A new session generation clears the trail.
	picture : Signal(ctx, { name : Str, scene : Scene.Drawing }), Signal(ctx, [NoDetails, Details(Str)]), Signal(ctx, U64), Signal(ctx, Ui.Pacing), Engine.HandlerOf(ctx, Ui.ShaderStatus) -> Elem(ctx)
	picture = |shown, details, reset, pacing, on_shader| {
		drawing = shown.map(|p| p.scene)
		Ui.surface(
			drawing.map(|d| Scene.marks(d).map(Visual.mark)),
			{
				description: Described({ label: shown.map(|p| "Visualizer, ${p.name}"), details }),
				space: Engine.const(Fit(Scene.space)),
				background: drawing.map(|d| Visual.color(Scene.background(d))),
				pacing,
				trail: drawing.map(|d| Visual.trail(Scene.trail(d))),
				reset,
				shader: drawing.map(|d| Visual.shader(d.shader)),
				on_shader: Handled(on_shader),
				height: AtLeast(Visual.height),
			},
		)
	}

	## A scene's mark as the surface takes it: the same tags and fields,
	## with each `0xRRGGBB` as a colour.
	mark : Scene.Mark -> Ui.Mark
	mark = |m|
		match m {
			Fill(figure, rgb) => Fill(Visual.shape(figure), Visual.color(rgb))
			Stroke(figure, pen) => Stroke(Visual.shape(figure), { color: Visual.color(pen.color), width: Visual.number(pen.width) })
			Save => Save
			Restore => Restore
			Translate(x, y) => Translate(Visual.number(x), Visual.number(y))
			Rotate(a) => Rotate(Visual.number(a))
			Scale(x, y) => Scale(Visual.number(x), Visual.number(y))
			Opacity(o) => Opacity(Visual.number(o))
		}

	shape : Scene.SurfaceShape -> Ui.Shape
	shape = |s|
		match s {
			Oval(area) => Oval(area)
			Wave(w) => Wave(w)
			Ring(r) => Ring(r)
			Bars(b) => Bars(b)
			Lissajous(l) => Lissajous(l)
		}

	number : Scene.Number -> Ui.Number
	number = |n|
		match n {
			Value(v) => Value(v)
			Source(s) => Source(s)
			Element(e) => Element(e)
		}

	## A preset's shaders as the surface takes them.
	shader : Scene.Shader -> Ui.Shader
	shader = |s|
		match s {
			NoShader => NoShader
			Shaders(stages) => Shaders({ warp: stages.warp, composite: stages.composite, params: stages.params.map(|(name, n)| (name, Visual.number(n))) })
		}

	trail : Scene.Trail -> Ui.Trail
	trail = |t|
		match t {
			NoTrail => NoTrail
			Trail(rates) => Trail(rates)
		}

	## A `0xRRGGBB` the same in light and dark mode, since the picture is
	## drawn on its own background.
	color : Scene.Rgb -> Ui.Color
	# tag::fixed-srgb-color[]
	color = |rgb| Adaptive({ light: rgb, dark: rgb })
	# end::fixed-srgb-color[]

	## Light text, for words over the picture.
	light : Ui.Color
	light = Adaptive({ light: 0xF4F1EA, dark: 0xF4F1EA })

	## Dimmer light text, for what is secondary.
	dim : Ui.Color
	dim = Adaptive({ light: 0xA9A39A, dark: 0xA9A39A })

	## The opaque dark backing behind words, kept to the words themselves.
	backing : Ui.Color
	backing = Adaptive({ light: 0x141210, dark: 0x141210 })
}

## Pass through an opacity binding to a single audio band.
expect Visual.mark(Opacity(Element({ source: "audio.bands", index: 2, scale: 1, offset: 0 }))) == Opacity(Element({ source: "audio.bands", index: 2, scale: 1, offset: 0 }))
