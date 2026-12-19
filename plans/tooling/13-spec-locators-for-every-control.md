---
title: Locate every kind of control in a spec, and aim `choose` and `files` at one
area: tooling
kind: feature
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [cli/Spec.roc, scripts/src/Spec.roc, host/Spec.swift, host/Dump.swift, docs/specs.adoc, examples/starter/tests/specs, examples/checksum/tests/specs, tests/apps/builders]
---

A spec can name the control it acts on when a window has two of a kind: `(choose (dropdown 2) "Dark")`, `(files (file-button "Add lyrics") "tests/fixtures/a.lrc")`, `(scroll (within (text "Queue") (list)) 40)`. Today several steps search the whole window and fail when it holds more than one candidate. `choose` takes only a title and looks through every dropdown and segmented control (`host/Spec.swift:236-255`); `files` and `drop` need exactly one file button or drop zone in the window (`host/Spec.swift:262-272`); `scroll` always scrolls the first list (`host/Spec.swift:284-285`). The locator kinds are ten (`cli/Spec.roc:543-545`), and dropdowns, segmented controls, progress bars, images, file buttons, drop zones and lists have none, so `expect-disabled` and `expect-tree` can't reach them except through a text they show.

## Proposed API

New locator kinds, each `(kind)` for the only one, `(kind K)` for the K-th in tree order from 1, and `(kind "text")` where the control shows a text of its own:

| Locator | Finds |
|---|---|
| `(dropdown)`, `(dropdown 2)` | a pop-up menu |
| `(segmented)`, `(segmented 2)` | a segmented control or a tab bar, which are one element, `ui-segmented` (the element table at `platform/Ui.roc:30-55`) |
| `(slider)`, `(slider 6)` | a slider; `(slider 6)` is today's form (`host/Spec.swift:452-455`) |
| `(progress)`, `(progress 2)` | a progress bar or a busy indicator |
| `(image "Logo")`, `(image 2)` | an asset image by its `label` (`platform/Ui.roc:659`), or the K-th image of either kind |
| `(file-button "Add lyrics")` | a file button, by its title |
| `(drop-zone)`, `(drop-zone 2)` | a drop zone |
| `(list)`, `(list 2)` | a list |

Steps that searched the window take a locator first, and keep their short form when the window has one candidate:

```scheme
(choose (dropdown 2) "Dark")            ; (choose "Dark") still works when one control offers it
(files (file-button "Add lyrics") "tests/fixtures/a.lrc")
(drop (drop-zone 2) "tests/fixtures/song.wav")
(scroll (list 2) 40)
(expect-text (slider 6) "80")           ; a slider's value, which shows as "" today
(expect-disabled (dropdown) true)
```

Windows finds most controls by an accessible label, `(combo-box "Theme")`, `(slider "Volume")` (`roc-native-windows/docs/spec-runner.adoc:55-76`), because its `Ui` controls take a `label`. Here only images and drawing surfaces have one (`platform/Ui.roc:659`, `platform/Ui.roc:951`), so this issue locates by kind, position and `within`. When "Require a label on every control that has no title of its own" lands, `(slider "Volume")` is the same locator with a text and needs only the host's match.

## Host work

All of it is main-thread code in the spec driver, which runs only under `ROC_SPEC`.

- `Host.locate` (`host/Spec.swift:413-469`) gains a case for each kind, matching the element name (`ui-dropdown`, `ui-segmented`, `ui-progress`, `ui-image` and `ui-asset-image`, `ui-file-button`, `ui-drop-zone`) or a `ListBox` view. An unknown kind stays a fatal error naming the release mismatch.
- `choose`, `files`, `drop` and `scroll` read an optional locator before their own fields, as `click` and `fill` do through `Host.locator` (`host/Spec.swift:355-362`). With no locator they search the window as now.
- `Host.shown` (`host/Spec.swift:483-493`) answers a slider's integer value, which is `""` today.
- `Host.controls` (`host/Spec.swift:351`), the elements that can be disabled, is checked against the kinds above.

No new system symbol: every class is already used by `host/Views.swift`.

## Modelling

Quint: none. The spec driver takes one step at a time on the main thread, and a locator is a read of the tree.

roc-star: `tests/star/spec/correctness.roc` gains a target for locators. Every kind in `Spec.locator_names`, in each of its forms and nested in `within`, parses, prints through `show_loc` and parses again to the same value; a kind with a form it does not take is refused with the forms it has. Parsing stays under the `Linear` workload in `tests/star/spec/perf.roc`.

## Tests

`cli/Spec.roc` gets `expect`s for parsing and lowering each kind and each long form, and negative ones for `(dropdown "x")` and the like. The fixture `tests/apps/builders`, which takes over the gallery's catalog of controls, gains a screen with two dropdowns, two sliders, two lists and two drop zones, and one spec that uses every long form; it is a fixture because no real app has that screen. The file inspector's spec aims `files` at its button by title.

## Documentation

- `docs/specs.adoc` (reference): the "Locators" table gains the nine kinds; the "Steps" table gains the located forms of `choose`, `files`, `drop` and `scroll`, and says which control each short form picks.
- Release notes: "Specs can locate dropdowns, segmented controls, sliders, progress bars, images, file buttons, drop zones and lists, and aim `choose`, `files`, `drop` and `scroll` at one."

## Examples

No app's code changes. The specs of Music (`examples/starter`) and Checksum (`examples/checksum`) use the located forms where a window has two controls of a kind. Every long form is covered in the fixture `tests/apps/builders`.

## Open questions

- Test ids. `Engine.test_id` is exposed (`platform/Engine.roc:1046`) and reaches the host as a `data-testid` attribute that the host stores and ignores (`host/Views.swift:304-308`, with the `default: break` at `host/Views.swift:493-494`). But an author can't attach it: every `Ui` builder makes its own attribute list from its props (`platform/Ui.roc:437-445`). I'd leave test ids out until a spec can't name something by text, kind and `within`, and then add a `(test-id "…")` locator with a `test_id` prop on the builders that show no text of their own (`Ui.surface`, `Ui.box`, the stacks).
- Whether a dump should print a control's position among its kind. I'd leave the dump alone: the path in a mismatch message already places the node.

## References

- `roc-native-windows/docs/spec-runner.adoc`, "Write a behaviour spec" (selectors, `select`, `expect-selection`, `files` and `folder` with a button locator)
- `docs/apps.adoc` today, "Locators" and "Steps"
