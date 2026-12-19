---
title: Make `macos.roc test --check` check the source and run the expects
area: tooling
kind: tooling
size: S
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [cli/Cases.roc, cli/App.roc, cli/MacOS.roc, cli/Workflow.roc, docs/tool.adoc, docs/test.adoc, docs/ship.adoc]
---

An author on Linux or Windows gets one command that says whether the app is sound, and exits 0 when it is: `roc macos.roc test --check` type-checks the app, runs its `expect`s, reads `macos.json` and the icon as `build` would, and parses every spec. Today `--check` parses the specs and returns before anything else runs (`cli/Cases.roc:39-51`). Plain `test` runs the `expect`s on any system but then always fails off a Mac with `NotAMac` (`cli/Cases.roc:60-63`), so a Linux CI job has no passing form of it. A typo in `macos.json` or a 100-pixel icon is found only by `build`.

## Proposed API

```sh
roc macos.roc test --check
```

In order, each stage printing one line:

1. `roc check src/main.roc`.
2. `roc test src/main.roc`, unless `--skip-expects` is given.
3. The metadata and the icon: `macos.json` parses and every field is valid, and `assets/` holds one usable icon. These are the checks `build` makes before it writes the bundle (`cli/App.roc:169-217`), run without building.
4. Every spec under `tests/specs/` parses, demos included, as today.

It runs no native program and needs no Mac. The first failing stage ends it with that stage's sentence from `MacOS.explain`. Windows' `test --check` does the same four things for its own files (`roc-native-windows/docs/spec-runner.adoc:34`, `roc-native-windows/docs/apps.adoc:1170-1175`).

## Tool work

`Cases.run!`'s check branch calls `roc check` and `roc test` before it parses. The metadata and icon checks move out of `App.build!` into a function both call, so one home holds each rule. `MacOS.explain` gains `CheckFailed(entry)` for a failed `roc check`. `cli/Workflow.roc` can then run `test --check` in the Linux packaging job before `ci package`, which costs no macOS minutes.

## Host work

None.

## Modelling

Quint: none. This issue changes no host code.

roc-star: `tests/star/tool/correctness.roc` gains a target for the shared metadata check. For any `macos.json` text and any set of flags, the function `--check` calls and the one `build` calls give the same verdict, and a refusal names the field. No performance suite: the input is a file of a dozen fields.

## Tests

`expect`s for the stage order and the new sentence. The cross-compile jobs of `release.yml` (Linux and Windows, no checkout) run `roc macos.roc test --check` in the app `init` wrote and expect exit 0, then break `macos.json` and expect the metadata sentence.

## Documentation

- `docs/tool.adoc`: the `test` row of "Commands" (reference); `docs/test.adoc` (how-to), which says today that `--check` only parses, gains the four stages and that the command needs no Mac; `docs/ship.adoc`, "Ship it from CI" says the Linux job runs it first.
- Release notes: "`test --check` now type-checks the app, runs its `expect`s and checks `macos.json` and the icon, on any system."

## Examples

No app's code changes. The workflow `init` writes with Music (`examples/starter`) runs `test --check` in its Linux job.

## Open questions

- Whether a `roc check` warning fails `--check`. I'd fail on errors only and print warnings: Windows treats warnings as errors in its own repository's check (`roc-native-windows/docs/contributing.adoc:81`), which is a contributor's rule, and an author can't always fix a warning that comes from a dependency or a newer compiler.

## References

- `roc-native-windows/docs/apps.adoc`, "Check an app"
- `roc-native-windows/docs/spec-runner.adoc`, "Write a behaviour spec"
