---
title: Organise the manual into one chapter per purpose and check it in the gate
area: foundation
kind: docs
size: L
depends_on: ["Gate the platform on Roc 0.1.0 and keep the nightly run as a report"]
needs_roc_signals_release: no
touches: [docs/index.adoc, docs/apps.adoc (removed), docs/ui.adoc, docs/architecture.adoc, docs/contributing.adoc, 18 new chapters under docs/, README.md, CONTRIBUTING.md, AGENTS.md, scripts/check_all.roc, scripts/src/Manual.roc (new), scripts/src/Repo.roc, cli/MacOS.roc, scripts/src/Build.roc, cli/Bundle.roc, examples/counter, examples/starter]
---

An app author who wants to do one thing finds one chapter about that kind of task, and a contributor who adds a section knows which chapter takes it. Today the manual is four chapters and 4,322 lines (`docs/index.adoc:19-25`). `docs/apps.adoc` holds a tutorial ("Get started", `:10`), a reference table ("The tool's commands", `:188`), the whole spec grammar (`:615-1041`) and three guides ("Hot reloading" `:499`, "Test an app" `:553`, "Ship your app" `:1108`) in 1,301 lines. roc-automation's guidance, which this repository follows, gives a page one purpose and says to split a page once its sections serve different readers or goals (`roc-automation/docs/documentation.adoc`, "Give each page one purpose"). Nearly all of the roadmap's 235 drafts add to the manual: 137 write to the `Ui` reference and 116 to the spec grammar. This issue sets the shape of the whole manual, moves today's text into it in one change, and adds a gate stage that keeps the shape.

Nothing about the old layout is kept. `docs/apps.adoc` is deleted, no page stands in for it, and every link in the tree changes in the same commit.

## The chapter map

A chapter is one file directly under `docs/`, with one form and one audience. The four forms are the guidance's: a tutorial, a how-to guide, a reference, an explanation. The three audiences are an app author, a contributor who changes the platform from a checkout, and the maintainer who releases it. `docs/index.adoc` includes the chapters in the order of this table, which is the guidance's order: first use, everyday tasks, reference, then contributing and maintenance (`roc-automation/docs/documentation.adoc`, "One manual, several audiences").

The map has 37 chapters. The last column says whether a chapter has text today. This issue creates the 21 that do, 18 of them new files.

| # | File | Title | Form | Audience | Holds | Text today |
|---|---|---|---|---|---|---|
| 1 | `docs/get-started.adoc` | Get started | tutorial | author | from nothing to a running app made by `init`, changed and tested | yes |
| 2 | `docs/first-app.adoc` | Write an app | tutorial | author | a first app in one module, the counter | yes |
| 3 | `docs/develop.adoc` | Build and run while you work | how-to | author | reloading, build profiles and variants, packages, common mistakes | yes |
| 4 | `docs/windows.adoc` | Lay out windows, sheets and panes | how-to | author | a window's size, panes, sheets, alerts, popovers, full screen | no |
| 5 | `docs/lists.adoc` | Show lists, tables and trees | how-to | author | rows: showing, sorting, selecting, ordering, editing, filtering | no |
| 6 | `docs/controls.adoc` | Use controls and build forms | how-to | author | one control for one kind of value, and forms that check input | no |
| 7 | `docs/commands.adoc` | Give an app commands, menus and toolbars | how-to | author | commands and where they appear | no |
| 8 | `docs/files.adoc` | Work with files and folders | how-to | author | assets, files the user gives, saving, folders, exports | yes |
| 9 | `docs/connections.adoc` | Connect to servers, databases and devices | how-to | author | HTTP, TCP, SQLite, serial and HID: what an app opens and talks to | no |
| 10 | `docs/background.adoc` | Run timers, workers and other programs | how-to | author | work that runs beside the window | no |
| 11 | `docs/media.adoc` | Draw, play sound and show video | how-to | author | pictures, surfaces, shaders, sound, video | no |
| 12 | `docs/visualize.adoc` | Show data in plots, charts, maps and tables | how-to | author | the visualization modules, against Harbourline | no |
| 13 | `docs/desktop.adoc` | Work with the desktop | how-to | author | the system around the app: pasteboard, Finder, notifications, the menu bar, the Dock, printing, the Mac's load | no |
| 14 | `docs/accessibility.adoc` | Make an app accessible | how-to | author | names, keyboard, focus, announcements, the user's settings | no |
| 15 | `docs/grants.adoc` | Declare what an app may do | how-to | author | selecting grants and the App Sandbox | no |
| 16 | `docs/test.adoc` | Test an app | how-to | author | specs, `expect`s, roc-star, fuzzing, screenshots, demos | yes |
| 17 | `docs/observatory.adoc` | Record and read performance | how-to | author | recording a session and reading a capture | no |
| 18 | `docs/ship.adoc` | Ship your app | how-to | author | packaging, signing, notarizing, CI, the App Store | yes |
| 19 | `docs/examples.adoc` | The examples | reference | author | a row for each of the nine apps | yes |
| 20 | `docs/tool.adoc` | The `macos.roc` reference | reference | author | commands, `macos.json`, the `ROC_*` variables | yes |
| 21 | `docs/ui.adoc` | The Ui reference | reference | author | module `Ui`: builders, props, drawing, looks, events, windows, menus | yes |
| 22 | `docs/services.adoc` | The effects and services reference | reference | author | the modules an app calls from effects and worker jobs, and the facts at launch | yes |
| 23 | `docs/data.adoc` | The data, chart and form modules | reference | author | the pure modules | no |
| 24 | `docs/specs.adoc` | The spec reference | reference | author | the spec grammar and its fixture files | yes |
| 25 | `docs/captures.adoc` | The capture reference | reference | author | a capture's tables, the exit summary, the query pack | no |
| 26 | `docs/security.adoc` | Security | explanation | author | what grants protect and what is left to the author and macOS | no |
| 27 | `docs/contributing.adoc` | Contributing | how-to | contributor | working from a checkout: building, the pinned tools, the tool, packages | yes |
| 28 | `docs/extending.adoc` | Extend the platform | how-to | contributor | adding a control, a look, a service, a hosted function | yes |
| 29 | `docs/checking.adoc` | Test and check a change | how-to | contributor | driving an app, specs, demos, host tests, models, suites, benches | yes |
| 30 | `docs/conventions.adoc` | Conventions and the gate | reference | contributor | the gate's stages, Blueprint tasks, where things go, the bars, the models | yes |
| 31 | `docs/wire-numbers.adoc` | Wire numbers | reference | contributor | service kinds, answer tags, handle kinds, hosted names | no |
| 32 | `docs/architecture.adoc` | Architecture | explanation | contributor | how the parts fit, boot, threads, the host's structure, the spec runner | yes |
| 33 | `docs/architecture-views.adoc` | How views are drawn | explanation | contributor | the wire vocabulary, layout, lists, keys, menus, text | yes |
| 34 | `docs/architecture-media.adoc` | How surfaces, sound and video work | explanation | contributor | drawing surfaces, audio, video | yes |
| 35 | `docs/architecture-services.adoc` | How effects, files and workers run | explanation | contributor | HTTP, files, workers, programs, TCP, SQLite, devices, telemetry, grants | yes |
| 36 | `docs/architecture-build.adoc` | How the platform is built and linked | explanation | contributor | the bundle, glue, targets, linker inputs, the Zig runtime | yes |
| 37 | `docs/releasing.adoc` | Releasing | how-to | maintainer | the release, the nightly report, checks by hand | yes |

