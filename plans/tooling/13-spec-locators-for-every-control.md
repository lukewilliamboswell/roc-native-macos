---
title: Locate every kind of control in a spec, and aim `choose` and `files` at one
area: tooling
kind: feature
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [cli/Spec.roc, scripts/src/Spec.roc, host/driver/Spec.swift, host/driver/Dump.swift, host/window/Views.swift, docs/specs.adoc, examples/starter/tests/specs, examples/checksum/tests/specs, tests/apps/builders]
---

A spec can name the control it acts on when a window has two of a kind: `(choose (dropdown 2) "Dark")`, `(files (file-button "Add lyrics") "tests/fixtures/a.lrc")`, `(scroll (within (text "Queue") (list)) 40)`. Today several steps search the whole window and fail when it holds more than one candidate. `choose` takes only a title and looks through every dropdown and segmented control (`host/driver/Spec.swift`); `files` and `drop` need exactly one file button or drop zone in the window; `scroll` always scrolls the first list. The locator kinds are ten (`cli/Spec.roc:543-544`), and dropdowns, segmented controls, progress bars, images, file buttons, drop zones and lists have none, so `expect-disabled` and `expect-tree` cannot reach them except through a text they show.

## Proposed API

New locator kinds, each `(kind)` for the only one in scope, `(kind K)` for the 1-indexed K-th in tree order (`K >= 1`), and `(kind "text")` where the control shows text or carries an accessible label:

| Locator | Forms | Finds |
|---|---|---|
| `dropdown` | `(dropdown)`, `(dropdown K)` | a pop-up menu (`ui-dropdown`) |
| `segmented` | `(segmented)`, `(segmented K)` | a segmented control or tab bar (`ui-segmented`, `platform/Ui.roc:42`) |
| `slider` | `(slider)`, `(slider K)` | a slider (`ui-slider`); `(slider K)` keeps today's form |
| `progress` | `(progress)`, `(progress K)` | a progress bar or busy indicator (`ui-progress`) |
| `image` | `(image)`, `(image K)`, `(image "label")` | an SF Symbol or asset image (`ui-image`, `ui-asset-image`) by its non-empty `label` (`platform/Ui.roc:659`) or position |
| `file-button` | `(file-button)`, `(file-button K)`, `(file-button "title")` | a file button (`ui-file-button`) by its title or position |
| `drop-zone` | `(drop-zone)`, `(drop-zone K)` | a drop zone (`ui-drop-zone`) |
| `list` | `(list)`, `(list K)` | a list (`ui-list` / `ListBox`) |

```roc
## Validated 1-based locator index and non-empty text forms in Spec.roc.
LocatorTarget : [
	Only,
	Nth(U64),
	Named(Str),
]
```

Steps that searched the window take an optional locator first, and keep their short form when the window has one candidate:

```scheme
(choose (dropdown 2) "Dark")            ; (choose "Dark") still works when one control offers it
(files (file-button "Add lyrics") "tests/fixtures/a.lrc")
(drop (drop-zone 2) "tests/fixtures/song.wav")
(scroll (list 2) 40)
(expect-text (slider 6) "80")           ; a slider's integer value, which shows as "" today
(expect-disabled (dropdown) true)
```

`cli/Spec.roc` rejects invalid locator arguments at parse time:
- `(kind 0)` or negative/non-integer `K` returns a parse error (`pos` at the argument) requiring an integer `>= 1`.
- `(kind "")` on text-bearing forms like `(image "")` or `(file-button "")` returns a parse error; omit the string and write `(image)` or `(file-button)` instead.
- Passing a string to a position-only kind such as `(dropdown "Dark")` or `(list "a")` returns a parse error listing the forms that kind accepts.

Windows finds most controls by an accessible label, `(combo-box "Theme")`, `(slider "Volume")` (`roc-native-windows/docs/spec-runner.adoc`), because its `Ui` controls take a `label`. Here only images and drawing surfaces have one (`platform/Ui.roc:659`, `:951`), so this issue locates by kind, position and `within`. When "Require a label on every control that has no title of its own" lands, `(slider "Volume")` reuses the same locator with a text and needs only the host's match.

## Host work

All host changes are `@MainActor` code in the spec driver, active only under `ROC_SPEC`:

- `Host.locate` (`host/driver/Spec.swift`) gains a case for each kind, matching the element name (`ui-dropdown`, `ui-segmented`, `ui-progress`, `ui-image` and `ui-asset-image`, `ui-file-button`, `ui-drop-zone`, `ui-list`) or `ListBox` view. An unknown kind remains a `fatal` error naming the release mismatch. For `K`-th lookups, `K < 1` or `K > matches.count` returns no nodes and records the match count in `candidates` so the tool reports how many existed.
- `choose`, `files`, `drop` and `scroll` read an optional locator before their own fields, as `click` and `fill` do through `Host.locator` (`host/driver/Spec.swift`). With no locator they search the window as today. When a locator is given:
  - `choose` verifies the matched node is `ui-dropdown` or `ui-segmented` and offers the requested title (failing with the offered titles as `candidates` if not);
  - `files` verifies the matched node is an enabled `ui-file-button`; `drop` verifies `ui-drop-zone`;
  - `scroll` verifies the matched node is a `ListBox` and `0 <= row < numberOfRows` (failing cleanly on out-of-range rows instead of indexing past the end).
