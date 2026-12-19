---
title: Write the accessibility chapter and the contract every builder must meet
area: accessibility
kind: docs
size: S
depends_on: []
needs_roc_signals_release: no
touches: [docs/accessibility.adoc (new), docs/index.adoc, docs/conventions.adoc, docs/ui.adoc, AGENTS.md]
---

The manual says almost nothing about accessibility, and a contributor adding a control has no rule to build to. The whole of it today is four remarks: a hidden title still names a button (`docs/ui.adoc:455`), an asset image takes a `label` (`docs/ui.adoc:130`), a surface requires one (`docs/ui.adoc:137`), and an overlay's foreground is read by VoiceOver (`docs/ui.adoc:415`). This issue adds a chapter for app authors, `docs/accessibility.adoc`, and writes two rules into `docs/conventions.adoc` that other issues cite by this issue's title: the contract a builder meets before it merges, and the bar an example passes.

## The contract for a builder

A builder meets all of these, and its pull request says how.

1. It has a name. A control with a visible title (a button, a checkbox) is named by it, and keeps the name when the title is hidden. A control with no title of its own takes a required `label : Signal(ctx, Str)`. A graphic takes a `description`, `Described(text)` or `Decorative`, and a decorative one is left out of the accessibility tree.
2. Its role, value and state are AppKit's. The builder maps to the AppKit control whose role fits, so VoiceOver gets the role, the value, and the enabled and selected state from AppKit. A view the host draws itself sets its role and value with the `NSAccessibilityProtocol` setters and updates them in the turn its state changes.
3. The keyboard can do what the pointer can. The control accepts first responder, takes part in the key view loop, shows a focus ring (AppKit's own, or `drawFocusRingMask()` for a view the host draws), and answers the keys the AppKit control of that kind answers. A gesture with no keyboard form (hover, drag and drop) is never the only route to what it does: the builder offers another, or its reference entry names the builder that does.
4. It never takes focus. An update from the engine leaves the first responder where it is. Focus moves only when the user moves it or the app sends `Focus`.
5. A change the user must hear is a value AppKit reports or an announcement. A status that changes on its own (a result, an error, a finished job) is shown with `Ui.status_text` or sent with `Ui.announce`.
6. It follows the system's settings. Its colours are `Ui.Color` values, so they follow light and dark mode, increased contrast and the accent colour. It carries no information by colour alone. Any animation the host adds for it stops under Reduce Motion.
7. A spec can see it. The control has a node in `expect-dump`, a role, a label and a value in `expect-accessible`, and a spec asserts them. The release walkthrough gains a line for it.
8. The reference says so. Its entry in `docs/ui.adoc` states what VoiceOver reads for it and which keys operate it.

Rules 1, 5 and 7 name API that later issues add: "Require a label on every control that has no title of its own", "Announce status changes to VoiceOver" and "Read the accessibility tree in a spec with expect-accessible". The manual states only what is true of the platform it ships with, so each of those three rules is written into `docs/conventions.adoc` by the issue that makes it checkable. This issue writes rules 2, 3, 4, 6 and 8, and the full list above stays in this issue as the target.

## The bar for an example

Every app under `examples/`, and what `macos.roc init` writes, passes these. Each is checked by a spec in the app's own `tests/specs/`, so the gate holds the bar. "Set the bar for examples and check its layout rules in the gate" takes these seven points as its rule 7.

1. One spec records the `expect-accessibility` tree of each screen the app has. No element in it is unnamed, and no name is a symbol's identifier or a placeholder.
2. One spec, named `keyboard`, does the app's main task with `focus`, `press` and `fill` steps alone. It has no `click`, `hover` or `drop` step.
3. One spec records `expect-tab-order` for each screen, and the order reads as the layout does.
4. Every outcome that arrives on its own (a response, a finished job, a failure) has an `expect-announcement`.
5. An app that animates has a spec that sets `(prefers-reduced-motion: reduce)` and expects the animation stopped.
6. Its colours are semantic `Ui.Color` values, or `Adaptive` with a light and a dark value chosen for contrast.
7. Its keyboard shortcuts are listed in the app's row of the manual's examples table (`docs/examples.adoc`). Its `README.md` stays a front door of at most 40 lines and takes no section from this area.

An example is brought up to each line by the issue that makes the line checkable, and "Audit every builder with VoiceOver and the keyboard, and record a baseline" walks every example by hand once.

## The chapter

`docs/accessibility.adoc` is a how-to guide for app authors, titled "Make an app accessible". Each section is a task, and each links to `docs/ui.adoc` for the props it uses and never repeats them.

- "Name every control": titles, `title_display: Hidden`, and the rule that a placeholder is a hint and never the name.
- "Make every action work from the keyboard": the default and cancel buttons (`role: Default`, `role: Cancel`), `Ui.shortcut`, and why `Ui.hover` and `Ui.drop_zone` need a second route.
- "Follow the user's settings": semantic colours and `Adaptive`.
- "Check an app with VoiceOver": turning VoiceOver on, moving through a window, and what to listen for.

The chapter makes no claim about what VoiceOver speaks for a builder. Those sentences are reference, they belong in `docs/ui.adoc`, and the audit writes them once a person has heard them. Each later issue in this area adds its task to the chapter in the commit that adds the API.

## Host work

None. The chapter describes the host as it is, and each later issue changes the host and the manual together.

## Modelling

Quint: none. This issue adds a chapter and changes no host code, so it has no state machine.

roc-star: none. It adds no Roc.

## Tests

No spec changes: nothing in the host, the platform or the tool changes.

## Documentation

Following roc-automation's `docs/documentation.adoc`, each piece goes to the chapter whose purpose it fits.

- `docs/accessibility.adoc`, new, a how-to guide for app authors with the four sections above. `docs/index.adoc` includes it at its row in the chapter map, with `leveloffset=+1` as the other chapters have.
- `docs/conventions.adoc`, reference for contributors: a new section "What a builder must meet", holding rules 2, 3, 4, 6 and 8. The example bar is added to "What an example is" by the examples issue named above. "The check gate" links both.
- `docs/ui.adoc`, reference: no new claims here. The four existing remarks stay until the audit confirms or corrects them.
- `AGENTS.md`, "Where things go": the list of manual chapters gains `docs/accessibility.adoc`. "Change discipline" gains one line: a new or changed builder meets the contract in `docs/conventions.adoc`.
- An author is told what to do and where to look each prop up. A contributor is told what a pull request for a builder must show.
- Release notes: "The manual has a chapter on making an app accessible, and the conventions chapter states what a new control must meet."

## Examples

No example changes here, and none is needed: this issue is the rule the nine apps are held to, and it ships no code for a reader to learn from. The later issues in this area name the app each one brings up to the bar.

## Open questions

- Should `AGENTS.md` carry the whole contract? I recommend the one line above. `AGENTS.md` holds what every change must keep, and the detail is the manual's.
- A chapter of its own, or sections in `docs/ui.adoc`? I recommend the chapter. `docs/ui.adoc` is reference, organised like the vocabulary, and a guide by task would interrupt it. Windows has a chapter too (`roc-native-windows/docs/accessibility.adoc`).

## References

- `roc-native-windows/docs/accessibility.adoc` (the chapter), `roc-native-windows/wip/28-accessible-controls.md` ("App-author contract").
- `roc-automation/docs/documentation.adoc` ("Give each page one purpose", "Keep documentation current").
- https://developer.apple.com/documentation/appkit/nsaccessibilityprotocol
- https://developer.apple.com/documentation/appkit/nsview/canbecomekeyview
- https://developer.apple.com/documentation/appkit/nsview/drawfocusringmask()
- https://developer.apple.com/design/human-interface-guidelines/accessibility
