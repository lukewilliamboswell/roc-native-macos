---
title: Set the bar for examples and check its layout rules in the gate
area: examples
kind: docs
size: M
depends_on: []
needs_roc_signals_release: no
touches: [docs/contributing.adoc, docs/conventions.adoc, docs/examples.adoc, AGENTS.md, README.md, .gitignore, scripts/check_all.roc, scripts/src/Repo.roc, scripts/build.roc, scripts/release.roc, scripts/src/Release.roc]
---

A contributor adding or changing an example can check it against written rules, and the gate checks the ones a script can see. Today the manual asks only that a new example has one spec, a tile in the README grid and a row in "The examples" (`docs/contributing.adoc:155-159`). No example has a README or a `macos.json`: `.gitignore:6-12` ignores everything under `examples/*/` except `.roc` and `.md` files, `assets/`, `tests/`, `src/` and `logic/`, so a `macos.json` cannot be committed. Only `examples/starter` has a `logic/` package, and only `about` and `starter` have an icon. The window of every example is titled with its process name (`host/App.swift:29`), which is why `docs/images/todos.png` shows a window called "todos".

## The bar

An example is an app a person would open twice. It has a purpose its user would name, real content, and a layout that looks finished. A screen that exists to exercise the platform is a fixture and lives in `tests/apps/` ("Move about, gallery, player and visualizer to tests/apps as fixtures").

The bar follows roc-automation's guidance for examples (`docs/examples.adoc` there, "What an example is for"): realistic, focused, documented, high quality, few. That guidance says an example "demonstrates one thing", and this repository keeps few, capable apps. The two agree when the one thing is a problem. Each example solves one problem a user would recognise, uses the features that problem needs, and takes nothing for coverage. A feature the problem does not need goes to another app or to a fixture, however small it is. Each example also teaches one part of the platform in depth, and its issue names that part.

An example teaches through its code. The reader is an author who has never seen the platform, reading `src/main.roc` from the top with nothing else open. Comments say what the code is about to do, why it is done that way, and what to change to adapt it. The README is a front door and stays short. A walkthrough of a task is a how-to in the manual, in the chapter that owns the task, written against the example whose problem needs it.

An example's directory:

```
examples/<name>/
  README.md                    the front door: what the app is for, a picture, how to run it, a link to the manual
  macos.json                   its name, bundle identifier, version, category and copyright
  src/main.roc                 the program
  src/<Module>.roc             views, stores and the sites that ask for effects
  logic/main.roc               the package header of its pure decisions
  logic/<Module>.roc
  assets/icon.png              the icon, 1024 by 1024 pixels
  assets/                      the content it ships; CREDITS.md for anything under another licence
  tests/specs/<task>.scm       one spec for each task the manual walks through, one for each failure state
  tests/specs/demo.scm         the (demo …) the app's picture is recorded from
  tests/fixtures/              the files its specs open or drop
  tests/star/correctness.roc   a roc-star suite over logic/
  tests/star/perf.roc          workloads for decisions whose cost grows with their input
```

The rules, each one checkable by a reviewer:

