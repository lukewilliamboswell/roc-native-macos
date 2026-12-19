---
title: Add Ui.tooltip, Ui.link and a help button
area: controls
kind: feature
size: M
depends_on: []
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Views.swift, host/Hover.swift, host/Dump.swift, host/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/controls.adoc, docs/architecture-views.adoc, docs/specs.adoc, examples/starter, examples/todos, examples/counter, tests/apps/builders, cli/Bundle.roc]
---

An author can give any element a tooltip, show a text that is pressed like a link, and add the round question-mark help button. Today no host file sets `toolTip`, so an icon-only button such as the remove button in `examples/todos` (`examples/todos/src/main.roc:172`) tells a sighted user nothing on hover. There is no link builder, and the `Bezel` type has no help style (`platform/Ui.roc:147-149`, `host/Views.swift:725-737`).

## Proposed API

```roc
## `content` with a tooltip: AppKit shows `text` when the pointer rests on
## it, and VoiceOver reads it as the element's help. An empty text shows
## none. It adds no view: `content` keeps its place and its frame.
tooltip : Signal(ctx, Str), Elem(ctx) -> Elem(ctx)

## A link: text in the link colour that is pressed like a button.
LinkProps(ctx) := {
	on_press : HandlerOf(ctx, Engine.Click),
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	size : ControlSize ?? Regular,
	width : Length ?? Auto,
	squeeze : Squeeze ?? Standard,
}

link : Signal(ctx, Str), LinkProps(ctx) -> Elem(ctx)

## `Help` is the round question-mark button. It draws no title; the title
## still names it to VoiceOver.
Bezel : [Push, FlexiblePush, Toolbar, AccessoryBar, Badge, Circular, SmallSquare, Borderless, Help]
```

```roc
Ui.tooltip(
	"Remove this item",
	Ui.button("Remove", { on_press: removed, icon: Symbol("trash"), title_display: Hidden, bezel: Borderless }),
)
Ui.link("Licence", { on_press: Engine.handle(|_| [cells.opening.set(Licence)]) })
Ui.button("Help", { bezel: Help, on_press: Engine.handle(|_| [cells.help.set(Shown)]) })
```

Windows has a `tooltip` prop on several controls and a `Ui.tooltip` wrapper with a placement, two delays and a visibility mode (`roc-native-windows/platform/Ui.roc:407-414`, `958-977`). Here there is only the wrapper, and it takes only the text: AppKit owns where and when a tooltip appears, and a wrapper serves every element without a new field in every props record. `link` is the Windows builder less its `tooltip` prop (`roc-native-windows/platform/Ui.roc:1158-1173`). It takes a handler and no URL: opening one is the effect in "Open URLs and files in other apps, and reveal files in Finder".

## Host work

`ui-tooltip` has no view, like `ui-hover`. Its element child's view stands in its place, so the three sites that name `ui-hover` name it too: the guard in `makeView` (`host/Views.swift:193`), `shownNode` (`host/Hover.swift:93-96`) and the dump (`host/Dump.swift:51`). Its `text` attribute sets `toolTip` and the accessibility help on the view that `shownView` answers, and clears both when it is empty. The attribute usually arrives before the child exists, so the host sets the tooltip when either the text or the child changes. Wrappers nest: `Ui.tooltip(text, Ui.hover(props, content))` reaches `content`'s view.

`ui-link` is a host subclass of `NSButton`: borderless, tinted with `linkColor` through `contentTintColor`, which Apple documents for borderless buttons, with the pointing-hand cursor over its bounds and the link accessibility role. Its title is its text content, so `refresh` names it beside `ui-button` (`host/Views.swift:977-979`), and its action is the existing `pressed` (`host/Views.swift:1045-1052`), which dispatches `click`. The `NSButton` cases for `size` and `enabled` apply.

The `help` bezel word maps to `NSButton.BezelStyle.helpButton` in `setBezel`. For it the host draws no title and sets the title as the accessibility label.

Everything runs on the main thread. The catalog gains `_OBJC_METACLASS_$_NSButton` (the first `NSButton` subclass), `_OBJC_CLASS_$_NSCursor` and `_NSAccessibilityLinkRole`, all in AppKit.

