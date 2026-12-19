---
title: Add --observe to macos.roc dev, run and test
area: observatory
kind: feature
size: M
depends_on: ["Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [cli/MacOS.roc, cli/Observing.roc (new), cli/App.roc, cli/Cases.roc, cli/Bundle.roc (regenerated), tests/star/tool-args/ (new), docs/observatory.adoc, docs/tool.adoc, docs/test.adoc]
---

An author records a session with the tool they already use:
`roc macos.roc dev --observe` while developing, `run --observe` against the
bundled app, and `test --observe` for one capture per spec. A contributor
asks for a complete record the same way, with `--observe=lossless`. Today
`dev` takes no arguments at all (`cli/MacOS.roc:86`), `test` takes exactly
one of `--update`, `--check` and `--metrics` (`cli/MacOS.roc:87-90`), and
the only way to pass the host a switch is to set the variable by hand
before the command.

## Proposed API

```
roc macos.roc dev --observe                     # records to .macos/observatory/
roc macos.roc dev --observe=full                # a detail level
roc macos.roc dev --observe=lossless            # nothing dropped; the app waits for the writer
roc macos.roc dev --observe=to=build/a.db       # records to that file
roc macos.roc run --observe                     # records to the app's default path
roc macos.roc test --observe                    # one capture per spec
roc macos.roc test --observe=lossless           # as the gate records them
```

`--observe` takes the settings `ROC_HOST_OBSERVE` takes, in the same words
and the same order rule (`to=PATH` last). There is one flag and one
variable behind it. The tool parses the settings, so a mistyped one fails
in the tool with a sentence that lists them, before anything is built.

In the tool the request is a value with closed sets as tag unions:

```roc
## What a launched app records.
Observing : [Unrecorded, Recorded(Settings)]

Settings : {
	## Which families are recorded.
	detail : [Summary, Standard, Full],
	## What a producer does when the buffer is full.
	pressure : [Drop, Wait],
	## Where the capture goes.
	to : [DefaultPath, At(Str)],
}

## The settings a bare `--observe` asks for.
default : Settings

## Read the text after `--observe=`.
parse : Str -> Try(Settings, [UnknownSetting(Str), PathNotLast, EmptyPath])

## The value of `ROC_HOST_OBSERVE` for a launch, if it sets one.
host_variable : Observing -> [Set(Str), Cleared]
```

```roc
match Observing.parse("lossless,to=build/a.db") {
	Ok(settings) => Ok(Dev({ observing: Recorded(settings) }))
	Err(problem) => Err(BadObserve(problem))
}
```

`Run`, `Dev` and `Test` each gain an `observing : Observing` field in
`MacOS.Command`. The Windows tool carries the same choice as a `Str` that
is `""`, `"1"` or a path (`cli/windows.roc:49-51` there), with the detail in
a second variable. Here the tags say which case it is, a path is never
confused with a word, and the mode travels with the request.

## Host work

None in the host. The tool only sets `ROC_HOST_OBSERVE` for the process it
starts:

- `dev` already passes an environment to `roc src/main.roc`
  (`cli/App.roc:267-272`). With no `to=`, `--observe` adds
  `to=<app>/.macos/observatory`, a directory the tool creates and the host
  names a file in. A reload stays in one process on macOS, so one capture
  spans every reload and the tool needs no `-2.db` naming, unlike Windows,
  where Ctrl+R relaunches.
- `run` starts `<bundle>/Contents/MacOS/<name>` with inherited standard
  streams (`cli/App.roc:241`). With no `to=` the host picks its default
  path, under Application Support for the app's bundle identifier, where a
  shipped copy would put it.
- `test --observe` gives each spec run its own
  `to=<app>/.macos/specs/<spec name>/observatory.db` through the `env` field
  `SpecRun.Run` already has (`cli/SpecRun.roc:26`), removes that file first
  because a capture never overwrites, and prints the path under the spec's
  `PASS` or `FAIL` line. A `to=` on `test` is refused, since each spec needs
  its own file. Without `--observe` the tool clears an inherited
  `ROC_HOST_OBSERVE`, so a test run never records by accident. `--observe`
  combines with `--metrics` and with no other flag; `--check --observe` is
  refused in a sentence by `MacOS.explain`, since `--check` starts no app.

`cli/SpecRun.roc` does not change, so its copy in `scripts/src/` does not
either. `build` and `package` take no `--observe`: they start nothing.

Everything that records asks in these words. The gate's stages and the
bench harnesses' `run.sh` scripts set `ROC_HOST_OBSERVE=lossless,to=…`, a
spec run under the tool uses `test --observe=lossless`, and the host's unit
tests hand the same text to the same parser in the host.

## Modelling

Quint: none. The tool sets one variable for the process it starts and the
host's recorder does not change.

roc-star: `tests/star/tool-args/correctness.roc` checks `MacOS.parse` and
`Observing.parse` over generated argument lists and setting lists, with
examples for each command and setting. Its properties: parsing never
crashes; every `Command` renders to arguments that parse back to the same
value; a path after `to=` comes back byte for byte, including one that
holds commas, is the word `lossless` or starts with `--`; the text
`host_variable` sets parses back to the same `Settings`, so the tool and
the host cannot disagree on a mode; and `host_variable` answers `Cleared`
for `Unrecorded` and for nothing else. `tests/star/tool-args/perf.roc` is a
`Bench.workload` over the number of arguments, bounded `Linear`.

## Tests

`expect`s in `cli/MacOS.roc` and `cli/Observing.roc` cover parsing
(`dev --observe`, `dev --observe=full,lossless`,
`dev --observe=to=build/a.db`, `run --observe --target arm64mac`,
`test --observe`, `test --metrics --observe`, `test --check --observe`,
`test --observe=to=x.db`, `dev --observe=loseless`) and `host_variable`'s
answer for each. The `bundle` stage of `blueprint run check`, which drives
`macos.roc` as an author would, runs `test --observe=lossless` on the
scaffolded app and checks that each spec left a capture whose `pressure`
is `wait`. Those are driven specs with stubbed effects, so nothing real is
needed. `cli/Bundle.roc` is regenerated if the starter's files change.

## Documentation

- `docs/tool.adoc`, "Commands" (reference), gains the flag on three rows,
  the settings it takes and where each command puts its capture. It says
  that `test` never records unless asked, even with `ROC_HOST_OBSERVE` set
  in the shell.
- `docs/observatory.adoc`, "Record a session" (how-to), leads with
  `roc macos.roc dev --observe` in Contacts (`examples/contacts`) and
  keeps the variable for an app started by hand.
- `docs/test.adoc` gains "Record a spec run" (how-to): `test --observe`,
  where each spec's capture lands and how to open it.
- Release notes: "`macos.roc dev`, `run` and `test` take `--observe`, with
  the settings `ROC_HOST_OBSERVE` takes."

## Examples

Contacts (`examples/contacts`) is the subject of the how-to. No app's code
changes, and nothing is added to a README.

## Open questions

- Should `test --observe` build as every other test run does?
  Recommendation: yes, with `--opt=dev`, which `run`, `test` and `dev`
  use. A capture should measure what the specs measure. An author who
  wants the timings of a shipped build records the app `build` made, with
  the variable.
- `--observe=to=PATH` reads oddly. The alternative is a second flag,
  `--observe-to PATH`. Recommendation: keep one flag whose text is the
  variable's value, so there is one grammar to learn and to test.

## References

- Windows precedent: `cli/windows.roc` (`DevOptions`, `TestOptions`,
  `observe_default`, `launch!`, `observe_path`, `run_scenario!`);
  `docs/observatory.adoc` ("Turn on recording").
- This repository: `cli/MacOS.roc`, `cli/App.roc`, `cli/Cases.roc`,
  `cli/SpecRun.roc`.
