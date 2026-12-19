---
title: Add Ui.tooltip, Ui.link and a help button
area: controls
kind: feature
size: M
depends_on: []
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/window/Views.swift, host/window/Hover.swift, host/window/WindowHost.swift, host/driver/Dump.swift, host/driver/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/controls.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/search-config.tsv, examples/starter, examples/todos, examples/counter, tests/apps/builders, cli/Bundle.roc]
---

An author can give any element a tooltip, show a text that is pressed like a link, and add the round question-mark help button. Today no host file sets `toolTip`, so an icon-only button such as the remove button in `examples/todos` (`examples/todos/src/main.roc:172`) tells a sighted user nothing on hover. There is no link builder, and the `Bezel` type has no help style (`platform/Ui.roc:147-149`, `host/window/Views.swift:725-737`).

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

## A clickable link titled `label`.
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

Windows has a `tooltip` prop on several controls and a `Ui.tooltip` wrapper with a placement, two delays and a visibility mode (`roc-native-windows/platform/Ui.roc:407-414`, `958-977`). Here there is only the wrapper, and it takes only the text: AppKit owns where and when a tooltip appears, and a wrapper serves every element without adding a field to every props record. `link` matches the Windows builder without its `tooltip` prop (`roc-native-windows/platform/Ui.roc:1158-1173`). It takes a handler and no URL: opening one is the desktop effect added separately.

## Host work

All host work runs `@MainActor` on the main thread (files under `host/window/` and `host/driver/`, or under `host/elements/` once the `ElementKind` split lands).

- `ui-tooltip`: has no view, like `ui-hover`. Its element child's view stands in its place, so the sites that handle `ui-hover` handle `ui-tooltip` too: `makeView`, `shownNode` (`host/window/Hover.swift`), and `Dump.swift`. Its `text` attribute (`paintOnly`) sets `view.toolTip` and `view.setAccessibilityHelp` on `shownView(n)` and clears both (`nil`) when empty (`""`) or when the child is `Ui.empty()` (`shownView(n) == nil`). Because `text` usually arrives before the child view exists, the host applies the tooltip whenever either `text` changes or `refresh` swaps the child view, clearing stale tooltip/help on any detached previous target view. Nesting wrappers (`Ui.tooltip(t, Ui.hover(p, c))`) reaches `c`'s view through `shownNode`.
- `ui-link`: a `LinkButton` subclass of `NSButton` configured borderless with `contentTintColor = .linkColor`, `accessibilityRole = .link`, and `resetCursorRects()` adding `addCursorRect(bounds, cursor: .pointingHand)`. Its title is `n.textContent`, so `refresh` (`host/window/Views.swift`) handles it beside `ui-button`, and its action calls `pressed(_:)`, dispatching `click`. `NSButton` `size` and `enabled` cases apply, and `LinkButton` accepts first responder and Space activation in the key view loop.
- `Bezel.Help`: maps `"help"` to `NSButton.BezelStyle.helpButton` in `setBezel`. In AppKit, setting a non-empty `button.title` on `.helpButton` draws text over or beside the `?` glyph, so `setBezel` and `refresh` keep `button.title = ""` when `bezel == "help"`, copy `n.textContent` to `button.setAccessibilityLabel(n.textContent)`, and skip `setTitleDisplay` for `"help"`. `Host.form` (`host/driver/Dump.swift`) and `Host.shown` (`host/driver/Spec.swift`) read `n.textContent` for `ui-button` when `bezel == "help"` so dumps print `(button "Help")` and `(button "Help")` locates it cleanly.

Catalog (`host/interfaces.json`): add `_OBJC_METACLASS_$_NSButton`, `_OBJC_CLASS_$_NSCursor`, and `_NSAccessibilityLinkRole`, all in AppKit (`/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit`) with Apple developer documentation as public evidence (`PROVENANCE.md`). No Apple SDK headers or `.tbd` files are read.

A tooltip is shown by AppKit's own pointer tracking, so it never appears in a driven run, where the pointer is scripted (`host/window/Hover.swift`).

## Modelling

Quint: none. A tooltip is a string property on a view, a link is an `NSButton` subclass, and `Help` is a bezel style; none holds state that can interleave. The child-before-text vs text-before-child ordering is tested directly in host unit tests.

roc-star: none. `Ui.roc` adds one closed bezel tag (`Help` -> `"help"`) covered by `expect`s.

## Tests

Spec grammar, in `cli/Spec.roc` (copied byte-identically to `scripts/src/Spec.roc`):

