---
title: Run named specs, or another directory of specs, with `macos.roc test`
area: tooling
kind: tooling
size: S
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [cli/MacOS.roc, cli/Cases.roc, docs/tool.adoc, docs/test.adoc]
---

An author can run the one spec they are working on (`roc macos.roc test increment`), keep specs that need a real server in a directory that runs only when asked (`--specs tests/live`), and skip the `expect` run when an earlier job did it. Today `test` runs every `(test …)` spec under `tests/specs/` or none: `Cases.run!` lists the whole directory (`cli/Cases.roc:34`), and the command line takes exactly one of `--update`, `--check` and `--metrics` with no names (`cli/MacOS.roc:87-90`). So `--update` rewrites every dump in the app, and a 30-spec app waits for all 30 to see one. The repository's own runner filters only by example, with `EXAMPLES="todos workers"` (`scripts/check_all.roc:325`).

## Proposed API

```sh
roc macos.roc test                        # every (test …) spec in tests/specs/
roc macos.roc test increment reset        # tests/specs/increment.scm and reset.scm
roc macos.roc test --update increment     # rewrite one spec's dumps and bounds
roc macos.roc test --specs tests/live     # another directory, in place of tests/specs/
roc macos.roc test --skip-expects         # the specs alone, without `roc test`
```

A name is a spec's file name without `.scm`, as `fuzz` already takes target names (`cli/MacOS.roc:292`). A name that matches no spec is refused with the names there are, as `UnknownFuzzTargets` is (`cli/Fuzz.roc:106-110`). Naming a `(demo …)` spec is refused with a sentence that points at the recording command, since `test` never runs a demo.

The three `Bool`s in `Command`'s `Test` (`cli/MacOS.roc:32`) are one closed set, of which at most one is true. They become a tag, and the new options sit beside it:

```roc
## What `test` was asked for.
Tested : {
	mode : [Judge, Update, Measure, Parse],
	specs : Str,
	names : List(Str),
	expects : [RunExpects, SkipExpects],
}

## Parse `macos.roc test` flags and optional spec names.
parse_test_args : List(Str) -> Try(
	Tested,
	[
		ConflictingTestModes({ first : Str, second : Str }),
		DuplicateFlag(Str),
		MissingSpecsDir,
		UnknownFlag(Str),
	],
)
```

`--specs` and `--skip-expects` are the Windows tool's flags (`roc-native-windows/docs/spec-runner.adoc:33-41`). Names are new here: Windows selects by directory only.

## Tool work

`MacOS.parse` (via `parse_test_args`) reads the flags in any order and the names after them, deduplicating repeated spec names while preserving order:
- Conflicting mode flags (`--update` with `--check` or `--metrics`) fail with `ConflictingTestModes`.
- Duplicate `--specs`, `--skip-expects`, or mode flags fail with `DuplicateFlag`.
- `--specs` with a missing value, empty string, or nonexistent directory fails with `MissingSpecsDir` / `NoSpecsInDir(dir)`.
- Spec names omit `.scm` (e.g., `increment`, matching `target` names); passing `increment.scm` fails with `UnknownSpecs` listing `increment`.
- `Cases.run!` takes `Tested`, lists `specs`, checks that every requested name matches a `.scm` file (failing with `UnknownSpecs({ unknown, known })` if any are missing), rejects any `(demo …)` spec with `SpecIsDemo(name)` pointing to the recording command, and matches on `mode` where it tests three `Bool`s today (`cli/Cases.roc:31-51`).
- `SpecRun` does not change. `MacOS.explain` gains clear one-sentence messages for every new error tag.

## Host work

None. The host receives one lowered spec per run (`--spec` stdin after "Run a spec from standard input, with its output and exit code as the verdict").

## Modelling

Quint: none. This issue changes no host code and adds no state machine.

roc-star: `tests/star/tool/correctness.roc` gains a target for `test`'s command line. For any list of flags and names, `Command.parse` (today's `MacOS.parse`) answers the same `Tested` whatever order the flags come in, never crashes, and reports every name that matches no spec. Parsing a dozen arguments has no growth worth a performance suite.

## Tests

Top-level `expect`s (with `##` doc comments) beside `MacOS.parse` / `Cases` for each flag order, for names with `--update`, for deduplicated repeated names, and for all error sentences (`ConflictingTestModes`, `MissingSpecsDir`, `UnknownSpecs`, `SpecIsDemo`). The bundle's consumer test (`scripts/bundle.roc`, the `bundle` stage) runs `roc macos.roc test presets` in the app `init` wrote, and `test --specs` on a directory that holds one spec.

## Documentation

- `docs/tool.adoc`: the `test` row of "Commands" (reference); `docs/test.adoc` (how-to), which gains running one spec by name, keeping specs that need a real service in another directory, and `--skip-expects`.
- Release notes: "`macos.roc test` takes spec names, `--specs DIR` and `--skip-expects`."

## Examples

No app's code changes. The how-to in `docs/test.adoc` uses Music (`examples/starter`): `roc macos.roc test --update presets` refreshes its one `presets` spec.

## Decisions

- **Keep `blueprint run examples` filtered by `EXAMPLES=` rather than adding spec names**: Contributors run individual specs directly in an example directory with `roc macos.roc test NAME`, keeping the gate script simple.

## Acceptance Criteria

- [ ] `Tested` replaces the three `Bool`s in `Command`'s `Test` (`cli/MacOS.roc:32`) with `[Judge, Update, Measure, Parse]`, `expects : [RunExpects, SkipExpects]`, `specs : Str`, and `names : List(Str)`.
- [ ] `MacOS.parse` accepts `--update`, `--check`, `--metrics`, `--specs DIR`, `--skip-expects`, and spec names in any flag order, rejecting conflicting modes, duplicate flags, missing `--specs` paths, unknown flags, unknown spec names (`UnknownSpecs`), and `(demo …)` names (`SpecIsDemo`) with one-sentence `MacOS.explain` messages.
- [ ] `Cases.run!` skips `roc test` when `expects == SkipExpects`, runs only matching specs in `specs` dir, and `cli/Bundle.roc` is regenerated if any scaffolded tool behavior/docs affect it (`blueprint run check -- tool --update`).
- [ ] `expect`s with `##` doc comments cover CLI parsing and error sentences; `tests/star/tool/correctness.roc` verifies permutation invariance and unknown-name detection; `scripts/bundle.roc` exercises `test presets` and `test --specs`.
- [ ] `docs/tool.adoc` and `docs/test.adoc` are updated; `blueprint run check -- tool`, `blueprint run check -- bundle`, `blueprint run check -- star`, and `blueprint run check` pass.

## References

- `roc-native-windows/docs/spec-runner.adoc`, "Write a behaviour spec" (the command table and `--skip-expects`)
- `roc-native-windows/cli/windows.roc:3324-3332` (`--skip-expects`, `--specs`)
