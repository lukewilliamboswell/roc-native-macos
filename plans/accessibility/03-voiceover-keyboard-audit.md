---
title: Audit every builder with VoiceOver and the keyboard, and record a baseline
area: accessibility
kind: research
size: M
depends_on: [Read the accessibility tree in a spec with expect-accessible]
needs_roc_signals_release: no
touches: [docs/contributing.adoc, docs/accessibility.adoc, docs/ui.adoc, docs/architecture-views.adoc]
---

Nobody has recorded what VoiceOver reads for this platform's controls, or whether the keyboard alone can run an app built with it. The host sets accessibility properties in three places only: an asset image (`host/Assets.swift:115-116`, `137-140`), a drawing surface (`host/Drawing.swift:532-533`, `590`) and the description of an SF Symbol (`host/Views.swift:390`, `464`). Everything else is whatever AppKit does for the control. This issue is the walkthrough a person does on a Mac, with VoiceOver and Accessibility Inspector, over the examples. It ends with a recorded baseline, an issue for each defect it finds, and the walkthrough kept in the manual as the release checklist.

Every finding below was read from code. None was heard or seen. The audit confirms or corrects each.

## What the code says, and what to check

The paths below are today's examples, cited as evidence. Of those named, `player` and `visualizer` are absorbed by Music (`examples/starter`), `gallery` becomes the fixture `tests/apps/builders`, and `file-inspector` is replaced by Checksum (`examples/checksum`).