1. The README's first sentence says what a person uses the app for and names no platform feature. "Verify a download against the checksum its publisher lists" passes; "`Ui.file_button` and a drop zone delivering `File` handles" does not.
2. The app opens on real content or a designed empty state. It has no sample data that stands for nothing (`examples/gallery/src/main.roc:115` offers Apple, Banana and Cherry), no control whose press is meant to be refused (`examples/player/src/main.roc:60`, "Escape Assets"), and no label that names an API.
3. `macos.json` names the app, so the Finder, the Dock and the menu bar show "Contacts" and not "contacts". From "Add Ui.window to set a window's title, size limits and starting placement" each example also sets its title and size limits; until then `width: AtLeast` on the root stack is the minimum.
4. Nothing truncates or overlaps at the window's smallest size, and the layout holds when the window grows. A reviewer runs the app once with `ROC_APPEARANCE=dark` (`host/App.swift:30-32`).
5. Every list and pane has an empty state. Every effect that can fail has a failure state written as a sentence the user can act on. An inspected tag is not such a sentence (`examples/file-inspector/src/main.roc:153` shows `unavailable (${Str.inspect(e)})`).
6. Every action can be done from the keyboard. The main action answers Return, and the actions a user repeats have shortcuts, listed in the app's row of the manual's examples table.
7. The example passes the accessibility bar of "Write the accessibility chapter and the contract every builder must meet", each point checked by a spec in its own `tests/specs/` once the step it needs exists: a recorded accessible tree for each screen with no unnamed element; a spec named `keyboard` that does the main task with `focus`, `press` and `fill` alone; a recorded tab order that reads as the layout does; an announcement expected for every outcome that arrives on its own; for an app that animates, a spec that sets Reduce Motion and expects the animation stopped; semantic `Ui.Color` values, or `Adaptive` with both values chosen for contrast. Colour is never the only signal (`examples/stopwatch/src/main.roc:97-101` marks the fastest and slowest lap by colour alone).
8. Decisions live in `logic/`, a package with no `pf.` import. `src/` holds views, stores and sites. The app's own types follow the Roc style guide: a closed set is a tag union (`examples/todos/src/main.roc:14` has `done : Bool`). A one-module example with no decision worth a property is exempt and is named in `Repo.single_module_examples`; `counter` is the only one.
9. `tests/star/correctness.roc` states the properties the logic holds over generated inputs, and `tests/star/perf.roc` states how a decision's cost may grow where it has a size axis. Both are registered as "Check pure Roc with roc-star correctness and performance suites" lays out.
10. Each task the manual walks through against the app has a spec, and each failure state has one. A spec simulates every effect, so no spec needs a network, a device or a system service. At least one of its specs is one the shared nightly runner can run, which "Run a spec from standard input, with its output and exit code as the verdict" calls portable: `Spec.portable` accepts it, so its setup cannot make the host skip. A spec that sets `(renderer metal)` is not portable. Music takes over the Metal specs of `player` and `visualizer`, and Mandelbrot and Harbourline draw on surfaces, so each of the three keeps at least one spec that does not set it. Every example is an application in the nightly suite; a fixture is not, and may hold unportable specs alone.
11. One demo, `tests/specs/demo.scm`, follows the manual's walkthrough and records a tile under 400 KB (`docs/contributing.adoc:380-384`). It reaches no network and shows no path on the recorder's machine.
12. A feature's example is an existing app made more capable. An issue that adds an example states why none of the existing ones can carry its features without a contrived screen, and the maintainer agrees before the directory is made. A feature with no honest home ships with a fixture under `tests/apps/` and no example, and its issue says so. A fixture is never listed among the examples.
13. The code is commented for a reader going top to bottom with no other context. Each module opens by saying what it holds and where to read next. Each top-level definition has a doc comment that says what it does and why it is done that way, and the places an author would change to adapt the app say so. `examples/counter/src/main.roc` on the `init-simple` branch is the model: its three comments explain the state, the view built once, and how an action changes the state.
14. The README is at most 40 lines: the app's name and one paragraph on what it is for, its picture, the two commands that run it from the release archive, and a link to its how-to in the manual. It holds no walkthrough, no API list and no measured result.
15. Between them the examples use every author-facing feature, or the feature is on a reviewed list. Each exposed builder of `platform/Ui.roc` and each exposed function of an effect module (`Audio`, `Files`, `Worker` and those the roadmap adds) is used by at least one example's `src/`, or is listed in `Repo.fixture_only` with the fixture under `tests/apps/` that covers it and the reason no example can use it honestly. An issue that adds a feature adds one or the other. This rule never justifies adding a feature to an app: where no app has a use for it, the answer is the list.
16. An example names a package in its own header, and only a maintained one, at the release the platform itself names for it ("Name packages in the platform and document how an app uses one"). It copies no package's module into `logic/`.

The README's picture comes from `docs/images/`, a still taken by a `(screenshot …)` step once "Take a screenshot in a spec, and one when a spec fails" lands. Its commands are `roc ../../../macos.roc run` from the archive, and `roc run macos run` once "Install the tool once with `roc install macos` and run it as `roc run macos`" lands. It names no compiler version and links to "Get started" for the compiler. Credits for shipped content stay in `assets/CREDITS.md`. What an app may do is its `grants` line in `src/main.roc` once "Add Grants and refuse services an app did not declare" lands, with a comment beside it.