A tooltip is shown by AppKit's own pointer tracking, so it never appears in a driven run, where the pointer is scripted (`host/Hover.swift:31-41`).

The line references here are to today's layout. Once "Give each element kind one file for its view, attributes and events" and "Move each element kind's dump and spec steps beside its view" have landed, each element in this issue is one file under `host/elements/`.

## Modelling

Quint: none. A tooltip is a string on a view, a link is a button, and the help button is a bezel word; none keeps host state. The one ordering question, text before child or child before text, is settled by setting the tooltip on either change, and a host unit test covers both orders.

roc-star: none. The issue adds one bezel word with its `expect` and no function over generated input.

## Tests

Spec grammar, in `cli/Spec.roc` and its copy: `(link "Licence")` locates by title, and `click` accepts it (`host/Spec.swift:183-188`). `(button "Help")` finds the help button by its title, as it finds any button whose title is hidden. `ui-link` joins `Host.controls` (`host/Spec.swift:351`).

A dump prints `(tooltip "Remove this item" (button "Remove"))`, in the form `hover` has, so `expect-tree` asserts a tooltip's text without a pointer. With "Read the accessibility tree in a spec with expect-accessible", `(expect-accessible (button "Remove") :help "Remove this item")` asserts what VoiceOver is given.

The To-Do spec expects the tooltip on a row's remove button. The fixture `tests/apps/builders` has a link and a help button; its spec clicks each and expects the text its handler sets.

## Documentation

- `docs/ui.adoc`, "Builders" and "Props" (reference): rows for `tooltip` and `link`, and `Help` in the bezel table. It says a tooltip adds no view, that AppKit decides its delay and place, that it is extra help and never the only route to a fact, that a link needs a handler, and what VoiceOver is given for each.
- `docs/controls.adoc` gains "Say what an icon button does" (how-to): keep the button's title for VoiceOver and specs, hide it, and wrap the button in `Ui.tooltip`. Its code is Counter's, and it links to the reference.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): `ui-tooltip` beside `ui-hover` as an element with no view, the `ui-link` row, and the `help` word.
- `docs/specs.adoc`, "Locators" and "Dumps" (reference): the `link` locator and the tooltip form.
- Release notes: "New: `Ui.tooltip`, `Ui.link`, and the `Help` bezel."

## Examples

Homes for the tooltip: Counter (`examples/counter`), To-Do (`examples/todos`) and Music (`examples/starter`). Between them they have 13 buttons with `title_display: Hidden` (`examples/starter/src/Player.roc:125` is one). Each gains a tooltip that says what it does. Music changes, so `cli/Bundle.roc` is regenerated.

What a reader learns from the new code: that an icon button has two texts, a title that VoiceOver and specs use and a tooltip a pointer shows. Counter's two buttons are the smallest place to see both.

The link's home is Releases (`examples/releases`): "View on GitHub" under a release's notes, opened with the effect from "Open URLs and files in other apps, and reveal files in Finder". Releases is built by "Replace http-fetch with Releases, a browser of a project's releases", so the second of the two to land writes the use. The help button has no example. It ships with the link in the fixture `tests/apps/builders`. No README changes.

## Open questions

- Should controls also take a `tooltip` prop, as on Windows? I recommend the wrapper alone. It is one host case in place of a field in every props record, and it works on a text or an image as well as a control.
- Should a link be underlined? I recommend no underline. macOS draws interface links in the link colour without one, and a link inside running text is a rich-text feature this issue doesn't add.

## References

- `roc-native-windows/platform/Ui.roc:407-414`, `958-977`, `1158-1173`; `roc-native-windows/docs/ui.adoc`, "Flyouts and tooltips"
- https://developer.apple.com/documentation/appkit/nsview/tooltip
- https://developer.apple.com/documentation/appkit/nsbutton/contenttintcolor
- https://developer.apple.com/documentation/appkit/nsbutton/bezelstyle-swift.enum/helpbutton
- https://developer.apple.com/documentation/appkit/nscursor/pointinghand
- https://developer.apple.com/documentation/appkit/nsaccessibility-swift.struct/role/link