| Builder | AppKit view and what the host sets | Check on a Mac |
| --- | --- | --- |
| `vstack`, `hstack`, `form`, `row`, `box`, `spacer`, `overlay` | `NSStackView`, plain `NSView`s (`host/Views.swift:196-204`, `270-274`, `289-290`). Not elements, so their children stand in their place. | VoiceOver passes straight through them. A `form` reads as nothing. |
| the window's page | Every app's content sits in one `NSScrollView` (`host/Host.swift:71`, `92-100`). | Whether VoiceOver makes the user interact with a scroll area before reaching anything, in an app whose content fits. |
| `scroll` | `NSScrollView` around a stack (`host/Views.swift:18-45`). | Page Up and Page Down scroll it. VoiceOver reads it as a scroll area and reaches its children. |
| `list`, `table_list` | `NSTableView`, one column, no header (`host/Lists.swift:72-88`). The table has no label, and `ListProps` has no field for one (`platform/Ui.roc:308-312`). A row's cell is a bare `NSTableCellView` holding the row's stack (`host/Lists.swift:257-281`). A row outside a windowed list's window is an empty cell (`host/Lists.swift:296-305`). | What a row reads as: every text in it, or nothing until the user interacts. What an empty placeholder row reads as, and whether VoiceOver re-reads it once the engine draws it. Whether VoiceOver opening `examples/contacts` (10,000 rows) or `bench/rows` (a million) stalls. Arrow keys move the selection and send `select` (`host/Lists.swift:283-294`). Whether Tab reaches a button or checkbox inside a row (`examples/todos/src/main.roc:167`, `172`). |
| `text` | `NSTextField` label (`host/Views.swift:213-214`). | Reads its whole string when truncated. No title style reads as a heading. |
| `button`, `submit_button`, `file_button` | `NSButton` titled by its text (`host/Views.swift:215-216`, `977-979`). `title_display: Hidden` sets `imagePosition = .imageOnly` and keeps the title (`host/Views.swift:753-762`). Its symbol carries the symbol's name as its accessibility description (`host/Views.swift:464`). | A hidden-title button reads its title, and `trash` or `backward.fill` is never spoken. `examples/counter` titles its buttons `−` and `+` (`examples/counter/src/main.roc:25`, `27`): what those read as. Space presses a focused button; Return and Escape press the default and cancel buttons (`host/Views.swift:741-751`). A borderless button shows a focus ring. |
| `text_field` | Editable `NSTextField` with a placeholder (`host/Views.swift:217-220`, `439-440`). No label: `TextFieldProps` has none (`platform/Ui.roc:475-484`). | What VoiceOver reads for an empty field and for one holding text. In `examples/todos`, `contacts` and `http-fetch` the placeholder is the only name. |
| `text_area` | `NSTextView` in a scroll view (`host/Views.swift:221-232`). No label, no placeholder, no `enabled` (`platform/Ui.roc:509-514`). | Its name. Tab types a tab; Control-Tab leaves it. |
| `checkbox` | Checkbox `NSButton` titled by the `title` attribute. | Reads title and state; a hidden title still reads (`examples/todos/src/main.roc:167`). |
| `slider` | `NSSlider` (`host/Views.swift:235-238`). No label: `SliderProps` has none (`platform/Ui.roc:554-561`). | `examples/player` has a seek slider, a volume slider and eleven EQ sliders (`examples/player/src/main.roc:74`, `84`, `217`): whether anything tells them apart. How far an arrow key moves one. |
| `dropdown`, `segmented`, `tabs` | `NSPopUpButton`, `NSSegmentedControl` (`host/Views.swift:239-249`). No label (`platform/Ui.roc:580-587`, `600-606`). `tabs` is a segmented control over an `Engine.switch`. | The role VoiceOver gives a segmented control and whether it reads "2 of 4". Arrow keys change the choice. After `tabs` switches, focus stays on the control. |
| `image` | `NSImageView` of an SF Symbol whose accessibility description is the symbol's name (`host/Views.swift:250-253`, `390`). No way to name it or mark it decorative (`platform/Ui.roc:621-628`). | Whether VoiceOver stops on it and reads `magnifyingglass` or `person.crop.circle.fill` (`examples/contacts/src/main.roc:40`, `60`). |
| `asset_image` | An image element when `label` is set, left out when empty (`host/Assets.swift:137-140`). | Both cases. |
| `progress`, `busy` | `NSProgressIndicator` (`host/Views.swift:256-261`). No label (`platform/Ui.roc:687-691`). | What it reads, and whether a change or a finish is spoken. |
| `shortcut` | A hidden view and a key handler (`host/Views.swift:262-265`). The menu bar holds only Reload and Quit (`host/App.swift:130-139`), so no shortcut is listed anywhere a user can find it. | Whether Command-C, Command-V and Command-A work in a text field with no Edit menu. |
| `drop_zone` | A view that takes dragged files (`host/Files.swift:438-476`). Not an element, not focusable. | Each example that has one also has a `file_button` (`examples/file-inspector/src/main.roc:59`, `63`). `examples/starter/src/Player.roc:41` wraps its visualizer in one: find its keyboard route to add a track. |
| `hover` | Pointer only (`host/Hover.swift:19-38`). | The gallery's colour swatches say their names only while the pointer is over them (`examples/gallery/src/main.roc:211-218`): a keyboard or VoiceOver user never learns them. |
| `surface` | One image element named by `label` (`host/Drawing.swift:532-533`, `590`). | Reads its label. `examples/visualizer` and the starter animate at the display's pace: what they do with Reduce Motion on. |
| `divider` | `NSBox` separator (`host/Views.swift:266-269`). | VoiceOver skips it. |

Across the whole app, check:

- Tab order follows the layout, with the system's Keyboard navigation setting off (text fields and lists only) and on (every control), after a tab switch and after rows are added. The host never sets or recalculates the key view loop.
- Where focus goes when the focused control is removed, such as the Remove button of a to-do row.
- The starter's Left and Right Arrow shortcuts (`examples/starter/src/Player.roc:249-250`) against its sliders, its segmented control and its text fields.
- Dark mode, Increase contrast, Reduce transparency and Differentiate without colour, each on `tests/apps/builders` and Music: text is legible, focus rings show, nothing is told by colour alone.
- The probe's `expect-accessibility` tree for the `tests/apps/builders` fixture against Accessibility Inspector's, element by element.

