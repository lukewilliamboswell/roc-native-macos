---
title: Add a sidebar and an inspector to the window
area: collections
kind: feature
size: L
depends_on: ["Add Ui.split for two panes with a divider the user drags", "Add Ui.window to set a window's title, size limits and starting placement", "Give every app the standard App, File, Edit, View, Window and Help menus", "Add a window toolbar with Ui.toolbar", "Give each element kind one file for its view, attributes and events", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/ListWords.roc, host/elements/PanesKind.swift, host/app/App.swift, host/app/Host.swift, host/window/WindowHost.swift, host/window/Layout.swift, host/driver/Spec.swift, host/driver/Dump.swift, host/interfaces.json, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, docs/ui.adoc, docs/windows.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/search-config.tsv, tests/star/collections, tests/apps/windows, bench/app, models/window_panes.qnt, host/tests/WindowPanesModelTests.swift]
---

An app author can give a window the three-region Mac layout of Mail, Notes, and Finder: a full-height sidebar on the leading edge running under the title bar, a central content region, and an optional trailing inspector. The user toggles each pane from the toolbar, View menu, or edge drag, and AppKit automatically collapses sidebars when the window narrows. Today every window mounts its root inside a padded stack and scroll view (`host/window/WindowHost.swift`), and `examples/contacts` fakes a sidebar with a fixed-width list.

## Proposed API

```roc
## Whether a side pane is visible or collapsed.
PaneState : [Shown, Collapsed]

## Configuration for a sidebar or inspector pane. Widths are in points.
## `opening` is used only when no state is saved under `remember`.
SidePaneProps(ctx) := {
	opening : PaneState ?? Shown,
	min_width : U32 ?? 180,
	max_width : U32 ?? 320,
	on_change : [Ignored, Handled(HandlerOf(ctx, PaneState))] ?? Ignored,
}

SidePane(ctx) : [NoPane, Pane(SidePaneProps(ctx), Elem(ctx))]

PanesProps(ctx) := {
	sidebar : SidePane(ctx) ?? NoPane,
	inspector : SidePane(ctx) ?? NoPane,
	remember : [Forget, Remember(Str)] ?? Forget,
}

## The window's root layout with a leading sidebar, trailing inspector, or
## both around `content`. Must be the window's root element (directly inside
## `Ui.window` if present).
panes : PanesProps(ctx), Elem(ctx) -> Elem(ctx)
```

```roc
Ui.panes(
	{ sidebar: Pane({}, Ui.table_list({ label: "Contacts", style: Automatic }, cells.contacts, { query, plan }, row)) },
	detail,
)
```

