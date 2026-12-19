# roc-native-macos

> [!NOTE]
> This platform is new. It builds on ideas that have matured across other Roc
> platforms, and its purpose is to put those ideas to the test: a fresh take
> on UI for productivity apps, written against the
> [roc-signals](https://github.com/lukewilliamboswell/roc-signals) reactive
> engine. Consider it experimental until more people have used it and told us
> how the approach holds up. If you try it, I'd love to hear how it went.

A Roc platform for native macOS apps. You write the app in Roc against the
[roc-signals](https://github.com/lukewilliamboswell/roc-signals) reactive
engine: state lives in signals and stores, and the view is a tree of `Ui`
builders. The platform draws it with real AppKit controls (no browser, no
HTML, no web view) and updates only what changed.

<img src="docs/images/todos.png" width="440" alt="The todos example: a large title with the count left, a text field and Add button, a segmented filter, and a list of to-dos with checkboxes and trash buttons">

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

An app can be as small as one module, `src/main.roc`, as this counter is:

```roc
app [grants, main] { pf: platform "https://github.com/lukewilliamboswell/roc-native-macos/releases/download/<version>/<hash>.tar.zst" }

import pf.Engine exposing [Elem, In, Root, State]
import pf.Grants
import pf.Ui

grants = Grants.none

## A counter: one piece of local state and three buttons that change it.
main : Engine.Program
main = Engine.program(|| Engine.state(0, view))

view : State(In(Root, I64), I64) -> Elem(In(Root, I64))
view = |count|
	Ui.vstack(
		{ spacing: 16, align: Center, padding: Axes({ horizontal: 24, vertical: 14 }), width: AtLeast(320) },
		[
			Ui.text("Counter", { style: Headline, color: SecondaryLabel }),
			Ui.box(
				{ fill: ControlBackground, border: Line({ color: Separator, width: 1 }), radius: 16, padding: All(16), width: Fill },
				Ui.text("${count.signal()}", { size: Fixed(72), weight: Medium, design: MonospacedDigits, align: Center, width: Fill }),
			),
			Ui.hstack(
				{ spacing: 12 },
				[
					Ui.button("−", { enabled: Engine.const(Bool.True), on_press: count.update(|n| n - 1), icon: Symbol("minus"), title_display: Hidden, size: Large }),
					Ui.button("Reset", { enabled: Engine.const(Bool.True), on_press: count.update(|_| 0), size: Large, width: AtLeast(88) }),
					Ui.button("+", { enabled: Engine.const(Bool.True), on_press: count.update(|n| n + 1), icon: Symbol("plus"), title_display: Hidden, size: Large }),
				],
			),
		],
	)
```

[Write an app](https://lukewilliamboswell.github.io/roc-native-macos/first-app.html)
walks through the counter. Look up commands in the
[tool reference](https://lukewilliamboswell.github.io/roc-native-macos/tool.html)
and controls in the [Ui reference](https://lukewilliamboswell.github.io/roc-native-macos/ui.html).
Search the platform modules and manual chapters in the
[API reference](https://lukewilliamboswell.github.io/roc-native-macos/api/).
Read the [manual online](https://lukewilliamboswell.github.io/roc-native-macos/)
or [download the PDF](https://lukewilliamboswell.github.io/roc-native-macos/roc-native-macos.pdf).

## Examples

Each example is a complete app. To try one, download the examples archive
from the [latest release](https://github.com/lukewilliamboswell/roc-native-macos/releases/latest)
and run it with `roc run macos`, as [Try an example](https://lukewilliamboswell.github.io/roc-native-macos/get-started.html#try-an-example)
describes. The archive needs only Roc. Building the
examples from a checkout builds the platform from source, which is for
contributors.

<table>
<tr>
<td width="33%" valign="top"><a href="examples/counter/README.md"><img src="docs/images/counter.gif" width="100%" alt="Counter running"></a><br><a href="examples/counter/README.md">Counter</a>. Count up or down and reset to zero.</td>
<td width="33%" valign="top"><a href="examples/todos/README.md"><img src="docs/images/todos.gif" width="100%" alt="To-Do running"></a><br><a href="examples/todos/README.md">To-Do</a>. Keep a short list and filter it by completion.</td>
<td width="33%" valign="top"><a href="examples/stopwatch/README.md"><img src="docs/images/stopwatch.gif" width="100%" alt="Stopwatch running"></a><br><a href="examples/stopwatch/README.md">Stopwatch</a>. Time an activity and compare its laps.</td>
</tr>
<tr>
<td width="33%" valign="top"><a href="examples/contacts/README.md"><img src="docs/images/contacts.gif" width="100%" alt="Contacts running"></a><br><a href="examples/contacts/README.md">Contacts</a>. Search 10,000 contacts and export the full directory as CSV.</td>
<td width="33%" valign="top"><a href="examples/http-fetch/README.md"><img src="docs/images/http-fetch.gif" width="100%" alt="HTTP Fetch running"></a><br><a href="examples/http-fetch/README.md">HTTP Fetch</a>. Fetch a URL to read the response, with an option to cancel.</td>
<td width="33%" valign="top"><a href="examples/file-inspector/README.md"><img src="docs/images/file-inspector.gif" width="100%" alt="File Inspector running"></a><br><a href="examples/file-inspector/README.md">File Inspector</a>. Inspect a file’s size, checksum and text preview, or save a copy.</td>
</tr>
<tr>
<td width="33%" valign="top"><a href="examples/workers/README.md"><img src="docs/images/workers.gif" width="100%" alt="Workers running"></a><br><a href="examples/workers/README.md">Workers</a>. Explore the Mandelbrot set by rendering and zooming into it.</td>
<td width="33%" valign="top"><a href="examples/starter/README.md"><img src="examples/starter/assets/icon.png" width="100%" alt="Music app icon"></a><br><a href="examples/starter/README.md">Music</a>. Play local songs and follow the timed lyrics.</td>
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