## The work

1. Build every example and fixture that exists when the audit runs, and a fresh app from `roc macos.roc init`, since Music is what an author begins with.
2. Walk each with VoiceOver (Command-F5) and with the keyboard alone, following the table. Use Accessibility Inspector, which ships with the pinned Xcode, for a missing name, role or value.
3. Record the macOS version, the Mac, the Keyboard navigation setting and VoiceOver's verbosity with the results, in the issue.
4. File an issue for each defect that is not already one of: "Give Ui.image a description and stop reading symbol names to VoiceOver", "Require a label on every control that has no title of its own", "Keep Tab order in step with the tree and keep focus when a control goes", "Stop plain-key shortcuts taking keys from the focused control". Correct those four where the audit disagrees with them.
5. Write the walkthrough into `docs/contributing.adoc` as "Accessibility by hand", modelled on "Audio/visual sync by hand" (`docs/contributing.adoc:580` today), as the checklist a release runs. Each later accessibility issue adds its line to it.

## Host work

None in this issue. Each defect the audit finds is fixed in an issue of its own.

## Modelling

Quint: none. The audit changes no host code. What it finds about focus is the evidence for `models/key_focus.qnt` in "Keep Tab order in step with the tree and keep focus when a control goes": each focus defect seen on a Mac becomes a witness run there.

roc-star: none. It adds no Roc.

## Tests

No spec changes. The audit is the part of this area that a spec cannot do: it needs a person, a Mac and VoiceOver. Every defect it finds gets a spec in the issue that fixes it, written against `expect-accessible`, `expect-tab-order` or `expect-announcement`, so the gate holds the fix without the person.

## Documentation

- `docs/contributing.adoc`, how-to for contributors: a new section "Accessibility by hand". It is the checklist a release runs, as numbered steps, with what a pass sounds like for each.
- `docs/ui.adoc`, reference: each builder's entry gains what VoiceOver reads for it and which keys operate it, which is rule 8 of the builder contract. Only what was heard on a Mac is written; a finding still read from code stays in this issue.
- `docs/ui.adoc:455` and `docs/architecture.adoc:176` (today, in "Looks", which goes to `docs/architecture-views.adoc`) claim a hidden title names the control to VoiceOver. The audit confirms the claim, or the sentence is corrected with the fix.
- `docs/accessibility.adoc`, how-to: "Check an app with VoiceOver" is revised from what the walk showed an author needs to do.
- Release notes: none. The audit changes nothing an author runs.

## Examples

The audit covers all nine apps and every fixture under `tests/apps/`, and it changes none of them. It walks whichever of them exist when it runs, and the "Accessibility by hand" checklist walks the rest as each app is polished or replaced: Counter (`examples/counter`), Music (`examples/starter`), To-Do (`examples/todos`), Contacts (`examples/contacts`), Stopwatch (`examples/stopwatch`), Checksum (`examples/checksum`), Releases (`examples/releases`), Mandelbrot (`examples/mandelbrot`) and Harbourline (`examples/business-dashboard`).

Its result for each app is a list of where it falls short of the bar in "Write the accessibility chapter and the contract every builder must meet", handed to that app's polish issue. Music comes first, because every author begins from it.

## Open questions

- Which macOS versions are the baseline? I recommend the oldest the host supports and the newest, since VoiceOver's reading of tables and groups has changed between releases.

## References

- roc-native-windows issue #2 "Record the native Windows accessibility baseline", issue #1 "Verify and fix default native control accessibility on Windows", `roc-native-windows/docs/accessibility.adoc` ("Manual release certification checklist"), `roc-native-windows/wip/30-accessibility-verification.md`.
- https://developer.apple.com/documentation/accessibility/accessibility-inspector
- https://developer.apple.com/documentation/appkit/nsapplication/isfullkeyboardaccessenabled
- https://developer.apple.com/design/human-interface-guidelines/voiceover