For Windows precedent, `roc-native-windows/platform/Dashboard.roc:172-204` (`roc-native-windows/docs/guide-shells-and-grids.adoc`) switches between a 240-px pane, a 48-px icon rail, and a top bar by breakpoints. On macOS `NSSplitViewController` handles narrow-window collapse and overlay behavior natively, so `Ui.panes` reports `PaneState` changes through `on_change` without taking a writable `collapsed` signal (which would fight AppKit's automatic narrow-window collapse).

## Wire encoding (`platform/ListWords.roc`)

- `pane_state_word : PaneState -> Str`: `Shown` -> `"shown"`, `Collapsed` -> `"collapsed"`.
- `parse_pane_state : Str -> Try(PaneState, [BadPaneState(Str)])`.
- `ui-panes` receives `remember` (`"forget"` or `"remember:" ++ name`, crashing on `Remember("")`), and each child element carries `pane-role` (`"sidebar"`, `"content"`, `"inspector"`), `pane-opening`, `pane-min-width`, and `pane-max-width`.

## Host work

Add `PanesKind` (`ElementKind` in `host/elements/PanesKind.swift`, post-`host-refactor/13`) for `ui-panes`. A `ui-panes` node must be the window's root element (or the sole child of `ui-window`), with one `"content"` child and optional `"sidebar"` / `"inspector"` children (`>= 1` and `<= 3` children, unique roles). Any nested `ui-panes` or invalid role set is a `fatal` error naming the rule.

- Window mounting (`WindowHost`, `host/window/WindowHost.swift`, `host/window/Layout.swift`):
  - Mount the `NSSplitViewController` as `window.contentViewController` without the default root stack's `20 pt` padding or the page `NSScrollView`.
  - Wrap each child view in an `NSViewController` pinned edge-to-edge and construct `NSSplitViewItem(sidebarWithViewController:)`, `NSSplitViewItem(viewController:)`, and `NSSplitViewItem(inspectorWithViewController:)`.
  - Enable `.fullSizeContentView` on the window's `styleMask`; keep `allowsFullHeightLayout = true` on the sidebar item so its visual effect reaches the title bar.
  - Clamp pane widths safely: ensure `min_width >= 1` and if `max_width < min_width`, raise `max_width` to `min_width`; assign `minimumThickness` and `maximumThickness` on each `NSSplitViewItem`.
  - Set `window.contentMinSize` from the content pane's minimum (plus zero for collapsible side panes) so the user can narrow the window far enough for AppKit to auto-collapse side panes without constraint conflicts; opening size follows `Ui.window` or defaults to `900 x 600` points.
- State observation & initial sync:
  - Observe `isCollapsed` on sidebar and inspector items via KVO on `@MainActor`. When `isCollapsed` changes, dispatch `pane-change` (`"shown"` or `"collapsed"`) on that pane's node. Never write `isCollapsed` back from an attribute update.
  - `remember: Remember(name)` sets `splitView.autosaveName` only when `Settings.current.specPath == nil`; otherwise apply `opening`.
  - If at mount or after a dev `reload()` (`AppDelegate.reload()` in `host/app/App.swift`) a pane's live `isCollapsed` differs from `opening` (due to saved state or an existing collapsed window across reload), dispatch `pane-change` once so the fresh engine starts with true state.
- Menus, toolbar, and side-list styling:
  - View menu adds `toggleSidebar(_:)` ("Show/Hide Sidebar") and `toggleInspector(_:)` ("Show/Hide Inspector") when those panes exist (`menus/01` / `menus/03`).
  - `Ui.toolbar` gains standard `toggleSidebar`, `toggleInspector`, `sidebarTrackingSeparator`, and `inspectorTrackingSeparator` items placed by AppKit over their split dividers.
  - A `Ui.list` inside the sidebar with `style: Automatic` resolves automatically to AppKit's source-list style via view hierarchy.

Collapsed panes still hold their engine nodes so state survives collapsing, with zero layout work while hidden. Everything runs on `@MainActor`. `NSSplitViewController`, `NSSplitViewItem`, and `NSViewController` (plus any audit symbols) join AppKit in `host/interfaces.json` with Apple documentation provenance.

## Modelling

Quint. Add `models/window_panes.qnt` (`module window_panes_rules`), distinct from `models/split_panes.qnt` because AppKit owns pane state here across user toggles, window narrowing, saved state, and reloads.

- State: for sidebar and inspector: `shown: Bool`, `heard: Bool`, `opening: Bool`; `windowWidth: Int`; `generation: Int` (incremented on reload).
- Actions: `togglePane`, `narrowWindow`, `widenWindow`, `restoreSaved`, `reloadEngine`, `tell`.
- Invariants:
  - `invHeardIsShown`: once pending `tell` events are delivered, `heard == shown` for each present pane, including immediately after `restoreSaved` or `reloadEngine`.
  - `invOneEventPerChange`: each state transition queues at most one `pane-change` event per affected pane.
  - `invContentAlwaysShown`: the content pane is never collapsed regardless of `windowWidth`.
  - `invHostNeverWrites`: no engine turn alters `shown`.
- Witness runs: `narrowCollapsesThenWidenRestoresTest`, `toggleWhileNarrowOverlaysTest`, `reloadKeepsPaneStateTest` (engine reloads with `opening == Shown` while pane is `Collapsed` and receives `Collapsed`).

Host replay test: `host/tests/WindowPanesModelTests.swift` drives an `NSSplitViewController` in an offscreen `NSWindow` across `isCollapsed` updates, window resizes, and reload rebinds, replaying traces and all three witnesses on `@MainActor`.

roc-star. `tests/star/collections/correctness.roc` adds `pane-words` testing `PaneState` and role string round-trips and malformed input rejection. Contacts' sidebar grouping logic and suites land in `examples/12-contacts-window.md`.

## Tests

Add `(toggle-pane sidebar|inspector)` and `(expect-pane sidebar|inspector shown|collapsed)` across `cli/{Spec,SpecRun}.roc`, `scripts/src/{Spec,SpecRun}.roc`, and `host/driver/Spec.swift`. Dumps format `(panes :sidebar shown :inspector none ...)`. `tests/apps/windows` covers a root `Ui.panes` with both sidebar and inspector: toggling sidebar, verifying `on_change` text, narrowing via `(window-size 500 600)` to trigger auto-collapse, and `(reload)` with a collapsed pane; plus a second screen placing `Ui.panes` inside a stack expecting the `fatal` failure. Spec runs always start from `opening` and ignore `UserDefaults`.

## Documentation

- `docs/ui.adoc`, "The window" (reference): `PaneState`, `SidePaneProps`, `SidePane`, `PanesProps`, `panes`, root-only rule, automatic window sizing change, read-only `on_change`, and narrow-window auto-collapse. Add new symbols to `docs/search-config.tsv`.
- `docs/windows.adoc`, "Lay out a window in panes" (how-to): add "Add a sidebar" and "Add an inspector".
- `docs/architecture-views.adoc`, "Layout" and "The vocabulary on the wire" (explanation & reference): `WindowHost` view-controller hosting, KVO sync across reloads, and `ui-panes` wire attributes.
- `docs/specs.adoc` (reference): `(toggle-pane ...)`, `(expect-pane ...)`, and `:sidebar` / `:inspector` dump fields.
- Release note: "`Ui.panes` gives a window a sidebar and an inspector."

## Examples

Home: Contacts (`examples/contacts`), wired in `examples/12-contacts-window.md` (which adds the sidebar of groups, toolbar, sheet, and status bar together). Inspectors ship and stay tested in `tests/apps/windows`.

## Decisions

- Keep sidebar/inspector collapse uncontrolled by the app (report via `on_change` only): Letting Roc drive `isCollapsed` fights `NSSplitViewController`'s narrow-window auto-collapse and overlay modes; user toggles use standard toolbar/menu items.
- Defer `contentListWithViewController:` (three-column Mail layout) out of `Ui.panes`: Nesting `Ui.split` inside the content region already provides a split list + detail without adding a fourth special-cased role.

## Performance

- **What can grow:** Rows in the sidebar list, views in the content and the inspector, and resize or divider events a second. Toggling a pane must not depend on how much the panes hold.
- **Record:** The panes specs in `tests/apps/windows`, and a scenario in `bench/app` that toggles each pane and narrows the window with 64, 512 and 4,096 views in the content.
- **Expected cost:** A user toggle or an automatic collapse is at most 1 `pane-change` turn for each pane, and none when `on_change` is ignored. No view is created or removed, no list reloads and no window resize is asked. A collapsed pane adds nothing to later layout passes, and an idle window makes no turns.
- **Look for:** A turn for each step of a divider drag or a live resize, rebuilding a pane's subtree on expand, and laying out or measuring a collapsed pane on every update.
- **Queries:** `turns`, `syncs` (`view-create`, `layout-pass`, `fitting-size`, `list-reload`) and `input_latency`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Ui.roc` defines `PaneState`, `SidePaneProps`, `SidePane`, `PanesProps`, and `panes`; `platform/ListWords.roc` encodes/decodes pane states and roles and rejects empty `Remember("")`.
- [ ] `host/elements/PanesKind.swift` (`ElementKind`) mounts `NSSplitViewController` as `WindowHost` root content, rejects non-root placement or duplicate/missing roles with `fatal`, clamps `min_width`/`max_width`, avoids `UserDefaults` in specs, dispatches `pane-change` on mismatch at mount/reload and on user/resize collapse, and passes `host/interfaces.json` audit.
- [ ] `models/window_panes.qnt` passes `quint test` and `quint run --mbt` (all 4 invariants and 3 witnesses), and `host/tests/WindowPanesModelTests.swift` passes plain, ASan, and TSan runs.
- [ ] `tests/star/collections/correctness.roc` (`pane-words`), `cli/Spec*.roc` + `scripts/src/Spec*.roc`, and `tests/apps/windows` panes specs pass.
- [ ] The panes scenario of `bench/app` passes at its three sizes: a toggle creates no view and is `constant` in the views the panes hold, and an update beside a collapsed pane runs no layout in it.
- [ ] `docs/ui.adoc`, `docs/windows.adoc`, `docs/architecture-views.adoc`, `docs/specs.adoc`, `docs/search-config.tsv`, release notes, `blueprint run docs`, and `blueprint run check` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows/platform/Dashboard.roc:172-204`, `roc-native-windows/docs/guide-shells-and-grids.adoc` (Windows precedent).
- `host/window/WindowHost.swift`, `host/app/App.swift`, `host/elements/PanesKind.swift`.
- `https://developer.apple.com/documentation/appkit/nssplitviewcontroller`, `https://developer.apple.com/documentation/appkit/nssplitviewitem`, `https://developer.apple.com/documentation/appkit/nstableview/style-swift.enum/automatic`.
