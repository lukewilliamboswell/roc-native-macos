---
title: Lay out only what one change moves
area: foundation
kind: fix
size: L
depends_on: []
needs_roc_signals_release: no
touches: [host/window, host/elements, host/tests, models, bench/app, tests/apps/builders, docs/architecture-views.adoc, docs/ui.adoc]
---

Changing the text of one row costs the same however many rows are mounted beside it, and mounting rows costs the same for each row. Today both grow much faster than the page: four times as many mounted texts make one change many times slower.

## The cause

After every change that can move something, the host asks the page's document for its `fittingSize`. AppKit answers by solving the constraints of every view in the window again, in time that grows with about the square of their number. `NSStackView` gives each child about seven constraints, so mounting is slow too, and nesting makes both worse. A plain AppKit program without any host code shows the same.

Stacks also do not add up. `NSStackView` treats padding across the stack as a wish. When its children differ in size, the padding can vanish, so no sum of the children gives AppKit's answer.

Mounts and changes in `bench/app` show it. Each of these scenarios froze the window at the largest size here:

| Scenario | Sizes | Views at the largest size |
|---|---|---|
| `breadth` | 64, 256 and 1,024 texts | 1,036 |
| `churn` | 12, 48 and 192 rows of three views | 588 |
| `form` | 16, 64 and 256 fields with labels | 525 |
| `popover` | 16, 64 and 256 texts in a popover | 269 |

Mounting `churn` is not a freeze at this size, but showing its rows again is. `breadth` and `form` took many seconds, so their benches now stop at half of that, where the turns still are at or near a freeze. Their `event` limits name this plan.

One changed row also makes AppKit measure every view of the page again, at each size and not only the largest. `depth`, `images`, `readers`, `sheet` and `timers` show that too, though none of them freezes for it. In `timers` all the timers but one fire together, and the turn of each measures the whole page, so that count follows the square of the rows. At 256 timers these turns held input back until the last of them had run, far past the freeze time, which made the spec the slowest of the bench. The spec of that step, `timers-together`, runs at 16, 32 and 64 until this plan lands. A `growth` limit for `:view-measure` names this plan in each of the nine scenarios.

## The change

The host measures and places every container by one set of rules, and asks AppKit only about single controls. `NSStackView`, `Frames.swift` and `NSGridView` go. There is no fast path beside a slow one.

Two steps land one after the other:

