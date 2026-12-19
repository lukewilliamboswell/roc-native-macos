---
title: Select a build variant from `config/` with `--config`
area: tooling
kind: feature
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [cli/Variant.roc (new), cli/App.roc, cli/Cases.roc, cli/Package.roc, cli/Command.roc, cli/MacOS.roc, cli/Init.roc, tests/apps/builders, examples/starter, cli/Bundle.roc (regenerated), scripts/check_all.roc, docs/tool.adoc, docs/develop.adoc, docs/security.adoc, docs/get-started.adoc]
---

An app can have a release build, a staging build and a developer's own build that differ in a service address or a feature flag, with the values checked when the app compiles. Roc has no conditional import, so the tool decides which file sits at the path the app imports: it copies `config/<variant>/` to `config/selected/` before it runs `roc`. Today the tool has no such step (no file under `cli/` mentions `config/`), and the manual offers only `import "data/words.txt" as words : Str` for one fixed file (`docs/files.adoc`). An author who wants a staging server edits the source and remembers to edit it back.

## Proposed API

```
config/
  release/build.txt         committed; the default
  staging/build.txt         committed
  dev/build.txt             committed
  dev/local.example.txt     committed; copy to local.txt
  dev/local.txt             git-ignored
  selected/                 git-ignored; written by the tool
```

```sh
roc macos.roc build                    # config/release/
roc macos.roc build --config staging   # config/staging/
roc macos.roc dev                      # config/dev/ when it exists
roc macos.roc package                  # config/release/
```

The app reads the selected file at compile time and turns it into types once:

```roc
import "../config/selected/build.txt" as build_text : Str

Build := [].{
	## Whether this build shows the debug panel.
	debug_panel : [Shown, Hidden]
	debug_panel = parse(build_text)
}

parse : Str -> [Shown, Hidden]
parse = |text|
	match text.trim() {
		"on" => Shown
		"off" => Hidden
		_ => crash "config/selected/build.txt: expected on or off"
	}
```

The rules follow the Windows tool (`roc-native-windows/docs/apps.adoc`, "Choose a build variant"), using only file operations so builds run on macOS, Linux, and Windows:

- `build`, `run`, `test`, and `package` use `release` unless `--config NAME` names another; `dev` uses `dev` when `config/dev/` exists (otherwise `release` if `config/` exists). Each prints `Using config <name>` on stderr.
- `package` and `ci package` refuse a variant named `dev` or starting with `dev-` with a one-sentence error in `Command.explain`.
- A file named `<name>.example.<ext>` requires a git-ignored `<name>.<ext>` beside it and is not copied into `config/selected/`. When `<name>.<ext>` is missing, the tool stops before `roc` runs and names the missing copy.
- An app with no `config/` directory builds as today, and passing `--config` fails in one sentence.
- Passing `--config` with an empty name, path separators, `..`, `"selected"`, or a directory absent from `config/` fails in one sentence listing the variants present.
- `init`'s `.gitignore` (`cli/Init.roc:116-125`) adds `/config/selected/`.

## Tool work

A new pure module `cli/Variant.roc` validates variant names and plans the selection before any file moves:

```roc
## Validated variant directory name (1 to 64 ASCII [a-z0-9_-], never "selected").
VariantName :: Str.{
	from_str : Str -> Try(VariantName, [EmptyVariant, ReservedVariant, BadVariantChar(U8), TooLong])
	from_quote : Str -> Try(VariantName, [BadQuotedBytes(Str)])
	to_str : VariantName -> Str
	to_inspect : VariantName -> Str
	is_eq : _
}

CommandKind : [BuildCmd, RunCmd, DevCmd, TestCmd, PackageCmd, CiPackageCmd]

SelectionPlan : {
	variant : VariantName,
	files : List({ source : Str, destination : Str }),
	stamp : Str,
}

plan : { command : CommandKind, requested : [DefaultVariant, Named(VariantName)], available : List(Str), files : List(Str) } -> Try([NoConfig, Selected(SelectionPlan)], _)
```

- `Variant.plan` checks: (1) reject `Named(_)` when `available` is empty; (2) reject `dev` / `dev-*` for `PackageCmd` and `CiPackageCmd`; (3) verify every `<name>.example.<ext>` has `<name>.<ext>` present; (4) exclude `.example.` files and `.DS_Store` from `files`; (5) reject symlinks escaping `config/<variant>/` so no file outside the variant tree is copied.
- One effect stages the variant files and a `.macos-variant` stamp (`<variant>\t<nonce>`) into a fresh temp directory under `config/.selected.tmp-<nonce>` and replaces `config/selected/` atomically.
- The universal build runs `roc build` twice (`cli/App.roc:135`), both against one selection. After `roc` finishes, the tool reads `config/selected/.macos-variant`; if another concurrent build replaced `config/selected/` mid-compile, it fails with a one-sentence `Command.explain` error rather than merging slices from two variants.
- Pure file operations and `roc` only: works identically on Linux, Windows, and macOS.

