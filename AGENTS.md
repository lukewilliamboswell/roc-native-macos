# Working in this repository

roc-native-macos is a Roc platform for native macOS apps: a Swift host that
draws real AppKit controls, driven by roc-signals' engine, and `macos.roc`,
the tool an app author creates, builds, tests and ships an app with. These
are the rules for anyone changing it, a person or an agent. The manual in
`docs/` holds the detail; this file holds only what every change must keep.

## The gate

CI runs `blueprint run check -- --smoke` on `macos-15` for every pull
request, and a green Check means only that. The full gate is
`blueprint run check`, with Roc 0.1.0 pinned in `Blueprint.roc`, which CI
runs in the Deep workflow on the `deep` label or on request: compiler pins, generated files, formatting, the manual,
`expect` tests, the build, Zig and Swift tests and Quint model replays,
specs for examples, fixture apps and bench harnesses,
the build matrix, and the platform bundle driven through `macos.roc` as an
author would. Run it before you open a pull request; its stages are listed
in `docs/conventions.adoc` ("The check gate").

## Routine work

Use the fast, incremental path while you work, and leave the full gate for
a pull request.

- Test a host change with `blueprint run test-host -- --filter Suite`. Swift
  recompiles only what changed, so do not delete `build/` between edits.
  Keep one checkout for one task, because its build state is what makes the
  next build quick.
- After a host change, `blueprint run build -- --platform --native` compiles
  what the change reaches and links it for apps. The full gate, the bundle and a
  release do not accept that host and compile their own from clean.
- Build apps with `--opt=dev`. Use `--opt=speed` to ship or to measure.
- Run `blueprint run check -- --smoke` once before you hand over or commit a
  change, and once for changes that land together. It runs every test it names
  and lists what it left out. A smoke run is not the gate.
- Run `blueprint run check -- --bench` once when you change how work grows or
  how threads share state. It runs only the expensive checks: benches, long
  random searches and sanitizers. Name a stage to run just that one.
- Suspect stale state only with evidence. If a clean build changes a result,
  that is a bug in the build's fingerprint or incremental state: fix it, and
  do not work around it with clean builds.
- Watch the times each run prints. A change that makes routine work slower
  needs a reason. A slow smoke run is a defect of the harness: fix it before
  you add to what it runs.

## Invariants

- **No Apple SDK material in linker inputs.** The linker stubs are generated
  from the reviewed catalog `host/interfaces.json` alone
  (`scripts/link_inputs.roc`, `host/PROVENANCE.md`), so the platform can be
  redistributed. Never read, copy or derive anything from SDK `.tbd` files,
  headers or framework binaries, and never commit generated stubs or
  `libhost.a`. A symbol the build's audit names joins the catalog in a
  reviewed edit that names its library and its evidence, never to silence a
  link error. Inventory compiled Zig imports just like compiled Swift
  imports. A catalog change is a new linker-input release.
- **The host is built with exactly the pinned Xcode and the pinned Zig.**
  `scripts/build.roc` checks Xcode and Swift against
  `.github/actions/setup-xcode` and Zig against `.github/actions/setup-zig`
  before compiling. Move these pins deliberately (`docs/contributing.adoc`,
  "The pinned Xcode" and "The pinned Zig").
