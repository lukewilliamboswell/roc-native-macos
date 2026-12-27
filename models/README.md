# Host state machine models

Each Quint model describes a Swift host state machine. Run the models and replay their
traces with `blueprint run test-models`. After editing a model, run
`blueprint run test-models -- parse <name>`, which needs Node.js, and commit the
file it writes under `parsed/`.

See [Model the host's state machines](../docs/checking.adoc#model-the-hosts-state-machines)
and [The models](../docs/conventions.adoc#the-models) in the manual.

Register each model in `host/tests/ItfTrace.swift` with its Swift replay driver
or as `.witnessOnly`. A witness-only model cannot have saved traces.
`key_dispatch` replays focused and document keymaps with standard AppKit menu
equivalents and app items that can be mounted, removed, or retargeted.
`menu_mirror` replays menu order, stacked bars, toggles, and stale actions
during tracking on the main actor. `local_menu` replays the menus of elements, rows,
buttons and status items while the page changes behind them. Run them with
`blueprint run test-models -- key_dispatch menu_mirror local_menu`.

`toolbar_items` replays native toolbar order, repeated spaces, visibility,
Find and stale actions on an unshown AppKit window. Run
`blueprint run test-models -- toolbar_items`.

`window_frame` replays saved-frame restoration, screen and size clamping,
content fitting, and presentation changes through the main actor's turn queue. Run it with
`blueprint run test-models -- window_frame`.

`outline_rows` checks the parent index and the app's control over expansion.
Run `blueprint run test-models -- outline_rows` to replay disclosure,
selection and tree changes against `NSOutlineView`.

`row_window` checks table and tile geometry, including width changes and
recycled item ownership. Its AppKit witnesses exercise the same row-window
policies in an offscreen collection view.

`worker_pool` replays how jobs are placed, cancelled, timed out and answered
against `WorkerSchedule`. Its worker threads exist in the model only. Run
`blueprint run test-models -- worker_pool`.

`worker_turns` has the rule for which jobs have a thread, and when one gives way.
A random walk in `host/zig/src/turns.zig` compares the host's rule with a plain form of it, and
a capture has each step, which `blueprint run test-models -- validate` replays. Run
`blueprint run test-models -- worker_turns`.

`sqlite_db` replays streams of rows, writes and transactions against the system's
SQLite. Run `blueprint run test-models -- sqlite_db`.

`cmd_process` replays the start, the end and the close of a program against
`ProcessLife`. Run `blueprint run test-models -- cmd_process`.

`tcp_connection` replays reads, lines, writes, timeouts and ends against `TcpState`, and
`tcp_policy` replays connects against the sealed grants. Run
`blueprint run test-models -- tcp_connection tcp_policy`.

Validate a complete host capture with `blueprint run test-models -- validate CAPTURE.db`.
For manual investigation of a state-only trace, first save its states and use
`quint run` with the model's nondeterministic `step` and a monitor that advances
when the next saved state matches. The search result depends on the bound and
the actions the model can choose. Capture validation follows each recorded
action through a driver in `captures/`.
