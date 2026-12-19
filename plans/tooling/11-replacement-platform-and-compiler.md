---
title: Build an app against a replacement platform or compiler without editing it
area: tooling
kind: tooling
size: S
depends_on: ["Gate the platform on Roc 0.1.0 and keep the nightly run as a report", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [cli/App.roc, cli/Cases.roc, cli/Fuzz.roc, cli/Init.roc, cli/MacOS.roc, scripts/bundle.roc, docs/develop.adoc, docs/tool.adoc, docs/architecture-build.adoc]
---

Someone testing a platform change in their own app, or a CI job that reuses one prebuilt bundle, points the tool at another platform with one flag and leaves `src/main.roc` alone. Today the only way is to edit the app's header to a localhost URL or a relative path (`docs/contributing.adoc:228-233`), and to edit it back.

## Proposed API

```sh
roc macos.roc test --platform http://localhost:8787/<new hash>.tar.zst
roc macos.roc build --platform ../roc-native-macos/platform/main.roc
roc macos.roc init my-app --platform ../roc-native-macos/platform/main.roc
```

`--platform` is one flag with one meaning: the platform to use in place of the one a release names.

| Command | What `--platform PLATFORM` does |
|---|---|
| `build`, `run`, `dev`, `test`, `package` | passes `--replace-dep SOURCE PLATFORM` to `roc`, where `SOURCE` is the platform exactly as `src/main.roc` declares it. The tool reads `SOURCE` from the header, so the author never types it. `PLATFORM` is a bundle URL or a path to a `platform/main.roc`. |
| `init` | writes `PLATFORM` into the new app's header in place of the release's URL (`Init.with_platform`, `cli/Init.roc:77-86`). |

`ci package` and `ci release` refuse it: what is published names the platform its header declares.

There is no variable and no second flag. The Windows tool has two variables for the pair and a third for the compiler (`roc-native-windows/cli/windows.roc:546-566`); here the header supplies the first half of the pair, and the compiler is chosen the way it is today.

### Another compiler

The tool runs the first `roc` on `PATH`, by name (`cli/App.roc:80`, `cli/App.roc:135`, `cli/Cases.roc:52-56`), so `PATH` is the switch, and it needs no other. To build an app with a compiler other than the one that runs the tool, start the tool by path with the other compiler first on `PATH`:

```sh
PATH=~/roc-nightly:$PATH ~/roc-0.1.0/roc macos.roc build
```

I measured the build profiles this way, with a stand-in `roc` first on `PATH`, and every command of the 0.0.3 tool used it. This issue documents it and adds nothing.

## Tool work

One function in `cli/App.roc` reads the platform from the app's header, by the split `Init.with_platform` already uses, and answers the extra arguments. `roc deps` prints the declared sources (`roc build --help`), and is the fallback if a header ever defeats the split. Every `Cmd.new("roc")` that builds, tests or runs the app asks that function. `--replace-dep` is an option of `roc build`, `roc test` and `roc` itself in Roc 0.1.0 (`roc build --help`); the tool only passes it through. The first line each command prints names the replacement platform, so a run's log shows it.

The bundle's consumer test (`scripts/bundle.roc -- --test`) makes a tool that names served URLs so that `init` writes a header pointing at localhost (`docs/contributing.adoc:213-226`). With this it can also run an unchanged app through the tool against the served bundle.

## Host work

None.

## Modelling

Quint: none. This issue changes no host code.

roc-star: `tests/star/tool/correctness.roc` gains a target for the function that reads the header and answers the extra arguments. For any header text and any replacement, it answers `--replace-dep` with the declared platform before the replacement, or one sentence saying it found no platform in the header, and it never crashes. No performance suite.

## Tests

`expect`s for the arguments with and without the flag, for a header with no platform, and for the refusal on `ci package`. The bundle's consumer test builds Counter (`examples/counter`) through the tool with `--platform` naming the served bundle and checks, from the build's printed first line, that it used it.

## Documentation

- `docs/develop.adoc`: a how-to, "Try another platform or compiler": the flag, and the `PATH` form for a compiler. `docs/tool.adoc`, "Commands" (reference) gains the flag on its rows.
- `docs/architecture-build.adoc`, "The bundle" (how-to): the header-editing paragraph (`docs/contributing.adoc:228-233` today) is replaced by the flag.
- Release notes: "`--platform PLATFORM` on `build`, `run`, `dev`, `test`, `package` and `init` builds against another platform without editing the app."

## Examples

No app changes, and no fixture: the consumer test uses Counter as it is.

## Open questions

- Whether a CI that cannot change the command line needs a variable after all. I'd wait for one to ask: a workflow that runs `roc macos.roc test` can add the flag, and one switch is easier to explain than two.

## References

- `roc-native-windows/docs/apps.adoc`, "Choose a Windows build target" (`init --platform`) and "Code-signed releases and CI" (the platform variables)
- `roc-native-windows/docs/contributing.adoc`, "Develop a downstream app against a local checkout"