### Who creates a chapter

A chapter's file exists only while it has text, because every paragraph must help a current reader (`roc-automation/docs/documentation.adoc`, "Keep documentation current"). So no issue is named as a chapter's creator, and no two issues need to agree on an order:

- The map is a table in the manual, in `docs/conventions.adoc`, "Add to the manual": every chapter's file, title, form and audience, in order. This issue writes all 37 rows.
- The first issue to write a section in a chapter that has no file creates the file, with the title, form and audience of its row and an opening paragraph that says who the chapter is for and what it holds. Every later issue adds its section to the file it finds.
- `docs/index.adoc`'s include lines are written by `blueprint run check -- manual --update` from the table and the files present. Nobody places an include by hand.
- A chapter outside the table is a row added to the table in the pull request that creates it.

A later issue's `touches` holds the chapter files it writes. It does not list `docs/index.adoc`, unless it changes the index's opening paragraph, and it does not say whether it creates a chapter, since that depends on what landed first.

### What each decision rests on

- How-tos are grouped one chapter a task family. A family is what the reader is doing, so a section's title is the task in the imperative ("Show rows in a table") and the chapter's title names the family. Authors have sixteen families (rows 3 to 18) and contributors three (rows 27 to 29). A chapter's title has to describe every section in it. That rule named two chapters: the how-tos on single controls (a choice, a date, a colour, a level, a token field) share a chapter with forms as `docs/controls.adoc`, and serial and HID devices share one with TCP and SQLite as `docs/connections.adoc`, since each is something the app opens and talks to from a task.
- A reference chapter documents one interface, organised like the interface, and length never splits it. `docs/ui.adoc` already holds two interfaces: the builders of module `Ui`, and from "Effects" on (`docs/ui.adoc:616-839`) the audio, worker and effect modules an app calls. The roadmap adds a dozen more of the second kind (files, grants, TCP, SQLite, serial ports, HID devices and telemetry among them), and a reader looking up `Tcp` would not open "The Ui reference". So the second interface is its own chapter, `docs/services.adoc`, and `docs/data.adoc` is the third, for the pure modules. `docs/ui.adoc` stays one chapter however many builders it lists. It would split only if module `Ui` itself were divided.
- The spec grammar is one language with one parser (`cli/Spec.roc`), so `docs/specs.adoc` is one chapter: 427 lines today (`docs/apps.adoc:615-1041`), with 116 drafts adding to it. The fixture file formats are part of it, because only a spec's setup form names one. `docs/test.adoc` keeps the tasks and links to it.
- The tool's command table, `macos.json` and the `ROC_*` variables are one reference chapter, `docs/tool.adoc`. They are the facts an author looks up about building and starting an app. The recorder's one variable, `ROC_HOST_OBSERVE`, and its settings are a row and a table there.
- The examples table is a chapter, `docs/examples.adoc`. Every how-to written against an app links from the app's row.
- `docs/architecture.adoc` splits into five by subsystem. One purpose would allow one chapter. The reason is size: it is 1,402 lines today, the drafts write to it in about 200 places, and each chapter is one HTML page and one Markdown file for retrieval (`roc-automation/docs/roc-docs.adoc`, "Build a manual"). The first keeps what every contributor reads. A subject sits in one of the five and in the matching author chapter: devices and telemetry are services on both sides.
- `docs/contributing.adoc` splits by form and then by family. Its tables and rules are reference (`docs/conventions.adoc`). Releasing is the maintainer's (`docs/releasing.adoc`). The how-tos that remain are three families of eight to twelve sections each: working from a checkout, extending the platform, and testing a change.
- Checks by hand are one section, `docs/releasing.adoc`, "Checks by hand", with a subsection a check. Each is a check the gate cannot run and a release runs, as "Audio/visual sync by hand" is today (`docs/contributing.adoc:580`). `docs/extending.adoc` links to the one a change to that subsystem should run early.
- Explanation written for an author has one chapter, `docs/security.adoc`. Nothing else in the roadmap needs one. A how-to may open with a sentence on when its task applies, and a reference may hold a table of choices; a second subject of author explanation would be a new row in the map.
- The chapter the wire-numbers draft first called `docs/allocations.adoc` is `docs/wire-numbers.adoc`. "Allocations" is already a section of the spec grammar about memory (`docs/apps.adoc:820`).
- A change to an app that a release forces is a line in that release's notes, `docs/releases/<version>.adoc`. The manual describes the platform as it is and has no migration guides.

## Where each section goes

### Today's sections

Every heading of today's manual is on the left. A subsection that has no row goes with its parent. An id in the third column is an explicit `[#id]` today and keeps its name in the new chapter.

`docs/apps.adoc`:

| Today | Line | Id | Goes to |
|---|---|---|---|
| "Build an app" (chapter opening) | 1 | | `docs/index.adoc`, opening paragraph |
| "Get started" | 10 | `get-started` | `docs/get-started.adoc`, chapter opening |
| "How an app is laid out" | 53 | `layout` | `docs/get-started.adoc`, "How an app is laid out" |
| "Where the starter meets the platform" | 82 | `starter-seams` | `docs/get-started.adoc`, "Where the starter meets the platform" |
| "Work on the starter" | 121 | `work-on-the-starter` | `docs/get-started.adoc`, "Work on the starter" |
| "The tool's commands" | 188 | `the-tool` | `docs/tool.adoc`, "Commands" |
| "The app's metadata" | 230 | `metadata` | `docs/tool.adoc`, "`macos.json`" |
| "Write an app" | 270 | `write-an-app` | `docs/first-app.adoc`, chapter opening |
| "Things to know" | 357 | `gotchas` | `docs/develop.adoc`, "Recover from common mistakes" |
| "Assets and the icon" | 390 | `assets` | `docs/files.adoc`, "Ship assets and an icon with an app" |
| "Try an example" | 447 | `try-an-example` | `docs/get-started.adoc`, "Try an example" |
| "The examples" | 476 | `the-examples` | `docs/examples.adoc`, chapter opening |
| "Hot reloading" | 499 | `hot-reloading` | `docs/develop.adoc`, "Reload as you save" |
| "Test an app" | 553 | `test-an-app` | `docs/test.adoc`, chapter opening |
| "Dumps" | 615 | `dumps` | `docs/specs.adoc`, "Dumps" |
| "Locators" | 654 | `locators` | `docs/specs.adoc`, "Locators" |
| "Steps" | 678 | `steps` | `docs/specs.adoc`, "Steps" |
| "Expectations" | 712 | `expectations` | `docs/specs.adoc`, "Expectations" |
| "Effects" | 733 | `effects-in-a-spec` | `docs/specs.adoc`, "Effects" |
| "Work metrics" | 783 | `work-metrics` | `docs/specs.adoc`, "Work metrics" |
| "Allocations" | 820 | `allocations` | `docs/specs.adoc`, "Allocations" |
| "Setup" | 889 | `setup` | `docs/specs.adoc`, "Setup" |
| "Drawing surfaces and audio" | 903 | `surfaces-and-audio` | `docs/specs.adoc`, "Drawing surfaces and audio" |
| "Measure audio/visual sync" | 979 | `av-sync` | `docs/test.adoc`, "Measure audio/visual sync" |
| "Under the hood" | 1033 | `the-spec-protocol` | `docs/specs.adoc`, "The spec protocol" |
| "Environment variables" | 1042 | `environment-variables` | `docs/tool.adoc`, "Environment variables" |
| "Fuzz the logic" | 1070 | `fuzz-the-logic` | `docs/test.adoc`, "Fuzz the logic" |
| "Ship your app" | 1108 | `ship-your-app` | `docs/ship.adoc`, chapter opening |
| "Share it with friends" | 1126 | `share-with-friends` | `docs/ship.adoc`, "Share it with friends" |
| "Distribute it with a Developer ID" | 1154 | `distribute` | `docs/ship.adoc`, "Distribute it with a Developer ID" |
| "Let GitHub release it" | 1208 | `automate` | `docs/ship.adoc`, "Let GitHub release it" |
| "Without the tool" | 1269 | `without-the-tool` | `docs/ship.adoc`, "Without the tool" |

`docs/ui.adoc`:

| Today | Line | Id | Goes to |
|---|---|---|---|
| The opening through "Keys" | 1-615 | `drawing`, `surface-sources`, `shaders`, `ui-looks`, `the-window` | `docs/ui.adoc`, unchanged |
| "Effects" | 616 | | `docs/services.adoc` |
| "Audio" | 659 | `audio` | `docs/services.adoc` |
| "Workers" | 767 | `workers` | `docs/services.adoc` |
| "The environment at launch" | 827 | | `docs/services.adoc` |
| "Testing an app" | 840 | | `docs/test.adoc`, chapter opening |

`docs/architecture.adoc`:

| Today | Line | Id | Goes to |
|---|---|---|---|
| "How it fits together" | 8 | | `docs/architecture.adoc` |
| "The vocabulary on the wire" | 70 | | `docs/architecture-views.adoc` |
| "Looks" | 105 | `looks` | `docs/architecture-views.adoc` |
| "Assets" | 235 | `assets` | `docs/architecture-services.adoc` |
| "Layout" | 274 | `layout` | `docs/architecture-views.adoc` |
| "Drawing surfaces" and its seven subsections | 303 | `drawing-surfaces`, `surface-shaders`, `surface-sources` | `docs/architecture-media.adoc` |
| "Lists" | 652 | `lists` | `docs/architecture-views.adoc` |
| "Keys" | 694 | `keys` | `docs/architecture-views.adoc` |
| "Boot and lifecycle" | 712 | | `docs/architecture.adoc` |
| "Effects and threads" | 745 | `effects-and-threads` | `docs/architecture.adoc` |
| "HTTP" | 784 | `http` | `docs/architecture-services.adoc` |
| "File jobs" | 825 | | `docs/architecture-services.adoc` |
| "Files" | 837 | `files` | `docs/architecture-services.adoc` |
| "Ports" | 887 | `ports` | `docs/architecture-services.adoc` |
| "Audio" | 924 | `audio` | `docs/architecture-media.adoc` |
| "Workers" and its four subsections | 1085 | `workers` | `docs/architecture-services.adoc` |
| "Glue" | 1238 | | `docs/architecture-build.adoc` |
| "Targets" | 1290 | `targets` | `docs/architecture-build.adoc` |
| "Linker inputs: no Apple SDK files" | 1325 | `linker-inputs` | `docs/architecture-build.adoc` |

`docs/contributing.adoc`:

