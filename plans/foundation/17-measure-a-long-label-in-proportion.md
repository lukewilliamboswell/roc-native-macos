---
title: Measure a long label in proportion to its text
area: foundation
kind: fix
size: M
depends_on: ["Lay out only what one change moves"]
needs_roc_signals_release: no
touches: [host/elements/TextKind.swift, host/window, host/tests, bench/app, docs/architecture-views.adoc]
---

A label with a long text measures and draws in proportion to the text, in any script. Today its cost grows much faster, and a few thousand characters freeze the window.

`TextKind` asks `NSTextField` for its intrinsic size, and AppKit answers by building one CoreText line of the whole text. A sample of the main thread while a page mounts shows it. These are the samples under AppKit's layout pass:

| Page | In layout | In `Label.intrinsicContentSize` | In `CTLineCreateWithAttributedString` |
|---|---|---|---|
| `mixed`, 16,000 characters | 1,739 | 1,738 | 1,672 (96%) |
| `text`, 128,000 characters | 1,824 | 1,805 | 1,770 (97%) |

The path is `Label.intrinsicContentSize`, `-[NSTextFieldCell cellSizeForBounds:]`, `__NSStringDrawingEngine`, `__NSCoreTypesetterCreateBaseLineFromAttributedString`, `CTLineCreateWithAttributedString`, `TGlyphEncoder::EncodeChars`. The line is slow for a long Latin text, as `text.scm` in `bench/app/tests/specs` shows at 128,000 characters, and far slower for text that mixes scripts, as `mixed.scm` shows at 4,000. It is paid at the mount and again at each change, also when the label's width and height are fixed.

## The change

* A label with a fixed width and height is not measured.
* The host lays out a long text by paragraph and stops at the height or the number of lines that the label can show. The label draws from that same layout, so AppKit is not asked for a line of the whole text.
* A label without a width still needs its longest line. The host measures each line of the text once and keeps the widest.

A short single-line text stays with `NSTextField`, whose result is the same.

## Tests

* The `mount` and `event` limits leave `text.scm` and `mixed.scm`.
* A host test compares the size and the drawing of short texts, in Latin, Arabic, Hebrew, Chinese, Thai and with emoji, between the two ways of measuring.
* Selection, truncation, VoiceOver's text and the baseline of a long label are checked against those of a short one.

## Performance

- **What can grow:** the characters, lines and scripts of one label, and the labels on a page. A label with a fixed size must not depend on the length of the text it cannot show.
- **Record:** `text` at three lengths up to 128,000 characters and `mixed` up to 16,000 in `bench/app`, and the specs of an example whose page is mostly short labels.
- **Expected cost:** a label's text is laid out once for each change of its text, font or width, and not again to draw it. `view-measure` for one changed label is the same at each length. No count follows the characters laid out, so this change records it in `sync_work`. It grows in proportion for a label without limits, and stays constant for one with a fixed height.
- **Look for:** one layout to measure and a second to draw, a new layout when only the colour changed, copies of the whole text for each paragraph, and short labels that pay for the long path.
- **Queries:** `growth`, `syncs`, `findings` and `spec_steps`. The counts alone do not show AppKit's own cost, so also check that the mount and the change have no freeze.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance criteria

- [ ] The tests above pass, and the limits that name this plan are gone.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