- `(link "Licence")` locates `ui-link` by `n.textContent` (`(link)` / `(link K)` for unnamed or indexed selection). `click` accepts `ui-link`.
- `(button "Help")` locates a help button by `n.textContent`, and `expect-text` reads `n.textContent`.
- `ui-link` joins `Host.controls` (`host/driver/Spec.swift`) for `expect-disabled`.
- A dump prints `(tooltip "Remove this item" (button "Remove"))`, matching `hover`, so `expect-tree` asserts a tooltip without a pointer. `(expect-accessible (button "Remove") :help "Remove this item")` asserts what VoiceOver receives.
- Host unit tests (`host/tests/`): verify `ui-tooltip` applies and clears `toolTip`/`accessibilityHelp` regardless of whether `text` arrives before or after the child, clears stale tooltips when the child swaps or detaches, and skips `Ui.empty()` without crashing; verify `ui-button` with `bezel: "help"` keeps `button.title == ""` while setting `accessibilityLabel` and `shown(n)`.
- `platform/Ui.roc` `expect`s (with `##` doc comments): `bezel_word(Help) == "help"`.
- Specs: To-Do asserts the tooltip on a row's remove button; `tests/apps/builders` adds a `Ui.link`, a disabled link, and a `Help` button, clicking each and asserting the handler's text output and `expect-accessible` attributes.

## Documentation

- `docs/ui.adoc`, "Builders" and "Props" (reference): add `tooltip` and `link`, and add `Help` to the bezel table. State that `tooltip` adds no view, AppKit owns its delay and position, it is supplemental help rather than the sole route to information, `link` requires `on_press`, and what VoiceOver reads for each.
- `docs/controls.adoc`: add "Say what an icon button does" (how-to, against Counter with `// spec:` and `include::`): keep the button's title for VoiceOver and specs, hide it (`title_display: Hidden`), and wrap the button in `Ui.tooltip`.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): list `ui-tooltip` beside `ui-hover` as a viewless wrapper, add `ui-link`, and add `help` to `bezel`.
- `docs/specs.adoc`, "Locators" and "Dumps" (reference): add the `link` locator and the `(tooltip …)` dump form.
- `docs/search-config.tsv`: add `term` rows for `Ui.tooltip` and `Ui.link`.
- Release notes: "New: `Ui.tooltip`, `Ui.link`, and the `Help` bezel."

## Examples

Homes for `Ui.tooltip`: Counter (`examples/counter`), To-Do (`examples/todos`), and Music (`examples/starter`). Between them they have 13 buttons with `title_display: Hidden` (`examples/starter/src/Player.roc:125` is one). Each gains a tooltip stating its action; because Music changes, regenerate `cli/Bundle.roc` with `blueprint run check -- tool --update`.

The link's home is Releases (`examples/releases`) for "View on GitHub" under release notes (added by whichever of this plan or the Releases plan lands second). The `Help` bezel ships in `tests/apps/builders`. No README changes.

## Decisions

- **Wrapper-only `Ui.tooltip`**: Use `Ui.tooltip(text, content)` alone instead of adding a `tooltip` field to every control props record. One wrapper works for text, images, and controls alike with one host element case.
- **System `linkColor` without underlines**: Render `ui-link` with `linkColor` and a pointing-hand cursor without an underline, matching native AppKit interface buttons (inline links inside prose remain out of scope).

## Acceptance Criteria

- [ ] `platform/Ui.roc` exports `tooltip`, `LinkProps`, `link`, and `Bezel.Help` with `##` doc comments and a `##`-documented `expect` for `bezel_word(Help)`.
- [ ] Host implements `ui-tooltip` (order-independent `text`/child application, empty/detach clearing, `Ui.empty()` safe), `ui-link` (`LinkButton` with `linkColor`, `.link` role, pointing-hand cursor, first-responder/Space support), and `bezel: "help"` (empty `button.title`, `accessibilityLabel` + `Dump`/`shown` reading `n.textContent`) under `@MainActor`.
- [ ] `host/interfaces.json` adds `_OBJC_METACLASS_$_NSButton`, `_OBJC_CLASS_$_NSCursor`, and `_NSAccessibilityLinkRole` with AppKit Apple documentation evidence.
- [ ] `cli/Spec.roc` (byte-identical copy in `scripts/src/Spec.roc`) and `host/driver/Spec.swift` support `(link ...)`, `(button ...)` for `Help`, `ui-link` in `Host.controls`, and `(tooltip ...)` dumps.
- [ ] Host unit tests cover tooltip ordering/detach edge cases and `Help` bezel title/label handling; To-Do and `tests/apps/builders` specs pass; `cli/Bundle.roc` is regenerated; `docs/{ui,controls,architecture-views,specs}.adoc` and `docs/search-config.tsv` are updated; `blueprint run check` passes.

## References

- `roc-native-windows/platform/Ui.roc:407-414`, `958-977`, `1158-1173`; `roc-native-windows/docs/ui.adoc`, "Flyouts and tooltips"
- https://developer.apple.com/documentation/appkit/nsview/tooltip
- https://developer.apple.com/documentation/appkit/nsbutton/contenttintcolor
- https://developer.apple.com/documentation/appkit/nsbutton/bezelstyle-swift.enum/helpbutton
- https://developer.apple.com/documentation/appkit/nscursor/pointinghand
- https://developer.apple.com/documentation/appkit/nsaccessibility-swift.struct/role/link
