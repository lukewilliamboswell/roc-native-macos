---
title: Compile host sources from subdirectories of host/
area: host-refactor
kind: tooling
size: S
depends_on: []
needs_roc_signals_release: no
touches: [scripts/build.roc, scripts/src/Build.roc, docs/contributing.adoc, docs/conventions.adoc]
---

A contributor can put a host source in a directory under `host/` and the build compiles it. Today `swift_sources!` lists `host/` itself and keeps the names ending in `.swift` (`scripts/build.roc:127-131`), so a file one level down is left out of `libhost.a` and out of the host's fingerprint without a word. This issue changes the build only. No file moves.

## Host work

`swift_sources!` walks `host/` and every directory under it recursively, and returns each `.swift` file's path relative to the checkout, sorted lexicographically. It skips `host/tests/` (compiled into a separate runner by "Unit-test the Swift host in the check gate") and `host/zig/` (non-Swift worker runtime), and ignores non-`.swift` files and empty directories. Symbolic links under `host/` are rejected with a one-sentence error so the host build never depends on paths outside the tree. Nothing else in the recipe changes, for these reasons, which also decide whether moving files later is cheap:

- `Build.swiftc_args` already maps each source to `../../<path>` and runs from `build/host-<target>` (`scripts/src/Build.roc:101-119`). `swiftc -c` with no output map writes each object into that directory under the source's file name, so `host/window/Views.swift` still gives `Views.o`, and `libtool` archives the same sorted names.
- The order of the sources on the command line changes no object. Compiling the 34 files in two orders gave 34 identical objects.
- The directory of a source does not enter its object, with one exception. Where Swift passes a closure to an Objective-C method that takes a non-escaping block, it calls `swift_isEscapingClosureAtFileLocation` with the length of the source path as given on the command line. `Drawing.swift` has three such calls, all to `performAsCurrentDrawingAppearance` (`host/Drawing.swift:450`, `758`, `825`). Moving that file changes three immediates in `Drawing.o` and the 16 bytes of its `__swift_modhash`.
- `Build.host_inputs` hashes each source under its path (`scripts/src/Build.roc:217-218`), so a moved file changes the fingerprint and CI rebuilds the host once.

Two sources with the same file name cannot both compile: each would be `X.o`, and `swiftc` stops with `filename "X.swift" used twice`. The build checks this before `swiftc` runs in a pure O(N) `Dict`-backed function `Build.shared_names` (never an O(N^2) pairwise loop), and fails in one sentence naming both colliding paths and stating that every host source needs its own file name:

```roc
## Return any filename shared by two or more host Swift source paths.
shared_names : List(Str) -> List({ name : Str, paths : List(Str) })
```

The glue task is unchanged. It writes `roc_swift_abi.h` and `RocGlue.swift` into `host/` and compares them there (`scripts/build.roc:428-451`), and the bridging header stays `../../host/roc_swift_abi.h`.

## Modelling

Quint: no state machine; the build recipe is a function of the source list.

roc-star: `tests/star/scripts/correctness.roc` gains a target over `scripts/src/Build.roc`, once "Check pure Roc with roc-star correctness and performance suites" has brought the tool in. This issue does not wait for that one: the `expect`s land here and the target follows. Its generator makes lists of paths from a small alphabet of directory and file names, so shared names occur often. The properties: `shared_names` is empty exactly when the file names are distinct, and otherwise names every path of each shared name; `swiftc_args` and `host_inputs` give the same answer for every permutation of the same list; and `swiftc_args` names each source once. No performance suite: the input is the host's 34 paths.

## Tests

Top-level `expect`s (each with a `##` doc comment) in `scripts/src/Build.roc` for `shared_names` (empty, distinct nested paths, two-way and three-way basename collisions) and for `swiftc_args` over nested paths, run by the `scripts` stage. With no file moved, `blueprint run build -- host --reproduce` gives the same `libhost.a` bytes as before; only the fingerprint moves, because `scripts/build.roc` and `scripts/src/Build.roc` are inputs to it.

## Documentation

Note: pre-M1 #16 sections in `docs/contributing.adoc` ("Constraints to build with") move to `docs/conventions.adoc` in M1 #16 (`11-organise-the-manual.md`, governed by `plans/README.md`).

- `docs/contributing.adoc`, "Build the platform" (how-to): the Host step says `host/` and its directories where it says `host/*.swift`.
- `docs/contributing.adoc` (post-#16: `docs/conventions.adoc`), "Constraints to build with" (reference): every host source has its own file name, with the failure sentence.
- No line in the release notes.

## Examples

No home among the nine apps and no fixture: the build changes and no app's code does.

## Acceptance Criteria

- [ ] `swift_sources!` in `scripts/build.roc` recursively collects sorted `.swift` paths under `host/`, skipping `host/tests/` and `host/zig/` and rejecting symlinks with a clear error.
- [ ] `Build.shared_names` detects colliding filenames in O(N) via `Dict` grouping before `swiftc` runs, returning a one-sentence failure naming the conflicting paths.
- [ ] `expect`s with `##` doc comments in `scripts/src/Build.roc` cover `shared_names` and nested paths in `swiftc_args` and `host_inputs`.
- [ ] `docs/contributing.adoc` (post-#16: `docs/conventions.adoc`) documents subdirectory scanning and unique-filename rules.
- [ ] `blueprint run build -- host --reproduce` produces identical `libhost.a` bytes for `arm64mac` and `x64mac`, and `blueprint run check` passes.

## References

- `scripts/build.roc:206-217` (`compile!`), `scripts/src/Build.roc:74-80` (why objects are compiled at fixed relative paths).
- `docs/conventions.adoc`, "Constraints to build with", "The same inputs bundle to the same name" (today in `docs/contributing.adoc`).
- The Swift runtime's `swift_isEscapingClosureAtFileLocation`: https://github.com/swiftlang/swift/blob/main/stdlib/public/runtime/SwiftObject.mm
