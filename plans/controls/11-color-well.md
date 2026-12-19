---
title: Add Ui.color_well to choose a colour
area: controls
kind: feature
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, host/Views.swift, host/Dump.swift, host/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, tests/star/controls, docs/ui.adoc, docs/controls.adoc, docs/architecture-views.adoc, docs/specs.adoc, examples/starter, tests/apps/builders, cli/Bundle.roc]
---

An author can let the user choose a colour with the system's colour well and colour picker, and use the result wherever a `Ui.Color` goes. Today an app can name colours but not ask for one: `Ui.Color` has the semantic colours and `Adaptive({ light, dark })` of two `0xRRGGBB` values (`platform/Ui.roc:109-142`), no builder returns a colour, and `NSColorWell` is not in `host/interfaces.json`. Music's preset editor shows a layer's palette as "Custom" when its colours match no named palette, and has no way to make one: choosing "Custom" keeps the colours the layer had (`examples/starter/src/Editor.roc:123`, `examples/starter/logic/Library.roc:119`). Windows has no colour control in `roc-native-windows/platform/Ui.roc`; this is an AppKit addition.

## Proposed API

```roc
## How a colour well is drawn (NSColorWell.Style): `Standard` opens the
## colour panel, `Minimal` opens a popover of swatches, `Expanded` has both.
ColorWellStyle : [Standard, Minimal, Expanded]

## A colour well; `on_change` receives the chosen colour as `0xRRGGBB`.
ColorWellProps(ctx) := {
	label : Signal(ctx, Str),
	on_change : HandlerOf(ctx, U32),
	style : ColorWellStyle ?? Standard,
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	size : ControlSize ?? Regular,
}

## A colour well showing `value`, an sRGB colour as `0xRRGGBB`.
color_well : Signal(ctx, U32), ColorWellProps(ctx) -> Elem(ctx)
```

```roc
Ui.color_well(cells.trace.signal(), { label: "Layer colour", on_change: Engine.handle(|rgb| [cells.trace.set(rgb)]) })

trace_color = cells.trace.signal().map(|rgb| Adaptive({ light: rgb, dark: rgb }))
```

The value is the `U32` that `Adaptive` already takes, so a chosen colour needs no conversion. It has no alpha: the well is made with `supportsAlpha` off, and `Ui.Color` has no alpha to carry one.

## Host work

`ui-color-well` is an `NSColorWell`. Its attributes are `value`, six hexadecimal digits in the form `Ui.hex6` writes (`platform/Ui.roc:1273-1279`) and `Host.color` already reads inside `adaptive:` (`host/Views.swift:665-703`); `style`; `label`; and the shared `size` and `enabled` (`host/Views.swift:471-480`). Its action, a new `colorChanged(_:)`, converts the well's colour to sRGB, puts the engine's colour back, and dispatches `change` with six digits. `Ui.roc` parses them and crashes with the text if the host sent anything else. A colour the user picks outside sRGB is converted, so the app always receives a colour it can draw.

Dragging in the colour panel sends the action continuously, and each is a turn, as a slider's drag is (`host/Views.swift:236-238`).

The colour panel is one window the whole app shares, and AppKit owns it. The host deactivates a well before its node is removed and on reload (`host/App.swift:76-85`), so the panel never targets a view that is gone. A driven run never clicks a well, so no panel opens and nothing takes focus (`host/Spec.swift:6-8`).

Everything runs on the main thread. The catalog gains `_OBJC_CLASS_$_NSColorWell` in AppKit; `NSColor` and `NSColorSpace` are already there. `NSColorWell.Style` is macOS 13 and `supportsAlpha` macOS 14, both below the host's macOS 15 floor (`scripts/src/Build.roc:54`).

`host/Dump.swift` prints `(color-well "Layer colour" :value 34c759)`. The pull request records what VoiceOver says for the well.

The line references here are to today's layout. Once "Give each element kind one file for its view, attributes and events" and "Move each element kind's dump and spec steps beside its view" have landed, each element in this issue is one file under `host/elements/`.

## Modelling

Quint: none. The well shows the colour it was last sent; a change is put back and dispatched in one action method. The shared colour panel is AppKit's state, and the host's one rule about it, deactivate before removal, is a host unit test that removes an active well.

roc-star: `tests/star/controls/correctness.roc` gains the target `colour-words`. It generates a `U32` and a string of up to eight bytes. It holds that parsing `hex6(n)` gives `n` with its top byte cleared; that a string parses only when it is exactly six hexadecimal digits; and that upper and lower case digits parse to the same value. No performance workload: six digits is constant work.

## Tests

Spec grammar, in `cli/Spec.roc` and its copy: `(color-well "Layer colour")` locates by label, and `(pick (color-well "Layer colour") "ff9500")` sets the well's colour and calls its action, as choosing in the panel would. `expect-text` reads the six digits through `Host.shown` (`host/Spec.swift:483-493`). `ui-color-well` joins `Host.controls` (`host/Spec.swift:351`).

The Music spec opens the editor, picks a colour for a layer and expects the layer's palette to read "Custom". The fixture `tests/apps/builders` has a well of each style and a disabled one, beside a text that shows the six digits.

## Documentation

- `docs/ui.adoc`, "Builders" and "Props" (reference): a row for the builder and the three styles. It says the value is sRGB with no alpha, how to use it as an `Adaptive` colour, that a chosen colour does not follow dark mode unless the app keeps two, that the colour panel is shared by every well in the app, and what VoiceOver is given.
- `docs/controls.adoc` gains "Let the user choose a colour" (how-to): hold the colour as a `U32`, show it in a well, and draw with it. Its code is Music's preset editor, and it links to the reference.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): the row and the six-digit word.
- `docs/specs.adoc`, "Locators" and "Steps" (reference): the locator and `pick`.
- Release notes: "New: `Ui.color_well`."

## Examples

Home: Music (`examples/starter`), in its preset editor. A layer row gains a colour well for each of the layer's colours, beside the palette dropdown (`examples/starter/src/Editor.roc:123`). Changing one makes the palette "Custom", so a listener can make a palette where today they can only choose one. `cli/Bundle.roc` is regenerated.

What a reader learns from the new code: that a colour the user picks is an ordinary value in the store, and that a named palette is found again by comparing colours. The comment beside the wells says why "Custom" is computed and never stored.

No README changes.

## Open questions

- Should the value be a named type, such as an opaque `Rgb`, in place of a bare `U32`? I recommend the `U32`. `Adaptive` already takes one, and a new type would need a conversion at both ends for no check it could make: every `U32`'s low 24 bits are a colour.
- Should the well offer alpha? I recommend no. `Ui.Color` carries no alpha, so the app could not draw with it.

## References

- https://developer.apple.com/documentation/appkit/nscolorwell
- https://developer.apple.com/documentation/appkit/nscolorwell/style
- https://developer.apple.com/documentation/appkit/nscolorwell/supportsalpha
- https://developer.apple.com/documentation/appkit/nscolorpanel
