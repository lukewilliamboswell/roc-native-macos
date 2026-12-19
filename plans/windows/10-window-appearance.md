---
title: Set a window's scheme, material background and title bar style
area: windows
kind: feature
size: M
depends_on: ["Add Ui.window to set a window's title, size limits and starting placement", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, host/app/App.swift, host/window/WindowHost.swift, host/window/Views.swift, host/app/Boot.swift, host/core/Settings.swift, host/driver/Dump.swift, host/interfaces.json, host/PROVENANCE.md, host/tests/WindowAppearanceTests.swift (new), docs/ui.adoc, docs/windows.adoc, docs/architecture-views.adoc, docs/tool.adoc, docs/specs.adoc, docs/search-config.tsv, tests/star/window/, tests/apps/windows/, examples/mandelbrot/]
---

An app can keep a window dark or light regardless of the system setting, give it a translucent system material background, and let content or material run under the title bar. Today windows use AppKit's opaque background and standard title bar, controllable globally only via `ROC_APPEARANCE` (`Settings.current.appearance` in `host/core/Settings.swift`), and `NSVisualEffectView` is absent from `host/interfaces.json`.

## Proposed API

```roc
## A system material (`NSVisualEffectView.Material`). Choose one by semantic
## purpose rather than colour: AppKit adapts materials to system settings.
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

## Color scheme preference for a window.
WindowScheme : [FollowSystem, Light, Dark]

## Background fill style for a window.
WindowBackground : [Opaque, Material(Material)]

## Title bar presentation style. `Transparent` removes the title bar background
## so the window's material fills to the top edge. `OverContent` also extends
## the app's content to the top edge under the title and traffic lights.
WindowTitleBar : [Standard, Transparent, OverContent]

## How a window is drawn. Every field defaults to the system's look.
WindowAppearance := {
	scheme : WindowScheme ?? FollowSystem,
	background : WindowBackground ?? Opaque,
	title_bar : WindowTitleBar ?? Standard,
}

WindowProps(ctx) := {
	# … the fields of `Ui.window` …
	appearance : Signal(ctx, WindowAppearance) ?? Engine.const({}),
}

## Pure attribute codecs shared with `Ui.window` and `tests/star/window/`.
encode_window_scheme : WindowScheme -> Str
decode_window_scheme : Str -> Try(WindowScheme, [UnknownWindowScheme(Str)])
encode_window_background : WindowBackground -> Str
decode_window_background : Str -> Try(WindowBackground, [UnknownWindowBackground(Str)])
encode_window_title_bar : WindowTitleBar -> Str
decode_window_title_bar : Str -> Try(WindowTitleBar, [UnknownWindowTitleBar(Str)])
```

```roc
Ui.window(
	{ appearance: Engine.const({ scheme: Dark, title_bar: OverContent }) },
	content,
)
```

`appearance` follows `roc-native-windows` (`AppearanceProps`), keeping `scheme`'s three tags, replacing `Solid`/`Mica`/`MicaAlt`/`Acrylic` with `Opaque`/`Material(Material)` over AppKit's 14 materials, and adding `title_bar`. Fluent control restyling (`accent`, `palette`, `caption`, `border`, `corners`, `density`) is omitted because AppKit draws controls to match system appearance and accent colour; shader backdrops already compose via `Ui.overlay` + `Ui.surface`.

## Host work

`Ui.window` emits three attributes following `appearance` (`scheme`, `background`, `title-bar`). Any unknown word stops with `fatal`.

On `@MainActor` inside `apply` (`WindowHost` in `host/window/WindowHost.swift` / `host/window/Views.swift`):

- `scheme` (`system`, `light`, `dark`): sets `window.appearance` to `nil`, `.aqua`, or `.darkAqua`. Semantic and `Adaptive` colours (`Host.color` in `host/window/Views.swift`) resolve against the drawing appearance automatically, and sheets inherit their owner window's effective appearance. `Settings.current.appearance` (`ROC_APPEARANCE`) overrides per-window `scheme` at the application level (`NSApp.appearance`). `(prefers-color-scheme: dark)` in `Boot.swift` continues reporting the system setting.
- `background` (`opaque`, or 14 kebab-case material names such as `under-window-background`): `Material` places one `NSVisualEffectView` at the back of `ContentView` (`blendingMode = .behindWindow`, `state = .followsWindowActiveState`, pinned to all 4 edges of `ContentView`) behind `WindowHost.page` (and `statusBar` if present). Changing the material updates `effectView.material`; `Opaque` removes the view. `page.drawsBackground` is already `false`, `NSTextField` renders vibrantly, and filled `Ui.box`, `NSTextField` inputs, `ListBox`, and `DrawingSurface` remain opaque.
- `title-bar` (`standard`, `transparent`, `over-content`):
  - `Standard`: removes `.fullSizeContentView`, sets `titlebarAppearsTransparent = false`, pins `page.topAnchor` to `content.topAnchor` (which sits below the title bar).
  - `Transparent`: adds `.fullSizeContentView`, sets `titlebarAppearsTransparent = true`, deactivates old top constraint, and pins `page.topAnchor` to `window.contentLayoutGuide.topAnchor` (so content still starts below the title bar while the material fills behind it). `WindowHost.sync` and `windowRoom()` add `titleBarHeight = content.frame.height - window.contentLayoutRect.height` to window height calculation.
  - `OverContent`: adds `.fullSizeContentView`, sets `titlebarAppearsTransparent = true`, pins `page.topAnchor` to `content.topAnchor` so content draws edge-to-edge under the title and traffic lights, with `titleBarHeight = 0` added. Dynamic switching between all three deactivates the prior top constraint cleanly without duplicating constraints or disturbing `status_bar`'s bottom anchor.

