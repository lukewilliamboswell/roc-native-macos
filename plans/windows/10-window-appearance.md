---
title: Set a window's scheme, material background and title bar style
area: windows
kind: feature
size: M
depends_on: ["Add Ui.window to set a window's title, size limits and starting placement", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/App.swift, host/Host.swift, host/Views.swift, host/Dump.swift, host/interfaces.json, docs/ui.adoc, docs/windows.adoc, docs/architecture-views.adoc, docs/tool.adoc, docs/specs.adoc, tests/star/window, tests/apps/windows, examples/mandelbrot]
---

An app can keep a window dark or light whatever the system's setting, give it a translucent system material as its background, and let that background run under the title bar. Today the window has AppKit's opaque window background and a standard title bar, and nothing in `Ui` changes either. The appearance can only be forced for the whole app from outside, with `ROC_APPEARANCE` (`host/App.swift:30-36`). The host makes no `NSVisualEffectView`, and the class is not in `host/interfaces.json`.

## Proposed API

```roc
## A system material (NSVisualEffectView.Material). Choose one for what
## the window is, never for the colour it happens to have: AppKit changes
## a material's look with the system's settings.
Material : [
	UnderWindowBackground,
	WindowBackground,
	ContentBackground,
	UnderPageBackground,
	Sidebar,
	HeaderView,
	Titlebar,
	Menu,
	Popover,
	Sheet,
	HudWindow,
	FullScreenUi,
	ToolTip,
	Selection,
]

## How a window is drawn. Every field defaults to the system's look.
## `Transparent` draws no title bar background, so the window's background
## runs to its top edge. `OverContent` also starts the app's content at the
## top edge, under the title and the window's buttons.
WindowAppearance := {
	scheme : [FollowSystem, Light, Dark] ?? FollowSystem,
	background : [Opaque, Material(Material)] ?? Opaque,
	title_bar : [Standard, Transparent, OverContent] ?? Standard,
}

WindowProps(ctx) := {
	# … the fields of `Ui.window` …
	appearance : Signal(ctx, WindowAppearance) ?? Engine.const({}),
}
```

```roc
Ui.window(
	{ appearance: Engine.const({ scheme: Dark, title_bar: OverContent }) },
	content,
)
```

`appearance` is a signal of one record, as on Windows (roc-native-windows `platform/Ui.roc:94`, `:134-144`), and `scheme` keeps its three cases. `background` is the macOS form of `backdrop`: `Solid` is `Opaque`, and `Mica`, `MicaAlt` and `Acrylic` are replaced by AppKit's fourteen materials, named as AppKit names them. `title_bar` is new: `Transparent` suits a window with a material, and `OverContent` suits a window whose content is a picture, which then runs under the title bar as it does in Photos or Maps.

The rest of Windows's `AppearanceProps` is not ported. `accent`, `palette`, `caption`, `border`, `corners` and `density` restyle Fluent controls that this platform does not have; AppKit draws controls to match the system and the user's accent colour, and `docs/ui.adoc:469-474` already says an app does not restyle them. `ShaderBackdrop` is not needed: an app already puts a shader behind its content with `Ui.overlay` over a `Ui.surface` (`docs/ui.adoc:278`, `:408-427`). `font` is covered by "Use packaged fonts in text".

## Host work

