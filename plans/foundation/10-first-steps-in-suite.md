---
title: Take an author's first steps in the nightly suite with the release's tool
area: foundation
kind: tooling
size: S
depends_on: ["Adopt roc-automation's shared nightly workflow and show its badges"]
needs_roc_signals_release: no
touches: [cli/Cases.roc, cli/App.roc, cli/Init.roc, cli/Command.roc, scripts/release.roc, scripts/src/Release.roc, tests/star/release/correctness.roc, docs/tool.adoc, docs/test.adoc, docs/releasing.adoc]
---

The nightly run again does what an author does first: it compiles the release's tool with the latest nightly and runs `test`, `build`, and `init` with it in Music (`examples/starter`), the app `init` writes. That restores the two checks `foundation/09-shared-nightly.md` leaves out: the `--opt=speed --specialize=no` build every author gets from `build` and `package` (`tooling/09-build-profiles.md`), which the shared runner skips because it builds examples with `--opt=dev`, and compiling the tool itself on the nightly. Today's nightly runs both in `beginner!` (`scripts/release.roc:372-394`).

## Proposed API

```sh
$ roc run macos test 2>/dev/null
PASS tests/specs/broken.scm
PASS tests/specs/default.scm
…
All 13 passed.
$ roc run macos build 2>/dev/null
Built starter.app: starter 0.1 (com.example.starter), for Apple silicon and Intel Macs with macOS 15.0 or later.
```

Standard output carries only the deterministic verdict lines. Progress lines and all child compiler output (`roc test`, `roc build`) go to standard error.

## Host work

The Swift host does not change.

### Standard output vs standard error

Today `test` and `build` write progress and child compiler output onto standard output, where lines vary across machines and runs:

```
Running the expect tests: roc test src/main.roc
All (0) tests passed in 5412.1 ms.
Building src/main.roc for Apple silicon Macs (arm64mac)...
0 errors and 0 warnings found in 3.0s while successfully building:
```

`roc test` and `roc build` print timings and error counts to child stdout by default, and `"Building ... for ..."` names the runner's architecture (`macos-15` vs `macos-15-intel`). The verdict lines after them (`PASS ...`, `All N passed.`, `Built starter.app: ...`, `Created an app on roc-native-macos ...`) are identical across machines.

Change `cli/Cases.roc` and `cli/App.roc` so:
- tool progress lines (`Cases.roc:54`, `:66`; `App.roc:134`) write via `Stderr.line!`;
- child `roc test` and `roc build` commands capture or pipe both child stdout and child stderr and forward both streams to the tool's `Stderr` (using `Cmd` capture + `Stderr.write!` or redirected file descriptors, not `InheritStdout`, since `roc` writes timings to stdout). A person at a terminal still sees the exact same lines in order, while `2>/dev/null` or `stdout` capture receives deterministic verdict lines only.

### Adding the tool application to `spec.json`