What each example's code teaches, and the how-to written against it:

| Example | Its problem | What its code teaches |
|---|---|---|
| Counter | Count by hand | State, a view built once, actions, keys: the whole of a first app in one module |
| To-Do | Keep a short list | A store table, a form, a derived filter, saving and loading, and decisions split into `logic/` |
| Contacts | Keep an address book | A list of thousands of rows with a query, a selection and a detail; a form that checks its input; a job that builds a file |
| Stopwatch | Time laps and count down | Time: an interval that runs only while needed, and a machine's states as a tag union |
| Checksum | Verify a download | Files as handles: a digest, reading text, saving, and each outcome in words |
| Releases | Read a project's releases | One HTTP request: built, cancelled, decoded, and every failure turned into a sentence |
| Mandelbrot | Explore a fractal | Work off the main thread: a task asked once a band, data answered, a new view cancelling the old |
| Music | Play songs | A whole app in modules, the one module where audio meets the platform, and a user's file handed to a job |
| Harbourline | Run a quarter from data | Turning data into a plan and showing it beside its table |

The two scaffolds differ in one place. `init` writes the `macos.json` of the app it creates (`cli/Init.roc:35`), so `examples/starter` tracks none, and neither does `examples/counter`, which `init --simple` writes (commit `150b707` on the `init-simple` branch; the tooling area reports it merged and released in 0.0.3, and it is not on `integration`). `release -- archive` writes one for each archived copy. Every tracked file of a scaffold reaches a new author's project, its README included, so a change to either regenerates `cli/Bundle.roc`. A scaffold's README is written for the author of the new app, and its comments matter most of all: they are the first thing that author edits around.

## Host work

None. The scripts change:

- `.gitignore` stops ignoring `examples/*/macos.json`.
- `scripts/build.roc` builds each example's `.app` itself (`scripts/build.roc:519-540`); it takes the name, identifier and version from the example's `macos.json`, as `macos.roc build` does (`cli/App.roc:188-201`), so a checkout's build and the tool's agree.
- The `examples` stage (`scripts/check_all.roc:320-331`) gains a layout check before it runs specs. `Repo.example_problems` takes the tracked paths of one example and answers a sentence for each missing part: `README.md`, `macos.json`, `assets/icon.png`, a demo, a spec that is not a demo, a spec that `Spec.portable` accepts (until that function exists, a spec with no `(renderer metal)` in its setup), and either `logic/main.roc` with `tests/star/correctness.roc` or an entry in `Repo.single_module_examples`. It also counts the README's lines against rule 14, looks for a link into the manual, and names a module whose first definition has no doc comment.
- Coverage is checked beside the layout check, by `Repo.coverage_problems` in the same stage. It reads three things: the names each author-facing module exposes, from the module's header; every `<Module>.<name>` used in `examples/*/src/*.roc`; and `Repo.fixture_only`, a list of `{ name, fixture, reason }`. It answers a sentence for an exposed name with neither a use nor an entry, for an entry an example now uses, and for an entry whose fixture does not use the name. From the same reading it writes the "Uses" column of the manual's examples table between two marker lines, with the stage's existing `--update`, and fails when the table differs, as `cli/Bundle.roc` is held to the starter. It adds no flag and no variable. It sees names, so a new tag of an existing type is outside it.
- `Repo.examples_below_bar` lists the examples that do not pass yet, so this issue merges with the gate green. Each polish issue removes its example from the list, and the list is deleted when it is empty.
- The archive already copies every tracked file of an example but its demo (`scripts/release.roc:203-212`), so READMEs, icons and `macos.json` files ship once they are tracked. The archive's own README (`scripts/release.roc:222-262`) gains a table of the examples with each one's first sentence and a link to the manual.

## Modelling

Quint: none. This issue changes no host state machine.