`Ui.window` sends three attributes that follow the `appearance` signal, one for each field, as every other look is sent (`docs/architecture.adoc:107-110`): `scheme` (`system`, `light`, `dark`), `background` (`opaque`, or a material's name such as `under-window-background`) and `title-bar` (`standard`, `transparent`, `over-content`). A word outside the grammar is a fatal error.

`scheme` sets `NSWindow.appearance` to `aqua`, `darkAqua` or nil. Semantic colours and `Adaptive` colours resolve against the appearance they are drawn in (`host/Views.swift:694-700`), so they follow the window with no further work. A sheet takes its owner's appearance. `ROC_APPEARANCE` keeps forcing the whole app and wins over `scheme`, since its purpose is to check both looks. The boot's `(prefers-color-scheme: dark)` answer stays the system's setting (`host/Boot.swift:153-161`), so it can differ from a window with a fixed scheme; `docs/ui.adoc` says so.

A material puts one `NSVisualEffectView` at the back of the window's content view, filling it, with that `material`, `blendingMode` `.behindWindow` and `state` `.followsWindowActiveState`. The page above it already draws no background (`host/Host.swift:95`). Text is drawn by `NSTextField`, which AppKit makes vibrant over a material. A `Ui.box` with a `fill`, a text field, a list and a drawing surface draw their own backgrounds and stay opaque. Changing the material sets the property on the existing view; `Opaque` removes the view. Apple's documentation says a material's look changes with system settings, so the host adds no handling of its own for them.

`Transparent` adds `.fullSizeContentView` to the style mask and sets `titlebarAppearsTransparent`, so the material fills the window to its top edge. The content view then includes the title bar's height. The page is pinned to the window's `contentLayoutGuide`, so content still starts below the title bar, and `sync` and `windowRoom` (`host/Views.swift:860-865`, `:918-924`) add the difference between the content view and `contentLayoutRect` when they size the window.

`OverContent` sets the same two things and pins the page to the content view's top edge, so the app's content starts at the top of the window and the title and buttons draw over it. The window's size is then the content's fit alone. What sits under the title bar should be a picture or a background: a control there is covered by the title bar's drag area, and `docs/ui.adoc` says so.

Everything runs on the main thread, inside `apply`.

`NSVisualEffectView` is a new class in the AppKit entry of `host/interfaces.json`, and pinning to `contentLayoutGuide` is likely to add `NSLayoutGuide`. Each joins the catalog with its documentation URL as evidence; the build's audit names the exact symbols.

This needs the window's content view to belong to a window that a `ui-window` node configures, the requirement "Add Ui.window to set a window's title, size limits and starting placement" states.

## Modelling

Quint. This issue adds no state machine: each of the three attributes sets a property of the window or its effect view, the last value wins, and no order between them matters.

roc-star. `tests/star/window/correctness.roc` gains the appearance words. Over generated `WindowAppearance` values, the three words decode back to the record, and the fourteen materials have fourteen distinct words, so no two tags can reach the host as one material. `tests/star/window/perf.roc` gains the three words with `max_growth: Constant`.

## Tests

A dump's window line gains `:scheme dark`, `:material hud-window` and `:title-bar over-content` when they differ from the defaults. Blur and vibrancy are the window server's work and are not asserted, so specs need no real display.

Mandelbrot (`examples/mandelbrot`) has a spec that expects its scheme and title bar in the dump, and the picture's top edge at the window's. The fixture app `tests/apps/windows` covers the rest: each material's word, a change of each attribute while the window is open, and a window with a `Transparent` title bar having the same content height as one without. A host test checks the title bar's term in the sizing rule for all three cases.

`platform/Ui.roc` gets `expect`s for one word of each attribute.

## Documentation

- `docs/ui.adoc`, a new "Window appearance" section after "Looks" (reference): the three fields and their defaults; Apple's guidance to choose a material for what the window is; which controls stay opaque over a material; what belongs under an `OverContent` title bar; that `(prefers-color-scheme: dark)` answers for the system and can differ from a window with a fixed scheme; what is not offered (accent, palette, corners) and why.
- `docs/windows.adoc` (how-to): a new section, "Run a picture under the title bar", that walks through Mandelbrot's `appearance` record and says why an app that shows a picture keeps one scheme.
- `docs/architecture-views.adoc`, "Looks" (reference table): the three attributes. "Layout" (explanation): the effect view behind the page, and the title bar's height in each of the three cases.
- `docs/tool.adoc`, "Environment variables" (reference): `ROC_APPEARANCE` wins over `scheme`. `docs/specs.adoc`, "Dumps" (reference): the three fields.
- Release notes: "`Ui.window`'s `appearance` sets a window's scheme, a material background and its title bar's style."

## Examples

Mandelbrot (`examples/mandelbrot`) takes the scheme and the title bar, once "Replace workers with Mandelbrot, a fractal explorer" has landed: its window is dark whatever the system's setting, and the picture runs to the window's top edge under the title bar. The new code is one `appearance` record, with comments that say why a picture wants one scheme and what to change for an app that follows the system.

The material background ships with the fixture `tests/apps/windows` and no example. None of the nine apps has an honest use for a translucent window: each fills its window with a list, a picture or controls that draw their own backgrounds.

Mandelbrot's `README.md` links to "Run a picture under the title bar".

## Open questions

- A material for one region of a window, such as a sidebar, is a different feature: an effect view around part of the content with `.withinWindow` or `.behindWindow` blending. I recommend handling it with the split view or sidebar control, and keeping this issue to the whole window.
- Offering all fourteen materials for a window background allows odd choices such as `ToolTip`. I recommend offering them all, named as AppKit does, so the type needs no change when a region material arrives.

## References

- roc-native-windows: `docs/ui.adoc` ("Native styling", "Window backdrops"), `platform/Ui.roc:131-157`, `host/src/backdrop.rs`.
- https://developer.apple.com/documentation/appkit/nsvisualeffectview
- https://developer.apple.com/documentation/appkit/nsvisualeffectview/material-swift.enum
- https://developer.apple.com/documentation/appkit/nsvisualeffectview/blendingmode-swift.enum
- https://developer.apple.com/documentation/appkit/nsvisualeffectview/state-swift.property
- https://developer.apple.com/documentation/appkit/nsappearancecustomization/appearance
- https://developer.apple.com/documentation/appkit/nswindow/titlebarappearstransparent
- https://developer.apple.com/documentation/appkit/nswindow/stylemask-swift.struct/fullsizecontentview
- https://developer.apple.com/documentation/appkit/nswindow/contentlayoutguide
