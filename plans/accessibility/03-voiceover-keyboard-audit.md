---
title: Audit every builder with VoiceOver and the keyboard, and record a baseline
area: accessibility
kind: research
size: M
depends_on: [Read the accessibility tree in a spec with expect-accessible]
needs_roc_signals_release: no
touches: [docs/releasing.adoc, docs/accessibility.adoc, docs/ui.adoc, docs/architecture-views.adoc, docs/examples.adoc]
---

Nobody has recorded what VoiceOver reads for this platform's controls, or whether the keyboard alone can run an app built with it. The host sets accessibility properties in three places only: an asset image (`host/elements/Assets.swift`), a drawing surface (`host/drawing/Drawing.swift`), and the description of an SF Symbol (`host/window/Views.swift`). Everything else is whatever AppKit does for the control. This issue is the walkthrough a person does on a Mac, with VoiceOver and Accessibility Inspector, over the examples and fixtures. It ends with a recorded baseline, an issue for each defect it finds, and the walkthrough kept in `docs/releasing.adoc` ("Checks by hand") as the release checklist.

Every finding below was read from code. None was heard or seen. The audit confirms or corrects each.

## What the code says, and what to check

The code references below reflect the host layout (`host/window/`, `host/elements/`, `host/drawing/`, `host/effects/`, `host/app/`) and `platform/Ui.roc`. Of the older examples, `player` and `visualizer` are fixtures (`tests/apps/audio` and `tests/apps/surface`), `gallery` is `tests/apps/builders`, `about` is `tests/apps/assets`, `file-inspector` is replaced by Checksum (`examples/checksum`), `http-fetch` by Releases (`examples/releases`), and `workers` by Mandelbrot (`examples/mandelbrot`).

| Builder | AppKit view and what the host sets | Check on a Mac |
| --- | --- | --- |
| `vstack`, `hstack`, `form`, `row`, `box`, `spacer`, `overlay` | `NSStackView`, plain `NSView`s (`host/window/Views.swift`). Not elements, so their children stand in their place. | VoiceOver passes straight through them. A `form` reads as nothing. |
| the window's page | Every app's content sits in one `NSScrollView` (`host/window/WindowHost.swift`, moved from `Host`). | Whether VoiceOver makes the user interact with a scroll area before reaching anything, in an app whose content fits. |
| `scroll` | `NSScrollView` around a stack (`host/window/Views.swift`). | Page Up and Page Down scroll it. VoiceOver reads it as a scroll area and reaches its children. |
| `list`, `table_list` | `NSTableView`, one column, no header (`host/elements/Lists.swift`). The table has no label (`ListProps` in `platform/Ui.roc` before required labels). A row's cell is an `NSTableCellView` holding the row's stack; a row outside a windowed list's window is an empty cell. | What a row reads as: every text in it, or nothing until the user interacts. What an empty placeholder row reads as, and whether VoiceOver re-reads it once the engine draws it. Whether VoiceOver opening `examples/contacts` (10,000 rows) or `bench/app`'s million rows stalls. Arrow keys move the selection and send `select`. Whether a range or Select All is spoken once, with the number of selected rows. Whether Tab reaches a button or checkbox inside a row (`examples/todos`). |
| `text` | `NSTextField` label (`host/window/Views.swift`). | Reads its whole string when truncated. No title style reads as a heading. |
| `button`, `submit_button`, `file_button` | `NSButton` titled by its text (`host/window/Views.swift`, `host/effects/Files.swift`). `title_display: Hidden` sets `imagePosition = .imageOnly` and keeps the title. Its symbol carries the symbol's name as its accessibility description until `04-image-description` lands. | A hidden-title button reads its title, and `trash` or `backward.fill` is never spoken. `examples/counter` titles its buttons `−` and `+`: check what VoiceOver reads for them. Space presses a focused button; Return and Escape press the default and cancel buttons. A borderless button shows a focus ring. |
| `text_field` | Editable `NSTextField` with a placeholder (`host/window/Views.swift`), no label until `05-required-labels`. | What VoiceOver reads for an empty field and for one holding text. In `examples/todos`, `contacts`, and `tests/apps/http` the placeholder is the only name. |
| `text_area` | `NSTextView` in a scroll view (`host/window/Views.swift`). No label, no placeholder, no `enabled`. | Its name. Tab types a tab; Control-Tab leaves it. |
| `checkbox` | Checkbox `NSButton` titled by the `title` attribute. | Reads title and state; a hidden title still reads (`examples/todos`). |
| `slider` | `NSSlider` (`host/window/Views.swift`). | `tests/apps/audio` (and `examples/starter` EQ) has seek, volume, and EQ sliders: check whether anything tells them apart before `05-required-labels`, and how far an arrow key moves one. |
| `dropdown`, `segmented`, `tabs` | `NSPopUpButton`, `NSSegmentedControl` (`host/window/Views.swift`). `tabs` is a segmented control over an `Engine.switch`. | The role VoiceOver gives a segmented control and whether it reads "2 of 4". Arrow keys change the choice. After `tabs` switches, focus stays on the control. |
| `image` | `NSImageView` of an SF Symbol whose accessibility description defaults to the symbol's name until `04-image-description`. | Whether VoiceOver stops on it and reads `magnifyingglass` or `person.crop.circle.fill` (`examples/contacts`). |
| `asset_image` | `Picture` (`host/elements/Assets.swift`): an image element when `label` is non-empty, left out when empty. | Both cases (`tests/apps/assets`). |
| `progress`, `busy` | `NSProgressIndicator` (`host/window/Views.swift`). | What it reads, and whether a change or completion is spoken. |
| `shortcut` | A hidden view and a key handler (`host/window/Views.swift`, `host/window/Keys.swift`). | Whether Command-C, Command-V, and Command-A work in a text field with and without an Edit menu. |
| `drop_zone` | A view that takes dragged files (`host/effects/Files.swift`). Not an element, not focusable. | Each example that has one also has a `file_button` (`examples/checksum`). `examples/starter` wraps its visualizer in one: verify its keyboard route to add a track. |
| `hover` | Pointer only (`host/window/Hover.swift`). | `tests/apps/builders`'s colour swatches say their names only while hovered: confirm whether a keyboard or VoiceOver user has a second route. |
| `surface` | `DrawingSurface` (`host/drawing/Drawing.swift`), one image element named by `label`. | Reads its label. `tests/apps/surface` and `examples/starter` animate at display pace: check what they do with Reduce Motion on. |
| `divider` | `NSBox` separator (`host/window/Views.swift`). | VoiceOver skips it. |