- **Roc runs on the main thread, or in a worker instance**, a coroutine that is
  on one thread at a time and can wake on another. Swift 6 and its runtime
  check the page engine's `@MainActor` isolation. Its turns are synchronous.
  Use `Host.post` for deferred page work and `Requests.start` for asynchronous
  service tasks. Use `Requests.holdPending` for callback-based requests covered
  by `await-work`. Use a separate pending claim for save or load commands and
  for a worker finishing after cancellation. Use `MainActorHop.post` to return
  an independent callback from another thread and `MainActorFIFO` where
  callback order matters. A worker's entry points run on that worker's
  coroutine through guarded calls. Only bytes, `FileEntry` values, unchanging
  resources that are shared, and moved resources cross between instances. See
  [Effects and
  threads](docs/architecture.adoc#effects-and-threads) and
  [Workers](docs/architecture-services.adoc#workers).
- **Fix the root cause at its source.** Do not land a partial fix, a
  workaround or a patch over a symptom, and do not document a limit in place
  of removing it. When the cause is in the host, the platform, the tool or
  roc-signals, it is ours: fix it there first. The one exception is a defect
  in a project we do not control, such as the Roc compiler. Record it in
  `UPSTREAM_COMPILER_BUGS.md`. Work around it only when code does not build,
  gives a wrong result or grows faster than the data, and mark the workaround
  with a `TODO` that names the section. Accept a constant factor. See
  [Fix the cause at its source](docs/conventions.adoc#fix-the-cause).
- **Never put important information in comments.** Implement it properly:
  what a tool reads or a check depends on is part of a grammar, a data file
  or a typed value, where a mistake is an error. If no such place exists,
  extend the grammar, the tool or the test harness in the same change, and do
  not land a comment to convert later. What a person must know belongs in the
  manual, a plan or `UPSTREAM_COMPILER_BUGS.md`, and a check holds it where
  one can. A comment only explains the code beside it or points to that
  place. See [Keep information where it is checked](docs/conventions.adoc#information-not-in-comments).
- **Slow work runs on a worker, never on the UI thread.** Work that waits, or
  whose cost grows with the user's data, such as parsing, sorting, searching
  or encoding, belongs in a worker job or a host service. The page applies a
  result in proportion to what it shows. Examples follow this rule because
  they teach it. When the platform cannot yet support it, fix the platform.
- **Never drop user input.** Every key press, click, edit, menu choice and
  drop reaches the app, in the order in which it was made, and each gets its own
  turn. Never merge, replace or give up on one. Input that must wait is kept in
  a queue. When input comes faster than the app answers, make the turn faster.
  Only a value that changes continuously, such as a pointer or scroll position,
  may keep the latest, and its last value must arrive. See
  [Never drop user input](docs/conventions.adoc#never-drop-user-input).
- **Test what you fly.** A spec drives the app that ships, unmodified, and the
  app can't tell. Its Roc code sees input, time and the answers of services,
  and nothing says that a spec is running. The harness acts only at those
  edges, and the host runs the same code behind them. Don't add an API for
  tests to the platform, or a branch for specs to the host: move the edge
  instead. Remove an existing spec or test branch only when you change that
  part for a feature or for a bug that specs missed because of it, never in a
  sweep for its own sake. See [Test what you fly](docs/conventions.adoc#test-what-you-fly).
- **There is one system for instrumentation and recordings: the observatory.**
  The host records into the SQLite capture, and the queries in
  `observatory/queries/` and the bounds in specs judge it. The check gate uses
  the same captures, queries and specs that app authors use to verify their
  own apps end to end. When a real bug or slow app needs a fact the capture
  lacks, record it there or improve a query. Do not add a second recorder,
  baseline table, history file or list of exceptions. The same holds elsewhere:
  improve the system that exists before you add another. See
  [One system for recordings](docs/conventions.adoc#one-system-for-recordings).
- **Run an expensive test only when its result decides something.** Use it to
  find a fault or to build a feature, once, and then leave a cheap test in the
  smoke run that catches the same fault. Never repeat a run for reassurance, to
  learn its time or to catch a rare count. When one run does not tell you what
  you need, the recording or the harness lacks it: add it there. See
  [When to run an expensive test](docs/conventions.adoc#expensive-tests).
- **Tests are fast themselves.** A smoke run really runs every test it names,
  and is quick because each one is. Never cache a test's result, track its
  inputs to skip it, or add another layer that hides its cost. The build caches
  of Roc, Zig and Swift are enough. Make a slow test smaller, or put it behind
  the flag for expensive work, which a smoke run never sets. Build with
  `--opt=dev` unless the test is about another level. See
  [Fast tests](docs/conventions.adoc#fast-tests).
- **Benches stress every part of the platform, so that it stays fast.** Each
  part whose cost can grow, with rows, views, windows, text, messages, jobs
  or bytes, has a bench under `bench/` that runs it at three sizes or more.
  Work may grow in proportion to what changed or what is shown, and never
  faster than the data. A change that adds such a part adds its bench, and a
  change that makes a count grow faster is fixed at its source before
  anything is built on it. Do not raise a bound to let it pass, and do not make
  a change only to tighten bounds that pass. See
  [Stress benches](docs/conventions.adoc#stress-benches).
- **Guard the order of growth, not constant factors.** Performance work is
  needed when work grows faster than what changed or what is shown, when a turn
  or frame misses its target, or when memory has no bound. Otherwise stop, until
  a real app misses a target. See
  [Show that it is efficient](docs/conventions.adoc#show-that-it-is-efficient).
- **Evidence before tooling.** Build a check, a capture table, a rule or a
  refactor of the harness only for a bug that got past the tests, an app that was
  slow, or something that slows down the work at hand. Name it, and do not build
  one for a failure nobody has hit.
- **Match the checks to the risk.** Specs are for what a person sees, benches
  for work that grows with data, Quint models for state that is shared or
  re-entered, and unit tests for edge cases. Do not add one where its failure
  can't happen. See
  [Match the checks to the risk](docs/conventions.adoc#match-checks-to-risk).
- **Generated files are regenerated, never hand-edited**, so they always
  match their generator, and the check fails when they do not:
  - the glue, `host/roc_swift_abi.h`, `host/RocGlueCore.swift`,
    `host/RocGlueWorkers.swift` and `host/RocGlueHosted.swift`, from
    `glue/SwiftGlue.roc`: `blueprint run build -- glue`. Extend SwiftGlue
    for a new shape rather than encoding a Roc value by hand in Swift;
  - the engine facades, `platform/{Engine,Layout}.roc`:
    `blueprint run build -- engine`. The platform owns `Wire.roc` and
    `Worker.roc` as handwritten modules;
  - `cli/Bundle.roc` embeds Music and Counter for `init` and `init --simple`.
    Run `blueprint run check -- tool --update`. Both scaffolds omit lines
    that mark the start or end of a manual listing.
  - `cli/Queries.roc`, which embeds the observatory query pack from
    `observatory/queries/`: `blueprint run check -- tool --update`;
  - the parsed models, `models/parsed/`, from `models/*.qnt` and
    `models/captures/*.qnt`: `blueprint run test-models -- parse NAME`. Only
    this step needs Node.js, after `npm ci --prefix models`;
  - the chapter includes in `docs/index.adoc` from the chapter table
    and the files present, via `blueprint run check -- manual --update`;
  - `scripts/src/{BuildProfile,HostName,Icon,InfoPlist,Meta,Spec,SpecFile,SpecRun}.roc` are byte-identical copies of
    `cli/{BuildProfile,HostName,Icon,InfoPlist,Meta,Spec,SpecFile,SpecRun}.roc` (and `HostName.roc` of `platform/HostName.roc`): change those, then copy.
- **The engine is not patched here.** It is roc-signals' engine package,
  named in `platform/main.roc`, so a change it needs is made in roc-signals
  and taken with a release.
- **The tool builds from any system.** An app author may be on Linux or
  Windows, so `macos.roc build` only writes files and runs `roc`; it never
  calls a macOS program.
- **Failures are one sentence.** Every failure of the tool is explained in
  a sentence by `MacOS.explain`; an unknown command or effect in the host
  is a fatal error with a clear message, never a silent skip.

## Where things go

- Use a maintained Roc package when one supplies the feature. Declare it
  in the platform only when a platform module imports it. Keep an app's
  shared package URL identical to the platform's in this repository.

- The host is several Swift modules, listed in `scripts/src/HostModules.roc`.
  Give a declaration another module needs `package` access and leave the
  rest internal or private.
- The host layout and standing rules are in [Host structure](docs/architecture.adoc#host-structure).
- The native vocabulary in `platform/Ui.roc`; the platform root in
  `platform/main.roc`.
- App authors find accessibility guidance in [Make an app accessible](docs/accessibility.adoc).
- An example is an app with a short README and commented code. Test screens
  live in `tests/apps/`. See "What an example is" in `docs/conventions.adoc`.
- An app's tests under its `tests/`: specs in `tests/specs/<name>.scm`
  (a `(demo …)` spec is a recording, parsed but never run as a test), the
  files they use in `tests/fixtures/`, roc-star suites in
  `tests/star/correctness.roc` and `tests/star/perf.roc`. Every example, fixture app under `tests/apps/` and
  bench harness follows this layout. Give an app used only for checks a fixture directory and at
  least one non-demo spec. Run `blueprint run check -- fixtures`. A
  new example needs at least one test spec accepted by `Spec.portable`, recorded with
  `blueprint run examples -- --update` and its diff reviewed.
- `roc run macos init` uses every tracked file of `examples/media-player`.
  `init --simple` uses `examples/counter`. Change the appropriate example,
  then regenerate `cli/Bundle.roc`.
- Each chapter is a file directly under `docs/`. Declare one form and one
  audience in its header. See "Add to the manual" in `docs/conventions.adoc`
  to choose a chapter for a new section. `README.md` is the app author's
  landing page, short and needing no checkout. `CONTRIBUTING.md` only points
  into the manual. Follow-up work goes in issues.
- Planned work in `plans/`, one file a change, in the order
  `plans/README.md` gives. The change that implements a plan deletes its
  file and its row there, so the directory is empty when the work is done.
  A new plan is only for a missing capability that a user would notice, for a
  wrong result, a crash or lost data, or for a freeze or work that grows faster
  than the data. Drop other ideas, or file a low-priority issue.
- Finish the plans at the front of the order, end to end, before you open later
  ones, and keep few branches open. Progress is capabilities finished and plans
  deleted. A change is done when its capability works, its work grows in
  proportion and it meets its targets. Remove a worktree when its work has landed
  or is dropped. The same holds for work in roc-signals.

## Change discipline

- Every new or changed builder meets [What a builder must meet](docs/conventions.adoc#what-a-builder-must-meet).
- Before 1.0, breaking changes are fine: no compatibility paths, and a line
  in the next release's notes.
- Keep the docs in step in the same commit. Update `docs/ui.adoc` with
  `platform/Ui.roc`, `docs/services.adoc` with the platform's other
  modules, `docs/tool.adoc` with commands, `macos.json` or the host's
  `ROC_*` variables, `docs/specs.adoc` with the spec grammar,
  `docs/get-started.adoc` with the starter and `docs/examples.adoc`
  with an example.
- Pin no compiler outside `scripts/`, whose scripts pin the `roc-stable`
  release `Blueprint.roc` names (`docs/conventions.adoc`, "Two compilers").
- Do not commit build outputs (`examples/<name>/<name>`, `platform/targets/`,
  `build/`) or `.blueprint/`.
- Do not commit or push unless asked.
