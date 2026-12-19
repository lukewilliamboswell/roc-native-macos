---
title: Add Ui.disclosure and Ui.group_box
area: controls
kind: feature
size: M
depends_on: ["Add Ui.empty for a branch that shows nothing"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/window/Views.swift, host/driver/Dump.swift, host/driver/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/controls.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/search-config.tsv, examples/starter, tests/apps/builders, cli/Bundle.roc]
---

An author can hide a section behind a disclosure triangle and put related controls in a titled box. Today the starter builds a disclosure by hand: `Widgets.section` is a borderless button with a chevron symbol, a state cell and an `Engine.when` (`examples/starter/src/Widgets.roc:28-52`), so VoiceOver is given a button titled "Hide" and the section's name where a Mac app gives it a disclosure triangle and its state. The only box is `Ui.box`, a filled and bordered surface with no title (`platform/Ui.roc:262-267`). The host uses `NSBox` only as a separator (`host/window/Views.swift:266-269`).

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
	width : Length ?? Auto,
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

## A titled container framing one child element.
group_box : GroupBoxProps(ctx), Elem(ctx) -> Elem(ctx)
```

```roc
Ui.disclosure(
	{ title: "Lyrics", expanded: cells.lyrics_open.signal(), on_toggle: Engine.handle(|open| [cells.lyrics_open.set(open)]) },
	|| lyrics(),
)
Ui.group_box({ title: "Equalizer" }, eq_sliders())
```

`disclosure` keeps the props of Windows' `expander` without `subtitle` (`roc-native-windows/platform/Ui.roc:1176-1200`) and follows AppKit's triangle-beside-title presentation. `expanded` stays a `Bool`, matching `checkbox.checked`. The content parameter is `() -> Elem(ctx)` (zero-arg thunk, never `{}`), so a closed section builds nothing. `group_box` maps to AppKit's titled `NSBox` with `Ui.box`'s child and padding shape.

## Host work

All host work runs `@MainActor` on the main thread (in `host/window/Views.swift` and `host/driver/`, or per-kind files under `host/elements/` once the `ElementKind` split lands).

- `ui-disclosure`: `Ui.roc` composes a vertical stack (`width: props.width`) of a header row (`ui-disclosure` beside `Ui.text_s(props.title, ...)`) and `Engine.when(props.expanded, content, || Ui.empty())`. `ui-disclosure` is an `NSButton` with `bezelStyle = .disclosure` and `setButtonType(.pushOnPushOff)`. It reuses `checked` (`host/window/Views.swift:448-449`), `toggled(_:)` (restoring the engine's `checked` attribute before dispatching `change`), and `Engine.on_checked`. Its `label` attribute (`paintOnly`) sets `setAccessibilityLabel(title)` while leaving `button.title = ""` so AppKit does not draw text inside the triangle button; `setTitleDisplay` skips `ui-disclosure`. `Dump.swift` and `Spec.swift` read `n.attrs["label"] ?? ""` for `ui-disclosure` (since `button.title` is `""`), printing `(disclosure "Lyrics" :expanded #t)` (with `:enabled #f` when disabled).
- `ui-group-box`: a `GroupBox` subclass of `NSBox` (`boxType = .primary`). Setting `title` sets `box.title` and switches `titlePosition` to `.noTitle` when `title.isEmpty` or `.atTop` when non-empty (so an untitled box reserves no title height). Because `NSBox.contentViewMargins` only supports symmetric horizontal/vertical margins, `GroupBox` sets `contentViewMargins = .zero` and pins its first `name != nil` child inside `contentView` with four edge constraints matching `Surface.place()` (`host/window/Views.swift`), supporting asymmetric `Insets` (`top`, `leading`, `bottom`, `trailing`) and cleanly handling `Ui.empty()` (`hold(nil)`). `refresh` handles `GroupBox` beside `Surface`, marking `parent` dirty if `framedViews` contains the box.

Catalog (`host/interfaces.json`): add `_OBJC_METACLASS_$_NSBox` in AppKit (`/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit`) with Apple developer documentation for `NSBox` as evidence (`_OBJC_CLASS_$_NSBox` and `_OBJC_CLASS_$_NSButton` are already present).

## Modelling

Quint: none. The triangle is a two-state button showing its last `checked` attribute, `Engine.when` controls whether content is mounted, and `GroupBox` is a stateless single-child container.

roc-star: none. Both builders compose existing elements and closed words with no generated-input logic.

## Tests

Spec grammar, in `cli/Spec.roc` (copied byte-identically to `scripts/src/Spec.roc`):

- `(disclosure "Lyrics")` and `(group-box "Equalizer")` locate by `label` / `title` (plus `(disclosure)`, `(disclosure K)`, `(group-box)`, `(group-box K)`).
- `toggle` accepts `ui-disclosure`, `expect-checked` reads `b.state == .on` (`#t`/`#f`), and `ui-disclosure` joins `Host.controls` (`host/driver/Spec.swift`) for `expect-disabled`.
- `(within (group-box "Equalizer") (slider 3))` scopes locators inside the box's child tree.
- Specs: Music toggles the "Bands" section closed, expects its content absent, toggles it open and expects it back, and locates a preamp slider inside `(group-box "Equalizer")`. `tests/apps/builders` covers a disabled disclosure, toggling an enabled disclosure, and a `group_box` with an empty title (`""`) and asymmetric `Each` padding.

## Documentation

- `docs/ui.adoc`, "Builders" and "Props" (reference): rows for `disclosure` and `group_box`, stating that closing `disclosure` disposes its child's state, that the triangle is the control while the title is adjacent text, that `group_box` takes one child, and what VoiceOver reads for both.
- `docs/controls.adoc`: add "Group controls and fold a section away" (how-to, against Music with `// spec:` and `include::`): wrap related controls in `Ui.group_box` and hold `expanded` in a cell.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): add `ui-disclosure` and `ui-group-box`.
- `docs/specs.adoc`, "Locators" (reference): add `disclosure` and `group-box`.
- `docs/search-config.tsv`: add `term` rows for `Ui.disclosure` and `Ui.group_box`.
- Release notes: "New: `Ui.disclosure`, `Ui.group_box`."