## Host work

None.

## Modelling

Quint: none. This issue changes no host code.

roc-star: `tests/star/tool/correctness.roc` gains a target for `Variant.plan`, `VariantName.from_str`, and `VariantName.from_quote`. For any set of file names under `config/` and any requested variant, `VariantName` rejects `/`, `\`, `..`, NUL, and `"selected"` (`from_quote` matches `from_str`, and `to_inspect` formats a concise summary); the plan copies each non-example file once, writes nowhere outside `config/selected/`, names every missing `<name>.<ext>`, never plans `dev` or `dev-*` for `PackageCmd` or `CiPackageCmd`, and never crashes on arbitrary paths. `tests/star/tool/perf.roc` gains a `Bench.workload` proving `Variant.plan` is `Linear` in the number of files (using a `Dict`/`Set` lookup for `.example.` matching, never pairwise `O(N^2)`).

## Tests

`expect`s in `Variant.roc` cover `DefaultVariant`, `Named`, `dev`/`dev-*` refusal, missing `<name>.<ext>`, invalid variant names via `from_str` and `from_quote` (`""`, `"../x"`, `"selected"`), `VariantName.to_inspect`, symlink escape rejection, and `NoConfig`. The fixture `tests/apps/builders` gains a `config/` directory with `release` and `dev` variants and one spec for each, which the gate runs with `--config`. A host/tool test starts two overlapping variant selections against the same directory and confirms the stamp mismatch stops cleanly with a one-sentence error.

## Documentation

- `docs/tool.adoc`: "When a value is set" (explanation, with a table of build time, launch time, and run time).
- `docs/develop.adoc`: "Choose a build variant" (how-to adding a `staging` variant to Music, with the selection rules table).
- `docs/security.adoc`: "Keep secrets out of builds" (explanation: imported config files are embedded in the binary, so production secrets never go in `config/`).
- `docs/get-started.adoc`: add `config/` to the project layout.
- Release notes: "`config/<variant>/` and `--config` select values at build time."

## Examples

Music (`examples/starter`) gains `config/release/` (leaving the frame-timing readout `Off`), with comments explaining build-time selection and how to add a `staging` or `dev` variant (`docs/develop.adoc` walks through adding `staging`). Music is the `init` scaffold, so `cli/Bundle.roc` is regenerated (`blueprint run check -- tool --update`). Edge cases (`dev` variant, `.example.` check) live in `tests/apps/builders`.

## Decisions

- **Copy `config/dev/` once at `dev` start**: `dev` runs `roc src/main.roc`, whose watcher reloads edited modules without invoking the tool (`docs/develop.adoc`, "Reload as you save"). Copying `config/dev/` once at start avoids hooking Roc's watcher; the tool notes at startup that changing variant files requires restarting `dev`.
- **`test` defaults to `config/release/`**: Unless `--config` is passed, `test` selects `release` so specs see identical committed values on every developer and CI machine.

## Acceptance Criteria

- [ ] `cli/Variant.roc` validates `VariantName` (`from_str`, `from_quote`, `to_str`, `to_inspect`, `is_eq : _`, `1..64` `[a-z0-9_-]`, rejecting `"selected"`, `/`, `..`, NUL), plans selections in `O(N)` (`Linear`), enforces `<name>.example.<ext>` pairs, rejects `dev`/`dev-*` for `package`/`ci package`, and verifies `.macos-variant` stamps after builds.
- [ ] `--config` works on `build`, `run`, `test`, and `package` without calling any macOS program (cross-OS `macos.roc build` works on Linux/Windows), `dev` selects `config/dev/` once at startup, and `Command.explain` reports all errors in one sentence.
- [ ] `tests/star/tool/correctness.roc` and `tests/star/tool/perf.roc` (`max_growth: Linear`) pass; `cli/Variant.roc` `expect`s, `tests/apps/builders` variant specs, and stamp-conflict tests pass.
- [ ] `examples/starter` and `cli/Bundle.roc` are updated; `docs/tool.adoc`, `docs/develop.adoc`, `docs/security.adoc`, and `docs/get-started.adoc` are updated; `blueprint run check` passes.

## References

- `roc-native-windows/docs/apps.adoc`, "Choose when to set a value", "Keep the values in one module", "Choose a build variant", "Keep secrets out of builds"
- `roc-native-windows/tests/variants-fixture/`