| Today | Line | Id | Goes to |
|---|---|---|---|
| "Build the platform" | 11 | `build-the-platform` | `docs/contributing.adoc` |
| "The pinned Xcode" | 115 | `the-pinned-xcode` | `docs/contributing.adoc` |
| "Run the examples" | 144 | `run-the-examples` | `docs/contributing.adoc` |
| "Blueprint tasks" | 161 | | `docs/conventions.adoc` |
| "Two compilers" | 185 | | `docs/conventions.adoc` |
| "The bundle" | 196 | `the-bundle` | `docs/architecture-build.adoc` |
| "The tool" | 240 | `the-tool` | `docs/contributing.adoc` |
| "Driving an app" | 309 | `driving-an-app` | `docs/checking.adoc` |
| "Specs" | 331 | `specs` | `docs/checking.adoc` |
| "Demos" | 356 | `demos` | `docs/checking.adoc` |
| "The check gate" | 395 | | `docs/conventions.adoc` |
| "Intel Macs" | 425 | `intel-macs` | `docs/contributing.adoc` |
| "The engine package" | 466 | `engine-package` | `docs/contributing.adoc` |
| "Releasing" | 492 | `releasing` | `docs/releasing.adoc`, chapter opening |
| "Audio/visual sync by hand" | 580 | `av-sync-by-hand` | `docs/releasing.adoc`, "Checks by hand", "Audio/visual sync" |
| "Repository settings" | 614 | `repository-settings` | `docs/releasing.adoc` |
| "Nightly compatibility" | 651 | | `docs/releasing.adoc` |
| "Styling" | 666 | `styling` | `docs/extending.adoc`, "Add a look" |
| "Constraints to build with" | 690 | `findings` | `docs/conventions.adoc` |
| "Reporting" | 767 | | `docs/contributing.adoc` |

### Sections the roadmap adds

Each row lists the sections the roadmap's drafts add to a chapter, by the name the draft gives. A section in brackets is a part of the one before it. A draft's own Documentation section says which of these it writes.

For authors:

| Chapter | Sections |
|---|---|
| `docs/develop.adoc` | "Try a newer release"; "Try another platform or compiler"; "Choose a build profile"; "Choose a build variant"; "Read declared environment variables"; "Use a package"; "Reload as you save" ["Develop inside the bundle"] |
| `docs/windows.adoc` | "Title and size the window"; "Ask before a destructive action"; "Ask before closing with unsaved work"; "Change the layout in full screen"; "Keep a status line in view"; "Collect input in a sheet"; "Show details in a popover"; "Open a window for each item"; "Run a picture under the title bar"; "Lay out a window in panes" ["Add a sidebar", "Add an inspector", "Put a divider between two panes"]; "Flow content onto new lines" |
| `docs/lists.adoc` | "Keep a list and save it between launches"; "Show a long list beside a detail"; "Show rows in a table" ["Sort from a header", "Group rows under headers", "Select several rows", "Own the selection"]; "Let the user order and edit a list" ["Reorder by dragging", "Rename a row in place", "Keep the user's order"]; "Show a tree"; "Show a grid of tiles"; "Act on every row at once"; "Filter a list from a search field" |
| `docs/controls.adoc` | "Offer a choice and store its key"; "Ask for a date or a time"; "Let the user choose a colour"; "Format text as the user types"; "Edit a list of tags"; "Show a measured level"; "Show that work is under way"; "Say what an icon button does"; "Group controls and fold a section away"; "Lay out a form"; "Build a form"; "Validate a record and report every error"; "Rank options against what the user typed"; "Show numbers, sizes and times" |
| `docs/commands.adoc` | "Give an app commands and menus"; "Answer Undo and the other Edit commands" |
| `docs/files.adoc` | "Work with files the user gives the app"; "Limit a panel to the files an app reads"; "Open files from a menu command or a shortcut"; "Take files from a panel, a drop and a paste with one handler"; "Save a file and tell the user what happened"; "Save changes back to the file the user opened"; "List a folder a page at a time"; "Write into a folder the user chose"; "Reopen a file the next time the app launches"; "Reopen a folder the next time the app launches"; "Let the user drag a file out"; "Preview a file with Space"; "Ship data with an app"; "Use your own font"; "Export a table as CSV" |
| `docs/connections.adoc` | "Fetch from a web API"; "Handle a failed request"; "Download a file"; "Follow a redirect to another origin"; "Keep an app's data in SQLite"; "Use SQL that not every Mac has"; "Talk to a server over TCP" ["Upgrade with StartTLS", "Keep a connection between jobs"]; "Talk to a serial device"; "Exchange reports with a HID device" |
| `docs/background.adoc` | "Run something on a timer"; "Do slow work off the main thread"; "Run other programs"; "Run interactive programs"; "A tool that ships with the app" |
| `docs/media.adoc` | "Show a picture the app computed"; "Show a picture the user chose"; "Let the user drag a picture"; "Save a picture of a drawing"; "Split a drawing into layers"; "Filter a picture with a shader"; "Make a shader follow the pointer"; "Stop a shader's clock when nothing moves"; "Play a sound when something happens"; "Let the user choose where sound plays"; "Generate sound in a worker job"; "Scan a sound file in a worker job"; "Play a video clip" |
| `docs/visualize.adoc` | every section the pure-roc drafts and the Harbourline draft name for it |
| `docs/desktop.adoc` | every section the desktop drafts name for it; "Show a count or progress on the Dock icon"; "Chart the system's load" |
| `docs/accessibility.adoc` | every section the accessibility drafts name for it |
| `docs/grants.adoc` | "Select grants"; "Grant TCP endpoints"; "Run in the App Sandbox" |
| `docs/test.adoc` | "Check the logic with roc-star"; "Test something that waits"; "Test an app that uses TCP"; "Simulate programs"; "Run one spec without the tool"; "Record a spec run"; "Assert native work"; "Take a screenshot"; "Record a demo". "Test your app", as one draft calls it, is the chapter's opening. |
| `docs/observatory.adoc` | every how-to the observatory drafts name for it, from "Record a session" to "Profile with Instruments" |
| `docs/ship.adoc` | "Ship it from CI"; "Package an app"; "Submit to the Mac App Store" |
| `docs/tool.adoc` | "When a value is set", a table of build time, launch time and run time with the mechanism for each; the row and settings table of `ROC_HOST_OBSERVE` under "Environment variables" |
| `docs/ui.adoc` | every section about a builder, a prop, a look, an event, a window, a menu or a toolbar: among them "Alerts", "Sheets", "Popovers", "Several windows", "Window appearance", "The Dock tile", "The menu bar", "Menus", "Toolbars", "Focus", "Forms", "Outlines", "Grids of tiles", "Packaged fonts", "Raster images", "Textures", "Layers", "Picking", "Exporting", "Video" |
| `docs/services.adoc` | "Files"; "Grants"; "SQLite" ["The SQL an app may rely on"]; "TCP and TLS"; "Serial ports"; "HID devices"; "Telemetry"; "The system"; under "Workers": "What a job may do", "Streaming tasks", "Handles in a request or an answer" and the slices; under "The environment at launch": "System settings" |
| `docs/specs.adoc` | steps, locators, expectations and setup forms under today's headings; "Fixture files", with a subsection a format ("TCP" the first) |
| `docs/captures.adoc` | the chapter's opening and a section a table family; "The exit summary"; "The query pack" |
| `docs/security.adoc` | "Trust boundaries and threat model"; "The App Sandbox"; "Keep secrets out of builds"; what each grant lets an app learn |