Across the whole app, check:

- Tab order follows the layout, with the system's Keyboard navigation setting off (text fields and lists only) and on (every control), after a tab switch and after rows are added. The host never sets or recalculates the key view loop.
- Where focus goes when the focused control is removed, such as the Remove button of a to-do row.
- The starter's Left and Right Arrow shortcuts (`examples/starter/src/Player.roc:249-250`) against its sliders, its segmented control and its text fields.
- Dark mode, Increase contrast, Reduce transparency and Differentiate without colour, each on `tests/apps/builders` and Music: text is legible, focus rings show, nothing is told by colour alone.
- The probe's `expect-accessibility` tree for the `tests/apps/builders` fixture against Accessibility Inspector's, element by element.

## The work

1. Build every example and fixture that exists when the audit runs, and a fresh app from `macos.roc init`, since Music is what an author begins with.
2. Walk each with VoiceOver (Command-F5) and with the keyboard alone, following the table. Use Accessibility Inspector, which ships with the pinned Xcode, for any missing name, role, or value.
3. Record the macOS version, the Mac hardware, the Keyboard navigation setting, VoiceOver's verbosity setting, and the element-by-element diff between `expect-accessibility` and Accessibility Inspector in `docs/accessibility.adoc`.
4. Open an issue for any defect not already covered by the image description, required labels, key-view loop, or plain-key shortcut work, and update those four plans if the live audit contradicts any assumption.
5. Write the walkthrough into `docs/releasing.adoc` ("Checks by hand" > `[#accessibility-by-hand]`, modelled on `[#av-sync-by-hand]`) as the checklist every release runs. Each later accessibility issue adds its line to it.

## Host work

None in this issue. Each defect the audit finds is fixed in an issue of its own.

## Modelling

Quint: none. The audit changes no host code. What it finds about focus is the evidence for `models/key_focus.qnt` in "Keep Tab order in step with the tree and keep focus when a control goes": each focus defect seen on a Mac becomes a witness run there.

