import pf.Engine exposing [Elem, Signal]
import pf.Ui
import State

## The page that a category of samples stands on.
Samples := [].{

	## Whether the samples can be used. The switch in the inspector turns them off.
	enabled : () -> Signal(ctx, Bool)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	enabled = || State.cells.are_samples_on.signal()

	## The groups below each other. They scroll when the window is low.
	page : List(Elem(ctx)) -> Elem(ctx)
	page = |groups| Ui.scroll({ width: Fill, height: Fill }, Ui.vstack({ spacing: 16, align: Fill, width: Fill }, groups))

	group : Str, List(Elem(ctx)) -> Elem(ctx)
	group = |title, content| Ui.group_box({ title: Engine.const(title), width: Fill }, Ui.vstack({ spacing: 12, align: Fill, width: Fill }, content))

	## A remark under a sample.
	note : Signal(ctx, Str) -> Elem(ctx)
	note = |text| Ui.text(text, { style: Callout, color: SecondaryLabel, overflow: Wrap, width: Fill })
}