Because `tooling/12-install-the-tool.md` deletes the per-app `macos.roc` launcher from releases and `init`, `scripts/release.roc archive` copies the bundled tool app (`examples/starter/macos.roc` as the archive-only suite entry for `cli/main.roc` + modules, without modifying the repo's `examples/starter/`) and appends it as the **last** application in `spec.json`:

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

This satisfies the suite contract:
- `examples/starter/macos.roc` names `basic-cli` (no compiler constraint);
- each case executes in `examples/starter/` (where `build` and `test` expect `src/main.roc`, and `init my-app` creates a clean subdirectory `my-app` without colliding with `examples/starter/`);
- `stderr_match: "ignore"` with `stderr: ""` permits varying compiler timings and architecture lines on stderr while preserving both streams as diagnostics on failure;
- `cli/App.roc` spawns `roc`, which inherits `PATH` with the nightly first.

`beginner!` remains in `scripts/release.roc` for the release gate, where it also compiles and tests the newly initialized `my-app`.

### Why the inner build finds the platform before the release is public

`release-package test-archive` passes `--replace-dep` to its own `roc build` of `examples/starter/macos.roc` and `examples/starter/src/main.roc`, while the tool's inner `roc build src/main.roc` passes no `--replace-dep`. Because Roc stores packages by content hash in a shared cache across a `release-package` run (`roc-automation/scripts/src/Examples.roc`, `run!`), placing `examples/starter/macos.roc` **last** in `spec.json` ensures `examples/starter/src/main.roc` has already populated the package cache with the release's platform bundle before the tool runs `build`. `Release.suite` enforces this ordering (returning a `SuiteError` if a tool application appears before any platform-dependent app).

### The budget

Building `macos.roc` with `--opt=dev --no-cache` takes under 1 s on Apple silicon. `test` builds with `--opt=dev` (~3 s + ~30 s for 13 specs), and `build` compiles both targets with `--opt=speed --specialize=no` (~52 s on Apple silicon, within the 300 s per-case ceiling; `release.yml` dry run confirms `macos-15-intel` timing).

## Modelling

Quint: none. No host state machine changes.

roc-star: `tests/star/release/correctness.roc` adds a property on `Release.suite`: the tool launcher application is always the final entry in `apps`, after every application that imports the platform bundle. No performance workload is needed (renders tens of cases once per release).

## Tests

- `expect`s in `cli/Cases.roc`, `cli/App.roc`, and `cli/Init.roc` verify stream routing (progress and compiler output on stderr; verdict lines on stdout, invariant across `arm64mac` vs `x64mac`).
- `release-suite` on `macos-15` and `macos-15-intel` runs the three tool cases (`test`, `build`, `init`) in every release and PR dry run.
- The gate's `tool` stage compares the tool's stdout against a recorded snapshot, catching any new progress line printed to stdout.

## Documentation

- `docs/tool.adoc`, "Commands" (reference): document stdout (verdict) vs stderr (progress/compiler) for `test`, `build`, and `init`.
- `docs/test.adoc` (how-to): show `2>/dev/null` script usage for `test` and `build`, linking to `docs/tool.adoc`.
- `docs/releasing.adoc`, "Nightly compatibility" (explanation) and "Releasing" (how-to): document the launcher entry in `archive`, why it sits last in `spec.json`, and what the nightly suite now covers.
- Release note: "`roc run macos test` and `build` print progress on standard error; standard output holds the result."

## Examples

Music (`examples/starter`) gets the archive-only `macos.roc` entry at archive time; its tracked repository files stay unchanged. Counter (`init --simple`) needs no duplicate `init` case because it is already checked and built as its own suite application.

## Decisions

- **Use shared package cache ordering (`examples/starter/macos.roc` last in `spec.json`)**: Avoids adding a hidden environment variable to `cli/App.roc` just for `release-package test-archive` (which passes no custom env vars per-case); `Release.suite` enforces the order statically and dry runs fail loudly if Roc's cache behavior ever changes.

## Performance

- **What can grow:** The tool's output and the number of specs in Music. No app code changes, so there is no capture to record and no bench.
- **Record:** Nothing with the observatory. The pull request states what the gate's `tool` stage and the release roc-star suite add to a smoke run.
- **Expected cost:** One check of stdout in the gate and one pure property. Capturing child output holds it in proportion to what `roc` prints, and it is forwarded once. The three suite cases run in the release and the nightly, not in a smoke run.
- **Look for:** A second build or test run made only to compare stdout, and child output held back until the child ends, so a long build looks stuck.
- **Queries:** None. Read the step times the check prints.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `cli/Cases.roc` (`test`) and `cli/App.roc` (`build`) route all progress lines and child `roc` stdout/stderr to `Stderr`, leaving only deterministic verdict lines on `Stdout`.
- [ ] `scripts/release.roc archive` and `Release.suite` include the tool application as the final entry in `spec.json` (`test`, `build`, `init my-app`) with `stderr_match: "ignore"`.
- [ ] `tests/star/release/correctness.roc`, `cli/` `expect`s, the gate `tool` stage stdout check, and `release-suite` on `macos-15` and `macos-15-intel` pass.
- [ ] `docs/tool.adoc`, `docs/test.adoc`, and `docs/releasing.adoc` are updated; `blueprint run check` passes.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-automation/docs/nightly-compatibility.adoc`, "Publish the suite contract" (`stderr_match`, header rule)
- `roc-automation/scripts/src/Examples.roc` at `tools-0.14.0`: `run!`
- `scripts/release.roc:372-394` (`beginner!`); `cli/Cases.roc:52-95`; `cli/App.roc:131-139`, `:226`
- `tooling/07-test-named-specs.md`, `tooling/08-test-check-on-any-system.md`, `tooling/12-install-the-tool.md`
