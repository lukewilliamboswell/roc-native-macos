---
title: Select a build variant from `config/` with `--config`
area: tooling
kind: feature
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [cli/Variant.roc (new), cli/App.roc, cli/Cases.roc, cli/Package.roc, cli/MacOS.roc, cli/Init.roc, tests/apps/builders, examples/starter, cli/Bundle.roc (regenerated), scripts/check_all.roc, docs/tool.adoc, docs/develop.adoc, docs/security.adoc, docs/get-started.adoc]
---

An app can have a release build, a staging build and a developer's own build that differ in a service address or a feature flag, with the values checked when the app compiles. Roc has no conditional import, so the tool decides which file sits at the path the app imports: it copies `config/<variant>/` to `config/selected/` before it runs `roc`. Today the tool has no such step (no file under `cli/` mentions `config/`), and the manual offers only `import "data/words.txt" as words : Str` for one fixed file (`docs/apps.adoc:430-434`). An author who wants a staging server edits the source and remembers to edit it back.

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

The rules are the Windows tool's (`roc-native-windows/docs/apps.adoc`, "Choose a build variant"), unchanged because they are file copying and fit any system:

- `build`, `run`, `test` and `package` use `release` unless `--config` names another; `dev` uses `dev` when `config/dev/` exists. Each prints `Using config <name>`.
- `package` and `ci package` refuse a variant named `dev` or starting with `dev-`.
- A file named `<name>.example.<ext>` stands for a git-ignored `<name>.<ext>` beside it. When that file is missing the tool stops before Roc runs and says to copy the example.
- An app with no `config/` directory is built as today, and `--config` is refused for it.
- `init`'s `.gitignore` (`cli/Init.roc:116-125`) gains `/config/selected/`.

The Windows example returns a `Bool`; the sketch above returns a tag, as the style guide asks of a closed set.

## Tool work

A new pure module `cli/Variant.roc` plans the copy as a list of steps (which variant, which files, which examples are unfilled), and one effect performs it into a stage and then replaces `config/selected/` whole, as `select_variant!` does on Windows (`roc-native-windows/cli/windows.roc:655-703`). The universal build runs `roc build` twice (`cli/App.roc:135`), both against one selection. A stamp in `config/selected/` names the build that wrote it, and a build that finds another's stamp when Roc returns fails and asks to build again, so a program never mixes two variants.

Everything is file writing and `roc`, so it works from Linux and Windows.

## Host work

None.

## Modelling

Quint: none. This issue changes no host code.

roc-star: `tests/star/tool/correctness.roc` gains a target for `Variant`'s plan. For any set of file names under `config/` and any requested variant, the plan copies each of the variant's files once, writes nowhere but `config/selected/`, names every unfilled example, and never plans a `dev` or `dev-*` variant for `package`. `tests/star/tool/perf.roc` gains a workload: planning is `Linear` in the number of files.

## Tests

`expect`s in `Variant.roc` for the default, a named variant, the `dev-` refusal, an unfilled example and no `config/`. The fixture app `tests/apps/builders` gains a `config/` directory with a `release` and a `dev` variant and one spec for each, which the gate runs with the variant the spec is for. A third run starts two builds of different variants at once and expects one to fail on the stamp.

## Documentation

- Three new sections: `docs/tool.adoc`, "When a value is set" (explanation, with a table of build time, launch time and run time), `docs/develop.adoc`, "Choose a build variant" (a how-to that adds a `staging` variant to Music, with the rules above as its reference table), and `docs/security.adoc`, "Keep secrets out of builds" (explanation: an imported file is readable by anyone holding the program, so production keys never go in one). The project layout in `docs/get-started.adoc` gains `config/`.
- Release notes: "`config/<variant>/` and `--config` select values at build time."

## Examples

Music (`examples/starter`) gains one variant with a use a developer would recognise: `config/release/`, the default, leaves the frame-timing readout over its visuals off. The comments in its file and at the import say what a variant is for, why the value is fixed at build time, and what to add for a second that turns the readout on. Adding a `staging` variant is a how-to in `docs/develop.adoc`, written against Music, and Music's `README.md` links to it. Music is what `init` writes, so `cli/Bundle.roc` is regenerated. Contrived cases, a `dev` variant among them, are in the `config/` directory of the fixture `tests/apps/builders`.

## Open questions

- What `dev` does when a file under `config/dev/` changes. `dev` runs `roc src/main.roc`, whose watcher reloads on a saved module (`docs/apps.adoc:505-510`); the tool is not in that loop, so it cannot copy again before each rebuild as Windows does. I'd copy once at start, say so, and ask for a restart of `dev` to change variant values. Whether Roc's watcher follows an `import "file" as` path is unverified.
- Whether specs default to `release`. I'd follow Windows: `test` uses the committed `release` variant unless `--config` is given, so a spec sees the same values on every machine.

## References

- `roc-native-windows/docs/apps.adoc`, "Choose when to set a value", "Keep the values in one module", "Choose a build variant", "Keep secrets out of builds"
- `roc-native-windows/tests/variants-fixture/`