For contributors and the maintainer:

| Chapter | Sections |
|---|---|
| `docs/contributing.adoc` | "The pinned Zig", after "The pinned Xcode"; "Packages", which is "The engine package" renamed |
| `docs/extending.adoc` | "Change the host", with its step "add a setting"; "Add a control"; "Add a service", which one draft calls "Add a host service"; "Add a hosted effect family"; "Write a hosted function that waits"; "Put a service behind a grant"; "Review a feature's authority"; "Record a transition"; "Count a new kind of native work"; "Add a visualization property or workload" |
| `docs/checking.adoc` | "Testing the host"; "Model the host's state machines" ["Validate a model from real runs"]; "Check pure Roc with roc-star"; "Check visualization correctness and growth"; "Find what a visualization module costs"; "Run the worker benches"; "Read a failed capture check"; "Watch a running app's budget"; "Running it", from the bench harnesses' `README.adoc` files |
| `docs/conventions.adoc` | "Where things go"; "What an example is"; "What a builder must meet"; "The models"; under "Constraints to build with": "Handles in host memory" |
| `docs/wire-numbers.adoc` | "Service kinds"; "Service answer tags"; "Handle kind numbers"; "Hosted function names" |
| `docs/architecture.adoc` | "Host structure" ["The directories", "Standing rules", "Where Swift concurrency is not used"]; "Observing the host"; "The recorder"; "The spec runner", for what the drafts call the description of spec runs; under "Effects and threads": "Effects that wait" |
| `docs/architecture-views.adoc` | "Menus"; "Toolbars"; "Popovers"; "Text editing"; the bench harnesses' cost models under "Lists" and "Layout". What one draft calls the command stream is "The vocabulary on the wire". |
| `docs/architecture-media.adoc` | "Video"; under "Drawing surfaces": textures, "Layers and their pictures", "Picking" |
| `docs/architecture-services.adoc` | under "HTTP": "Body size", "Timeout", "URLs and redirects", "Text"; under "Files": "Folders"; under "Workers": "Streams", "Slices", "What a job opens belongs to the host"; "Other programs"; "Terminals"; "TCP and TLS"; "SQLite"; "Devices"; "Telemetry"; "Grants" |
| `docs/architecture-build.adoc` | "The Zig worker runtime"; under "Linker inputs: no Apple SDK files": "Where the catalog's facts come from" |
| `docs/releasing.adoc` | "Move to a new Roc release"; "Report a nightly failure"; "Reproduce a nightly failure"; "Checks by hand" with "Accessibility", "Input latency", "Audio output devices", "A tone from a worker job", "Video", "Serial devices" and "HID devices" beside "Audio/visual sync" |

A section in no row follows three rules. A section added beneath an existing section goes where that section goes. A new task goes to the family chapter whose title describes it. A line a draft quotes for the release notes stays in the release notes.

### An issue that cites today's manual

Many issues written before this one cite a section of today's manual by name as evidence, such as `docs/architecture.adoc`, "Workers". The citation is true of the tree the issue was written against and needs no edit. Whoever works the issue after this change finds the section in the tables above, and anything they write into the tree names the section at its new home, which the `manual` stage checks.

## Host work

No host code changes. The work is in the manual, the gate's scripts and the files that link the manual.

### The move

1. Create the 18 new chapters that have text today and move each section by the tables under "Today's sections". A sentence changes only where it links another section, where a how-to or tutorial shows Roc, or where the same fact was written twice. The manual has `xref:` links on 98 lines today, and each takes its target's new chapter.
2. Delete `docs/apps.adoc`. `docs/index.adoc`'s opening sends each reader to a start: an author to `docs/get-started.adoc`, an author looking something up to `docs/tool.adoc`, `docs/ui.adoc`, `docs/services.adoc` and `docs/specs.adoc`, a contributor to `docs/contributing.adoc` and `docs/architecture.adoc`, the maintainer to `docs/releasing.adoc`. Its include lines are written by the stage's `--update`.
3. Every chapter's header declares its form and audience as two attributes, and roc-docs accepts them:

   ```
   = Test an app
   :form: how-to
   :audience: author
   ```

4. The four Roc listings in what become tutorial and how-to chapters (one in "Get started", two in "Write an app", one in "Test an app") become includes of a tagged region of an example's source, so the manual shows code the gate builds:

   ```
   // spec: examples/counter/tests/specs/increment.scm
   [#the-view]
   == The view

   [source,roc]
   ----
   include::../examples/counter/src/main.roc[tag=view]
   ----
   ```

   The example marks the region with `# tag::view[]` and `# end::view[]` comments. roc-docs fails the build when the file or the tag is gone.
5. Write the map as the table in `docs/conventions.adoc`, "Add to the manual".
6. Change the files outside `docs/` that name a chapter. Three kinds exist: site URLs (`README.md:50`, `:86-90`, `:96`, `:119`; `CONTRIBUTING.md:7-9`; `cli/MacOS.roc:146`, which the tool prints as its documentation line; `scripts/src/Build.roc:140`), paths of the form `docs/ui.adoc`, most with a quoted section after them (44 lines in 25 tracked files, among them `AGENTS.md`, `host/SurfaceShaders.swift`, `platform/Ui.roc` and `cli/App.roc:152`), and a chapter's title in prose (`examples/starter/src/main.roc:23`, "the platform manual's "Build an app""). A change under `examples/starter` regenerates `cli/Bundle.roc` with `blueprint run check -- tool --update`.

