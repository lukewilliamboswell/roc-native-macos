# Plans

This directory holds the plan for the work that lands on the `integration` branch: one file a change, grouped by area, each written as the issue it would be (what a person can do after it, the proposed API, the host work, modelling, tests, documentation, examples, open questions). The front matter of each file names what it depends on by title. `spike/` holds the reports of spikes the plans rest on.

Each plan has a "Performance" section, and its acceptance depends on it. The section says what can grow, what to record with the observatory and what the change should cost. The method, and what counts as efficient enough, is [Show that it is efficient](../docs/conventions.adoc#show-that-it-is-efficient). A new plan has this section from the start.

A plan is deleted in the change that implements it, and its row leaves the table below. When the work is done this directory is gone.

Where a plan names a chapter of the manual and [the manual's map](../docs/conventions.adoc#add-to-the-manual) puts that section elsewhere, the map is right: a plan was written against the tree of its day, and whoever implements it writes the section at its row in the map.

## The order

137 plans: 30 small, 69 medium, 38 large. A plan appears after everything it depends on. Within a milestone, plans are listed in the order their dependencies allow, and the ones that unblock the most come first.

Workers and streaming come first, ahead of the milestones below, so that
interface work and services are written once, on the finished pattern:

1. The way to SQLite, because Contacts works on its whole book on the UI
   thread until it is done: `network/04`, and `network/05`, which moves
   Contacts.
2. The rest of the pool, and streams and fairness: `workers/06`,
   `15`, `04`, `14`, and asking a prepared state by handle, `workers/16`.
3. The other services that prove them: `network/06` (TCP) and `workers/08`
   (`Cmd`).

`workers/17`, updating a prepared state, comes just before long texts
(`ui/text-edits`), which are the first to need it.

New work on views and other features waits for the first two groups. Two fixes
go before all of them. `media/16` breaks the rule that the main thread never
waits. `collections/16` comes first of all, because a list can start a range at
a row that the app no longer has selected.

A capture counts work under a name that says what one unit is, and never where
the code is. The names are one enumeration, `WorkOp`, and
[Count a new kind of native work](../docs/extending.adoc#count-native-work)
says how to add one. A plan that adds a service or a view adds these:

| `op` | Where it is counted | Added by |
|---|---|---|
| `entry-scan`, `entry-stat` | `request_work` | "Add folder handles: choose a folder, list it and open its children" |
| `database-step`, `database-prepare`, `database-row` | `request_work` | "Query SQLite databases from a worker job with `Sqlite`" |
| `request-bytes` | `request_work`: the bytes of the request as the page sent it | "Ask a prepared state by handle, without encoding its input again" |
| the work of a program a job runs | `request_work` | "Run other programs from a worker task with `Cmd`" |
| `menu-item-build`, `status-item-write` | `sync_work` | the menu and status item plans |
| `pasteboard-read`, `drop-validate` | `idle_work` in a drag or a menu, `request_work` for an ask | the pasteboard, paste and drag plans |
| `print-page`, `image-decode`, `png-encode` | `request_work` | the print, dock tile and pasteboard plans |
| `pcm-wait`, `pcm-frames`, `pcm-silent-frames`, `hid-report`, `hid-report-drop`, `process-read`, `counter-read` | `request_work` | the sound, HID and telemetry plans |
| `mark-decode`, `mark-draw` | `sync_work` for the page's own marks, `request_work` and `idle_work` for a drawing from a job | "Send a surface only the marks that changed" and "Build a large drawing in a worker job", whose index is in "Find, highlight and hide the marks of a large drawing" |
| `surface-draw`, `text-layout`, `dash-run`, `layer-draw`, `picture-bytes` | `idle_work`, by window | the drawing surface plans |
| `pick-test` | `idle_work`: outlines tested for the pointer | "Report which mark of a surface the pointer is over" |
| `a11y-element` | `sync_work`: accessibility elements created | "Reach a surface's pickable marks from the keyboard and VoiceOver" |
| `export-pixels`, `label-measure` | `request_work` | the export and label width plans |
| `access-start`, `access-stop` | `request_work` when a request does it, `idle_work` otherwise | "Let an app opt in to the App Sandbox" |
| `bookmark-write`, `bookmark-write-bytes` | `request_work` | "Reopen a chosen file after a relaunch with a bookmark" |
| `shader-compile`, `texture-upload`, `texture-upload-bytes` | `idle_work` | "Let a surface's shaders read textures of the app's own" |

| Milestone | Plans | S | M | L |
|---|---|---|---|---|
| 1. Ground: toolchain, gate, tests, manual | 0 | 0 | 0 | 0 |
| 2. Organise the host | 0 | 0 | 0 | 0 |
| 3. Engine 0.10.0, grants, observatory | 8 | 2 | 4 | 2 |
| 4. Apps and native UI | 21 | 6 | 8 | 7 |
| 5. Files, desktop and security | 34 | 7 | 23 | 4 |
| 6. Workers, network and media | 43 | 8 | 21 | 14 |
| 7. Visualization and Harbourline | 32 | 7 | 13 | 12 |

### 1. Ground: toolchain, gate, tests, manual

Organise the manual so every later issue writes to the chapters it creates. The three test issues (roc-star suites, host unit tests, Quint models) are what almost every other issue depends on.

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|

### 2. Organise the host

The host's settings, dispatch seam, AppKit-free core and Swift 6 mode land before the engine upgrade rewrites the same code. The Zig worker runtime builds beside them and is used by nothing until milestone 6.

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|

### 3. Engine 0.10.0, grants, observatory

The engine upgrade is the one large change everything after it assumes. Grants and the capture recorder follow it directly.

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|
| 275 | [Keep a selection by row, so it survives a search and stays cheap](collections/16-selection-ranges.md) | collections | L | 2 |
| 283 | [Charge the app for the time its own threads and waits take](observatory/19-charge-the-app-for-its-own-threads.md) | observatory | M |  |
| 52 | [Adopt roc-automation's shared nightly workflow and show its badges](foundation/09-shared-nightly.md) | foundation | S | 1 |
| 59 | [Take an author's first steps in the nightly suite with the release's tool](foundation/10-first-steps-in-suite.md) | foundation | S |  |
| 61 | [Replay recorded command streams in the host's tests, and mutate them](tooling/06-replay-and-mutate-command-streams.md) | tooling | M |  |
| 241 | [Make a write reach only what reads it](foundation/13-reach-only-the-readers.md) | foundation | M | 1 |
| 242 | [Give each new view a fixed, small cost](foundation/15-cost-of-a-new-view.md) | foundation | L | 1 |
| 271 | [Show new code when it is saved, and release the state of the old code](tooling/07-remount-when-the-code-changes.md) | tooling | M |  |

### 4. Apps and native UI

Split the list's row model first, then give each element kind one file, so every new control lands in one place. The nine apps are polished here as their controls arrive, and AppKit Gallery closes the milestone by showcasing every native control together.

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|
| 278 | [Keep the page and the selection of a paged list in one platform helper](collections/18-ask-a-worker-for-a-page.md) | collections | M |  |
| 276 | [Keep AppKit's selection when a list changes length](collections/17-selection-across-a-reload.md) | collections | M |  |
| 285 | [Select everything without a list of its rows](collections/19-select-everything-without-a-list.md) | collections | L |  |
| 243 | [Lay out only what one change moves](foundation/14-lay-out-only-what-changed.md) | foundation | L | 2 |
| 250 | [Open and close a panel of 200 views within its target](foundation/16-open-and-close-a-panel.md) | foundation | L |  |
| 284 | [Show the first window of an app within its target](foundation/20-show-the-first-window-within-its-target.md) | foundation | M |  |
| 277 | [Run the same host code in a spec as for a person](foundation/19-test-what-you-fly.md) | foundation | L |  |
| 244 | [Bench a paged list at a million records, a canvas and coalesced effects](collections/14-bench-a-million-records.md) | collections | S |  |
| 251 | [Order the windows of one turn as a group](foundation/18-order-windows-as-a-group.md) | foundation | S |  |
| 272 | [Let the choices, ranges and hints of a control change while it is shown](ui/live-choices-and-ranges.md) | ui | M |  |
| 273 | [Find why a row's cells leave the table, and stop reloading the list to edit](collections/15-keep-a-rows-cells-attached.md) | collections | S |  |
| 104 | [Draw a hand-ordered table in a windowed list](collections/08-ordered-list.md) | collections | S | 2 |
| 108 | [Audit every builder with VoiceOver and the keyboard, and record a baseline](accessibility/03-voiceover-keyboard-audit.md) | accessibility | M |  |
| 123 | [Drag rows to reorder a list and to move them between lists](collections/09-drag-rows.md) | collections | L | 1 |
| 132 | [Add context menus and pull-down menu buttons](menus/04-context-menus-and-menu-buttons.md) | menus | M | 1 |
| 133 | [Let an app answer Undo, Copy and other Edit commands outside text](menus/07-edit-commands.md) | menus | M | 1 |
| 134 | [Add a sidebar and an inspector to the window](collections/12-sidebar-inspector.md) | collections | L | 2 |
| 135 | [Add a search field to the toolbar](menus/06-toolbar-search.md) | menus | S | 2 |
| 136 | [Move each element kind's dump and spec steps beside its view](host-refactor/14-kind-dump-and-spec.md) | host-refactor | M |  |
| 137 | [Let an app's windows merge into tabs](windows/09-window-tabs.md) | windows | S |  |
| 139 | [Add AppKit Gallery, a macOS design system showing every native control](examples/13-design-system.md) | examples | L |  |

### 5. Files, desktop and security

Files before desktop: the pasteboard and drag issues use the file types the files issues add.

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|
| 140 | [Add accepted file types and a selection mode to `Ui.file_button`](files/02-file-button-types-and-selection.md) | files | S | 3 |
| 142 | [Accept promised files on a drop zone](files/09-promised-files-on-drop.md) | files | S |  |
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
| 156 | [Hide a window without closing it, and show it again](desktop/09-window-visibility.md) | desktop | M | 2 |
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
| 282 | [Check held files, their readers and their descriptors with a model](files/16-check-held-files-with-a-model.md) | files | M |  |
| 261 | [Read a file's contents in jobs only](files/15-read-contents-in-jobs.md) | files | M | 1 |
| 170 | [Save changes back to a file the user opened](files/08-save-back-to-opened-file.md) | files | M |  |
| 171 | [Find out what a Mac App Store submission needs from the tool and the host](security/08-mac-app-store.md) | security | M |  |
| 172 | [Write, copy, rename and delete files inside a chosen folder](files/06-folder-writes.md) | files | M |  |
| 173 | [Bookmark a folder so an app can reopen it in a later launch](files/07-folder-bookmarks.md) | files | S |  |

### 6. Workers, network and media

The waiting draft comes first; clocks, handles, streams, Cmd, TCP and the media devices all wait at the same two calls.

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|
| 174 | [Give a shader's frame the pointer, the appearance and the backing scale](media/10-shader-frame-pointer-appearance.md) | media | S |  |
| 175 | [Replace Bool and Some/None in Audio and Ui.Shader with named tags](media/01-audio-shader-named-tags.md) | media | M | 3 |
| 176 | [Deliver pointer events on a drawing surface](media/06-surface-pointer-events.md) | media | M | 3 |
| 179 | [Answer an HTTP request with a file, and give its failures types](network/01-http-typed-failures.md) | network | L | 3 |
| 180 | [Let an app list the audio outputs and choose one](media/02-audio-output-devices.md) | media | M | 2 |
| 181 | [Show an image from a file handle or from the app's own pixels](media/05-images-from-files-and-pixels.md) | media | M | 1 |
| 182 | [Report scroll and pinch gestures on a drawing surface](media/07-surface-scroll-and-pinch.md) | media | S | 1 |
| 183 | [Run a surface's shaders when it is paced on demand](media/08-shaders-on-demand.md) | media | M | 1 |
| 184 | [Play local video in a view with AVPlayerLayer](media/11-video-view.md) | media | L |  |
| 185 | [Read system load and the process list with a Telemetry module](media/12-telemetry.md) | media | L |  |
| 187 | [Send a file as an HTTP request body](network/02-http-file-bodies.md) | network | S | 1 |
| 188 | [Play short sounds over the playback session](media/03-one-shot-sounds.md) | media | S |  |
| 189 | [Let a surface's shaders read textures of the app's own](media/09-shader-textures.md) | media | M |  |
| 237 | [Ask a prepared state by handle, without encoding its input again](workers/16-ask-a-prepared-state-by-handle.md) | workers | M | 2 |
| 246 | [Gather answers in proportion to their number](workers/18-gather-answers-in-proportion.md) | workers | S |  |
| 191 | [Give HTTP a `NotGranted` tag, header rules and redirects a spec can drive](network/03-http-grant-checks.md) | network | M |  |
| 200 | [Query SQLite databases from a worker job with `Sqlite`](network/04-sqlite.md) | network | L | 1 |
| 210 | [Keep a SQLite database open between jobs](network/05-sqlite-between-jobs.md) | network | M | 1 |
| 193 | [Stream updates from a worker task to the page](workers/06-stream-updates-from-a-worker-task.md) | workers | L | 6 |
| 195 | [Give a job its clocks and random bytes, pinned in specs](workers/04-job-clocks-and-random-bytes.md) | workers | M | 1 |
| 196 | [Run an HTTP request as one task over a stream of transport events](host-refactor/16-http-request-as-a-task.md) | host-refactor | M |  |
| 197 | [Deliver worker answers in batches](workers/15-deliver-answers-in-batches.md) | workers | M | 1 |
| 281 | [Take a drop of thousands of files cheaply](files/17-take-a-large-drop-cheaply.md) | files | M |  |
| 198 | [Run other programs from a worker task with `Cmd`](workers/08-run-programs-with-cmd.md) | workers | L | 3 |
| 199 | [Open TCP and TLS connections from a worker job with `Tcp`](network/06-tcp.md) | network | L | 3 |
| 201 | [Answer clocks, regional settings and a machine identifier with `System`](workers/07-system-facts-on-the-page.md) | workers | M | 1 |
| 202 | [Stream PCM samples from a worker job to the audio output](media/04-pcm-stream-from-job.md) | media | L |  |
| 203 | [Let a worker job read a sound file's decoded samples](media/15-decode-samples-in-a-job.md) | media | M |  |
| 204 | [Preempt a job that computes past its slice](workers/14-preempt-a-job-past-its-slice.md) | workers | L |  |
| 206 | [Simulate programs in a spec with process fixtures](workers/09-process-fixtures-in-specs.md) | workers | M | 2 |
| 207 | [Package and sign helper programs and run them with `Cmd.helper`](workers/10-helper-programs.md) | workers | M |  |
| 208 | [Replay TCP connections from fixtures in specs](network/07-tcp-fixtures.md) | network | M | 2 |
| 209 | [Open serial ports from a worker job](media/13-serial-ports.md) | media | L | 1 |
| 211 | [Run an interactive program in a pseudo-terminal with `Pty`](workers/12-interactive-programs-with-pty.md) | workers | L |  |
| 212 | [Exchange HID reports with a device from a worker job](media/14-hid-devices.md) | media | L |  |
| 213 | [Upgrade a plain connection to TLS with `start_tls!`](network/08-tcp-starttls.md) | network | M |  |
| 214 | [Keep a TCP connection open between jobs](network/09-tcp-between-jobs.md) | network | S |  |
| 240 | [Update a prepared state without preparing it again](workers/17-update-a-prepared-state.md) | workers | L | 1 |
| 138 | [Give Contacts its window: a sidebar, a toolbar, a sheet and a status bar](examples/12-contacts-window.md) | examples | M |  |
| 238 | [Send only what changed when a person types](ui/text-edits.md) | ui | L | 1 |
| 239 | [Send only the tag that changed](foundation/11-send-only-changed-tags.md) | foundation | S |  |
| 249 | [Make outline items only for what is in sight](collections/15-make-outline-items-in-sight.md) | collections | M |  |

### 7. Visualization and Harbourline

The surface work has no dependency on the ports and can run beside them; the first chart on screen needs both.

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|
| 247 | [Send a surface only the marks that changed](pure-roc/22-send-only-the-marks-that-changed.md) | pure-roc | M | 1 |
| 215 | [Draw text on a drawing surface](pure-roc/04-surface-text.md) | pure-roc | M | 7 |
| 216 | [Port Radix, Evidence, Reports, MarkIds and Geometry](pure-roc/01-pure-data-modules.md) | pure-roc | M | 4 |
| 217 | [Port Format with its locale presets](pure-roc/02-format.md) | pure-roc | M | 4 |
| 218 | [Port the Viz plan model, ChartCore and SVG export](pure-roc/11-viz-plan-chartcore.md) | pure-roc | L | 7 |
| 219 | [Add dashes, joins, caps, even-odd fills and clips to surface marks](pure-roc/05-surface-stroke-fill-clip.md) | pure-roc | M | 2 |
| 220 | [Port the pure half of Forms: checks, masks, numbers, date ranges and undo](pure-roc/19-forms-logic.md) | pure-roc | L | 5 |
| 221 | [Report which mark of a surface the pointer is over](pure-roc/06-surface-mark-picking.md) | pure-roc | M | 5 |
| 222 | [Port the plot, comparison and scorecard planners](pure-roc/12-plot-planners.md) | pure-roc | L | 1 |
| 223 | [Export a drawing surface as a PNG or PDF file](pure-roc/09-surface-export.md) | pure-roc | M | 1 |
| 224 | [Port Diagrams and add the roc-graph-layout package](pure-roc/13-diagrams.md) | pure-roc | L | 1 |
| 225 | [Measure label widths in a worker job](pure-roc/10-measure-labels.md) | pure-roc | S | 1 |
| 226 | [Reach a surface's pickable marks from the keyboard and VoiceOver](pure-roc/08-surface-marks-keyboard-voiceover.md) | pure-roc | M | 3 |
| 227 | [Compose a surface from layers that each have a view transform](pure-roc/07-surface-layers.md) | pure-roc | L | 3 |
| 228 | [Add Harbourline, the one example that reads data from plots, maps and tables](examples/11-business-dashboard.md) | examples | L |  |
| 262 | [Build a large drawing in a worker job](pure-roc/23-drawings-from-a-job.md) | pure-roc | L | 1 |
| 263 | [Find, highlight and hide the marks of a large drawing](pure-roc/24-find-marks-in-a-drawing.md) | pure-roc | M | 2 |
| 229 | [Show a Viz.Plan on a surface with Viz.view](pure-roc/14-viz-view.md) | pure-roc | L | 4 |
| 230 | [Add Canvas for layered, zoomable, pickable drawings in world coordinates](pure-roc/15-canvas.md) | pure-roc | L | 3 |
| 231 | [Declare bar and line charts with Charts.chart](pure-roc/16-charts.md) | pure-roc | L | 2 |
| 264 | [Add the other charts and the micro charts to Charts](pure-roc/25-more-charts.md) | pure-roc | L |  |
| 232 | [Show a thematic map with GeoMap](pure-roc/17-geomap.md) | pure-roc | L |  |
| 233 | [Check that unused visualization modules add nothing to an app](pure-roc/21-visualization-cost.md) | pure-roc | M |  |
| 234 | [Pair a canvas with a data table, and copy or export it](pure-roc/18-canvas-data-table.md) | pure-roc | M |  |
| 235 | [Report the user's number and currency conventions to Format](pure-roc/03-locale-conventions.md) | pure-roc | S | 1 |
| 236 | [Label a form's fields, show their messages and guard unsaved work](pure-roc/20-forms-fields.md) | pure-roc | M | 1 |
| 265 | [Add a number field to Forms](pure-roc/26-forms-number-field.md) | pure-roc | S |  |
| 266 | [Add a masked text field to Forms](pure-roc/27-forms-masked-text-field.md) | pure-roc | S |  |
| 267 | [Add date range and date and time fields to Forms](pure-roc/28-forms-date-fields.md) | pure-roc | S |  |
| 268 | [Offer matches as a person types with Forms.suggestions](pure-roc/29-forms-suggestions.md) | pure-roc | M |  |
| 269 | [Add a token field to Forms](pure-roc/30-forms-token-field.md) | pure-roc | S |  |
| 270 | [Lead a person through steps with Forms.wizard](pure-roc/31-forms-wizard.md) | pure-roc | S |  |
