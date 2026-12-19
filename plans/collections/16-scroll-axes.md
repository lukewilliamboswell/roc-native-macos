---
title: Let Ui.scroll scroll sideways or both ways
area: collections
kind: feature
size: S
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/ListWords.roc, host/Views.swift, host/Dump.swift, host/Spec.swift, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, tests/star/collections, docs/ui.adoc, docs/architecture-views.adoc, docs/specs.adoc, tests/apps/builders]
---

An app author can put content wider than its area in a scroll view that scrolls sideways, or both ways: unwrapped monospaced text, a wide chart, a row of cards. Today `Ui.scroll` scrolls vertically only. `ScrollBox` turns on the vertical scroller alone (`host/Views.swift:23`) and pins its document to the clip view's leading and trailing edges (`host/Views.swift:39-40`), so content is always squeezed to the area's width.

## Proposed API

```roc
## Which way a scroll area scrolls. Its content is laid out along the
## axis: top to bottom for `Vertical` and `Both`, leading to trailing for
## `Horizontal`.
ScrollAxis : [Vertical, Horizontal, Both]

ScrollProps := {
	axis : ScrollAxis ?? Vertical,
	opening_width : U32 ?? 320,
	# and opening_height, height, width, spacing and padding, as today
}
```

```roc
Ui.scroll({ axis: Both, opening_height: 240 }, Ui.text(preview, { design: Monospaced, overflow: Clip }))
```

`ScrollAxis` is Windows' type (roc-native-windows `platform/Ui.roc:541`). Windows has a second builder, `scroll_view`, that takes the axis (roc-native-windows `platform/Ui.roc:555`); here it is a prop of the one builder, because the view is the same `NSScrollView` either way.

## Host work

`axis` crosses as an attribute on `ui-scroll`: `vertical`, `horizontal` or `both`. An unknown word is a fatal error, as for every attribute in the grammar.

- `Vertical` is today's behaviour: the document is pinned to the clip view's width.
- `Horizontal` turns on the horizontal scroller, makes the document's stack horizontal, and pins the document to the clip view's height in place of its width.
- `Both` turns on both scrollers and pins neither side, so the document keeps its content's size. Its children no longer fill the area's width, since there is no width to fill.
- `opening_width` does for a `Horizontal` or `Both` area what `opening_height` does for a vertical one (`host/Views.swift:364-365`): it is the width the area has when the window first opens, and the window decides it from then on.
- Scrollers hide when the content fits, as now (`host/Views.swift:24`).

A scroll area holds all of its content, on any axis. That is unchanged, and the manual keeps pointing to lists for many rows.

Everything runs on the main thread. No catalog change.

## Modelling

Quint. This issue adds no host state machine: the axis is one attribute read when the view is configured, and scrolling is AppKit's.

roc-star. `tests/star/collections/correctness.roc` gains `scroll-words`: the three axes have three distinct words. Nothing here grows with input, so it adds no performance workload.

## Tests

The dump of a scroll area gains `:axis`, the content's size and the visible rectangle. A step `(scroll-to LOC)` scrolls the nearest enclosing scroll area until the element is in sight, on either axis, and `(expect-visible LOC)` then holds. A spec in `tests/apps/builders` narrows the window and expects a long line's end to be out of sight, then in sight after `scroll-to`, on each axis.

## Documentation

- `docs/ui.adoc`, "Props" (reference): `ScrollAxis` and `opening_width`, and under `scroll` how content is laid out on each axis, with the rules that with `Both` children keep their natural width and that text must not wrap (`overflow`) if it is to scroll sideways.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): the `axis` and `opening-width` attributes.
- `docs/specs.adoc` (reference): the step.
- Release note: "`Ui.scroll` takes `axis: Horizontal` or `Both`."

It needs no how-to: the prop is one line of the reference.

## Examples

None of the nine apps scrolls sideways, so this feature ships with a fixture and no example. `tests/apps/builders` gets a scroll area on each axis: unwrapped monospaced text that scrolls both ways and a row of boxes that scrolls sideways.

## References

- roc-native-windows `platform/Ui.roc:541-570`.
- https://developer.apple.com/documentation/appkit/nsscrollview