## Examples

Home: Music (`examples/starter`). `Widgets.section` becomes `Ui.disclosure` (removing the hand-built chevron button and `Ui.empty()` wrapper), and the equalizer panel (`examples/starter/src/Panels.roc:129`) goes inside `Ui.group_box({ title: "Equalizer" }, ...)`. Regenerate `cli/Bundle.roc` with `blueprint run check -- tool --update`. No README changes.

## Decisions

- **Keep the disclosure title as adjacent `Ui.text_s`**: Leave clicking the title text as a non-toggle rather than building a custom clickable header view, keeping standard AppKit `NSButton.BezelStyle.disclosure` semantics and accessibility behavior.

## Acceptance Criteria

- [ ] `platform/Ui.roc` exports `DisclosureProps`, `disclosure`, `GroupBoxProps`, and `group_box` with `##` doc comments.
- [ ] Host implements `ui-disclosure` (`NSButton` `.disclosure` + `.pushOnPushOff`, `label` -> `accessibilityLabel`, empty `button.title`) and `ui-group-box` (`GroupBox` `NSBox` subclass supporting empty titles and 4-edge `Insets` constraints, `Ui.empty()` safe) under `@MainActor`.
- [ ] `host/interfaces.json` adds `_OBJC_METACLASS_$_NSBox` with Apple documentation evidence.
- [ ] `cli/Spec.roc` (copied byte-identically to `scripts/src/Spec.roc`), `host/driver/Dump.swift`, and `host/driver/Spec.swift` support `(disclosure ...)`, `(group-box ...)`, `toggle`, `expect-checked`, `within`, and `expect-disabled`.
- [ ] Music (`examples/starter`) and `tests/apps/builders` specs pass, `cli/Bundle.roc` is regenerated, `docs/{ui,controls,architecture-views,specs}.adoc` and `docs/search-config.tsv` are updated, and `blueprint run check` passes.

## References

- `roc-native-windows/platform/Ui.roc:1176-1200`
- https://developer.apple.com/documentation/appkit/nsbutton/bezelstyle-swift.enum/disclosure
- https://developer.apple.com/documentation/appkit/nsbutton/buttontype
- https://developer.apple.com/documentation/appkit/nsbox