- `Host.shown` (`host/driver/Spec.swift`) returns `String(Int(slider.doubleValue.rounded()))` for `NSSlider` (matching `Ui.slider`'s `I64` value), instead of `""`.
- `Host.controls` (`host/driver/Spec.swift`) is verified against every control kind that can be disabled (`ui-button`, `ui-checkbox`, `ui-text-field`, `ui-dropdown`, `ui-segmented`, `ui-slider`, `ui-file-button`).

`scripts/src/Spec.roc` is kept byte-identical to `cli/Spec.roc`. No new system symbol joins `host/interfaces.json`: every view class is already used by `host/window/Views.swift`.

## Modelling

Quint: none. The spec driver takes one step at a time on the main thread, and a locator is a read-only traversal of the node tree.

roc-star: `tests/star/spec/correctness.roc` gains a target for locators. Every kind in `Spec.locator_names`, in each valid form and nested inside `within`, parses, prints through `show_loc` and parses again to the same value; any form a kind does not take (such as `(dropdown "x")`, `(slider 0)`, `(image "")`) is refused with a parse error listing its accepted forms, and arbitrary input never crashes. Parsing stays under the `Linear` `Bench.workload` in `tests/star/spec/perf.roc`.

## Tests

`cli/Spec.roc` gets `expect`s for parsing and lowering each kind, each short/long form, and negative `expect`s for `(dropdown "x")`, `(slider 0)`, `(list -1)`, and `(image "")`. The fixture `tests/apps/builders`, which takes over the gallery's catalog of controls, gains a screen with two dropdowns, two sliders, two lists and two drop zones, and one spec exercising every long form, `(expect-text (slider 6) "...")`, and `(expect-disabled ...)`. `examples/checksum` aims `(files (file-button "...") ...)` at its button by title.

## Documentation

- `docs/specs.adoc` (reference): the "Locators" table gains the eight new/expanded kinds and their accepted forms; the "Steps" table gains the located forms of `choose`, `files`, `drop` and `scroll`, and states which control each short form picks.
- Release notes: "Specs can locate dropdowns, segmented controls, sliders, progress bars, images, file buttons, drop zones and lists, and aim `choose`, `files`, `drop` and `scroll` at a specific control."

## Examples

No app's code changes. The specs of Music (`examples/starter`) and Checksum (`examples/checksum`) use the located forms where a window has two controls of a kind. Every long form is covered in the fixture `tests/apps/builders`.

## Decisions

- **Defer test IDs**: `Engine.test_id` reaches the host as `data-testid`, which is currently stored in `Node.attrs` and ignored (`host/window/Views.swift`). Leave `(test-id "...")` locators out until a real spec cannot identify a control by text, kind, index, and `within`, at which point `test_id` props can be added to layout containers (`Ui.surface`, `Ui.box`, stacks).
- **Keep window dumps unchanged**: Do not add ordinal position numbers to `dumpWindow()` (`host/driver/Dump.swift`). Mismatch diagnostics already print the locator and the full list of candidate controls.

## Acceptance Criteria

- [ ] `cli/Spec.roc` (copied byte-identically to `scripts/src/Spec.roc`) parses and lowers `dropdown`, `segmented`, `slider`, `progress`, `image`, `file-button`, `drop-zone`, and `list` locators in all valid forms (`(kind)`, `(kind K)` with `K >= 1`, `(kind "text")` where supported, and nested in `within`), and rejects `K <= 0`, empty string literals, and unsupported forms with clear position errors.
- [ ] `choose`, `files`, `drop`, and `scroll` accept an optional locator first while preserving their unlocated short-form behavior when a single candidate exists.
- [ ] `host/driver/Spec.swift` resolves all new locator kinds (`@MainActor`), validates target element types and row bounds (`scroll`), reports integer slider values in `Host.shown`, and keeps unknown locator kinds as `fatal` errors.
- [ ] `tests/star/spec/correctness.roc` verifies locator round-trips and negative form rejections, and `tests/star/spec/perf.roc` keeps parsing `Linear`.
- [ ] `tests/apps/builders`, `examples/starter`, and `examples/checksum` specs cover the new locators and long forms; `docs/specs.adoc` documents them; `blueprint run check` passes.

## References

- `roc-native-windows/docs/spec-runner.adoc`, "Write a behaviour spec" (Windows precedent: selectors, `select`, `expect-selection`, `files` and `folder` with a button locator)
- `docs/specs.adoc` ("Locators" and "Steps")
