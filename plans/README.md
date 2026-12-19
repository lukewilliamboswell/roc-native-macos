# Plans

This directory holds the plan for the work that lands on the `integration` branch: one file a change, grouped by area, each written as the issue it would be (what a person can do after it, the proposed API, the host work, modelling, tests, documentation, examples, open questions). The front matter of each file names what it depends on by title. `spike/` holds the reports of spikes the plans rest on.

A plan is deleted in the change that implements it, and its row leaves the table below. When the work is done this directory is gone.

Where a plan names a chapter of the manual and [the manual's map](foundation/11-organise-the-manual.md) puts that section elsewhere, the map is right: a plan was written against the tree of its day, and whoever implements it writes the section at its row in the map.

## The order

236 plans: 48 small, 140 medium, 48 large. A plan appears after everything it depends on. Within a milestone, plans are listed in the order their dependencies allow, and the ones that unblock the most come first.

| Milestone | Plans | S | M | L |
|---|---|---|---|---|
| 1. Ground: toolchain, gate, tests, manual | 18 | 7 | 9 | 2 |
| 2. Organise the host | 10 | 4 | 3 | 3 |
| 3. Engine 0.10.0, grants, observatory | 38 | 7 | 27 | 4 |
| 4. Apps and native UI | 73 | 14 | 46 | 13 |
| 5. Files, desktop and security | 34 | 8 | 22 | 4 |
| 6. Workers, network and media | 41 | 6 | 23 | 12 |
| 7. Visualization and Harbourline | 22 | 2 | 10 | 10 |

### 1. Ground: toolchain, gate, tests, manual

Start with the two foundation issues that move the scripts and the gate to Roc 0.1.0; the manual's reorganisation follows them, so every later issue writes to the chapters it creates. The three test issues (roc-star suites, host unit tests, Quint models) are what almost every other issue depends on.

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|
| 1 | [Unit-test the Swift host in the check gate](tooling/02-host-unit-tests.md) | tooling | M | 86 |
| 2 | [Move about, gallery, player and visualizer to tests/apps as fixtures](examples/02-move-fixtures.md) | examples | M | 17 |
| 3 | [Set the bar for examples and check its layout rules in the gate](examples/01-example-bar.md) | examples | M | 10 |
| 4 | [Name packages in the platform and document how an app uses one](pure-roc/00-packages.md) | pure-roc | M | 5 |
| 5 | [Write the host's standing rules and layout into the architecture chapter](host-refactor/01-host-structure-rules.md) | host-refactor | S | 3 |
| 6 | [Move the scripts to Roc 0.1.0, Blueprint 0.15.0 and roc-automation 0.14.0](foundation/01-scripts-on-roc-0-1-0.md) | foundation | M | 2 |
| 7 | [Compile host sources from subdirectories of host/](host-refactor/02-build-from-subdirectories.md) | host-refactor | S | 2 |
| 8 | [Choose a build profile with `--profile dev`, `size` or `speed`](tooling/09-build-profiles.md) | tooling | M | 1 |
| 9 | [Check pure Roc with roc-star correctness and performance suites](tooling/01-roc-star-suites.md) | tooling | L | 143 |
| 10 | [Check host state machines with Quint models in the gate](tooling/03-quint-models.md) | tooling | M | 89 |
| 11 | [Gate the platform on Roc 0.1.0 and keep the nightly run as a report](foundation/02-gate-on-roc-0-1-0.md) | foundation | M | 6 |
| 12 | [Move the host's Swift files into directories by concern](host-refactor/03-move-sources-into-directories.md) | host-refactor | S | 5 |
| 13 | [Run the host's unit tests under Thread Sanitizer and Address Sanitizer](tooling/05-host-tests-under-sanitizers.md) | tooling | S |  |
| 14 | [Run a spec from standard input, with its output and exit code as the verdict](foundation/07-spec-from-stdin.md) | foundation | M | 1 |
| 15 | [Publish a searchable API reference at /api/](foundation/03-api-reference.md) | foundation | S |  |
| 16 | [Organise the manual into one chapter per purpose and check it in the gate](foundation/11-organise-the-manual.md) | foundation | L | 1 |
| 17 | [Run named specs, or another directory of specs, with `macos.roc test`](tooling/07-test-named-specs.md) | tooling | S |  |
| 18 | [Make `macos.roc test --check` check the source and run the expects](tooling/08-test-check-on-any-system.md) | tooling | S |  |

### 2. Organise the host

The host's settings, dispatch seam, AppKit-free core and Swift 6 mode land before the engine upgrade rewrites the same code. The Zig worker runtime builds beside them and is used by nothing until milestone 6.

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|
| 19 | [Add the Swift concurrency runtime to the linker catalog](host-refactor/07-concurrency-runtime-in-catalog.md) | host-refactor | S | 1 |
| 20 | [Build the Zig worker runtime on zio into libhost.a](host-refactor/19-zig-worker-runtime.md) | host-refactor | L | 4 |
| 21 | [Read the host's ROC_* variables once, into one Settings value](host-refactor/04-settings-read-once.md) | host-refactor | M | 7 |
| 22 | [Give the host's handle table a kind for each resource](foundation/04-handle-kinds.md) | foundation | S | 6 |
| 23 | [Dispatch effects through one table and send every answer from one function](host-refactor/05-service-dispatch-seam.md) | host-refactor | S | 3 |
| 24 | [Collect the AppKit-free logic in host/core and compile it alone](host-refactor/06-core-without-appkit.md) | host-refactor | M | 3 |
| 25 | [Adopt Swift 6 mode and the main actor as the page's threading model](host-refactor/08-swift-6-main-actor-model.md) | host-refactor | L | 4 |
| 26 | [Split Host into the app's engine side and a WindowHost per window](host-refactor/09-split-host-per-window.md) | host-refactor | L | 8 |
| 27 | [Replace the hand-placed main-queue hops with main-actor tasks](host-refactor/10-main-actor-tasks-for-hops.md) | host-refactor | S | 3 |
| 28 | [Have the spec driver wait for the host to settle, not for a fixed time](host-refactor/11-driver-awaits-settled.md) | host-refactor | M | 1 |

### 3. Engine 0.10.0, grants, observatory

The engine upgrade is the one large change everything after it assumes. Grants and the capture recorder follow it directly.

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|
| 29 | [Link the system's SQLite and add its functions to the linker catalog](observatory/01-link-system-sqlite.md) | observatory | S | 2 |
| 30 | [Take roc-signals engine 0.10.0 and own the platform's services](foundation/05-engine-0-10-0.md) | foundation | L | 54 |
| 31 | [Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE](observatory/02-capture-ticks-turns.md) | observatory | L | 9 |
| 32 | [Locate every kind of control in a spec, and aim `choose` and `files` at one](tooling/13-spec-locators-for-every-control.md) | tooling | M | 4 |
| 33 | [Fire due timers when a spec's clock advances, and run chosen effects live](tooling/14-spec-clock-and-live-effects.md) | tooling | M | 2 |
| 34 | [Take a screenshot in a spec, and one when a spec fails](tooling/15-spec-screenshots.md) | tooling | M | 1 |
| 35 | [Select a build variant from `config/` with `--config`](tooling/10-build-variants.md) | tooling | M |  |
| 36 | [Build an app against a replacement platform or compiler without editing it](tooling/11-replacement-platform-and-compiler.md) | tooling | S |  |
| 37 | [Install the tool once with `roc install macos` and run it as `roc run macos`](tooling/12-install-the-tool.md) | tooling | M |  |
| 38 | [Validate logs of real host runs against the Quint models](tooling/04-validate-host-logs-against-models.md) | tooling | M | 40 |
| 39 | [Add Grants and refuse services an app did not declare](security/01-add-grants.md) | security | L | 31 |
| 40 | [Record the platform's wire numbers in one chapter of the manual](foundation/06-wire-numbers.md) | foundation | S | 9 |
| 41 | [Add --observe to macos.roc dev, run and test](observatory/04-tool-observe-flags.md) | observatory | M | 5 |
| 42 | [Make a Developer ID app ignore the ROC_ development variables](security/03-ignore-development-variables.md) | security | S | 3 |
| 43 | [Record Roc allocations per turn and worker job in a capture](observatory/07-allocation-totals.md) | observatory | M | 2 |
| 44 | [Publish the examples archive as a suite the shared nightly runner accepts](foundation/08-examples-suite.md) | foundation | M | 1 |
| 45 | [Print a capture's summary when the app exits](observatory/03-exit-summary.md) | observatory | M | 1 |
| 46 | [Ship the observatory query pack and read a capture with macos.roc observe](observatory/05-query-pack-observe-command.md) | observatory | M |  |
| 47 | [Sample memory, queue depths and thread CPU time during a capture](observatory/09-process-samples.md) | observatory | M |  |
| 48 | [Record a demo with `macos.roc record`, without ffmpeg or Screen Recording](tooling/16-record-demos-with-the-tool.md) | tooling | M |  |
| 49 | [Read declared environment variables at boot, and set them in a spec](tooling/17-declared-environment-variables.md) | tooling | M |  |
| 50 | [Record layout passes, effects and worker jobs in a capture](observatory/06-syncs-effects-worker-jobs.md) | observatory | L | 3 |
| 51 | [Develop inside an app bundle with `macos.roc dev --bundle`](tooling/18-dev-in-a-development-bundle.md) | tooling | M | 2 |
| 52 | [Adopt roc-automation's shared nightly workflow and show its badges](foundation/09-shared-nightly.md) | foundation | S | 1 |
| 53 | [Record surface frames and audio/visual timing in a capture](observatory/13-surface-frames-av-timing.md) | observatory | M | 1 |
| 54 | [Give a spec's held effects one type with its rules, apart from the driver](host-refactor/17-held-effects-type.md) | host-refactor | S |  |
| 55 | [Sample individual Roc allocations at full detail](observatory/08-sampled-allocations.md) | observatory | M |  |
| 56 | [Emit signpost intervals so Instruments shows turns and frames](observatory/15-signposts-instruments.md) | observatory | M | 1 |
| 57 | [Count the host's native work and record it per layout pass](observatory/10-native-work-counters.md) | observatory | M | 2 |
| 58 | [Report turns, layout and effects to observers through one probe](host-refactor/12-probe-for-observers.md) | host-refactor | M | 1 |
| 59 | [Take an author's first steps in the nightly suite with the release's tool](foundation/10-first-steps-in-suite.md) | foundation | S |  |
| 60 | [Record run loop passes and input-to-display latency](observatory/14-run-loop-passes-input-latency.md) | observatory | M |  |
| 61 | [Replay recorded command streams in the host's tests, and mutate them](tooling/06-replay-and-mutate-command-streams.md) | tooling | M |  |
| 62 | [Move each service's state into its handler, and make a request one task](host-refactor/15-service-state-into-handlers.md) | host-refactor | M | 1 |
| 63 | [Judge each layout pass with a budget sentry](observatory/11-budget-sentry.md) | observatory | M | 1 |
| 64 | [Assert native work in a spec and record each measured step](observatory/12-expect-work-and-work-report.md) | observatory | M |  |
| 65 | [Give ROC_TRACE, ROC_BENCH and the observatory one set of timing points](observatory/16-fold-existing-switches.md) | observatory | M |  |
| 66 | [Check every example's capture in the gate](observatory/17-gate-check-captures.md) | observatory | M |  |

### 4. Apps and native UI

Split the list's row model first, then give each element kind one file, so every new control lands in one place. The nine apps are polished here as their controls arrive, and AppKit Gallery closes the milestone by showcasing every native control together.

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|
| 67 | [Add Ui.empty for a branch that shows nothing](controls/01-empty-element.md) | controls | S | 2 |
| 68 | [Add Ui.tooltip, Ui.link and a help button](controls/08-tooltip-link-help-button.md) | controls | M | 2 |
| 69 | [Write the accessibility chapter and the contract every builder must meet](accessibility/01-accessibility-chapter-and-builder-contract.md) | accessibility | S |  |
| 70 | [Add Ui.disclosure and Ui.group_box](controls/09-disclosure-and-group-box.md) | controls | M | 1 |
| 71 | [Polish counter into the smallest complete app](examples/03-counter.md) | examples | S |  |
| 72 | [Give the starter a README and a place in the examples grid](examples/07-starter-music.md) | examples | M |  |
| 73 | [Read the accessibility tree in a spec with expect-accessible](accessibility/02-accessibility-probe.md) | accessibility | M | 7 |
| 74 | [Give every app the standard App, File, Edit, View, Window and Help menus](menus/01-standard-menus.md) | menus | M | 6 |
| 75 | [Separate a list's row model from its table view](collections/01-row-model.md) | collections | M | 5 |
| 76 | [Add Ui.split for two panes with a divider the user drags](collections/11-split.md) | collections | M | 3 |
| 77 | [Replace workers with Mandelbrot, a fractal explorer](examples/10-mandelbrot.md) | examples | M | 3 |
| 78 | [Keep Tab order in step with the tree and keep focus when a control goes](accessibility/06-key-view-loop.md) | accessibility | M | 2 |
| 79 | [Identify a choice by key, and hand slider and choice handlers typed values](controls/02-keyed-choices-and-typed-values.md) | controls | M | 2 |
| 80 | [Add Ui.secure_field, Ui.search_field and Ui.combo_box](controls/04-secure-search-combo-fields.md) | controls | M | 3 |
| 81 | [Polish todos into a to-do list a person would keep](examples/04-todos.md) | examples | M | 2 |
| 82 | [Polish contacts into an address book](examples/05-contacts.md) | examples | M | 2 |
| 83 | [Ask a question in a native alert with Ui.alert](windows/02-alert.md) | windows | M | 2 |
| 84 | [Answer the system-setting media queries and report their changes](accessibility/11-system-media-queries.md) | accessibility | M | 2 |
| 85 | [Align a form's labels and controls in columns with Ui.form_grid](collections/13-form-grid.md) | collections | M | 2 |
| 86 | [Add Ui.wrap and Ui.grid for content that flows onto new lines](collections/14-wrap-grid.md) | collections | M | 2 |
| 87 | [Polish stopwatch into a stopwatch and a timer](examples/06-stopwatch.md) | examples | M | 1 |
| 88 | [Present a sheet on a window with Ui.sheet](windows/07-sheet.md) | windows | M | 2 |
| 89 | [Let Ui.scroll scroll sideways or both ways](collections/16-scroll-axes.md) | collections | S | 1 |
| 90 | [Add Ui.popover to show content in an NSPopover beside an element](controls/10-popover.md) | controls | L | 1 |
| 91 | [Add Ui.color_well to choose a colour](controls/11-color-well.md) | controls | M | 1 |
| 92 | [Replace file-inspector with Checksum, an app that verifies downloads](examples/08-checksum.md) | examples | M |  |
| 93 | [Replace http-fetch with Releases, a browser of a project's releases](examples/09-releases.md) | examples | M |  |
| 94 | [Show a badge and progress on the Dock tile](windows/11-dock-tile.md) | windows | M |  |
| 95 | [Use packaged fonts in text](windows/12-packaged-fonts.md) | windows | M |  |
| 96 | [Add Ui.window to set a window's title, size limits and starting placement](windows/01-window-builder.md) | windows | M | 8 |
| 97 | [Let the app own which list row is selected](collections/04-list-selection.md) | collections | M | 7 |
| 98 | [Add columns and a header to lists](collections/02-list-columns.md) | collections | L | 4 |
| 99 | [Report and set a text field's selection, and never write over marked text](controls/12-text-field-selection-and-marked-text.md) | controls | L | 2 |
| 100 | [Give Ui.image a description and stop reading symbol names to VoiceOver](accessibility/04-image-description.md) | accessibility | S | 1 |
| 101 | [Require a label on every control that has no title of its own](accessibility/05-required-labels.md) | accessibility | M | 2 |
| 102 | [Let an app move keyboard focus to a control](accessibility/08-focus-reference.md) | accessibility | S | 1 |
| 103 | [Announce status changes to VoiceOver](accessibility/10-announce-status-changes.md) | accessibility | M | 2 |
| 104 | [Draw a hand-ordered table in a windowed list](collections/08-ordered-list.md) | collections | S | 1 |
| 105 | [Add Ui.stepper and Ui.level_indicator](controls/05-stepper-and-level-indicator.md) | controls | M | 2 |
| 106 | [Add Ui.date_picker and Ui.time_picker with roc-time's dates and times](controls/06-date-and-time-pickers.md) | controls | L | 2 |
| 107 | [Match a key against the focused element, the menu bar, then Ui.shortcut](menus/02-key-order.md) | menus | M | 1 |
| 108 | [Audit every builder with VoiceOver and the keyboard, and record a baseline](accessibility/03-voiceover-keyboard-audit.md) | accessibility | M |  |
| 109 | [Stop plain-key shortcuts taking keys from the focused control](accessibility/07-plain-key-shortcuts.md) | accessibility | S |  |
| 110 | [Add SystemFacts, typed system settings read from the media queries](accessibility/12-system-facts.md) | accessibility | S |  |
| 111 | [Add Ui.toggle_switch, Ui.radio_group and a mixed state for checkboxes](controls/03-switch-radio-group-mixed-checkbox.md) | controls | M | 1 |
| 112 | [Replace Ui.progress and Ui.busy with one Progress state, and add a spinner](controls/07-progress-state-and-spinner.md) | controls | M | 1 |
| 113 | [Declare an app's commands and menus with Ui.menu_bar](menus/03-menu-bar.md) | menus | L | 6 |
| 114 | [Let a window hear its close request, and hold quit while work is unsaved](windows/03-close-request.md) | windows | M | 3 |
| 115 | [Describe a drawing surface and its regions to VoiceOver](accessibility/13-surface-description-and-regions.md) | accessibility | M | 2 |
| 116 | [Show a control's label beside it and make it the VoiceOver title](accessibility/09-visible-label.md) | accessibility | M | 1 |
| 117 | [Sort a list from its column headers](collections/03-list-sort.md) | collections | S | 1 |
| 118 | [Select several rows of a list](collections/05-list-multiple-selection.md) | collections | M | 1 |
| 119 | [Add Ui.token_field to edit a list of tokens in an NSTokenField](controls/13-token-field.md) | controls | L | 2 |
| 120 | [Add a status bar to a window's bottom edge](windows/06-status-bar.md) | windows | S | 2 |
| 121 | [Group a list's rows under section headers](collections/06-list-group-rows.md) | collections | M | 1 |
| 122 | [Edit a list cell's text in place](collections/07-edit-cell-text.md) | collections | M | 1 |
| 123 | [Drag rows to reorder a list and to move them between lists](collections/09-drag-rows.md) | collections | L | 1 |
| 124 | [Add Ui.outline for trees and tree tables](collections/10-outline.md) | collections | L | 1 |
| 125 | [Add Ui.tiles for a windowed grid of items](collections/15-tiles.md) | collections | L | 1 |
| 126 | [Open a window minimized, zoomed or full screen, and report its state](windows/04-window-state.md) | windows | M | 1 |
| 127 | [Remember a window's frame between launches](windows/05-frame-autosave.md) | windows | S |  |
| 128 | [Set a window's scheme, material background and title bar style](windows/10-window-appearance.md) | windows | M | 1 |
| 129 | [Add a window toolbar with Ui.toolbar](menus/05-toolbar.md) | menus | M | 3 |
| 130 | [Give each element kind one file for its view, attributes and events](host-refactor/13-element-kinds.md) | host-refactor | L | 21 |
| 131 | [Open several windows over one store with Ui.windows](windows/08-windows.md) | windows | L | 4 |
| 132 | [Add context menus and pull-down menu buttons](menus/04-context-menus-and-menu-buttons.md) | menus | M | 1 |
| 133 | [Let an app answer Undo, Copy and other Edit commands outside text](menus/07-edit-commands.md) | menus | M | 1 |
| 134 | [Add a sidebar and an inspector to the window](collections/12-sidebar-inspector.md) | collections | L | 2 |
| 135 | [Add a search field to the toolbar](menus/06-toolbar-search.md) | menus | S | 2 |
| 136 | [Move each element kind's dump and spec steps beside its view](host-refactor/14-kind-dump-and-spec.md) | host-refactor | M |  |
| 137 | [Let an app's windows merge into tabs](windows/09-window-tabs.md) | windows | S |  |
| 138 | [Give Contacts its window: a sidebar, a toolbar, a sheet and a status bar](examples/12-contacts-window.md) | examples | M |  |
| 139 | [Add AppKit Gallery, a macOS design system showing every native control](examples/13-design-system.md) | examples | L |  |

### 5. Files, desktop and security

Files before desktop: the pasteboard and drag issues use the file types the files issues add.

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|
| 140 | [Add accepted file types and a selection mode to `Ui.file_button`](files/02-file-button-types-and-selection.md) | files | S | 3 |
| 141 | [Declare URL schemes and document types in `macos.json`](desktop/01-declare-url-schemes-and-document-types.md) | desktop | M | 1 |
| 142 | [Accept promised files on a drop zone](files/09-promised-files-on-drop.md) | files | S |  |
| 143 | [Hold files by descriptor and raise the handle cap to 4096](files/01-hold-files-by-descriptor.md) | files | M | 12 |
| 144 | [Open a packaged asset as a `File`](files/13-open-packaged-asset.md) | files | S | 1 |
| 145 | [Deliver files pasted with Edit > Paste to a files handler](files/10-paste-files.md) | files | S |  |
| 146 | [Put the file picker, drop zone and Save behind Grants.files](security/02-grants-files.md) | security | S | 10 |
| 147 | [Copy text, HTML, images and files to the pasteboard](desktop/02-copy-to-the-pasteboard.md) | desktop | M | 2 |
| 148 | [Deliver the URLs and files macOS asks an app to open](desktop/04-deliver-open-requests.md) | desktop | M | 2 |
| 149 | [Post notifications with the user's permission](desktop/06-post-notifications.md) | desktop | L | 1 |
| 150 | [Print a mounted view and export it as PDF](desktop/12-print-a-view.md) | desktop | L | 1 |
| 151 | [Open URLs and files in other apps, and reveal files in Finder](desktop/05-open-in-other-apps.md) | desktop | S |  |
| 152 | [Write App Transport Security exceptions and usage strings from macos.json](security/04-transport-exceptions-and-usage-strings.md) | security | M |  |
| 153 | [Show a status item with a menu in the menu bar](desktop/08-status-item.md) | desktop | M | 2 |
| 154 | [Report a save's outcome with `Files.save_file`](files/04-save-file-with-outcome.md) | files | M | 2 |
| 155 | [Let an app opt in to the App Sandbox](security/06-app-sandbox.md) | security | L | 2 |
| 156 | [Hide a window without closing it, and show it again](desktop/09-window-visibility.md) | desktop | S | 1 |
| 157 | [Open the files panel from a menu or shortcut with `Files.pick_files`](files/03-pick-files-ask.md) | files | M | 1 |
| 158 | [Read the pasteboard and watch it for changes](desktop/03-read-and-watch-the-pasteboard.md) | desktop | M |  |
| 159 | [Deliver notification clicks and action buttons to the app](desktop/07-notification-clicks-and-actions.md) | desktop | M |  |
| 160 | [Print a document of several pages](desktop/13-print-several-pages.md) | desktop | M |  |
| 161 | [Let an app register itself to launch at login](desktop/15-launch-at-login.md) | desktop | M |  |
| 162 | [Drag a file out of the app](files/11-drag-files-out.md) | files | M |  |
| 163 | [Preview files in Quick Look](files/12-quick-look.md) | files | M |  |
| 164 | [Add a security chapter that states what grants protect and what they do not](security/05-security-chapter.md) | security | M |  |
| 165 | [Add folder handles: choose a folder, list it and open its children](files/05-folder-handles.md) | files | L | 2 |
| 166 | [Reopen a chosen file after a relaunch with a bookmark](security/07-file-bookmarks.md) | security | M | 2 |
| 167 | [Record opened files in the system's recent documents](desktop/14-recent-documents.md) | desktop | M |  |
| 168 | [Build menu bar apps that have no Dock icon](desktop/10-menu-bar-apps.md) | desktop | M |  |
| 169 | [Show a popover from a status item](desktop/11-status-item-popover.md) | desktop | M |  |
| 170 | [Save changes back to a file the user opened](files/08-save-back-to-opened-file.md) | files | M |  |
| 171 | [Find out what a Mac App Store submission needs from the tool and the host](security/08-mac-app-store.md) | security | M |  |
| 172 | [Write, copy, rename and delete files inside a chosen folder](files/06-folder-writes.md) | files | M |  |
| 173 | [Bookmark a folder so an app can reopen it in a later launch](files/07-folder-bookmarks.md) | files | S |  |

### 6. Workers, network and media

The worker pool's model and the waiting draft come first; clocks, handles, streams, Cmd, TCP and the media devices all wait at the same two calls.

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|
| 174 | [Give a shader's frame the pointer, the appearance and the backing scale](media/10-shader-frame-pointer-appearance.md) | media | S |  |
| 175 | [Replace Bool and Some/None in Audio and Ui.Shader with named tags](media/01-audio-shader-named-tags.md) | media | M | 3 |
| 176 | [Deliver pointer events on a drawing surface](media/06-surface-pointer-events.md) | media | M | 3 |
| 177 | [Stop a job that outgrows its `memory_limit`](workers/13-memory-limit-for-a-job.md) | workers | S |  |
| 178 | [Model the worker pool's placement, cancel and timeout in Quint](workers/01-model-the-worker-pool.md) | workers | M | 4 |
| 179 | [Give HTTP typed failures and a per-request body bound](network/01-http-typed-failures.md) | network | M | 3 |
| 180 | [Let an app list the audio outputs and choose one](media/02-audio-output-devices.md) | media | M | 2 |
| 181 | [Show an image from a file handle or from the app's own pixels](media/05-images-from-files-and-pixels.md) | media | M | 1 |
| 182 | [Report scroll and pinch gestures on a drawing surface](media/07-surface-scroll-and-pinch.md) | media | S | 1 |
| 183 | [Run a surface's shaders when it is paced on demand](media/08-shaders-on-demand.md) | media | M | 1 |
| 184 | [Play local video in a view with AVPlayerLayer](media/11-video-view.md) | media | L |  |
| 185 | [Read system load and the process list with a Telemetry module](media/12-telemetry.md) | media | L |  |
| 186 | [Split Workers.swift so a hosted effect family is one file](host-refactor/18-worker-families.md) | host-refactor | M | 5 |
| 187 | [Send a file as an HTTP body and fetch a response body into a file](network/02-http-file-bodies.md) | network | M | 1 |
| 188 | [Play short sounds over the playback session](media/03-one-shot-sounds.md) | media | S |  |
| 189 | [Let a surface's shaders read textures of the app's own](media/09-shader-textures.md) | media | M |  |
| 190 | [Let a worker job wait without holding a pool slot](workers/03-wait-without-holding-a-pool-slot.md) | workers | L | 12 |
| 191 | [Give HTTP a `NotGranted` tag, header rules and redirects a spec can drive](network/03-http-grant-checks.md) | network | M |  |
| 192 | [Give a job's handles kinds, caps and a close when the job ends](workers/05-handle-kinds-caps-and-close.md) | workers | M | 8 |
| 193 | [Stream updates from a worker task to the page](workers/06-stream-updates-from-a-worker-task.md) | workers | L | 3 |
| 194 | [Stop a worker job that never allocates or calls the host](workers/02-stop-a-job-that-never-yields.md) | workers | M | 1 |
| 195 | [Give a job its clocks and random bytes, pinned in specs](workers/04-job-clocks-and-random-bytes.md) | workers | M | 1 |
| 196 | [Run an HTTP request as one task over a stream of transport events](host-refactor/16-http-request-as-a-task.md) | host-refactor | M |  |
| 197 | [Deliver worker answers in batches and find a pool slot in constant time](workers/15-deliver-answers-in-batches.md) | workers | M |  |
| 198 | [Run other programs from a worker task with `Cmd`](workers/08-run-programs-with-cmd.md) | workers | L | 4 |
| 199 | [Open TCP and TLS connections from a worker job with `Tcp`](network/06-tcp.md) | network | L | 3 |
| 200 | [Query SQLite databases from a worker job with `Sqlite`](network/04-sqlite.md) | network | L | 1 |
| 201 | [Answer clocks, regional settings and a machine identifier with `System`](workers/07-system-facts-on-the-page.md) | workers | M | 1 |
| 202 | [Stream PCM samples from a worker job to the audio output](media/04-pcm-stream-from-job.md) | media | L |  |
| 203 | [Let a worker job read a sound file's decoded samples](media/15-decode-samples-in-a-job.md) | media | M |  |
| 204 | [Preempt a job that computes past its slice](workers/14-preempt-a-job-past-its-slice.md) | workers | L |  |
| 205 | [Send a process or connection between the page and a job](workers/11-send-a-handle-between-page-and-job.md) | workers | M | 5 |
| 206 | [Simulate programs in a spec with process fixtures](workers/09-process-fixtures-in-specs.md) | workers | M | 2 |
| 207 | [Package and sign helper programs and run them with `Cmd.helper`](workers/10-helper-programs.md) | workers | M |  |
| 208 | [Replay TCP connections from fixtures in specs](network/07-tcp-fixtures.md) | network | M | 2 |
| 209 | [Open serial ports from a worker job](media/13-serial-ports.md) | media | L | 1 |
| 210 | [Keep a SQLite database open between jobs](network/05-sqlite-between-jobs.md) | network | S |  |
| 211 | [Run an interactive program in a pseudo-terminal with `Pty`](workers/12-interactive-programs-with-pty.md) | workers | L |  |
| 212 | [Exchange HID reports with a device from a worker job](media/14-hid-devices.md) | media | L |  |
| 213 | [Upgrade a plain connection to TLS with `start_tls!`](network/08-tcp-starttls.md) | network | M |  |
| 214 | [Keep a TCP connection open between jobs](network/09-tcp-between-jobs.md) | network | S |  |

### 7. Visualization and Harbourline

The surface work has no dependency on the ports and can run beside them; the first chart on screen needs both.

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|
| 215 | [Draw text on a drawing surface](pure-roc/04-surface-text.md) | pure-roc | M | 7 |
| 216 | [Port Radix, Evidence, Reports, MarkIds and Geometry](pure-roc/01-pure-data-modules.md) | pure-roc | M | 4 |
| 217 | [Port Format with its locale presets](pure-roc/02-format.md) | pure-roc | M | 4 |
| 218 | [Port the Viz plan model, ChartCore and SVG export](pure-roc/11-viz-plan-chartcore.md) | pure-roc | L | 7 |
| 219 | [Add dashes, joins, caps, even-odd fills and clips to surface marks](pure-roc/05-surface-stroke-fill-clip.md) | pure-roc | M | 2 |
| 220 | [Port the pure half of Forms: checks, masks, numbers, date ranges and undo](pure-roc/19-forms-logic.md) | pure-roc | L | 1 |
| 221 | [Report which mark of a surface the pointer is over](pure-roc/06-surface-mark-picking.md) | pure-roc | M | 4 |
| 222 | [Port the plot, comparison and scorecard planners](pure-roc/12-plot-planners.md) | pure-roc | L | 2 |
| 223 | [Export a drawing surface as a PNG or PDF file](pure-roc/09-surface-export.md) | pure-roc | M | 1 |
| 224 | [Port Diagrams and add the roc-graph-layout package](pure-roc/13-diagrams.md) | pure-roc | L | 1 |
| 225 | [Measure label widths in a worker job](pure-roc/10-measure-labels.md) | pure-roc | S |  |
| 226 | [Reach a surface's pickable marks from the keyboard and VoiceOver](pure-roc/08-surface-marks-keyboard-voiceover.md) | pure-roc | M | 2 |
| 227 | [Compose a surface from layers that each have a view transform](pure-roc/07-surface-layers.md) | pure-roc | L | 1 |
| 228 | [Add Harbourline, the one example that reads data from plots, maps and tables](examples/11-business-dashboard.md) | examples | L |  |
| 229 | [Show a Viz.Plan on a surface with Viz.view](pure-roc/14-viz-view.md) | pure-roc | M | 3 |
| 230 | [Add Canvas for layered, zoomable, pickable drawings in world coordinates](pure-roc/15-canvas.md) | pure-roc | L | 3 |
| 231 | [Port Charts on Canvas](pure-roc/16-charts.md) | pure-roc | L | 1 |
| 232 | [Port GeoMap on Canvas](pure-roc/17-geomap.md) | pure-roc | L |  |
| 233 | [Check that unused visualization modules add nothing to an app](pure-roc/21-visualization-cost.md) | pure-roc | M |  |
| 234 | [Pair a canvas with a data table, and copy or export it](pure-roc/18-canvas-data-table.md) | pure-roc | M |  |
| 235 | [Report the user's number and currency conventions to Format](pure-roc/03-locale-conventions.md) | pure-roc | S | 1 |
| 236 | [Build Forms fields, masked input and wizards on AppKit controls](pure-roc/20-forms-fields.md) | pure-roc | L |  |