This lands as soon as the gate is green, which is after "Gate the platform on Roc 0.1.0 and keep the nightly run as a report", and before any feature issue. The two toolchain issues ahead of it write to today's chapters, and their sections are in the tables above.

### Published links

The site is published, and 0.0.3's files link it. The examples archive, the scaffold `init` writes and the tool package of 0.0.3 hold twelve distinct URLs: `apps.html` and six of its anchors (`work-on-the-starter`, `write-an-app`, `work-metrics`, `locators`, `fuzz-the-logic`, `test-an-app`), and five anchors of `ui.html` (`shaders`, `workers`, `surface-sources`, `drawing`, `audio`).

After this change `ui.html` and three of its anchors still resolve, as do `architecture.html`, `contributing.html`, the PDF and the site's root. The seven `apps.html` links answer 404, since deploying the site replaces it whole and no page named `apps` is built. `ui.html#workers` and `ui.html#audio` open the `Ui` reference at its top, because those two sections are in `services.html`. That is accepted before 1.0. roc-docs has no redirect, and a stand-in chapter would be a page in the site, the PDF and `llms.txt`. The next release's archive, scaffold and tool carry the new URLs.

What keeps a link working from then on is the id. Every explicit `[#id]` in the tables above moves with its section under the same name, and the gate stage below fails when a tracked file links a page or an id the manual does not have.

### README.md

The README is the front door: the problem and audience, a brief example or picture, and links to the manual, the releases and minimal setup (`roc-automation/docs/documentation.adoc`, "Keep the README short"). It is 131 lines today.

Stays: the note and the statement of what the platform is (`README.md:3-15`), the picture (`:17`), what an author needs and the four commands (`:19-36`), the counter listing as the brief example (`:52-84`), the links to the manual and its PDF (`:86-90`), the grid of example pictures (`:92-117`), Contributing and Licence (`:122-131`).

Goes: the paragraph that describes what `init` writes and walks through `run`, `dev`, `build`, `test`, `fuzz` and `package` (`:38-50`). It is a task guide, and `docs/get-started.adoc` and `docs/tool.adoc` hold the same facts. One sentence replaces it and links "Get started". The line under the grid links `docs/examples.adoc`'s page.

The grid stays in the README because roc-docs takes PNG images only (`roc-automation/docs/roc-docs.adoc`, "Source formats and links"), and it rejected `docs/images/counter.gif` when I tried it, so the manual cannot show the apps running. Which tiles it has is the examples area's: "Set the bar for examples and check its layout rules in the gate" and the polish issues own them.

`CONTRIBUTING.md` keeps its two links and gains one to "Conventions and the gate".

### AGENTS.md

`AGENTS.md` names chapters in six places, and they change in the same commit. The line numbers are the working tree's, which has the bullet on `plans/` after line 79. Two later issues reword the invariants at lines 31 and 39 ("Build the Zig worker runtime on zio into libhost.a" and "Let a worker job wait without holding a pool slot"), and both cite the chapters this table gives.

| Line | Today | Becomes |
|---|---|---|
| 16 | stages listed in `docs/contributing.adoc` ("The check gate") | `docs/conventions.adoc` ("The check gate") |
| 31 | `docs/contributing.adoc`, "The pinned Xcode" | unchanged |
| 39 | `docs/architecture.adoc`, "Effects and threads" and "Workers" | `docs/architecture.adoc`, "Effects and threads", and `docs/architecture-services.adoc`, "Workers" |
| 75-79 | "Documentation in the manual, one chapter a file: `docs/apps.adoc` and `docs/ui.adoc` for app authors, `docs/architecture.adoc` and `docs/contributing.adoc` for contributors." | "Documentation in the manual, one chapter a file directly under `docs/`, each with one form and one audience declared in its header. `docs/conventions.adoc` ("Add to the manual") lists the chapters and says which takes a new section." The sentences on `README.md`, `CONTRIBUTING.md` and issues stay. |
| 88-90 | "`docs/ui.adoc` with `platform/Ui.roc`, and `docs/apps.adoc` with the tool, the starter, the spec grammar or the host's `ROC_*` variables" | "`docs/ui.adoc` with `platform/Ui.roc`; `docs/services.adoc` with the platform's other modules; `docs/tool.adoc` with the tool's commands, `macos.json` and the host's `ROC_*` variables; `docs/specs.adoc` with the spec grammar; `docs/get-started.adoc` with the starter; `docs/examples.adoc` with an example" |
| 92 | `docs/contributing.adoc`, "Two compilers" | `docs/conventions.adoc`, "Two compilers" |

"The gate" gains the new stage's name in its list. The list of generated files gains one line: the include lines of `docs/index.adoc`, from the chapter table and the chapter files present, with `blueprint run check -- manual --update`.

### What keeps the shape

roc-docs already checks most of what a manual needs, and `docs.yml` runs it on every pull request through `blueprint run docs` (`Blueprint.roc:150`). I tried each of these on a scratch manual with the released roc-docs 0.14.0, the version "Move the scripts to Roc 0.1.0, Blueprint 0.15.0 and roc-automation 0.14.0" pins:

| Mistake | roc-docs 0.14.0 |
|---|---|
| An `xref:` to an id the target chapter lacks | fails: "unknown publication reference b.html#nope" |
| An `xref:` to a chapter that does not exist | fails without `--site-url`. With it, as this repository builds, the build passes and publishes a dead link to `zzz.html#x`. |
| The same explicit id twice in a chapter | fails: "duplicate explicit heading ID" |
| A listing include whose file or tag is gone | fails: "missing or unclosed selected tag" |
| A listing included from a spec by `; tag::steps[]` comments | builds, as it does from Roc by `# tag::view[]` |
| A GIF image | fails: "PNG signature or input limit" |
| An inline anchor, `[[id]]` | fails |
| An `[#id]` on a paragraph | builds, and the id is no link target: an `xref:` to it fails. Ids belong on headings. |
| A `// comment` line and custom header attributes | build, and neither shows in the page |
| A chapter under `docs/` that `index.adoc` does not include | builds: the page is published, listed in `llms.txt` and missing from the book and the PDF |