roc-star: none. It adds no Roc.

## Tests

No spec changes. The audit is the part of this area that a spec cannot do: it needs a person, a Mac and VoiceOver. Every defect it finds gets a spec in the issue that fixes it, written against `expect-accessible`, `expect-tab-order` or `expect-announcement`, so the gate holds the fix without the person.

## Documentation

- `docs/releasing.adoc`, "Checks by hand" (how-to for maintainers): a new subsection `[#accessibility-by-hand]` with numbered steps and what a pass sounds like for each control/flow.
- `docs/ui.adoc` (reference): each builder's entry gains what VoiceOver reads for it and which keys operate it (rule 8 of the builder contract). Only behavior observed on a Mac is written here.
- `docs/ui.adoc` (`TitleDisplay`) and `docs/architecture-views.adoc` (`Looks`) claim a hidden title names the control to VoiceOver. Confirm on a Mac or update both sentences with the fix.
- `docs/accessibility.adoc` (how-to): "Check an app with VoiceOver" is revised from what the walk showed an author needs to do, and records any difference between the in-process `expect-accessibility` probe and Accessibility Inspector.
- `docs/examples.adoc`: record the baseline shortfall list for each unpolished example so subsequent polish issues resolve every gap.
- Release notes: none. The audit changes nothing an author runs.

## Examples

The audit walks all nine apps (`examples/counter`, `examples/starter`, `examples/todos`, `examples/contacts`, `examples/stopwatch`, `examples/checksum`, `examples/releases`, `examples/mandelbrot`, `examples/business-dashboard`) and every fixture under `tests/apps/` that exists at audit time, without modifying app code. Music (`examples/starter`) is audited first because `macos.roc init` scaffolds from it.

## Decisions

- **Baseline across oldest supported and current macOS**: Run the walkthrough on both the minimum macOS version the host targets and the current release (e.g., `macos-15`), since VoiceOver's reading of `NSTableView` rows and groups has changed between releases.

## Performance

- **What can grow:** Nothing, because the audit changes no code. What it may find slow is VoiceOver walking a long list or a large tree, such as the rows of Contacts or of `bench/app`.
- **Record:** No new spec or bench, and nothing is added to a smoke run. When a step stalls or lags with VoiceOver on, capture it with `--observe`, repeat it with VoiceOver off and attach both to the defect's issue.
- **Expected cost:** No bound changes. The pull request says that no code runs, and lists each stall it saw. With VoiceOver on, rows materialized and views created should follow the rows in sight, never the length of the list.
- **Look for:** A stall that comes from building every row to answer an accessibility request, and announcements repeated by ordinary updates.
- **Queries:** `compare` on the pair of captures, then `slow_ticks`, `syncs` (`row-materialize`, `view-create`) and `resources`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] Walkthrough completed on both the oldest supported macOS release and current macOS with VoiceOver and Accessibility Inspector across all existing examples, `tests/apps/`, and a fresh `macos.roc init` app, with hardware, OS versions, Keyboard navigation, and VoiceOver verbosity recorded.
- [ ] Every builder in `docs/ui.adoc` documents observed VoiceOver speech and keyboard controls (rule 8), and the `TitleDisplay` hidden-title claim in `docs/ui.adoc` and `docs/architecture-views.adoc` is verified or corrected.
- [ ] `docs/accessibility.adoc` documents any differences observed between `expect-accessibility` and Accessibility Inspector, and updates "Check an app with VoiceOver".
- [ ] `docs/releasing.adoc` ("Checks by hand") gains `[#accessibility-by-hand]`, and every uncovered defect has a tracked follow-up issue.
- [ ] `blueprint run check -- manual` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- roc-native-windows issue #2 "Record the native Windows accessibility baseline", issue #1 "Verify and fix default native control accessibility on Windows", `roc-native-windows/docs/accessibility.adoc` ("Manual release certification checklist"), `roc-native-windows/wip/30-accessibility-verification.md`.
- https://developer.apple.com/documentation/accessibility/accessibility-inspector
- https://developer.apple.com/documentation/appkit/nsapplication/isfullkeyboardaccessenabled
- https://developer.apple.com/design/human-interface-guidelines/voiceover
