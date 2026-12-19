---
title: Add Ui.color_well to choose a colour
area: controls
kind: feature
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, host/window/Views.swift, host/app/Host.swift, host/app/App.swift, host/driver/Dump.swift, host/driver/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, tests/star/controls/, docs/ui.adoc, docs/controls.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/search-config.tsv, examples/starter, tests/apps/builders, cli/Bundle.roc]
---

An author can let the user choose a colour with the system's colour well and colour picker, and use the result wherever a `Ui.Color` goes. Today an app can name colours but not ask for one: `Ui.Color` has semantic colours and `Adaptive({ light, dark })` of two `0xRRGGBB` values (`platform/Ui.roc:109-142`), no builder returns a colour, and `NSColorWell` is not in `host/interfaces.json`. Music's preset editor shows a layer's palette as "Custom" when its colours match no named palette, and has no way to make one (`examples/starter/src/Editor.roc:123`, `examples/starter/logic/Library.roc:119`).

## Proposed API

```roc
## How a colour well is drawn (NSColorWell.Style): `Standard` opens the
## colour panel, `Minimal` opens a popover of swatches, `Expanded` has both.
ColorWellStyle : [Standard, Minimal, Expanded]

## A colour well; `on_change` receives the chosen sRGB colour as `0xRRGGBB`.
ColorWellProps(ctx) := {
	label : Signal(ctx, Str),
	on_change : HandlerOf(ctx, U32),
	style : ColorWellStyle ?? Standard,
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	size : ControlSize ?? Regular,
}

## A colour well showing `value`, an sRGB colour as `0xRRGGBB` (high byte ignored).
color_well : Signal(ctx, U32), ColorWellProps(ctx) -> Elem(ctx)
```

```roc
Ui.color_well(cells.trace.signal(), { label: "Layer colour", on_change: Engine.handle(|rgb| [cells.trace.set(rgb)]) })

trace_color = cells.trace.signal().map(|rgb| Adaptive({ light: rgb, dark: rgb }))
```

`UiWords.parse_hex6 : Str -> Try(U32, [InvalidHex6(Str)])` decodes the host's six-hex-digit payload; `Ui.roc` crashes naming `Ui.color_well` if the host sends malformed text. `Ui.hex6` masks to the low 24 bits (`0x00ffffff`), so any bits in the top byte are ignored cleanly. `supportsAlpha` is off, and `Ui.Color` carries no alpha.

## Host work

All host work runs `@MainActor` on the main thread (`host/window/Views.swift`, `host/app/Host.swift`, `host/driver/`, or per-kind files under `host/elements/` once the `ElementKind` split lands).

`ui-color-well` is an `NSColorWell` configured with `supportsAlpha = false`. Its attributes are:

- `value` (`paintOnly`): six lowercase hex digits read by `Host.rgb` (`host/window/Views.swift`); an invalid string is a `fatal` error. Applied only when the formatted hex differs from the well's current sRGB color.
- `style`: maps `"standard"` -> `.default` (`NSColorWell.Style.default`, not `.standard`), `"minimal"` -> `.minimal`, `"expanded"` -> `.expanded`; any other word is `fatal`.
- `label` (`paintOnly`): calls `setAccessibilityLabel`.
- `size` and `enabled`: reuse `NSControl` cases.

**sRGB gamut conversion and clamping**: `colorChanged(_:)` converts `sender.color` via `usingColorSpace(.sRGB)` (converting Display P3, extended sRGB, grayscale, CMYK, and named catalog colors). Because wide-gamut colors like Display P3 produce out-of-range extended-sRGB components (such as `red = 1.093`, `green = -0.227`), check each component (`redComponent`, `greenComponent`, `blueComponent`) with `isFinite`, clamp each to `0.0...1.0`, and round `Int((c * 255.0).rounded())` before formatting `%02x%02x%02x`. If `usingColorSpace(.sRGB)` returns `nil` (for example on a pattern color), restore the engine's `value` and return without dispatching. Always restore the engine's `value` onto `sender.color` before dispatching `change` with the six-digit hex string.

Dragging in the colour panel sends the action continuously, and each step runs a turn, like `Ui.slider`.

**Shared `NSColorPanel` lifecycle**: The colour panel is shared across the process. Call `well.deactivate()` before removing `ui-color-well` in `Host.forget`, on `AppDelegate.reload()`, and on `Host.stop()` so the panel never holds a dangling target. Driven runs (`ROC_SPEC`) never activate `NSColorWell` or open `NSColorPanel`.

Catalog (`host/interfaces.json`): add `_OBJC_CLASS_$_NSColorWell` in AppKit (`/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit`) with Apple developer documentation as evidence (`_OBJC_CLASS_$_NSColor` and `_OBJC_CLASS_$_NSColorSpace` are already present). `NSColorWell.Style` (macOS 13) and `supportsAlpha` (macOS 14) are within the host's macOS 15 floor.

`host/driver/Dump.swift` prints `(color-well "Layer colour" :value 34c759)` (with `:enabled #f` when disabled).