roc-docs reports no warnings apart from these failures, so there is nothing to promote to an error. Two rows build when they should fail: a link to a missing chapter and a chapter left out of the book. After this change a leftover `xref:apps.adoc#steps` would be the first of them. roc-docs also cannot see a chapter's form or a link from outside `docs/`. A new gate stage, `manual`, checks those. It reads text and runs no renderer, so it also runs on `macos-15-intel`, where roc-docs has no build (`Blueprint.roc:24`).

`scripts/src/Manual.roc` holds the rules as pure functions that take file contents and answer one sentence per problem, as `Repo.example_problems` does in "Set the bar for examples and check its layout rules in the gate". `scripts/check_all.roc` runs them as the stage `manual`, after `specs`:

```roc
## A chapter declared in `docs/conventions.adoc`'s "Add to the manual" table.
ChapterRow := {
	file : Str,
	title : Str,
	form : [Tutorial, HowTo, Reference, Explanation],
	audience : [Author, Contributor, Maintainer],
}

## Check the entire manual layout, chapter headers, index ordering, tutorial/how-to includes, and cross-references.
check : ManualInput -> List(Str)

## Regenerate `docs/index.adoc` include lines from the ordered chapter table, present chapter paths, and current index text.
update_index : List(ChapterRow), { present : List(Str), index : Str } -> Try(Str, [MissingIncludesMarker])
```

The six pure checks `Manual.check` enforces:

1. The table in `docs/conventions.adoc`, "Add to the manual", parses as the map: a file, a title, a form (`tutorial`, `how-to`, `reference` or `explanation`) and an audience (`author`, `contributor` or `maintainer`) a row. Authors' rows come first, then contributors', then the maintainer's, and within an audience the forms come in that order. Duplicate chapter paths or invalid `:form:`/`:audience:` labels fail with one sentence naming the row.
2. Every `docs/*.adoc` but `index.adoc` is a row of the table, its header gives the row's title, `:form:` and `:audience:`, and it has non-whitespace text after its header.
3. `docs/index.adoc` includes each chapter file present once, with `leveloffset=+1`, in the table's order. `--update` writes those lines (and fails with `MissingIncludesMarker` if `docs/index.adoc` has no valid include region).
4. In a tutorial or how-to chapter every `==` section has an explicit `[#id]` and a `// spec: PATH` line naming a tracked spec under `examples/` or `tests/apps/`, or a `// stage: NAME` line naming a gate stage when no spec can exercise the task (signing and notarizing, for one). A `[source,roc]` block there is an `include::` from `examples/` or `tests/apps/`. A spec listing may be an include too, and need not be.
5. Every `xref:<chapter>.adoc#<id>` in the manual names a chapter file that exists; roc-docs then checks the id.
6. Every `https://lukewilliamboswell.github.io/roc-native-macos/<page>.html#<id>` in a tracked file names a chapter and an explicit id in it, and every `docs/<chapter>.adoc, "<Section>"` in a tracked file names a chapter and a heading in it (skipping `docs/search-config.tsv` `document` rows only after updating them to the new chapter URLs).

The rule a contributor follows is the text beside the table in "Add to the manual":

1. Name the reader and what they need: to learn by a first success, to do a task, to look up a fact, or to understand a choice. That is the form.
2. The form and the audience pick the chapter. A task goes to the family chapter whose title describes it, as a section titled with the task. A fact goes to the reference chapter for its interface, in the interface's order. A reason goes to the architecture chapter for its subsystem, or to `docs/security.adoc`.
3. If the chapter has no file, create it from its row and run `blueprint run check -- manual --update`.
4. A how-to is written against one of the examples, or a fixture app under `tests/apps/` when no example reaches the case. It includes its code from that app, names the spec that runs it, and is linked from the app's row in `docs/examples.adoc`.
5. A section that other files link has an explicit id, and the id is never renamed.
6. A chapter the table lacks needs a task family or an interface that no chapter covers, and is a new row.
7. Pending work stays out of the manual: it goes in an issue or under `plans/`. A change between releases goes in `docs/releases/<version>.adoc`.

## Modelling

Quint: none, because the issue adds no host state and no ordering between threads. roc-star: none, because the stage's functions map text to a list of sentences and their cases are `expect`s beside them.

## Tests

- `scripts/src/Manual.roc` has an `expect` for each rule's passing case and each failure: a table row with an unknown form, a contributor's row ahead of an author's, a chapter file with no row, a header that disagrees with its row, a chapter with nothing after its header, a chapter `index.adoc` omits or includes twice or out of order, a how-to section with no `// spec:` line, a spec path that is not tracked, an inline Roc block in a how-to, an `xref:` to `apps.adoc`, a URL to `apps.html`, a URL to an id that is implicit, and a comment citing a heading that does not exist. Another `expect` holds that `--update` on an index with no include lines gives the lines rule 3 accepts. The `scripts` stage runs them.
- The `manual` stage passes on the reorganised tree, and `blueprint run check -- manual` runs it alone.
- `blueprint run docs` builds the site and the PDF, which proves every `xref:` id and every listing include resolves.
- The reviewer checks that the move lost nothing: the non-blank lines of the four chapters before and of the 21 after, each set sorted, differ only in headings, `xref:` targets, the four listings, the header attributes and the chapter table.
- After the deploy, each link in `README.md`, `CONTRIBUTING.md` and the tool's documentation line is opened once.

## Documentation

This issue is the documentation change. What it adds beyond moved text:

- `docs/conventions.adoc`, "Add to the manual" (reference): the chapter table of 37 rows and the seven rules above.
- `docs/conventions.adoc`, "The check gate" (reference): the `manual` stage's row.
- `docs/index.adoc`: the opening paragraph that sends each of the three audiences to its first chapter.
- `docs/examples.adoc` (reference): the table described under Examples.
- `README.md`, `CONTRIBUTING.md` and `AGENTS.md` as above.
- Release notes: "The manual is organised by task. `apps.html` is gone: start at the site's front page."

## Examples

`docs/examples.adoc` is the examples table. It has a row for each of the ten apps in the examples archive and no row for a fixture. A row gives the app's name and directory, what a person uses it for, its keys, what its code teaches, and links to the tutorial or how-tos written against it. The examples area's drafts fill the rows; the homes they give are:

