---
title: Add AppKit Gallery, a macOS design system showing every native control
area: examples
kind: feature
size: L
depends_on: ["Set the bar for examples and check its layout rules in the gate", "Move about, gallery, player and visualizer to tests/apps as fixtures", "Check pure Roc with roc-star correctness and performance suites", "Add Grants and refuse services an app did not declare", "Add Ui.toggle_switch, Ui.radio_group and a mixed state for checkboxes", "Add Ui.secure_field, Ui.search_field and Ui.combo_box", "Add Ui.stepper and Ui.level_indicator", "Add Ui.date_picker and Ui.time_picker with roc-time's dates and times", "Replace Ui.progress and Ui.busy with one Progress state, and add a spinner", "Add Ui.tooltip, Ui.link and a help button", "Add Ui.disclosure and Ui.group_box", "Add Ui.popover to show content in an NSPopover beside an element", "Add Ui.color_well to choose a colour", "Add Ui.token_field to edit a list of tokens in an NSTokenField", "Group a list's rows under section headers", "Edit a list cell's text in place", "Drag rows to reorder a list and to move them between lists", "Add Ui.outline for trees and tree tables", "Add a sidebar and an inspector to the window", "Align a form's labels and controls in columns with Ui.form_grid", "Add Ui.wrap and Ui.grid for content that flows onto new lines", "Add Ui.tiles for a windowed grid of items", "Let Ui.scroll scroll sideways or both ways", "Open a window minimized, zoomed or full screen, and report its state", "Add a status bar to a window's bottom edge", "Present a sheet on a window with Ui.sheet", "Set a window's scheme, material background and title bar style", "Add context menus and pull-down menu buttons", "Add a search field to the toolbar", "Let an app answer Undo, Copy and other Edit commands outside text", "Require a label on every control that has no title of its own", "Announce status changes to VoiceOver", "Answer the system-setting media queries and report their changes"]
needs_roc_signals_release: no
touches: [examples/design-system (new), docs/images/design-system.gif, docs/images/design-system.png, docs/images/design-system-appearance.png, docs/examples.adoc, docs/ui.adoc, README.md, scripts/star.roc]
---

AppKit Gallery (`examples/design-system`) is the macOS design system showcase that closes Milestone 4, parallel to `roc-native-windows`'s `examples/fluent` ("Fluent 2 Gallery"). A designer or app author opens it to browse every native AppKit control, window material, title-bar style, collection view, and layout container in one coherent Mac window, toggle Light/Dark/System schemes and window size presets live, compare control density and semantic color tokens side by side, and inspect live control state and accessibility labels in the trailing inspector.

None of the other apps carries every native UI builder in one interactive reference: Counter through Contacts each stay focused on one user task (Rule 12 of `examples/01-example-bar.md`), Harbourline owns quantitative plots/charts/maps, and `tests/apps/builders` holds bare edge-case fixtures. Those stay there, and the gallery repeats none of them. AppKit Gallery gives the platform an authentic, Mac-native living design system with real HIG content (no "Apple, Banana, Cherry" placeholders and zero contrived error buttons) and `grants = Grants.none` so every control runs self-contained with zero network, disk, or device dependency.

## Window chrome and eight categories

The app uses `Ui.window` with `Ui.panes` (leading `sidebar` category list, central `content` showcase, trailing `inspector` toggled with `⌘I`), `Ui.toolbar` (with toolbar search filtering categories/controls and quick scheme switcher), `Ui.status_bar` (live window state, dimensions, and active appearance summary), standard + app menu bar (`⌘K` Quick Jump sheet, `⌘I` Inspector toggle, `⌘1`..`⌘8` category shortcuts), and `Ui.edit_command` for Undo/Redo/Copy/Paste on custom canvas/text selections.

