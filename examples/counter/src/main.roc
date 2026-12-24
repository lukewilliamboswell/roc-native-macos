app [grants, main] { pf: platform "../../../platform/main.roc" }
# Keep a tally of people, laps or stitches. See https://lukewilliamboswell.github.io/roc-native-macos/first-app.html#write-an-app
import pf.Engine exposing [Elem, In, Root, State]
import pf.Grants
import pf.Ui

## Counter needs no optional services.
grants : Grants.Config
grants = Grants.none

# tag::counter-main[]
## Start a local unsigned count at zero and build its view once.
main : Engine.Program
main = Engine.program(|| Engine.state(0.U64, view))

# end::counter-main[]
# TODO(omitted-signals)
## The text follows the count's signal. Add keys in the shortcut list below.
view : State(In(Root, U64), U64) -> Elem(In(Root, U64))
view = |count| {
	increment = |n| n + 1 # Change this step for both the button and keys.
	reset = |_| 0
	Ui.vstack(
		{ spacing: 16, align: Center, padding: Axes({ horizontal: 24, vertical: 14 }), width: AtLeast(320) },
		[
			Ui.text("Counter", { style: Headline, color: SecondaryLabel }),
			Ui.box(
				{ fill: ControlBackground, border: Line({ color: Separator, width: 1 }), radius: 16, padding: All(16), width: Fill },
				# VoiceOver says each new count.
				Ui.status_text("${count.signal()}", { text: { size: Fixed(72), weight: Medium, design: MonospacedDigits, align: Center, width: Fill } }),
			),
			Ui.hstack(
				{ spacing: 12 },
				[
					Ui.tooltip(
						"Decrease count",
						Ui.button("Decrease", { enabled: count.signal().map(|n| n > 0), on_press: count.update(decrement), icon: Symbol("minus"), title_display: Hidden, size: Large }),
					),
					Ui.button("Reset", { enabled: Engine.const(Bool.True), on_press: count.update(reset), size: Large, width: AtLeast(88) }),
					# tag::counter-tooltip[]
					Ui.tooltip(
						"Increase count",
						Ui.button("Increase", { enabled: Engine.const(Bool.True), on_press: count.update(increment), icon: Symbol("plus"), title_display: Hidden, size: Large }),
					),
					# end::counter-tooltip[]
				],
			),
			# tag::counter-keys[]
			Ui.shortcut([Ui.plain_key("ArrowUp"), Ui.plain_key("=")], { on_key: count.update(increment) }),
			Ui.shortcut([Ui.plain_key("ArrowDown"), Ui.plain_key("-")], { on_key: count.update(decrement) }),
			Ui.shortcut([Ui.command_key("0")], { on_key: count.update(reset) }),
			# end::counter-keys[]
		],
	)
}

## Stop at zero so a decrement from the keyboard cannot underflow.
decrement : U64 -> U64
decrement = |n| if (n == 0) 0 else n - 1

expect (decrement(0), decrement(3), Grants.check(grants)) == (0, 2, Ok({}))
