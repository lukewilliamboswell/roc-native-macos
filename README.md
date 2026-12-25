# roc-native-macos

Build native macOS apps in Roc. Describe your view with `Ui` builders and
manage state with signals and stores. The platform draws AppKit controls
and uses [roc-signals](https://github.com/lukewilliamboswell/roc-signals)
to update the parts of the view that read changed state.

> [!NOTE]
> This platform is experimental. If you try it, let us know what worked and
> what got in your way. [Feedback and contributions are welcome](CONTRIBUTING.md).

<img src="docs/images/todos.png" width="440" alt="To-Do showing five tasks, two checked off, with an Active filter and a Clear Completed button">

## Getting started

Install [Roc 0.1.0](https://github.com/roc-lang/roc/releases/tag/0.1.0)
as `roc` on your PATH on macOS, Linux or Windows. We also
[check compatibility with the latest nightly each day](https://github.com/lukewilliamboswell/roc-native-macos/issues/14).
The platform carries the prebuilt native host and its linker inputs.
You can build your app without Xcode, Swift, Zig or the Apple SDK.
The universal app runs on Apple silicon and Intel Macs with macOS 15 or later.

Copy the tool bundle URL from the [release notes](https://github.com/lukewilliamboswell/roc-native-macos/releases).
Install the tool once, then create an app.

```sh
roc install macos "<tool-bundle-url>"
roc run macos init my-app
cd my-app
roc run macos run
```

[Get started](https://lukewilliamboswell.github.io/roc-native-macos/get-started.html)
shows how to change and test the music player that `init` creates.

For a one-module app with tests, run `roc run macos init --simple my-counter`.
Here’s the [Counter source](examples/counter/src/main.roc) in `src/main.roc`.

```roc
app [grants, main] { pf: platform "https://github.com/lukewilliamboswell/roc-native-macos/releases/download/<version>/<hash>.tar.zst" }
# Keep a tally of people, laps or stitches. See https://lukewilliamboswell.github.io/roc-native-macos/first-app.html#write-an-app
import pf.Engine exposing [Elem, In, Root, State]
import pf.Grants
import pf.Ui

## Counter needs no optional services.
grants : Grants.Config
grants = Grants.none

## Start a local unsigned count at zero and build its view once.
main : Engine.Program
main = Engine.program(|| Engine.state(0.U64, view))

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
					Ui.tooltip(
						"Increase count",
						Ui.button("Increase", { enabled: Engine.const(Bool.True), on_press: count.update(increment), icon: Symbol("plus"), title_display: Hidden, size: Large }),
					),
				],
			),
			Ui.shortcut([Ui.plain_key("ArrowUp"), Ui.plain_key("=")], { on_key: count.update(increment) }),
			Ui.shortcut([Ui.plain_key("ArrowDown"), Ui.plain_key("-")], { on_key: count.update(decrement) }),
			Ui.shortcut([Ui.command_key("0")], { on_key: count.update(reset) }),
		],
	)
}

## Stop at zero so a decrement from the keyboard cannot underflow.
decrement : U64 -> U64
decrement = |n| if (n == 0) 0 else n - 1

expect (decrement(0), decrement(3), Grants.check(grants)) == (0, 2, Ok({}))
```

[Write an app](https://lukewilliamboswell.github.io/roc-native-macos/first-app.html)
walks through the counter. Look up commands in the
[tool reference](https://lukewilliamboswell.github.io/roc-native-macos/tool.html)
and controls in the [Ui reference](https://lukewilliamboswell.github.io/roc-native-macos/ui.html).
Search the platform modules and manual chapters in the
[API reference](https://lukewilliamboswell.github.io/roc-native-macos/api/).
Read the [manual online](https://lukewilliamboswell.github.io/roc-native-macos/)
or download it as two PDFs, the
[guide](https://lukewilliamboswell.github.io/roc-native-macos/roc-native-macos.pdf) and the
[reference](https://lukewilliamboswell.github.io/roc-native-macos/roc-native-macos-reference.pdf).
To change the platform itself, take the
[contributors' PDF](https://lukewilliamboswell.github.io/roc-native-macos/roc-native-macos-contributors.pdf).

## Examples

Each example is a complete app. To try one, download the examples archive
from the [latest release](https://github.com/lukewilliamboswell/roc-native-macos/releases/latest)
and run it with `roc run macos`, as [Try an example](https://lukewilliamboswell.github.io/roc-native-macos/get-started.html#try-an-example)
describes. The archive needs only Roc. Building the
examples from a checkout builds the platform from source, which is for
contributors.

<table>
<tr>
<td width="33%" valign="top"><a href="examples/media-player/README.md"><img src="docs/images/media-player.gif" width="100%" alt="Music playing a song and switching visualizers"></a><br><a href="examples/media-player/README.md">Music: what <code>init</code> writes</a>. Play local songs and follow the timed lyrics.</td>
<td width="33%" valign="top"><a href="examples/counter/README.md"><img src="docs/images/counter.gif" width="100%" alt="Counter running"></a><br><a href="examples/counter/README.md">Counter</a>. Keep a tally of people, laps or stitches.</td>
<td width="33%" valign="top"><a href="examples/todos/README.md"><img src="docs/images/todos.gif" width="100%" alt="To-Do running"></a><br><a href="examples/todos/README.md">To-Do</a>. Keep a short list and filter it by completion.</td>
</tr>
<tr>
<td width="33%" valign="top"><a href="examples/stopwatch/README.md"><img src="docs/images/stopwatch.gif" width="100%" alt="Stopwatch showing lap splits and a countdown"></a><br><a href="examples/stopwatch/README.md">Stopwatch</a>. Compare laps or run a countdown.</td>
<td width="33%" valign="top"><a href="examples/contacts/README.md"><img src="docs/images/contacts.gif" width="100%" alt="Contacts running"></a><br><a href="examples/contacts/README.md">Contacts</a>, an address book.</td>
<td width="33%" valign="top"><a href="examples/release-explorer/README.md"><img src="docs/images/release-explorer.gif" width="100%" alt="Release Explorer showing Roc builds and notes"></a><br><a href="examples/release-explorer/README.md">Release Explorer</a>. Browse a GitHub project’s release notes and files.</td>
</tr>
<tr>
<td width="33%" valign="top"><a href="examples/checksum/README.md"><img src="docs/images/checksum.gif" width="100%" alt="Checksum highlighting a changed download"></a><br><a href="examples/checksum/README.md">Checksum</a>. Compare downloads with a publisher’s SHA-256 list.</td>
<td width="33%" valign="top"><a href="examples/mandelbrot/README.md"><img src="docs/images/mandelbrot.gif" width="100%" alt="Zooming into a spiral in Mandelbrot"></a><br><a href="examples/mandelbrot/README.md">Mandelbrot</a>. Explore a fractal while worker jobs draw it in bands.</td>
<td width="33%" valign="top"><a href="examples/design-system/README.md"><img src="docs/images/design-system.gif" width="100%" alt="Trying controls in AppKit Gallery"></a><br><a href="examples/design-system/README.md">AppKit Gallery</a>. Try every kind of control and keep a palette.</td>
</tr>
</table>

[What each example shows](https://lukewilliamboswell.github.io/roc-native-macos/examples.html#the-examples) lists each app’s keyboard shortcuts and the platform features it uses.

## Contributing

To change the platform itself, see [CONTRIBUTING.md](CONTRIBUTING.md). Report
vulnerabilities as [SECURITY.md](SECURITY.md) describes.

## Licence

[UPL 1.0](LICENSE). The engine modules come from roc-signals (UPL 1.0, the
same copyright holder). Third-party notices are in
[THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).