1. `view-measure` records how many views AppKit solved for each fitting size. It is recorded and not judged, because every update would exceed a fair allowance.
2. The rules below. In that change `view-measure` joins the judged counters with the usual allowance, 16 for each changed node, the allowance for `size-request` gets tighter, because stacks no longer ask for sizes (today the closest healthy update is in `tests/apps/menus/tests/specs/toolbar.scm`, with 285 of 304; if CI fails there, look at AppKit's version first), and every limit that names this plan goes: `event` in `breadth`, `churn`, `form` and `popover`, and `growth` for `:view-measure` in those four and in `depth`, `images`, `readers`, `sheet` and `timers`.

### Measuring, from the bottom up

1. A view answers how large it is, at a given width or at none. A stack keeps both answers for each child. Only wrapping text, a flow and what holds one of them depend on the width.
2. Along a stack: the children, plus spacing, plus padding. Across it: the largest child plus padding. Padding always holds.
3. `fixed`, `at-least`, `at-most` and `between` bound the answer. `fill` measures at its natural size. Hidden and empty children take no room and no spacing.
4. AppKit measures a control alone, by its alignment rectangle, rounded up to a whole pixel.

One pass has three walks: natural sizes from the bottom up, widths from the top down, then heights from the bottom up at those widths. So no view is asked more than twice in a pass, however deep it is.

### Placing, from the top down

5. With room to spare along the stack, `fill` children and spacers share the spare room equally, up to their maximum. Scroll areas and lists in a vertical stack also grow. With none of these, the space stays at the end, unless the distribution is `Fill`: then all children share it equally. A `fixed` child, or one at its maximum, takes no share, and room that nobody can take stays at the end. `FillEqually` gives equal lengths, `FillProportionally` shares by natural size, and `EqualSpacing` and `EqualCentering` space the edges or the centres.
6. With too little width, scroll areas shrink first, then `yield`, `standard` and `resist`. Within a class each child shrinks in proportion to its natural width, down to its minimum. `fixed` never shrinks. Heights of text and controls do not shrink.
7. Across the stack, `align` places each child inside the padding, and centring is between the paddings. `Fill` and `fill` stretch a child to the inner size, up to its maximum. A control that cannot grow taller keeps its height and is centred.
8. First baselines line up. The row is the largest part above plus the largest part below. A child without text uses its bottom edge.
9. Wrapping text: widths are settled first, then heights, then positions. With a `fill` width it asks for no more than its floor and takes the room the others leave. The floor is the width of the text on one line, or 8 times its font size if that is less (104 points for the body style). A minimum the author gives, as in `FillAtLeast(n)`, replaces the floor.
10. Right to left is the same result, mirrored.
11. Each edge is rounded to a pixel, not each size, so rounding never adds up and leaves no gaps.

### When the height does not fit

Nothing is cut off in silence.

- The page of a window or a sheet scrolls, also in a window of fixed size. A popover gets the same scrolling page, which it lacks today.
- In a place whose height the author fixed (a `Fixed` height, a tile, a list row of fixed height), the content is clipped to that place. `dev` prints one sentence with the element's path, and the capture records it.
- While a person resizes, the host answers each proposed size with the smallest height at that width, from the kept answers. If that height is more than the screen has, the page scrolls.

### Other containers

12. Form grid: a column is as wide as its widest cell, a row follows rule 8, and `fill` columns share spare width. A cell that spans widens the last column only if needed.
13. Split pane: `NSSplitView` keeps its dividers. Each pane's page is placed in the size the pane has.
14. Scroll area: content gets the area's width and its own height. The area asks for its opening height, or its minimum.
15. Box, group box, overlay, labelled control, wrap, grid, list cell, tile, popover, sheet and status bar answer the same two questions, with their own insets.

### Changes

16. A write from Roc, or a control that asks for a new size (typing, a loaded image, font, style, appearance), forgets only that control's answers. If its new size is the same, nothing above it moves. If not, the question goes one level up. Every control class reports a new size in one place. A new scale factor or direction forgets every answer in that window. Each answer remembers the scale factor, appearance, direction and font it was measured for. A control that joins a window is measured again if any of these differ there, and only then.
17. The window's minimum is the page's measured size at the current width.

### Two costs that are AppKit's

- A text field adds an inner view in its first layout, and AppKit then walks every view drawn after it to update their order. In a mounted page that is the square of the rows. A new control therefore gets its size and first layout before it joins its container, when no other view follows it.
- A window with any constraint keeps an entry for every view in its solver. The page is placed by frame, up to the window's content view.

## Tests

- Generated trees: children do not overlap, padding holds, right to left mirrors left to right, no view is asked more than twice in a pass, and the kept answers after any change equal those of a fresh measurement.
- Where the rules and AppKit should agree, generated trees compare the two.
- `models/layout_sizes.qnt`: an answer that is no longer true is never used.
- A test over every element kind changes its size and finds the change reported.
- A control measured before it joins a window is measured once more when the window's scale, appearance, direction or font differs, and not at all when they are the same. The test counts `view-measure`.
- `depth` in `bench/app` gets wrapping text inside, and its `view-measure` grows with the number of views.
- A `resize` scenario in `bench/app` drives a live resize over many frames at three sizes. Work for a frame grows with the views that move, and `view-measure` stays at the text whose width changed.
- Every spec. The pages and screenshots that change are listed with the reason for each.

## Documentation

- `docs/architecture-views.adoc`: how the host measures and places.
- `docs/ui.adoc`: what an author can rely on, which is padding, who grows, who shrinks, and when a page scrolls.
- Release notes, one line for each of these, which were accidents of AppKit:
  - padding across a stack always holds;
  - several `fill` children share the spare room equally;
  - children that lack room shrink in proportion;
  - centring is between the paddings when they differ;
  - a control that cannot grow no longer squeezes its neighbour;
  - a popover taller than the screen scrolls;
  - stacks of fixed-size children work from right to left.

## Performance

- **What can grow:** the views of a page, how deep they are nested, the text in a label that wraps, and the frames of a resize. The cost of a change may depend on what moves, never on the views that stay.
- **Sizes:** This change runs `breadth` at 64, 256 and 1,024, `churn` at 32, 128 and 512, `form` at 16, 64 and 256, and `timers-together` at 64, 128 and 256, and none of them needs a limit for a freeze.
- **Record:** `breadth`, `churn`, `form`, `popover`, `depth`, `images`, `readers`, `sheet` and `timers` in `bench/app` at their three sizes, and the `resize` scenario this plan adds. For ordinary use, the specs of Music and Contacts, which hold the most kinds of container, and Checksum's `files-32` and `files-1000`, whose drop draws 12 new list rows.
- **Expected cost:** changing one text is `constant` in `view-measure`, `size-request`, `constraint-pass`, `arrange` and `allocations`. Mounting is `linear` in each, with at most two answers for a view in a pass. A page at rest measures nothing. No turn in these scenarios is a freeze at any size.
- **Look for:** an answer forgotten that is still true, a question that goes further up than the first container whose size stays the same, a control that AppKit measures again with nothing changed, and a frame set to the value it had.
- **Queries:** `growth`, `syncs`, `idle_work` and `findings`, and `compare` with a capture from before each of the two steps.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance criteria

- [ ] One changed row in `breadth`, `churn`, `form`, `popover`, `depth`, `images`, `readers`, `sheet` and `timers` measures the same number of views at each size.
- [ ] When the timers of `timers` fire together, the views measured grow in proportion to the rows.
- [ ] Mounting grows by at most the slope the bench allows, from 256 to 4,096 rows.
- [ ] `churn` in `bench/app` runs at 32, 128 and 512 rows again. It was made smaller only because its middle size froze as well, in mounting and in changing one row.
- [ ] No limit in `bench/app/tests/specs/` names this plan, whether for a `mount`, an `event` or a `growth` step. `timers-together` runs at 64, 128 and 256 rows, and when its timers fire, input waits less than its freeze time.
- [ ] The drops in Checksum's `files-32` and `files-1000` do the same layout work, and drawing their 12 rows takes less than one frame. Today that layout asks for 1,500 sizes and is most of the turn.
- [ ] No use of `NSStackView`, `NSGridView` or `Frames.swift` is left in the host.
- [ ] No page, sheet or popover cuts content off without scrolling or a message.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
