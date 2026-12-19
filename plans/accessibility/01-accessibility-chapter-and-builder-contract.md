---
title: Write the accessibility chapter and the contract every builder must meet
area: accessibility
kind: docs
size: S
depends_on: []
needs_roc_signals_release: no
touches: [docs/accessibility.adoc (new), docs/index.adoc (regenerated), docs/conventions.adoc, docs/ui.adoc, docs/examples.adoc, AGENTS.md]
---

The manual says almost nothing about accessibility, and a contributor adding a control has no rule to build to. Today it has only four remarks: a hidden title still names a button (`docs/ui.adoc`, `TitleDisplay`), an asset image takes a `label` (`docs/ui.adoc`, `AssetImageProps`), a surface requires one (`docs/ui.adoc`, `SurfaceProps`), and an overlay's foreground is read by VoiceOver (`docs/ui.adoc`, "Overlays"). This issue adds `docs/accessibility.adoc` for app authors and writes two rules into `docs/conventions.adoc` that later accessibility issues enforce: the contract every builder meets before it merges, and the accessibility bar an example passes.

## The contract for a builder

A builder meets all of these, and its pull request says how.

1. It has a name. A control with a visible title (a button, a checkbox) is named by it, and keeps the name when the title is hidden. A control with no title of its own takes a required `label : Signal(ctx, Str)`. A graphic takes a `description`, `Described(text)` or `Decorative`, and a decorative one is left out of the accessibility tree.
2. Its role, value and state are AppKit's. The builder maps to the AppKit control whose role fits, so VoiceOver gets the role, the value, and the enabled and selected state from AppKit. A view the host draws itself sets its role and value with the `NSAccessibilityProtocol` setters and updates them in the turn its state changes.
3. The keyboard can do what the pointer can. The control accepts first responder, takes part in the key view loop, shows a focus ring (AppKit's own, or `drawFocusRingMask()` for a view the host draws), and answers the keys the AppKit control of that kind answers. A gesture with no keyboard form (hover, drag and drop) is never the only route to what it does: the builder offers another, or its reference entry names the builder that does.
4. It never takes focus. An update from the engine leaves the first responder where it is. Focus moves only when the user moves it or the app sends `Focus`.
5. A change the user must hear is a value AppKit reports or an announcement. A status that changes on its own (a result, an error, a finished job) is shown with `Ui.status_text` or sent with `Ui.announce`.
6. It follows the system's settings. Its colours are `Ui.Color` values, so they follow light and dark mode, increased contrast and the accent colour. It carries no information by colour alone. Any animation the host adds for it stops under Reduce Motion.
7. A spec can see it. The control has a node in `expect-dump`, a role, a label and a value in `expect-accessible` and `expect-accessibility`, and a spec asserts them. The release walkthrough gains a line for it.
8. The reference says so. Its entry in `docs/ui.adoc` states what VoiceOver reads for it and which keys operate it.

Rules 1, 5 and 7 name API added in three follow-up changes: required labels (`accessibility/05`), announcements (`accessibility/10`), and the accessibility probe (`accessibility/02`). Because the manual states only what is true of the platform as it ships, this issue writes rules 2, 3, 4, 6 and 8 into `docs/conventions.adoc` now, and each follow-up writes its own checkable rule into `docs/conventions.adoc` when it lands.

## The bar for an example

Every app under `examples/`, and what `macos.roc init` writes, passes these seven rules. Each is checked by a spec in the app's own `tests/specs/`, so the gate holds the bar alongside the layout rules in `docs/conventions.adoc` ("What an example is").

1. One spec records the `expect-accessibility` tree of each screen the app has. No element in it is unnamed, and no name is a symbol's identifier or a placeholder.
2. One spec, named `keyboard`, does the app's main task with `focus`, `press` and `fill` steps alone. It has no `click`, `hover` or `drop` step.
3. One spec records `expect-tab-order` for each screen, and the order reads as the layout does.
4. Every outcome that arrives on its own (a response, a finished job, a failure) has an `expect-announcement`.
5. An app that animates has a spec that sets `(initial-media "(prefers-reduced-motion: reduce)" true)` or `(set-media ...)` and expects the animation stopped.
6. Its colours are semantic `Ui.Color` values, or `Adaptive` with a light and a dark value chosen for contrast.
7. Its keyboard shortcuts are listed in the app's row of `docs/examples.adoc`. Its `README.md` stays a front door of at most 40 lines and takes no section from this area.

Each later issue in this area brings the relevant example up to the line it makes checkable, and the VoiceOver audit walks every example by hand once.

## The chapter

`docs/accessibility.adoc` is a how-to guide for app authors, titled "Make an app accessible", included in `docs/index.adoc` with `leveloffset=+1`. Each section uses an explicit anchor (`[#accessibility]`, `[#name-every-control]`, `[#make-every-action-work-from-the-keyboard]`, `[#follow-system-settings]`, `[#check-with-voiceover]`), describes one task, and links to `docs/ui.adoc` via `xref:` instead of repeating props:

- "Name every control" (`[#name-every-control]`): button/checkbox titles, `title_display: Hidden`, and the rule that a placeholder is a hint and never the name.
- "Make every action work from the keyboard" (`[#make-every-action-work-from-the-keyboard]`): default and cancel buttons (`role: Default`, `role: Cancel`), `Ui.shortcut`, and why `Ui.hover` and `Ui.drop_zone` need a second route.
- "Follow the user's settings" (`[#follow-system-settings]`): semantic colours and `Adaptive`.
- "Check an app with VoiceOver" (`[#check-with-voiceover]`): turning VoiceOver on, moving through a window, and what to listen for.

The chapter makes no claim about what VoiceOver speaks for individual builders. Those sentences are reference, they belong in `docs/ui.adoc`, and the VoiceOver audit writes them after testing on a Mac. Each later issue in this area adds its task to `docs/accessibility.adoc` in the commit that adds the API.

## Host work

None. The chapter describes the host as it is, and each later issue changes the host and the manual together.

## Modelling

Quint: none. This issue adds a chapter and changes no host code, so it has no state machine.

roc-star: none. It adds no Roc.

## Tests

No spec changes: nothing in the host, the platform or the tool changes.

## Documentation

Following `docs/conventions.adoc` ("Add to the manual"), each piece goes to the chapter whose purpose it fits:

- `docs/accessibility.adoc` (new): how-to guide for app authors with the four sections above, valid AsciiDoc (`*bold*`, `xref:`, no Markdown headings), and zero internal wire IDs or roadmap labels. `docs/index.adoc` is regenerated with `blueprint run check -- manual --update` to include it at its row in the chapter map.
- `docs/conventions.adoc` (reference for contributors): new section "What a builder must meet" holding rules 2, 3, 4, 6 and 8; "What an example is" gains the seven-point accessibility bar; "The check gate" links both.
- `docs/ui.adoc` (reference): unchanged here; the four existing remarks stay until the VoiceOver audit confirms or corrects them.
- `AGENTS.md`: "Where things go" lists `docs/accessibility.adoc`; "Change discipline" adds one line requiring every new or changed builder to meet the contract in `docs/conventions.adoc`.
- Release notes (`docs/releases/<version>.adoc`): "The manual has a chapter on making an app accessible, and the conventions chapter states what a new control must meet."

## Examples

No example changes here: this issue defines the rules that later accessibility changes enforce in each app.

## Decisions

- **Keep `AGENTS.md` to one pointer line**: `AGENTS.md` holds standing rules that every change keeps; the full builder contract and example bar live in `docs/conventions.adoc` so `AGENTS.md` stays brief.
- **Give accessibility its own how-to chapter**: `docs/accessibility.adoc` holds task-oriented author guides, while `docs/ui.adoc` stays pure reference organised by the `Ui` vocabulary.

## Acceptance Criteria

- [ ] `docs/accessibility.adoc` exists with sections `[#name-every-control]`, `[#make-every-action-work-from-the-keyboard]`, `[#follow-system-settings]`, and `[#check-with-voiceover]`, valid AsciiDoc `xref:` links into `docs/ui.adoc`, and no unverified VoiceOver claims.
- [ ] `docs/conventions.adoc` includes "What a builder must meet" (rules 2, 3, 4, 6, 8) and the seven accessibility rules under "What an example is", linked from "The check gate".
- [ ] `docs/index.adoc` is regenerated via `blueprint run check -- manual --update`, `AGENTS.md` names `docs/accessibility.adoc` and the builder contract rule, and release notes are updated.
- [ ] `blueprint run check -- manual` and `blueprint run docs` pass with zero broken anchors or `xref:` targets.

## References

- `roc-native-windows/docs/accessibility.adoc` (the chapter), `roc-native-windows/wip/28-accessible-controls.md` ("App-author contract").
- `roc-automation/docs/documentation.adoc` ("Give each page one purpose", "Keep documentation current").
- https://developer.apple.com/documentation/appkit/nsaccessibilityprotocol
- https://developer.apple.com/documentation/appkit/nsview/canbecomekeyview
- https://developer.apple.com/documentation/appkit/nsview/drawfocusringmask()
- https://developer.apple.com/design/human-interface-guidelines/accessibility