| # | Category (`Category`) | Controls & native macOS behaviors showcased |
|---|---|---|
| 1 | `Appearance` ("Appearance & Window") | `WindowAppearance`: `WindowScheme` (`FollowSystem`, `Light`, `Dark`), `WindowBackground` (`Opaque`, `Material(UnderWindowBackground / Sidebar / HudWindow / HeaderView)`), `WindowTitleBar` (`Standard`, `Transparent`, `OverContent`); window size-limit presets (`Compact 520x420..820x640`, `Standard 720x520..1280x900`, `Unbounded`) and live `WindowState` readout; Save / Revert / Reset appearance snapshot (persisted in `Local` storage); live `Environment.media_changes` readout (Reduce Motion, Increased Contrast, Differentiate Without Color) and semantic `Ui.Color` contrast swatch comparison. |
| 2 | `Buttons` ("Buttons & Menus") | Button bezels (`Push`, `Rounded`, `Inline`, `Recessed`, `Borderless`, `Accessory`), prominent/default/destructive/disabled states, `Ui.segmented`, pull-down & pop-up menu buttons (`Ui.menu_button`), `Ui.context_menu` target, `Ui.link`, `Ui.help_button` paired with `Ui.popover`, and `Ui.tooltip`. |
| 3 | `Selection` ("Selection & Toggles") | `Ui.toggle_switch`, `Ui.checkbox` including tri-state `Mixed` parent checkbox driving child toggles, `Ui.radio_group`, keyed `Ui.picker`, `Ui.slider` (continuous and ticked), `Ui.stepper`, `Ui.level_indicator` (continuous, discrete, rating, relevancy), and `Ui.color_well`. |
| 4 | `Inputs` ("Text & Inputs") | `Ui.text_field` with live validation message and character counter, `Ui.secure_field` with password strength indicator, `Ui.search_field`, `Ui.combo_box` with completions, `Ui.token_field` with deduplicated tag chips, multiline `Ui.text_area` (IME-safe selection + Edit menu Undo/Cut/Copy/Paste), and `Ui.date_picker` + `Ui.time_picker` (using `roc-time` `GregorianDate` and `ClockTime`). |
| 5 | `Collections` ("Collections & Trees") | `Ui.table_list` with sortable columns (`collections/02, 03`), multi-selection (`collections/05`), section grouping (`collections/06`), inline cell editing (`collections/07`), and drag-to-reorder (`collections/09`) over real HIG token/component rows; `Ui.outline` tree table of AppKit control taxonomy (`collections/10`); `Ui.tiles` windowed grid (`collections/15`); `Ui.wrap` and `Ui.grid` (`collections/14`); two-axis `Ui.scroll` (`collections/16`). |
| 6 | `Layout` ("Layout & Containers") | Resizable `Ui.split` panes, right-aligned macOS Settings-style `Ui.form_grid`, `Ui.group_box`, collapsible `Ui.disclosure`, `Ui.tabs`, and `Ui.scroll` (vertical, horizontal, and both axes). |
| 7 | `Feedback` ("Feedback & Overlays") | `Ui.progress` (determinate with interactive step/simulate action and indeterminate bar, honoring Reduce Motion), `Ui.spinner`, anchored `Ui.popover`, modal `Ui.sheet` (also powering `⌘K` Quick Jump), `Ui.alert` (informational & destructive confirmation), and live `Ui.announce` VoiceOver status region. |
| 8 | `Tokens` ("Tokens & Density") | Side-by-side preview of an identical control cluster (`Button`, `TextField`, `ToggleSwitch`, `Picker`, `Progress`) rendered at `Compact`, `Regular`, and `Spacious` spacing/padding presets alongside semantic typography and color tokens, synchronized with the trailing `Ui.panes` inspector (`⌘I`) displaying the focused/selected sample's live value, accessibility label, and state. |

## Data schema, `grants`, and `logic/` package

