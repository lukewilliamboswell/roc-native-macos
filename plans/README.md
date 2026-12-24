# Plans

This directory holds the plan for the work that lands on the `integration` branch: one file a change, grouped by area, each written as the issue it would be (what a person can do after it, the proposed API, the host work, modelling, tests, documentation, examples, open questions). The front matter of each file names what it depends on by title. `spike/` holds the reports of spikes the plans rest on.

Each plan has a "Performance" section, and its acceptance depends on it. The section says what can grow, what to record with the observatory and what the change should cost. The method, and what counts as efficient enough, is [Show that it is efficient](../docs/conventions.adoc#show-that-it-is-efficient). A new plan has this section from the start.

A new plan has to earn its place. It is one of these:

1. a capability that is missing and that a user would notice
2. a wrong result, a crash or lost data
3. a freeze, or work that grows faster than the data

Nothing else becomes a plan: no saving of a constant factor, no refactor for its own sake, and no recording or check for a failure that nobody has seen. Drop such an idea, or file it as a low-priority issue. The same bar holds for work in roc-signals.

A plan is done when its capability works, its work grows in proportion and it meets its targets, not when everything beside it is spotless. Progress is counted in capabilities finished and plans deleted.

A plan is deleted in the change that implements it, and its row leaves the table below. When the work is done this directory is gone.

Where a plan names a chapter of the manual and [the manual's map](../docs/conventions.adoc#add-to-the-manual) puts that section elsewhere, the map is right: a plan was written against the tree of its day, and whoever implements it writes the section at its row in the map.

## The order

53 plans: 14 small, 23 medium, 16 large. A plan appears after everything it depends on. Within a milestone, plans are listed in the order their dependencies allow, and the ones that unblock the most come first.

The order is a gate. Finish what is at the front end to end, and delete its plan, before you open anything further down. Keep few branches open at a time, and remove a worktree as soon as its work has landed or is dropped.

The milestones come in their order. The ninth is not in it: each group there waits until the user wants it.

A capture counts work under a name that says what one unit is, and never where
the code is. The names are one enumeration, `WorkOp`, and
[Count a new kind of native work](../docs/extending.adoc#count-native-work)
says how to add one. A plan that adds a service or a view adds these:

| `op` | Where it is counted | Added by |
|---|---|---|
| `drop-validate` | `idle_work` in a drag | the drag plans |
| `image-decode`, `png-encode` | `request_work` | the dock tile and pasteboard plans |
| `pcm-wait`, `pcm-frames`, `pcm-silent-frames`, `hid-report`, `hid-report-drop`, `process-read`, `counter-read` | `request_work` | the sound, HID and telemetry plans |
| `mark-decode` | `sync_work` for the page's own marks, `request_work` for a drawing from a job. `mark-draw`, in `idle_work`, is there already | "Compose a surface from layers that each have a view transform" and "Build a large drawing in a worker job", whose index is in "Find, highlight and hide the marks of a large drawing" |
| `surface-draw`, `text-layout`, `dash-run`, `layer-draw`, `picture-bytes` | `idle_work`, by window | the drawing surface plans |
| `pick-test` | `idle_work`: outlines tested for the pointer | "Reach a surface's pickable marks from the keyboard and VoiceOver" |
| `a11y-element` | `sync_work`: accessibility elements created | "Reach a surface's pickable marks from the keyboard and VoiceOver" |
| `export-pixels`, `label-measure` | `request_work` | the export and label width plans |
| `bookmark-write`, `bookmark-write-bytes` | `request_work` | "Reopen a chosen file after a relaunch with a bookmark" |
| `shader-compile`, `texture-upload`, `texture-upload-bytes` | `idle_work` | "Let a surface's shaders read textures of the app's own" |

| Milestone | Plans | S | M | L |
|---|---|---|---|---|
| 1. Ground: toolchain, gate, tests, manual | 0 | 0 | 0 | 0 |
| 2. Organise the host | 0 | 0 | 0 | 0 |
| 3. The front of the lists | 0 | 0 | 0 | 0 |
| 4. Apps and native UI | 1 | 0 | 1 | 0 |
| 5. Files, desktop and security | 5 | 3 | 2 | 0 |
| 6. Windows from a list | 0 | 0 | 0 | 0 |
| 7. A first chart | 1 | 0 | 1 | 0 |
| 8. Before a release | 0 | 0 | 0 | 0 |
| 9. If the user wants them | 46 | 11 | 19 | 16 |

### 1. Ground: toolchain, gate, tests, manual

Organise the manual so every later issue writes to the chapters it creates. The three test issues (roc-star suites, host unit tests, Quint models) are what almost every other issue depends on.

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|

### 2. Organise the host

The host's settings, dispatch seam, AppKit-free core and Swift 6 mode land before the engine upgrade rewrites the same code. The Zig worker runtime builds beside them and is used by nothing until milestone 6.

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|

### 3. The front of the lists

A paged list counts every click and key press, and its app keeps the selection in a `RowSet`.

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|

### 4. Apps and native UI

The native controls come first, and the work inside the lists comes after them. The audit closes the milestone, because it goes through every native control.

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|
| 108 | [Audit every builder with VoiceOver and the keyboard, and record a baseline](accessibility/03-voiceover-keyboard-audit.md) | accessibility | M |  |

### 5. Files, desktop and security

What is left of files, printing, the sandbox and the login item. Music, which we ship, loses the person's songs at each quit, so its bookmarks are here too.

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|
| 155 | [Let an app opt in to the App Sandbox](security/06-app-sandbox.md) | security | S | 2 |
| 142 | [Take many promised files without a freeze](files/09-many-promised-files.md) | files | S |  |
| 150 | [Print a document from the app](desktop/12-print-a-document.md) | desktop | S |  |
| 161 | [Let an app register itself to launch at login](desktop/15-launch-at-login.md) | desktop | M |  |
| 166 | [Reopen a chosen file after a relaunch with a bookmark](security/07-file-bookmarks.md) | security | M | 2 |

### 6. Windows from a list

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|

### 7. A first chart

`Charts` draws bars and lines. What is left is the value under the pointer.

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|
| 304 | [Show the value under the pointer in a chart](pure-roc/32-charts.md) | pure-roc | M | 1 |

### 8. Before a release

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|

### 9. If the user wants them

Nothing here starts without the user's yes. Nothing before this milestone waits for a plan in it, and no app here needs one today. Each group says what a person would gain and which app would need it. A yes names the app, and only the plans which that app needs move up.

**Special charts.** An app could show plots from a plan, diagrams, maps and a canvas to zoom and brush. A tool for exploring data would need them, and so would Harbourline, the example that shows them. `Charts` draws bars and lines without any of it.

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|
| 216 | [Port Radix, Evidence, Reports, MarkIds and Geometry](pure-roc/01-pure-data-modules.md) | pure-roc | M | 2 |
| 219 | [Add dashes, joins, caps, even-odd fills and clips to surface marks](pure-roc/05-surface-stroke-fill-clip.md) | pure-roc | M | 2 |
| 227 | [Compose a surface from layers that each have a view transform](pure-roc/07-surface-layers.md) | pure-roc | L | 4 |
| 226 | [Reach a surface's pickable marks from the keyboard and VoiceOver](pure-roc/08-surface-marks-keyboard-voiceover.md) | pure-roc | M | 3 |
| 262 | [Build a large drawing in a worker job](pure-roc/23-drawings-from-a-job.md) | pure-roc | L | 1 |
| 263 | [Find, highlight and hide the marks of a large drawing](pure-roc/24-find-marks-in-a-drawing.md) | pure-roc | M | 2 |
| 229 | [Show a Viz.Plan on a surface with Viz.view](pure-roc/14-viz-view.md) | pure-roc | L | 6 |
| 222 | [Port the plot, comparison and scorecard planners](pure-roc/12-plot-planners.md) | pure-roc | L | 1 |
| 224 | [Port Diagrams and add the roc-graph-layout package](pure-roc/13-diagrams.md) | pure-roc | L | 1 |
| 223 | [Export a drawing surface as a PNG or PDF file](pure-roc/09-surface-export.md) | pure-roc | M | 1 |
| 225 | [Measure label widths in a worker job](pure-roc/10-measure-labels.md) | pure-roc | S | 1 |
| 230 | [Add Canvas for layered, zoomable, pickable drawings in world coordinates](pure-roc/15-canvas.md) | pure-roc | L | 3 |
| 264 | [Add the other charts and the micro charts to Charts](pure-roc/25-more-charts.md) | pure-roc | L |  |
| 232 | [Show a thematic map with GeoMap](pure-roc/17-geomap.md) | pure-roc | L |  |
| 234 | [Pair a canvas with a data table, and copy or export it](pure-roc/18-canvas-data-table.md) | pure-roc | M |  |
| 228 | [Add Harbourline, the one example that reads data from plots, maps and tables](examples/11-business-dashboard.md) | examples | L |  |

**Media and devices.** An app could play video, choose the sound output, make or measure sound, give shaders pictures and the pointer, show what keeps the Mac busy, and talk to serial and HID devices. A video player, a synth, a system monitor or a tool for hardware would need them. The first question for the video is whether Quick Look is enough.

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|
| 174 | [Give a shader's frame the pointer, the appearance and the backing scale](media/10-shader-frame-pointer-appearance.md) | media | S |  |
| 180 | [Let an app list the audio outputs and choose one](media/02-audio-output-devices.md) | media | M | 1 |
| 184 | [Show a video in a view](media/11-video-view.md) | media | M |  |
| 189 | [Let a surface's shaders read textures of the app's own](media/09-shader-textures.md) | media | M |  |
| 209 | [Open serial ports from a worker job](media/13-serial-ports.md) | media | L | 1 |
| 212 | [Exchange HID reports with a device from a worker job](media/14-hid-devices.md) | media | L |  |
| 185 | [Read system load and the process list with a Telemetry module](media/12-telemetry.md) | media | L |  |
| 202 | [Stream PCM samples from a worker job to the audio output](media/04-pcm-stream-from-job.md) | media | L |  |
| 203 | [Let a worker job read a sound file's decoded samples](media/15-decode-samples-in-a-job.md) | media | M |  |

**Network and programs.** An app could keep a connection open, switch it to TLS midway, ship helper programs, run one that needs a terminal, tie a licence to the Mac, and test all that without a server or a real program. A mail or chat client, a terminal or an app that is sold would need them.

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|
| 214 | [Keep a TCP connection open between jobs](network/09-tcp-between-jobs.md) | network | S | 1 |
| 206 | [Simulate programs in a spec with process fixtures](workers/09-process-fixtures-in-specs.md) | workers | M | 2 |
| 207 | [Package and sign helper programs and run them with `Cmd.helper`](workers/10-helper-programs.md) | workers | M |  |
| 208 | [Replay TCP connections from fixtures in specs](network/07-tcp-fixtures.md) | network | M | 1 |
| 211 | [Run an interactive program in a pseudo-terminal with `Pty`](workers/12-interactive-programs-with-pty.md) | workers | L |  |
| 213 | [Upgrade a plain connection to TLS with `start_tls!`](network/08-tcp-starttls.md) | network | M |  |
| 298 | [Read and write one TCP connection from two jobs](network/10-tcp-halves.md) | network | S |  |
| 201 | [Give an app a stable identifier of the Mac](workers/07-machine-identifier.md) | workers | S |  |

**Forms.** A person would get masked fields, date ranges, ranked matches, tokens without repeats and forms in steps. An app that takes in a lot of data would need them. The forms of Contacts and To-Do do without.

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|
| 220 | [Port the pure half of Forms: checks, masks, date ranges and undo](pure-roc/19-forms-logic.md) | pure-roc | L | 4 |
| 266 | [Add a masked text field to Forms](pure-roc/27-forms-masked-text-field.md) | pure-roc | S |  |
| 267 | [Add date range and date and time fields to Forms](pure-roc/28-forms-date-fields.md) | pure-roc | S |  |
| 268 | [Offer matches as a person types with Forms.suggestions](pure-roc/29-forms-suggestions.md) | pure-roc | M |  |
| 269 | [Add a token field to Forms](pure-roc/30-forms-token-field.md) | pure-roc | S |  |
| 270 | [Lead a person through steps with Forms.wizard](pure-roc/31-forms-wizard.md) | pure-roc | S |  |

**Documents and the App Store.** A person could go back to a folder after a relaunch, find an opened file in the system's recent documents, save into the file that they opened, and get the app from the App Store. An editor for documents would need them, and an app for the store.

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|
| 167 | [Record opened files in the system's recent documents](desktop/14-recent-documents.md) | desktop | M |  |
| 170 | [Save changes back to a file the user opened](files/08-save-back-to-opened-file.md) | files | M |  |
| 171 | [Find out what a Mac App Store submission needs from the tool and the host](security/08-mac-app-store.md) | security | M |  |
| 172 | [Write, rename and delete files inside a chosen folder](files/06-folder-writes.md) | files | M |  |
| 173 | [Bookmark a folder so an app can reopen it in a later launch](files/07-folder-bookmarks.md) | files | S |  |
| 240 | [Update a prepared state without preparing it again](workers/17-update-a-prepared-state.md) | workers | L |  |

**The shared dashboard.** A person who reads the README would see from a badge, and on roc-automation's dashboard beside its other Roc projects, whether the latest release works on the latest Roc nightly. No app needs it, and no release. The nightly run would lose most of an author's first steps with the tool. It needs a push, a published release and a change in roc-automation, and the badge stays red while the engine fails on the nightly (roc-signals#333).

| # | Plan | Area | Size | Unblocks |
|---|---|---|---|---|
| 52 | [Join roc-automation's shared nightly workflow and its dashboard](foundation/09-shared-nightly.md) | foundation | S |  |