Catalog provenance (`host/interfaces.json`, `host/PROVENANCE.md`):

- Add `_OBJC_CLASS_$_NSVisualEffectView` (`https://developer.apple.com/documentation/appkit/nsvisualeffectview`) and `_OBJC_CLASS_$_NSLayoutGuide` (`https://developer.apple.com/documentation/appkit/nslayoutguide`) under `AppKit`, plus any symbol flagged by the build audit.

## Modelling

Quint: none. `scheme`, `background`, and `title-bar` independently set properties/constraints on `@MainActor` inside `apply`, with last-write-wins semantics and no cross-turn or async interleaving.

roc-star: `tests/star/window/correctness.roc` verifies round-trips for `WindowScheme`, `WindowBackground` (all 14 `Material` cases encode to 14 distinct kebab-case words and decode back uniquely, plus `Opaque`), and `WindowTitleBar`, and confirms invalid strings return `Err(...)` without crashing. `tests/star/window/perf.roc` measures all three codecs with `max_growth: Constant`.

## Tests

- `Host.dumpWindow()` (`host/driver/Dump.swift`) emits `:scheme dark`, `:material hud-window`, and `:title-bar over-content` only when non-default.
- Mandelbrot (`examples/mandelbrot`) checks its `:scheme dark` and `:title-bar over-content` dump and verifies the surface top edge meets the window top edge.
- `tests/apps/windows` tests all 14 material encodings, live transitions across `Standard` <-> `Transparent` <-> `OverContent` and `Opaque` <-> `Material`, and confirms `Transparent` preserves identical content height to `Standard`.
- `host/tests/WindowAppearanceTests.swift`: verifies the title-bar height term in `WindowHost`'s sizing calculation across all three `WindowTitleBar` modes without needing a live display.
- `platform/UiWords.roc` and `platform/Ui.roc`: `##`-documented happy and negative `expect`s for all three codecs.

## Documentation

- `docs/ui.adoc`, new "Window appearance" subsection after "Looks" (reference): `WindowAppearance`, `WindowScheme`, `WindowBackground`, `Material`, `WindowTitleBar`, defaults, guidance on semantic materials and `OverContent` drag regions, opaque controls, `(prefers-color-scheme: dark)` scope, and omitted Fluent properties. Add `WindowAppearance`, `Material`, `WindowScheme`, `WindowBackground`, `WindowTitleBar` to `docs/search-config.tsv`.
- `docs/windows.adoc` (how-to): new section "Run a picture under the title bar", walking through Mandelbrot's `appearance` record.
- `docs/architecture-views.adoc`, "Looks" (reference table: three attributes) and "Layout" (explanation: `NSVisualEffectView` layer and title bar height math).
- `docs/tool.adoc`, "Environment variables": `ROC_APPEARANCE` precedence over `scheme`; `docs/specs.adoc`, "Dumps": `:scheme`, `:material`, `:title-bar`.
- Release notes: "`Ui.window`'s `appearance` sets a window's scheme, a material background and its title bar's style."

## Examples

Mandelbrot (`examples/mandelbrot`, after "Replace workers with Mandelbrot, a fractal explorer") sets `{ scheme: Dark, title_bar: OverContent }` with comments explaining why image viewers fix a dark scheme and how system-following apps omit `scheme`. `examples/mandelbrot/README.md` links to "Run a picture under the title bar". Material backgrounds stay in `tests/apps/windows`.

## Decisions

`WindowAppearance` stays whole-window here because per-region vibrancy (such as sidebars with `.withinWindow` blending) belongs with split and sidebar controls. Exposing all 14 `NSVisualEffectView.Material` cases directly lets later per-region controls reuse `Ui.Material` without breaking changes.

## Acceptance Criteria

- [ ] `platform/Ui.roc` and `platform/UiWords.roc` define `Material` (14 variants), `WindowScheme`, `WindowBackground`, `WindowTitleBar`, `WindowAppearance`, `WindowProps.appearance`, and pure codecs with `##`-documented happy and negative `expect`s.
- [ ] `WindowHost` applies `window.appearance` (respecting `ROC_APPEARANCE` override), manages `NSVisualEffectView` lifecycle, switches `page.topAnchor` cleanly across `Standard`/`Transparent`/`OverContent` (including `contentLayoutRect` height math in `sync`/`windowRoom`), and stops `fatal` on invalid words.
- [ ] `host/interfaces.json` and `host/PROVENANCE.md` add `_OBJC_CLASS_$_NSVisualEffectView` and `_OBJC_CLASS_$_NSLayoutGuide` from Apple docs without reading SDK `.tbd`s or headers.
- [ ] `host/tests/WindowAppearanceTests.swift` passes under plain, ASan, and TSan builds; `tests/star/window/{correctness,perf}.roc`, Mandelbrot specs, and `tests/apps/windows` specs pass.
- [ ] `docs/ui.adoc`, `docs/windows.adoc`, `docs/architecture-views.adoc`, `docs/tool.adoc`, `docs/specs.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.

## References

- `roc-native-windows`: `docs/ui.adoc` ("Native styling", "Window backdrops"), `platform/Ui.roc`, `host/src/backdrop.rs`.
- `NSVisualEffectView`: https://developer.apple.com/documentation/appkit/nsvisualeffectview
- `NSAppearanceCustomization.appearance`: https://developer.apple.com/documentation/appkit/nsappearancecustomization/appearance
- `NSWindow`: `titlebarAppearsTransparent`, `fullSizeContentView`, `contentLayoutGuide`: https://developer.apple.com/documentation/appkit/nswindow
