---
title: Take an author's first steps in the nightly suite with the release's tool
area: foundation
kind: tooling
size: S
depends_on: ["Adopt roc-automation's shared nightly workflow and show its badges"]
needs_roc_signals_release: no
touches: [cli/Cases.roc, cli/App.roc, scripts/release.roc, scripts/src/Release.roc, docs/tool.adoc, docs/test.adoc, docs/releasing.adoc]
---

The nightly run again does what an author does first: it compiles the release's `macos.roc` with the latest nightly and runs `test`, `build` and `init` with it in Music (`examples/starter`), the app `init` writes. That puts back the two things the shared workflow leaves out: the `--opt=speed --specialize=no` build every author gets from `build` and `package` ("Choose a build profile with `--profile dev`, `size` or `speed`"), which the shared runner never asks for because it builds with `--opt=dev`, and the tool itself as a program the nightly must compile. Today's nightly covers both in `beginner!` (`scripts/release.roc:372-394`), and "Adopt roc-automation's shared nightly workflow and show its badges" drops that step.

The tool can be a suite application as the contract stands. Two small things are in the way, and both are ours.

## Proposed API

```sh
$ roc macos.roc test 2>/dev/null
PASS tests/specs/broken.scm
PASS tests/specs/default.scm
…
All 13 passed.
$ roc macos.roc build 2>/dev/null
Built starter.app: starter 0.1 (com.example.starter), for Apple silicon and Intel Macs with macOS 15.0 or later.
```

Standard output carries the result. Progress and the compiler's own output go to standard error.

## Host work

The Swift host does not change.

### The tool prints its result on standard output and the rest on standard error

Today `test` and `build` print everything on standard output, and two kinds of line there differ from run to run. I ran the 0.0.3 tool's `test` in the archived Counter on 19 December and it printed:

```
Running the expect tests: roc test src/main.roc
All (0) tests passed in 5412.1 ms.
Building src/main.roc for Apple silicon Macs (arm64mac)...
0 errors and 0 warnings found in 3.0s while successfully building:
```

The compiler's lines carry timings, because the tool runs `roc test` and `roc build` with inherited output (`cli/Cases.roc:56`, `cli/App.roc:135`). The "Building … for" line names the Mac's kind, so it differs between `macos-15` and `macos-15-intel`. The lines after them (`PASS …`, `All 3 passed.`, `Built counter.app: …`) are the same everywhere.

The change: the two child processes write to the tool's standard error (basic-cli 0.28.1 has `InheritStderr` as a standard-output mode), and the tool's own progress lines (`cli/Cases.roc:54`, `:66`; `cli/App.roc:134`) use `Stderr.line!`. A person at a terminal sees the same text in the same order.

### The archive holds the launcher, and the suite ends with it

`scripts/release.roc archive` copies the release's `macos.roc` to `examples/starter/macos.roc` and adds one last application to `spec.json`:

```json
{
  "path": "examples/starter/macos.roc",
  "cases": [
    { "name": "test",  "args": ["test"],  "stdin": "", "stdout": "PASS …\nAll 13 passed.\n", "stderr": "", "stderr_match": "ignore", "exit_code": 0 },
    { "name": "build", "args": ["build"], "stdin": "", "stdout": "Built starter.app: …\n", "stderr": "", "stderr_match": "ignore", "exit_code": 0 },
    { "name": "init",  "args": ["init", "my-app"], "stdin": "", "stdout": "Created an app on roc-native-macos 0.0.4, …\n", "stderr": "", "stderr_match": "ignore", "exit_code": 0 }
  ]
}
```

This fits the contract as written:

- The launcher's header names `macos-<hash>.tar.zst`, one of the release's own bundles, and no compiler. Its platform is basic-cli, and an example may name one platform.
- A case runs in the directory of the application's file, which is `examples/starter/`. That is where an author runs the tool, and `init` needs `macos.roc` in the current directory.
- `stderr_match: "ignore"` with `stderr: ""` is the contract's form for a case whose standard error varies. Both streams are still captured and kept as evidence, so a compiler crash inside `build` is in the run's logs.
- The tool spawns plain `roc` (`cli/App.roc:135`). The runner adds to the environment it was started with, and the shared action puts the nightly first on `PATH`, so the tool's builds use the nightly.

Music is the app `init` writes, so `test` and `build` there are an author's first steps on the same files. `init` runs last and proves the nightly-built tool can write the scaffold. `beginner!` stays in the release gate, where it also checks that what `init` writes builds.

### Why the inner build finds the platform before the release is public

