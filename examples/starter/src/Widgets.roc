import pf.Engine exposing [Elem, In, Signal]
import pf.Ui

## Reusable widgets: views that any screen can place, as often as it
## likes. A widget is handed everything it shows (values, signals, a
## handler or a view to wrap) and never imports `Store`, so it knows
## nothing of this app and can move to another one unchanged.
##
## To add a widget, write a function here that returns `Elem(ctx)` for
## any `ctx`, taking its subject first and what it needs after, as
## `Ui`'s own builders do. State only the widget cares about is local to
## it, in an `Engine.state`, as `section`'s is.
Widgets := [].{

	## A panel section starts open and owns its expansion state. The body is
	## built in that state context and disposed when the triangle closes it.
	# tag::section-disclosure[]
	section : Signal(ctx, Str), (() -> Elem(In(ctx, Bool))) -> Elem(ctx)
	section = |title, body|
		Engine.state(
			Bool.True,
			|open| Ui.disclosure({ title: title.lift(), expanded: open.signal(), on_toggle: open.set_value(|_, value| value) }, body),
		)
	# end::section-disclosure[]

	## A labelled slider with its value beside it, such as an EQ band:
	## Text beside the slider shows its name. The slider also uses `label`
	## as its VoiceOver name. `readout` shows the current value.
	labelled_slider : Str, Signal(ctx, I64), { min : I64, max : I64 }, Engine.HandlerOf(ctx, I64), Signal(ctx, Str) -> Elem(ctx)
	labelled_slider = |label, value, range, on_input, readout|
		Ui.hstack(
			{ spacing: 8 },
			[
				Ui.text(Engine.const(label), { style: Caption1, color: SecondaryLabel, width: Fixed(64), align: Trailing }),
				Ui.slider(value, { label: Engine.const(label), range, on_input, width: Fill }),
				Ui.text(readout, { style: Caption1, design: MonospacedDigits, width: Fixed(64) }),
			],
		)
}
