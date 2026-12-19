---
title: Add Ui.disclosure and Ui.group_box
area: controls
kind: feature
size: M
depends_on: ["Add Ui.empty for a branch that shows nothing"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Views.swift, host/Dump.swift, host/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/controls.adoc, docs/architecture-views.adoc, docs/specs.adoc, examples/starter, tests/apps/builders, cli/Bundle.roc]
---

An author can hide a section behind a disclosure triangle and put related controls in a titled box. Today the starter builds a disclosure by hand: `Widgets.section` is a borderless button with a chevron symbol, a state cell and an `Engine.when` (`examples/starter/src/Widgets.roc:28-52`), so VoiceOver is given a button titled "Hide" and the section's name where a Mac app gives it a disclosure triangle and its state. The only box is `Ui.box`, a filled and bordered surface with no title (`platform/Ui.roc:262-267`). The host uses `NSBox` only as a separator (`host/Views.swift:266-269`).

## Proposed API

```roc
## A disclosure triangle and its title; `on_toggle` receives the new state.
DisclosureProps(ctx) := {
	title : Signal(ctx, Str),
	expanded : Signal(ctx, Bool),
	on_toggle : HandlerOf(ctx, Bool),
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	spacing : U32 ?? 8,
	size : ControlSize ?? Regular,
}

## A titled triangle above `content()`, which is built only while
## `expanded`; its state is disposed when the section closes.
disclosure : DisclosureProps(ctx), (() -> Elem(ctx)) -> Elem(ctx)

## A box with a title (NSBox).
GroupBoxProps(ctx) := {
	title : Signal(ctx, Str),
	padding : Insets ?? All(12),
	width : Length ?? Auto,
	height : Length ?? Auto,
	squeeze : Squeeze ?? Standard,
}

group_box : GroupBoxProps(ctx), Elem(ctx) -> Elem(ctx)
```

```roc
Ui.disclosure(
	{ title: "Lyrics", expanded: cells.lyrics_open.signal(), on_toggle: Engine.handle(|open| [cells.lyrics_open.set(open)]) },
	|| lyrics(),
)
Ui.group_box({ title: "Equalizer" }, eq_sliders())
```

`disclosure` has the props of Windows' `expander` less `subtitle` (`roc-native-windows/platform/Ui.roc:1176-1200`). The name changes because the control changes: Windows draws a settings card with a header, and AppKit's control is a triangle beside a title. `expanded` stays a `Bool`, as on Windows and as `checkbox` has `checked`. The content is a function where Windows takes an element, so a closed section's content is never described; `Engine.when` and the starter's `section` take one too. `group_box` has no Windows counterpart; it is AppKit's titled `NSBox`, with the shape of `Ui.box`.

## Host work

`Ui.roc` builds a disclosure from parts: a vertical stack of a header row and `Engine.when(props.expanded, content, || Ui.empty())`. The header row is a new element, `ui-disclosure`, beside a `Ui.text` of the title.

`ui-disclosure` is an `NSButton` with the `disclosure` bezel style and an on-off button type. It reuses what a checkbox has: the `checked` attribute (`host/Views.swift:448-449`), the `toggled` action, which puts the engine's state back and dispatches `change` with the flag (`host/Views.swift:1054-1060`), and `Engine.on_checked` in Roc. It adds a `label` attribute that sets the accessibility label to the title, because a `title` attribute would draw text inside the triangle's button (`host/Views.swift:450-451`). The block that places a button's image after `title`, `bezel` or `size` (`host/Views.swift:496-500`) must leave this button alone.

`ui-group-box` is a host subclass of `NSBox` that holds its first named child in its content view, the way `Surface.hold` pins a box's child (`host/Views.swift:109-117`), with a new case in `refresh` beside the box's (`host/Views.swift:969-973`). Its attributes are `title`, `padding` (the content view's margins) and the frame attributes. The box's natural size is its title and margins around the child's.

Both run on the main thread. The catalog gains `_OBJC_METACLASS_$_NSBox`, for the subclass; the `NSBox` and `NSButton` classes are already there.

`host/Dump.swift` prints `(disclosure "Lyrics" :expanded #t)` and `(group-box "Equalizer" …)` with its child. The dump's `NSButton` case names `ui-checkbox` (`host/Dump.swift:79-81`) and gains this element. The pull request records what VoiceOver says for the triangle, open and closed, and for the box.

The line references here are to today's layout. Once "Give each element kind one file for its view, attributes and events" and "Move each element kind's dump and spec steps beside its view" have landed, each element in this issue is one file under `host/elements/`.

## Modelling

Quint: none. The triangle is a two-state button that shows the attribute it was sent, and whether the content exists is the engine's `Engine.when`. The group box holds a child and has no state.

roc-star: none. The issue adds builders that compose elements and no function over generated input.

## Tests

Spec grammar, in `cli/Spec.roc` and its copy: `(disclosure "Lyrics")` and `(group-box "Equalizer")` locate by title. `toggle` accepts a disclosure (`host/Spec.swift:207-212`), and `expect-checked` reads whether it is expanded. `(within (group-box "Equalizer") (slider 3))` scopes a locator to the box. `ui-disclosure` joins `Host.controls` (`host/Spec.swift:351`).

A Music spec toggles the "Bands" section closed, expects its content absent, toggles it open and expects it back, and locates the preamp slider inside the "Equalizer" box. The fixture `tests/apps/builders` has a disabled disclosure and a box with no title.

## Documentation

- `docs/ui.adoc`, "Builders" and "Props" (reference): rows for the two. It says a closed disclosure's content is disposed with its state, that the triangle is the control and the title is a text beside it, that a group box takes one child, and what VoiceOver is given.
- `docs/controls.adoc` gains "Group controls and fold a section away" (how-to): put related controls in a `group_box`, and hold a section's `expanded` in a cell. Its code is Music's equalizer, and it links to the reference.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): the two rows.
- `docs/specs.adoc`, "Locators" (reference): the two locators.
- Release notes: "New: `Ui.disclosure`, `Ui.group_box`."

## Examples

Home: Music (`examples/starter`). `Widgets.section` becomes a call to `Ui.disclosure`, and its hand-built button, chevron and `Engine.text("")` go. The equalizer panel, which today is a headline over its controls (`examples/starter/src/Panels.roc:129`), goes in a group box titled "Equalizer", the way a Mac audio app frames one. `cli/Bundle.roc` is regenerated.

What a reader learns from the new code: that a section which folds away is a control with a state the app holds. The comment on `Widgets.section` says what closing disposes and why the cell lives outside the content.

No README changes.

## Open questions

- Should clicking the title toggle the section? I recommend leaving the title a plain text here. Making the header one control needs a custom view with its own accessibility, and the triangle alone is what AppKit gives.

## References

- `roc-native-windows/platform/Ui.roc:1176-1200`
- https://developer.apple.com/documentation/appkit/nsbutton/bezelstyle-swift.enum/disclosure
- https://developer.apple.com/documentation/appkit/nsbutton/buttontype
- https://developer.apple.com/documentation/appkit/nsbox