`release-package test-archive` serves the bundles from a loopback address and passes `--replace-dep` to its own `roc check` and `roc build`. The tool's inner `roc build src/main.roc` gets no such argument, and at release time the platform's URL does not exist yet.

It still builds, because Roc keeps packages by content hash and the runner gives every command of a run one package cache (`roc-automation/scripts/src/Examples.roc`, `run!`). I checked this with Roc 0.1.0 on 19 December, with a header naming a release URL that does not exist:

1. With an empty cache, `roc build` fails with `DownloadFailed`.
2. With `--replace-dep <that URL> http://localhost:8791/<hash>.tar.zst`, it builds.
3. With the same cache, no replacement and the server stopped, it builds.

So the launcher's application goes last in `spec.json`: by then the runner has built `examples/starter/src/main.roc` and the platform is in the cache. `Release.suite` enforces that order. At night the URL is public and the order does not matter.

### The budget

The runner's build command for the 0.0.3 launcher, `roc build macos.roc --no-cache --opt=dev`, took under a second on an Apple silicon Mac. In the 0.0.3 archive's `starter`, the 0.0.3 tool's `test` took 44 seconds (88 `expect`s, a 10-second `--opt=size` build and 13 specs) and its `build` took 22; that tool builds everything with `--opt=size`. With the build profiles, `test` builds with `--opt=dev`, which took 3 seconds for the same app, and `build` with `--opt=speed --specialize=no`. "Choose a build profile with `--profile dev`, `size` or `speed`" measured that build at about 52 seconds for both kinds of Mac together. The case limit is 300 seconds. I have no figure for `macos-15-intel`.

## Modelling

Quint: none. No host state machine changes.

roc-star: `Release.suite` gains one property in `tests/star/release/correctness.roc`: the launcher's application is last, and an application that names the platform bundle comes before it. No performance suite, for the reason given in "Publish the examples archive as a suite the shared nightly runner accepts".

## Tests

- `expect`s in `cli/` for which stream each line goes to.
- The `release-suite` step on both runners runs the three cases against the candidate, in every release and dry run. A dry run is the first evidence of the Intel timing.
- The gate's `tool` stage compares the tool's standard output with a recorded copy, so a new progress line on standard output fails there.

## Documentation

- `docs/tool.adoc`, "Commands" (today "The tool's commands", `docs/apps.adoc:188`), reference: `test` and `build` print their result on standard output and progress on standard error.
- `docs/test.adoc` (today "Test an app", `docs/apps.adoc:553`), a how-to: the two-line example above for a script that wants only the result, linking to that reference.
- `docs/releasing.adoc`, "Nightly compatibility" (`docs/contributing.adoc:651` today), explanation: the launcher's three cases, why its application is last, and what the nightly now covers. The chapter's opening (today "Releasing", `docs/contributing.adoc:492`), a how-to, lists the launcher among what `archive` writes.

Release note: "`macos.roc test` and `build` print progress on standard error; standard output holds the result."

## Examples

Home: Music (`examples/starter`), in the archive only. It gains a `macos.roc` there, and nothing in the repository's copy changes. If another app becomes what `init` writes, the three cases move to it.

Counter is what `init --simple` writes. It gets no case of its own: the suite already checks and builds it as an application, and a second `init` case would prove nothing more about the compiler.

No flag or variable is added. The tool changes which stream its lines go to.

## Open questions

Is the cache order acceptable as the way the inner build is served at release time? I recommend yes. It depends on one compiler behaviour, measured on the pinned release, and the release workflow fails loudly if that changes. The alternative needs no ordering: "Build an app against a replacement platform or compiler without editing it" gives the tool `MACOS_PLATFORM_BUNDLE`, but the runner chooses its loopback port at run time and `test-archive` passes no environment, so nothing could set it.

## References

- `roc-automation/docs/nightly-compatibility.adoc`, "Publish the suite contract" (`stderr_match`, the header rule)
- `roc-automation/scripts/src/Examples.roc` at tools-0.14.0: `run!`, and the comment "A case runs where a reader would run the example, in its own directory"
- `scripts/release.roc:372-394` (`beginner!`); `cli/Cases.roc:52-95`; `cli/App.roc:131-139`, `:226`
- Tooling drafts that touch the same output: "Run named specs, or another directory of specs, with `macos.roc test`" and "Make `macos.roc test --check` check the source and run the expects" both change what `test` prints, and the stream rule must hold for them. "Install the tool once with `roc install macos` and run it as `roc run macos`" ends the per-app launcher; the archive would still write one for this application.
