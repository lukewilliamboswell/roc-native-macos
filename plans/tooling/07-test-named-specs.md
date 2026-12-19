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
```

`--specs` and `--skip-expects` are the Windows tool's flags (`roc-native-windows/docs/spec-runner.adoc:33-41`). Names are new here: Windows selects by directory only.

## Tool work

`MacOS.parse` reads the flags in any order and the names after them. `Cases.run!` takes `Tested`, lists `specs`, keeps the named files, and matches on `mode` where it tests three `Bool`s today (`cli/Cases.roc:31-51`). `SpecRun` does not change. `MacOS.explain` gains `UnknownSpecs({ unknown, known })` and `SpecIsDemo(name)`.

## Host work

None. The host already takes one lowered spec a run in `ROC_SPEC` (`cli/SpecRun.roc:49`).

## Modelling

Quint: none. This issue changes no host code and adds no state machine.

roc-star: `tests/star/tool/correctness.roc` gains a target for `test`'s command line. For any list of flags and names, `Command.parse` (today's `MacOS.parse`) answers the same `Tested` whatever order the flags come in, never crashes, and reports every name that matches no spec. Parsing a dozen arguments has no growth worth a performance suite.

## Tests

`expect`s beside `MacOS.parse` for each flag order, for names with `--update`, and for the two new failures' sentences. The bundle's consumer test (`scripts/bundle.roc`, the `bundle` stage) runs `roc macos.roc test presets` in the app `init` wrote, and `test --specs` on a directory that holds one spec.

## Documentation

- `docs/tool.adoc`: the `test` row of "Commands" (reference); `docs/test.adoc` (how-to), which gains running one spec by name, keeping specs that need a real service in another directory, and `--skip-expects`.
- Release notes: "`macos.roc test` takes spec names, `--specs DIR` and `--skip-expects`."

## Examples

No app's code changes. The how-to in `docs/test.adoc` uses Music (`examples/starter`): `roc macos.roc test --update presets` refreshes its one `presets` spec.

## Open questions

- Whether `blueprint run examples` should take spec names too. I'd leave it: `EXAMPLES=` picks the example, and `roc macos.roc test NAME` in the example's directory runs the same modules.

## References

- `roc-native-windows/docs/spec-runner.adoc`, "Write a behaviour spec" (the command table and `--skip-expects`)
- `roc-native-windows/cli/windows.roc:3324-3332` (`--skip-expects`, `--specs`)