| App | Its tutorial or first how-to |
|---|---|
| Counter (`examples/counter`) | `docs/first-app.adoc`, the whole chapter |
| Music (`examples/starter`) | `docs/get-started.adoc`, the whole chapter; `docs/develop.adoc`, "Choose a build variant"; `docs/test.adoc`, "Check the logic with roc-star" and "Record a demo" |
| To-Do (`examples/todos`) | `docs/lists.adoc`, "Keep a list and save it between launches" |
| Contacts (`examples/contacts`) | `docs/lists.adoc`, "Show a long list beside a detail"; `docs/observatory.adoc`, "Record a session" |
| Stopwatch (`examples/stopwatch`) | `docs/background.adoc`, "Run something on a timer"; `docs/test.adoc`, "Test something that waits" |
| Checksum (`examples/checksum`) | `docs/files.adoc`, "Work with files the user gives the app" |
| Releases (`examples/releases`) | `docs/connections.adoc`, "Fetch from a web API"; `docs/develop.adoc`, "Read declared environment variables" |
| Mandelbrot (`examples/mandelbrot`) | `docs/background.adoc`, "Do slow work off the main thread" |
| AppKit Gallery (`examples/design-system`) | `docs/ui.adoc` and `docs/examples.adoc`, live macOS design system gallery |
| Harbourline (`examples/business-dashboard`) | `docs/visualize.adoc`, the whole chapter |

This issue changes two apps' sources. Counter and Music gain tag comments around the regions the two tutorials show. No app gains a feature.

A how-to that shows a contrived case includes its code from one of the nineteen fixture apps under `tests/apps/` (`assets`, `builders`, `audio`, `surface`, `files`, `http`, `workers`, `menus`, `windows`, `menubar`, `grants`, `sandbox`, `sqlite`, `tcp`, `cmd`, `system`, `video`, `viz`, `packages`), as the TCP how-tos do from `tests/apps/tcp/src/`. A fixture has no row in the table.

## Decisions

- **Strip `# tag::...[]` and `# end::...[]` lines when generating `cli/Bundle.roc`**: Have `scripts/src/Bundle.roc` strip lines consisting solely of AsciiDoc tag comments when embedding `examples/starter`, and document that rule in `AGENTS.md`, so scaffolded author apps stay clean while manual tutorials continue compiling directly from `examples/starter`.
- **Keep Rules 3 and 5 in `scripts/src/Manual.roc` alongside reporting upstream**: Report missing-include and dangling-chapter gaps to `roc-automation`'s `roc-docs`, while retaining Rules 3 and 5 in `Manual.roc` so chapter order and cross-chapter checks stay enforced in the gate.
- **Keep `roc-docs build` in `docs.yml` rather than `check`'s `manual` stage**: Run `Manual.check` (pure text) in `blueprint run check -- manual` on both Apple silicon and Intel Macs, and run `blueprint run docs` in `.github/workflows/docs.yml` on `macos-15` where `roc-docs` exists.

## Acceptance Criteria

- [ ] `docs/apps.adoc` is deleted, all 21 chapters with existing content (18 new files + updated `docs/{ui,architecture,contributing}.adoc`) declare `:form:` and `:audience:`, all explicit `[#id]` targets stay intact, and `docs/search-config.tsv` / `README.md` / `CONTRIBUTING.md` / `AGENTS.md` / `cli/MacOS.roc` / `scripts/` / `examples/starter/` links are updated.
- [ ] `docs/conventions.adoc` defines the 37-row "Add to the manual" map and the 7 contributor rules; `docs/index.adoc` includes are generated via `blueprint run check -- manual --update`; `cli/Bundle.roc` is regenerated via `blueprint run check -- tool --update` with `# tag::...[]` lines stripped.
- [ ] `scripts/src/Manual.roc` implements `Manual.check` and `Manual.update_index` for all 6 rules, wired into `scripts/check_all.roc` as the `manual` stage.
- [ ] `expect`s with `##` doc comments in `scripts/src/Manual.roc` verify all passing and failing rule cases (malformed table, ordering, missing header/body, missing `include::`, untracked `// spec:`, stale `apps.adoc`/`apps.html`, implicit id, missing heading, and `--update` round-trip).
- [ ] `blueprint run check -- manual`, `blueprint run check -- scripts`, `blueprint run docs`, and `blueprint run check` pass, and the line-diff check confirms zero lost manual text.

## References

- This repository: `docs/index.adoc:12-25`; `docs/apps.adoc` (headings at the lines in the tables); `docs/ui.adoc:616-849`; `docs/architecture.adoc`; `docs/contributing.adoc:395-423` (the gate's stages) and `:580`; `README.md`; `CONTRIBUTING.md`; `AGENTS.md:16`, `:31`, `:39`, `:75-79`, `:88-92`; `Blueprint.roc:24`, `:83-90`, `:150`; `.github/workflows/docs.yml`; `scripts/check_all.roc:127-143`; `cli/MacOS.roc:146`; `scripts/src/Build.roc:140`; `examples/starter/src/main.roc:23`.
- roc-automation: `docs/documentation.adoc` ("Give each page one purpose", "Write for the shared renderer", "One manual, several audiences", "Keep documentation current", "Keep the README short"), `docs/roc-docs.adoc` ("Build a manual", "Source formats and links"), `docs/examples.adoc` ("What an example is for"); the `roc-docs-aarch64-darwin` program of release `tools-0.14.0`.
- Windows precedent (`roc-native-windows`): `roc-native-windows/docs/index.adoc:105-129`, which includes thirteen chapters, four of them guides named by task family (`roc-native-windows/docs/guide-shells-and-grids.adoc`, `roc-native-windows/docs/guide-forms-and-formatting.adoc`, `roc-native-windows/docs/guide-graphics-charts-maps.adoc`, `roc-native-windows/docs/guide-desktop-integration.adoc`), and `roc-native-windows/docs/allocations.adoc`, the precedent for the wire-numbers chapter.
- Drafts whose chapters or sections this map places: "Write the accessibility chapter and the contract every builder must meet", "Add a security chapter that states what grants protect and what they do not", "Record the platform's wire numbers in one chapter of the manual", "Set the bar for examples and check its layout rules in the gate", "Publish a searchable API reference at /api/", "Build the Zig worker runtime on zio into libhost.a", "Let a worker job wait without holding a pool slot", "Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE".
