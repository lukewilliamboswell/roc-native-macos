---
title: Let Ui.scroll scroll sideways or both ways
area: collections
kind: feature
size: S
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/ListWords.roc, host/window/Views.swift, host/driver/Dump.swift, host/driver/Spec.swift, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, docs/ui.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/search-config.tsv, tests/star/collections, tests/apps/builders]
---

An app author can place content wider than its viewport inside a scroll area that scrolls horizontally or in both directions (unwrapped monospaced text, wide charts, horizontal card rows). Today `Ui.scroll` scrolls vertically only: `ScrollBox` enables only `hasVerticalScroller` and pins its document view to both leading and trailing edges of the clip view (`host/window/Views.swift`).

## Proposed API

```roc
## Which directions a scroll area scrolls. Content lays out top to bottom
## for `Vertical` and `Both`, and leading to trailing for `Horizontal`.
ScrollAxis : [Vertical, Horizontal, Both]

ScrollProps := {
	axis : ScrollAxis ?? Vertical,
	opening_width : U32 ?? 320,
	opening_height : U32 ?? 240,
	height : Length ?? AtLeast(80),
	width : Length ?? Fill,
	spacing : U32 ?? 8,
	padding : Insets ?? Zero,
}
```

```roc
Ui.scroll(
	{ axis: Both, opening_height: 240 },
	Ui.text(preview, { design: Monospaced, overflow: Clip }),
)
```

`ScrollAxis` matches `roc-native-windows/platform/Ui.roc:541`. Rather than adding Windows' separate `scroll_view` builder (`roc-native-windows/platform/Ui.roc:555`), extending `ScrollProps` keeps one builder for `NSScrollView`.

## Wire encoding (`platform/ListWords.roc`)

- `scroll_axis_word : ScrollAxis -> Str`: `Vertical` -> `"vertical"`, `Horizontal` -> `"horizontal"`, `Both` -> `"both"`.
- `parse_scroll_axis : Str -> Try(ScrollAxis, [BadScrollAxis(Str)])`.

## Host work

`axis` (`"vertical"`, `"horizontal"`, `"both"`) and `opening-width` cross as attributes on `ui-scroll` (`fatal` on any unknown `axis` word or invalid `U32` width).

- `Vertical`: preserves current behavior (`hasVerticalScroller = true`, `hasHorizontalScroller = false`, vertical stack, document width pinned to `contentView.widthAnchor`).
- `Horizontal`: sets `hasHorizontalScroller = true`, `hasVerticalScroller = false`, `stack.orientation = .horizontal`, and pins document height (`topAnchor` + `bottomAnchor`) to `contentView` instead of width.
- `Both`: enables both `hasVerticalScroller = true` and `hasHorizontalScroller = true`, keeps `stack.orientation = .vertical`, and pins neither document width nor document height to `contentView` so the document keeps its intrinsic content size. (Inside `Both`, children keep their natural width because there is no fixed viewport width to fill.)
- `opening-width`: for `Horizontal` and `Both`, applies an `"opening-width"` constraint with priority `300` before `settled` and `49` once settled (mirroring `opening-height` in `host/window/Views.swift`), clamped within `windowRoom` on initial layout; ignored on `Vertical`.
- Empty & edge cases: empty `ui-scroll` renders a zero-content document with scrollers auto-hidden (`autohidesScrollers = true`); `opening_width == 0` is valid and falls back to minimum/intrinsic sizing without negative constraints.
- Scale & threading: `Ui.scroll` realizes all child nodes eagerly on `@MainActor` (the manual directs large collections to `Ui.list` / `Ui.table_list` / `Ui.tiles`). No `host/interfaces.json` changes.

## Modelling

Quint. None: `ScrollAxis` is configured statically on mount/attribute update, and scrolling itself is handled by `NSScrollView`.

roc-star. `tests/star/collections/correctness.roc` adds `scroll-words` testing `scroll_axis_word` / `parse_scroll_axis` round-trips and rejection of invalid strings. Nothing scales with `N`, so no performance workload is added.

## Tests

Dumps for `ui-scroll` add `:axis` (`vertical`, `horizontal`, `both`), `:content-width`, `:content-height`, and `:visible (x y w h)`. Add `(scroll-to LOC)` across `cli/{Spec,SpecRun}.roc`, `scripts/src/{Spec,SpecRun}.roc`, and `host/driver/Spec.swift` to scroll the nearest enclosing `ScrollBox` (clamped to valid scroll bounds `[0, maxOffset]`) until `LOC` is inside `visibleRect`, so `(expect-visible LOC)` succeeds afterward. `tests/apps/builders` covers `Horizontal` (row of boxes), `Both` (unwrapped monospaced text), and `Vertical`, narrowing the window and verifying `(expect-visible ...)` fails before `(scroll-to ...)` and passes after.

## Documentation

- `docs/ui.adoc`, "Props" and `scroll` (reference): `ScrollAxis`, `opening_width`, layout orientation per axis, natural-width rule under `Both`, and `overflow: Clip` requirement for horizontal text scrolling. Add `ScrollAxis` to `docs/search-config.tsv`.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): `axis` and `opening-width` attributes on `ui-scroll`.
- `docs/specs.adoc` (reference): `(scroll-to LOC)` step and `:axis` / `:visible` dump fields.
- Release note: "`Ui.scroll` takes `axis: Horizontal` or `Both`, and `opening_width`."

## Examples

None of the nine examples scrolls sideways; this ships with full coverage in `tests/apps/builders`.

## Acceptance Criteria

- [ ] `platform/Ui.roc` defines `ScrollAxis` and `ScrollProps.{axis, opening_width}`; `platform/ListWords.roc` encodes/decodes `ScrollAxis`.
- [ ] `host/window/Views.swift` configures `ScrollBox` scrollers, stack orientation, clip-view constraints, and `opening-width` settlement per axis, and calls `fatal` on unknown `axis` words.
- [ ] `tests/star/collections/correctness.roc` (`scroll-words`), `cli/Spec*.roc` + `scripts/src/Spec*.roc`, `(scroll-to LOC)` + dump updates in `host/driver/{Spec,Dump}.swift`, and `tests/apps/builders` scroll-axis specs pass.
- [ ] `docs/ui.adoc`, `docs/architecture-views.adoc`, `docs/specs.adoc`, `docs/search-config.tsv`, release notes, `blueprint run docs`, and `blueprint run check` pass.

## References

- `roc-native-windows/platform/Ui.roc:541-570` (Windows `ScrollAxis` / `scroll_view` precedent).
- `host/window/Views.swift` (`ScrollBox`), `https://developer.apple.com/documentation/appkit/nsscrollview`.