roc-star: this issue adds no suite. It makes a `logic/` package and a correctness suite part of what an example is. The layout check only looks for the files, so this issue depends on nothing, and every example starts in `Repo.examples_below_bar`. Running the suites is the work of "Check pure Roc with roc-star correctness and performance suites", which holds the list of suites the gate runs, and each polish issue depends on it for its suite. For each example, the issue that polishes it says what its `logic/` package holds and what its suite checks.

## Tests

`Repo.example_problems` is pure and has `expect`s in the `scripts` stage: a complete example answers nothing, each missing part answers its one sentence, a README of 41 lines is named, an exposed name with no use and no entry is named, a stale entry is named, an example whose every spec sets `(renderer metal)` is named, and a single-module example is not asked for a logic package. The `examples` stage fails on an example that is neither complete nor in `Repo.examples_below_bar`, and on a name in that list that now passes, so the list cannot go stale.

## Documentation

The manual follows roc-automation's `docs/documentation.adoc`: one chapter a file, each text one of tutorial, how-to, reference or explanation.

- `docs/conventions.adoc`: a new section, "What an example is" (reference), with the directory and the sixteen rules, and one paragraph of explanation on how one problem an app reconciles "focused" with "few". `docs/contributing.adoc`, "Driving an app" > "Specs" keeps its paragraph on fixtures and points at `tests/apps/`. "Demos" says a demo follows the manual's walkthrough. `docs/conventions.adoc`, "The check gate" describes the layout check in the `examples` row (reference).
- `docs/examples.adoc` (reference): a table of app, what it is for, its keys, a link to the how-to written against it, and a generated column, "Uses", of the builders and effects its source calls. Below it a second generated table lists the fixture-only features with their reasons, from `Repo.fixture_only`. The list of builders each example uses goes; `docs/ui.adoc` is the reference for builders. Each polish issue adds or revises one how-to in the task-family chapter that owns its task and names it in its own Documentation section.
- `AGENTS.md`, "Where things go": one bullet, that an example is an app with a short README and commented code, and that a test screen goes in `tests/apps/`.
- `README.md`: the grid shows every example, the starter included, and each tile links to the example's README.
- Release notes: "Each example in the archive has a README, an icon and its metadata."

## Examples

Every example is held to this bar, and none changes in this issue. The polish issues bring each one up to it: "Polish counter into the smallest complete app", "Polish todos into a to-do list a person would keep", "Polish contacts into an address book", "Polish stopwatch into a stopwatch and a timer", "Give the starter a README and a place in the examples grid", "Replace file-inspector with Checksum, an app that verifies downloads", "Replace http-fetch with Releases, a browser of a project's releases" and "Replace workers with Mandelbrot, a fractal explorer". "Move about, gallery, player and visualizer to tests/apps as fixtures" takes the four test screens out, which leaves eight examples where there are twelve. Under rule 12 the roadmap adds one, "Add Harbourline, the one example that reads data from plots, maps and tables". No example has a README today. These issues create them, short. A feature issue adds its walkthrough to the manual, and adds to the example the commented code that uses the feature; it adds no section to a README.

## Open questions

- Should a release attach built apps for people with no Roc? I recommend no for now. A downloaded app needs a Developer ID signature and notarization to open without a warning (`docs/ship.adoc`, "Distribute it with a Developer ID"), and the release workflow holds no certificate. The archive needs only Roc, on any system.

## References

- roc-automation: `docs/examples.adoc` ("What an example is for"), `docs/documentation.adoc` ("Keep the README short", "Give each page one purpose").
- roc-native-windows: `examples/*/README.md`, `examples/*/logic/main.roc`, `examples/*/tests/star/correctness.roc`, `docs/apps.adoc` ("Choose an example"), `docs/contributing.adoc` ("Review the example windows", "Check pure app logic with roc-star", "Refresh the README recordings"), `scripts/build.roc:26` (`star_examples`) and `:38-49` (`test_apps`).
- This repository: `docs/contributing.adoc:143-159` and `:331-354`, `docs/apps.adoc:447-497`, `scripts/check_all.roc:309-331`, `scripts/src/Release.roc:83-96`.
