---
title: Build an app against a replacement platform or compiler without editing it
area: tooling
kind: tooling
size: S
depends_on: ["Gate the platform on Roc 0.1.0 and keep the nightly run as a report", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [cli/App.roc, cli/Cases.roc, cli/Star.roc, cli/Init.roc, cli/Command.roc, cli/MacOS.roc, scripts/bundle.roc, docs/develop.adoc, docs/tool.adoc, docs/architecture-build.adoc]
---

Someone testing a platform change in their own app, or a CI job that reuses one prebuilt bundle, points the tool at another platform with one flag and leaves `src/main.roc` alone. Today the only way is to edit the app's header to a localhost URL or a relative path (`docs/architecture-build.adoc`, "The bundle"), and to edit it back.

## Proposed API

```sh
roc macos.roc test --platform http://localhost:8787/<new hash>.tar.zst
roc macos.roc build --platform ../roc-native-macos/platform/main.roc
roc macos.roc init my-app --platform ../roc-native-macos/platform/main.roc
```

```roc
## Replacement platform passed to `build`, `run`, `dev`, `test`, `package`, or `init`.
PlatformOverride : [DefaultPlatform, ReplacePlatform(Str)]
```

`--platform` is one flag with one meaning: the platform to use in place of the one a release names.

| Command | What `--platform PLATFORM` does |
|---|---|
| `build`, `run`, `dev`, `test`, `package` | passes `--replace-dep SOURCE PLATFORM` to `roc`, where `SOURCE` is the platform exactly as `src/main.roc` declares it. The tool reads `SOURCE` from the header, so the author never types it. `PLATFORM` is a bundle URL (`http://`/`https://`) or a path to a `platform/main.roc`. |
| `init` | writes `PLATFORM` into the new app's header in place of the release's URL (`Init.with_platform`, `cli/Init.roc:77-86`). |

`ci package` and `ci release` refuse `--platform`: published artifacts always use the platform declared in `src/main.roc`, explained in one sentence by `Command.explain`. An empty `--platform ""` or duplicate `--platform` flag is refused at parse time in `cli/Command.roc` (`UnexpectedArguments` / `InvalidPlatform`).

There is no environment variable and no second flag. The Windows tool has two variables for the pair and a third for the compiler (`roc-native-windows/cli/windows.roc`); here the header supplies the first half of the pair, and the compiler is chosen via `PATH`.

### Another compiler

The tool runs the first `roc` on `PATH`, by name (`cli/App.roc:80`, `:135`, `cli/Cases.roc:52`), so `PATH` is the switch. To build an app with a compiler other than the one that runs the tool, start the tool by path with the other compiler first on `PATH`:

```sh
PATH=~/roc-nightly:$PATH ~/roc-0.1.0/roc macos.roc build
```

## Tool work

```roc
## Extract the declared platform source (URL or path) from `src/main.roc` header bytes.
platform_source : Str -> Try(Str, [NoPlatformInHeader])

## Build `--replace-dep` arguments for `roc`, failing if the header declares no platform.
replace_args : { header : Str, override : PlatformOverride } -> Try(List(Str), [NoPlatformInHeader])
```

- `App.platform_source` parses the `app [...] { ... }` header using `Init.with_platform`'s split (`cli/Init.roc:77-86`), handling multiline package blocks. If the header has no parseable `platform "..."` entry, it returns `Err(NoPlatformInHeader)`, which `Command.explain` turns into one sentence (or invokes `roc deps` fallback when a complex header format needs it).
- When `PLATFORM` is a local filesystem path rather than an `http://` or `https://` URL, the tool resolves it to an absolute path against `Env.cwd!` before passing `--replace-dep`. That keeps `dev` working even though `dev` spawns `roc` with working directory `.macos/` (`cli/App.roc:270`).
- Every `Cmd.new("roc")` in `cli/App.roc` and `cli/Cases.roc` (`build`, `run`, `dev`, `test`, `package`) appends the `--replace-dep` args. `cli/Star.roc` leaves `tests/star/` unaffected (suites use `roc-star` and staged `build/star/platform/`, not `src/main.roc`).
- The first line each command prints names the replacement platform on stderr so a run's log records it.
- All file parsing and argument building are pure Roc; `macos.roc build --platform ...` works on macOS, Linux, and Windows without calling macOS programs.
- The bundle's consumer test (`scripts/bundle.roc -- --test`) tests an unchanged app against the served bundle using `--platform`.

## Host work

None.

## Modelling

Quint: none. This issue changes no host code.

roc-star: `tests/star/tool/correctness.roc` gains a target for `App.platform_source` and `App.replace_args`. For any header text and non-empty replacement, it either returns `["--replace-dep", source, replacement]` for the declared `source` or `Err(NoPlatformInHeader)`, and never crashes on malformed or truncated headers. No performance suite (runs once per command on one file header).

## Tests

`expect`s in `cli/App.roc` and `cli/Command.roc` cover `replace_args` with `DefaultPlatform` and `ReplacePlatform`, multiline headers, missing platform declarations, empty `--platform ""`, relative path resolution for `dev`, and refusal on `ci package` and `ci release`. The bundle's consumer test builds Counter (`examples/counter`) through the tool with `--platform` naming the served bundle and verifies the replacement line is printed.

## Documentation

- `docs/develop.adoc`: add "Try another platform or compiler" covering `--platform` and the `PATH` form for a compiler.
- `docs/tool.adoc`, "Commands" (reference): document `--platform` on `build`, `run`, `dev`, `test`, `package`, and `init`.
- `docs/architecture-build.adoc`, "The bundle" (how-to): replace the header-editing instructions with `--platform`.
- Release notes: "`--platform PLATFORM` on `build`, `run`, `dev`, `test`, `package` and `init` builds against another platform without editing the app."

## Examples

No app changes, and no fixture: the consumer test uses Counter as it is.

## Decisions

- **Keep `--platform` flag-only (no environment variable)**: A workflow running the tool can pass `--platform` directly on the command line, avoiding a second override switch and keeping precedence rules simple.

## Acceptance Criteria

- [ ] `cli/Command.roc`, `cli/App.roc`, `cli/Cases.roc`, and `cli/Init.roc` accept `--platform PLATFORM` on `build`, `run`, `dev`, `test`, `package`, and `init`, resolve relative local paths against `Env.cwd!` (so `dev` works from `.macos/`), and refuse `--platform` on `ci package`, `ci release`, or empty values with one-sentence `Command.explain` errors.
- [ ] `App.platform_source` and `App.replace_args` pass `--replace-dep SOURCE PLATFORM` to `roc` without editing `src/main.roc`, and work cross-OS on macOS, Linux, and Windows.
- [ ] `tests/star/tool/correctness.roc`, `cli/` `expect`s, and `scripts/bundle.roc -- --test` (building Counter via `--platform`) pass.
- [ ] `docs/develop.adoc`, `docs/tool.adoc`, and `docs/architecture-build.adoc` are updated; `blueprint run check` passes.

## References

- `roc-native-windows/docs/apps.adoc`, "Choose a Windows build target" (`init --platform`) and "Code-signed releases and CI"
- `roc-native-windows/docs/contributing.adoc`, "Develop a downstream app against a local checkout"