## Modelling

Quint: none. The well displays the last `value` attribute sent and restores/dispatches inside one `@MainActor` action. Deactivating an active well before removal is verified by a host unit test (`host/tests/`).

roc-star: `tests/star/controls/correctness.roc` adds target `colour-words`, generating `U32` values (covering `0`, `0xFFFFFF`, `0xFF000000`, `U32.max`) and arbitrary strings up to 16 bytes (including `"#ff9500"`, 5/7-digit strings, non-hex characters, uppercase hex). Asserts `parse_hex6(hex6(n)) == Ok(Bitwise.and(n, 0xffffff))`, `parse_hex6` accepts only 6 ASCII hex digits, and uppercase/lowercase parse identically. No performance workload: 6-digit encoding/decoding is constant time.

## Tests

Spec grammar, in `cli/Spec.roc` (copied byte-identically to `scripts/src/Spec.roc`):

- `(color-well "Layer colour")` locates by `label` (plus `(color-well)` and `(color-well K)`).
- `(pick (color-well "Layer colour") "ff9500")` validates 6 hex digits in `Spec.roc` at parse time (rejecting invalid hex strings with a clear position error), sets the well's sRGB color, and invokes `colorChanged(_:)` directly without opening `NSColorPanel`.
- `expect-text` reads the formatted six hex digits via `Host.shown`; `ui-color-well` joins `Host.controls` for `expect-disabled`.
- Host unit tests (`host/tests/`): verify P3/out-of-gamut `NSColor` conversion clamps cleanly to `0x00..0xFF` without overflow, `usingColorSpace(.sRGB) == nil` restores engine color without dispatching, and `deactivate()` runs on removal/reload of an active well.
- `platform/UiWords.roc` adds `##`-documented `expect`s for `parse_hex6` (happy and negative paths).
- Specs: Music opens the preset editor, picks a layer colour, and expects its palette dropdown to read `"Custom"`. `tests/apps/builders` covers all three `ColorWellStyle` variants and a disabled well beside a text readout.

## Documentation

- `docs/ui.adoc`, "Builders" and "Props" (reference): `color_well`, `ColorWellProps`, and `ColorWellStyle`. State that values are alpha-free sRGB (`0xRRGGBB`), show `Adaptive` usage, note that `NSColorPanel` is shared across wells, and document VoiceOver readout.
- `docs/controls.adoc`: add "Let the user choose a colour" (how-to, against Music's preset editor with `// spec:` and `include::`): store `U32`, bind `color_well`, and convert to `Adaptive`.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): add `ui-color-well` and the six-digit `value`/`change` format.
- `docs/specs.adoc`, "Locators" and "Steps" (reference): add `(color-well ...)` and `(pick ...)`.
- `docs/search-config.tsv`: add `term` rows for `Ui.color_well` and `Ui.ColorWellStyle`.
- Release notes: "New: `Ui.color_well`."

## Examples

Home: Music (`examples/starter`), adding `Ui.color_well` controls to each layer in `Editor.roc:123` so users can customize layer colours directly (making `"Custom"` reachable rather than read-only). Regenerate `cli/Bundle.roc` with `blueprint run check -- tool --update`. No README changes.

## Decisions

- **Keep `U32` (`0xRRGGBB`) for `color_well`**: Reuse the `U32` representation `Adaptive` already takes rather than wrapping an opaque `Rgb` type; all 24 low bits are valid sRGB values (`Ui.hex6` masks out top bits).
- **Omit alpha channel**: Set `supportsAlpha = false` because `Ui.Color` has no alpha representation.

## Acceptance Criteria

- [ ] `platform/Ui.roc` exports `ColorWellStyle`, `ColorWellProps`, and `color_well`, and `platform/UiWords.roc` implements `parse_hex6` with `##`-documented positive and negative `expect`s.
- [ ] Host implements `ui-color-well` under `@MainActor` with `supportsAlpha = false`, wide-gamut sRGB conversion + `[0.0, 1.0]` finite clamping, and `well.deactivate()` on node removal, `reload()`, and `Host.stop()`.
- [ ] `host/interfaces.json` adds `_OBJC_CLASS_$_NSColorWell` with AppKit Apple documentation evidence.
- [ ] `tests/star/controls/correctness.roc` (`colour-words`), host unit tests (out-of-gamut P3 clamping, `deactivate()` on removal), and `cli/Spec.roc` (`scripts/src/Spec.roc`) + Music + `tests/apps/builders` specs pass.
- [ ] `cli/Bundle.roc` is regenerated, `docs/{ui,controls,architecture-views,specs}.adoc` and `docs/search-config.tsv` are updated, and `blueprint run check` passes.

## References

- https://developer.apple.com/documentation/appkit/nscolorwell
- https://developer.apple.com/documentation/appkit/nscolorwell/style
- https://developer.apple.com/documentation/appkit/nscolorwell/supportsalpha
- https://developer.apple.com/documentation/appkit/nscolorpanel