- Header and grants: `app [main, grants] { logic: "../logic/main.roc", pf: platform "../../../platform/main.roc" }` with `grants = Grants.none` (checked with `expect Grants.check(grants) == Ok({})`). No simulated network, file, or device calls are needed; interactive demonstrations such as "Simulate Sync" use deterministic state or timers alone.
- `src/` module split: `src/main.roc` (program root, `grants`, `Ui.window`, `Ui.panes`, `Ui.toolbar`, `Ui.status_bar`, menus, `⌘K` sheet, `⌘I` inspector) plus focused category view modules `src/{AppearanceView,ButtonsView,SelectionView,InputsView,CollectionsView,LayoutView,FeedbackView,TokensView}.roc`, each opening with top-to-bottom explanatory comments for authors reading the code.
- `logic/main.roc` (`package [Gallery, Appearance, Tokens] {}`, zero `pf.` imports so `tests/star/` runs under `roc-star`'s platform):
  - `logic/Gallery.roc`:
    - `Category : [Appearance, Buttons, Selection, Inputs, Collections, Layout, Feedback, Tokens]` (with `all : List(Category)`, `title`, `shortcut_index`, `from_shortcut : U8 -> Try(Category, [OutOfRange])`, `keywords`).
    - `QuickJumpMatch := { category : Category, title : Str, summary : Str }` and `search_categories : Str -> List(QuickJumpMatch)` (case-insensitive substring match over category titles and control keywords, deterministic order, no duplicates).
    - `CheckState : [Off, Mixed, On]` and `Checklist := { items : List({ id : Str, label : Str, checked : [Checked, Unchecked] }) }` with `parent_state : Checklist -> CheckState`, `toggle_parent : Checklist -> Checklist`, `toggle_item : Checklist, Str -> Checklist`.
    - `CatalogNode := { id : Str, title : Str, kind : [Group, Control], detail : Str, children : List(CatalogNode) }` powering `Ui.outline` with pure expand/collapse and search filter.
  - `logic/Appearance.roc`:
    - `Scheme : [FollowSystem, Light, Dark]`, `Backdrop : [Opaque, UnderWindow, Sidebar, Hud, Header]`, `TitleBar : [Standard, Transparent, OverContent]`, `BoundsPreset : [Compact, StandardBounds, Unbounded]`, `Density : [CompactDensity, RegularDensity, SpaciousDensity]`.
    - `Settings := { scheme : Scheme, backdrop : Backdrop, title_bar : TitleBar, bounds : BoundsPreset, density : Density, accent_hex : Str }.{ is_eq : _ }` with `defaults : () -> Settings`, `bounds_for : BoundsPreset -> { min_w : U32, min_h : U32, max : [Unbounded, Max({ width : U32, height : U32 })] }`.
    - `Session := { current : Settings, saved : Settings }` with `save_snapshot`, `revert_snapshot`, `reset_defaults`, and lossless `encode : Settings -> Str` / `decode : Str -> Try(Settings, [InvalidSettings])` for `Engine.storage_set(Local, ...)`.
  - `logic/Tokens.roc`:
    - `TokenGroup : [Color, Spacing, Typography, Motion]`, `TokenRow := { id : Str, name : Str, group : TokenGroup, light_value : Str, dark_value : Str, role : Str }.{ is_eq : _ }`.
    - `SortColumn : [Name, Group, Role]`, `SortOrder : [Ascending, Descending]`.
    - `filter_and_sort : List(TokenRow), { query : Str, column : SortColumn, order : SortOrder } -> List(TokenRow)`.
    - `reorder_row : List(TokenRow), { from : U64, to : U64 } -> Try(List(TokenRow), [OutOfBounds])`.
    - `rename_row : List(TokenRow), { id : Str, name : Str } -> Try(List(TokenRow), [EmptyName, NotFound])`.
    - `normalize_tags : List(Str) -> List(Str)` (trims whitespace, drops blanks, deduplicates case-insensitively in O(N) via `Dict` while preserving first-seen order for `Ui.token_field`).
- Every collection in `src/` keys rows via `Engine.Rows.from_list` / `distinct` by stable ID (`row.id` / `node.id`), and every control has an explicit non-empty `label` passing `accessibility/05`.
- `examples/design-system/{macos.json,README.md,assets/icon.png}`: `macos.json` names `"AppKit Gallery"`, bundle ID `"org.roc-lang.examples.design-system"`, category `"public.app-category.developer-tools"`; `assets/icon.png` is a 1024x1024 PNG; `README.md` is at most 40 lines.

## Host work

None. AppKit Gallery uses only the builders, window chrome, menus, and accessibility APIs already delivered by Milestone 4.

## Modelling

Quint: none. The example adds no host state machine.

roc-star, over `logic/` (registered in `scripts/star.roc`):

- `examples/design-system/tests/star/correctness.roc`:
  - `Appearance.decode(Appearance.encode(s)) == Ok(s)` for all generated `Settings` combinations, and arbitrary/corrupt strings return `Err(InvalidSettings)` without crashing;
  - `Session`: `save_snapshot` -> arbitrary mutations -> `revert_snapshot` restores the exact saved `Settings`; `reset_defaults` returns `Appearance.defaults()`;
  - `Checklist`: `parent_state` equals `On` iff all items are `Checked`, `Off` iff none are `Checked`, and `Mixed` otherwise; `toggle_parent` sets every child uniformly (`On` -> all `Unchecked`, `Off`/`Mixed` -> all `Checked`);
  - `Tokens.reorder_row`: returns a permutation of its input placing the moved element at `to` for all valid `(from, to)` and returns `Err(OutOfBounds)` otherwise without crashing;
  - `Tokens.filter_and_sort`: deterministic and stable under tie keys, every returned row matches the query; `rename_row` rejects whitespace-only names (`EmptyName`) and missing IDs (`NotFound`);
  - `Tokens.normalize_tags`: idempotent, contains no empty/blank strings, and has zero case-insensitive duplicates;
  - `Gallery.search_categories`: returns zero duplicates and every category for empty query.
- `examples/design-system/tests/star/perf.roc`:
  - `Tokens.filter_and_sort` over `250..8_000` rows (`max_growth: NLogN`);
  - `Tokens.normalize_tags` over `250..8_000` tags (`max_growth: Linear`);
  - `Appearance.encode`/`decode` and `Gallery.search_categories` (`max_growth: Linear`).

## Tests

All specs under `examples/design-system/tests/specs/` are portable (`Spec.portable` accepts them, zero `(renderer metal)`):

- `appearance.scm`: opens `Appearance`, switches to `Dark`, selects `Sidebar` material and `Transparent` title bar, clicks `Save`, mutates to `Light`/`Opaque`, verifies `Tokens` density comparison, returns and clicks `Revert` (confirming saved dark/sidebar state returns) and `Reset`, and verifies persistence across `(reload)`.
- `window-bounds.scm`: selects `Compact 520x420..820x640`, verifies min/max bounds hold across resize, zoom, and restore, then switches to `Unbounded`.
- `controls.scm`: exercises interactive controls across categories: tri-state `Mixed` checkbox transitions, `Ui.radio_group`, `Ui.slider`/`Ui.stepper`/`Ui.level_indicator`, `Ui.combo_box` and `Ui.token_field` deduplication, `Ui.table_list` sort/group/inline-edit/reorder, `Ui.outline` expand/collapse, `Ui.tiles`, `Ui.popover`, `Ui.sheet`, `Ui.alert`, and `Ui.progress` under Reduce Motion (`(media (reduced-motion #t))`).
- `keyboard.scm`: navigates via `⌘K` Quick Jump sheet, `⌘I` inspector toggle, and `⌘1..⌘8` shortcuts; completes tasks using `focus`, `press`, and `fill` alone; records `expect-tab-order`, `expect-accessibility` (zero unnamed controls), and `Ui.announce` status expectation.
- `demo.scm`: follows the gallery walkthrough and records `docs/images/design-system.gif` (under 400 KB, for root `README.md` only), `docs/images/design-system.png`, and `docs/images/design-system-appearance.png` via `(screenshot ...)`.
- `##`-documented `expect`s in `logic/{Gallery,Appearance,Tokens}.roc` and `src/main.roc` (`roc test`).

## Documentation

- `examples/design-system/README.md` (at most 40 lines): what AppKit Gallery is for (no API names in the first sentence), `docs/images/design-system.png`, run/test commands, and link to `docs/ui.adoc` / `docs/examples.adoc`.
- `docs/examples.adoc` (reference): adds the AppKit Gallery (`examples/design-system`) row with purpose, shortcuts (`⌘K`, `⌘I`, `⌘1..⌘8`), what its code teaches, and generated "Uses" column via `blueprint run check -- examples --update`.
- `docs/ui.adoc`: links to `examples/design-system` as the live interactive showcase of all native AppKit controls, window appearances, and collections.
- `README.md`: adds the AppKit Gallery tile (`docs/images/design-system.gif`) to the examples grid.
- Release notes: "New example `design-system` (AppKit Gallery) showcases every native macOS control, window material, collection view, and accessibility behavior."

## Examples

This is the example, AppKit Gallery (`examples/design-system`). It is the tenth shipped example and the macOS counterpart to `roc-native-windows/examples/fluent`. Its code teaches how to compose an idiomatic, full-featured macOS window (sidebar, toolbar, search, inspector, status bar, sheets, popovers, semantic colors, materials, keyboard navigation, and VoiceOver labels) with pure `logic/` state and zero unnecessary grants (`Grants.none`).

## Decisions

- **Place AppKit Gallery at the end of Milestone 4 with `grants = Grants.none`**: It is the counterpart of Windows' gallery and comes after the controls it shows. Landing it right after all native AppKit controls, collections, windows, menus, and accessibility builders complete gives authors and contributors an immediate living design system without blocking on Milestone 5–7 file/network/media/chart work, and keeps every spec 100% portable and deterministic.
- **Name the directory `examples/design-system` and app `"AppKit Gallery"`**: Clearly distinguishes this living HIG & control showcase from `tests/apps/builders`, which keeps the edge cases of each builder, while matching `roc-native-windows/examples/fluent` ("Fluent 2 Gallery") in scope and UX polish (including `⌘K` Quick Jump, `⌘I` Inspector, Save/Revert/Reset appearance snapshots, and Compact/Unbounded window-bounds testing).
- **Keep real macOS HIG content rather than synthetic test labels**: Use real semantic tokens, control taxonomies, and settings checklists across all eight categories so the gallery passes `examples/01-example-bar.md` Rules 1–16 without exceptions.

## Performance

- **What can grow:** Views in one category, rows in the token table and outline, tags and tiles. Only the shown category is mounted, and a change to one control must not touch the others.
- **Record:** `controls.scm` and `keyboard.scm` for ordinary use. Each collection shown already has its own `bench/app` scenario, so add one only for switching through the eight categories 1, 8 and 64 times. The roc-star suite keeps the plan's growth.
- **Expected cost:** A toggle or a slider step is 1 turn whose commands follow that control and its readouts. A category switch mounts that category and removes the last one, and heap is flat across repeats. An idle gallery makes no turns.
- **Look for:** Views kept or signals run for hidden categories, the inspector rebuilt on every change, a simulated sync timer left running after leaving its screen, and token filtering run when the query did not change.
- **Queries:** `turns`, `syncs` (`view-create`, `view-remove`, `attr-apply`, `layout-pass`), `allocations` and `resources`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `examples/design-system/logic/{Gallery,Appearance,Tokens}.roc` (zero `pf.` imports) implement all 8 categories, quick-jump search, tri-state `Checklist`, lossless `Appearance.Settings` codec + Save/Revert/Reset session state, and `Tokens` filter/sort/reorder/rename/tag-normalization with `##`-documented `expect`s.
- [ ] `examples/design-system/src/main.roc` and its 8 category view modules export `grants = Grants.none` (verified by `expect Grants.check(grants) == Ok({})`), compose `Ui.window` + `Ui.panes` (sidebar + inspector `⌘I`) + `Ui.toolbar` (with search) + `Ui.status_bar` + `⌘K` Quick Jump `Ui.sheet` + `⌘1..⌘8` shortcuts, and showcase every native M4 control, collection, layout, window appearance/material/bounds preset, overlay, and accessibility behavior with explicit non-empty labels.
- [ ] `examples/design-system/{macos.json,README.md,assets/icon.png}` pass `Repo.example_problems` (README <= 40 lines, icon 1024x1024 PNG) and update the generated "Uses" table via `blueprint run check -- examples --update`.
- [ ] `examples/design-system/tests/star/correctness.roc` and `perf.roc` (`filter_and_sort` `NLogN`, `normalize_tags` / `encode` / `search_categories` `Linear`) pass under `scripts/star.roc` and `macos.roc star`.
- [ ] Portable specs (`appearance.scm`, `window-bounds.scm`, `controls.scm`, `keyboard.scm` with `expect-tab-order`, `expect-accessibility`, `Ui.announce`, and Reduce Motion, plus `demo.scm`) pass under `blueprint run check -- examples`, recording `docs/images/design-system.{gif,png}` and `docs/images/design-system-appearance.png`.
- [ ] `docs/examples.adoc`, `docs/ui.adoc`, and `README.md` are updated; `blueprint run check`, `blueprint run check -- examples`, and `blueprint run docs` pass cleanly.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent (`roc-native-windows`): `examples/fluent/README.md`, `examples/fluent/src/{main,FluentStyle,GalleryData}.roc`, `examples/fluent/tests/specs/{appearance,appearance-preview,window-bounds}.scm`.
- Example bar: `plans/examples/01-example-bar.md` (Rules 1–16).
- Apple Human Interface Guidelines (macOS): https://developer.apple.com/design/human-interface-guidelines/
