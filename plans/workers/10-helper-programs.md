---
title: Package and sign helper programs and run them with `Cmd.helper`
area: workers
kind: feature
size: M
depends_on: ["Run other programs from a worker task with `Cmd`", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Cmd.roc, host/Cmd.swift, host/Assets.swift, cli/App.roc, cli/Package.roc, cli/Archive.roc, cli/Sign.roc, cli/Universal.roc, cli/MacOS.roc, tests/star/tool, tests/apps/cmd, scripts/build.roc, docs/background.adoc, docs/get-started.adoc, docs/ship.adoc, docs/tool.adoc, docs/architecture-services.adoc]
---

Once this lands an app can ship a command-line tool inside its `.app` and
run it by name: a converter, a solver, a build of an open-source utility.
Today the bundle holds one program. `macos.roc build` copies the Roc
program to `Contents/MacOS` and `assets/` to `Contents/Resources/assets`
(`cli/App.roc:214` to `:217`), the zip marks only files under
`Contents/MacOS/` as executable (`cli/Package.roc:213`), and signing
assumes "the bundle holds one program and no nested code"
(`cli/Sign.roc:9`). An executable placed in `assets/` would lose its
execute bit in the zip and would be code inside `Contents/Resources`, where
Apple's bundle rules say code does not go.

## Proposed API

```roc
Cmd := [].{
	## A program shipped in the app's `helpers/` directory, by file name.
	helper : Str -> Command
}

convert! : Engine.File => Try(Cmd.Output, Cmd.RunError)
convert! = |input| Cmd.helper("converter").arg_file(input).output!()
```

Windows calls this `Cmd.asset(name)` and finds the program in the asset
catalog. Here it is `helper` and has its own directory, because a Mac
bundle keeps code apart from resources and signs it separately. A script
is still an asset: ship it in `assets/` and give it to its interpreter with
`arg_asset`.

A helper's name is one path component. A name that holds `/` or is `..` is
`InvalidProgram`; a name with no file is `NotFound`.

## Host work

The tool. An app's `helpers/` directory sits at the top of the app's
directory beside `assets/`. All of this only reads and writes files, so it
works on Linux and Windows:

- `build` copies each file of `helpers/` to `Contents/Helpers/<name>`.
  Apple's "Placing content in a bundle" lists `Contents/Helpers` and
  `Contents/MacOS` as the places for helper tools; `Contents/Helpers` keeps
  them apart from the app's own program.
- `build` reads each helper's Mach-O header, with the reader
  `cli/Universal.roc` already has for joining the two builds of the app,
  and stops with one sentence when a helper is not Mach-O ("helpers/run.sh
  is not a Mac program; ship a script in assets/ and run it with its
  interpreter") or lacks an architecture the app is built for
  ("helpers/converter is built for arm64 only, and this app is universal").
- `package` marks files under `Contents/Helpers/` as `Program`
  (mode 0755) in the zip, beside those under `Contents/MacOS/`
  (`cli/Package.roc:213`, `cli/Archive.roc:33`).
- `Sign.sign` signs each helper before the bundle, with the same identity
  and, for a Developer ID, the hardened runtime and a timestamp, since
  notarization checks every program in the bundle. The steps are still
  plain command lines in a list (`cli/Sign.roc:80`), one per helper, then
  the bundle.

The host. `Cmd.helper(name)` resolves inside the job's call, in the
order `host/Assets.swift:13` uses for assets: `helpers/` beside the folder
`ROC_ASSETS` names when that is set, so the one variable places both;
`Contents/Helpers` of the `.app` the program is in, `helpers/` beside a
bare program, and `helpers/` of the current directory for `roc
macos.roc dev`. The resolved path then goes down `Cmd`'s start path
unchanged.

No symbol joins the catalog. The app needs no entitlement. A helper built
for Apple silicon must itself be signed at least ad hoc to run, which the
linker that built it does.

## Modelling

Quint. No model: resolving a name is a function of the name and the
bundle's files, and the tool's steps run in a fixed order.

roc-star. `tests/star/tool/correctness.roc` over the tool's pure modules:

- for any list of helper names, `Sign.sign` puts one step for each helper
  before the bundle's step, with the bundle's identity and flags, for each
  of the four signers;
- for any bundle tree, the archive gives mode 0755 to exactly the files
  under `Contents/MacOS/` and `Contents/Helpers/`;
- for any bytes, the Mach-O reader answers the architectures or "not a
  Mac program" and never crashes; for a header the test builds, it answers
  the architectures that were written;
- a helper name is accepted exactly when it is one path component.

`tests/star/tool/perf.roc`: reading the architectures of a file of `n`
bytes, `max_growth: Constant` (only the header is read); the signing steps
for `n` helpers, `max_growth: Linear`.

## Tests

`tests/apps/cmd` gains a helper, `helpers/echo-args`, built from a C file
of about ten lines by `scripts/build.roc` with the pinned Xcode's `clang`,
for both architectures. Contributors build it; the binary is never
committed.

- A spec under `(live-effects cmd)` runs `Cmd.helper("echo-args")` with
  three arguments and sees them back.
- A spec with a process fixture uses `arg file` and a helper by name with
  no program run.
- The `bundle` stage of the gate packages `tests/apps/cmd`, checks the
  helper's mode in the zip, and runs `codesign --verify --strict` on the
  bundle, which fails if the helper is unsigned or was signed after the
  bundle.
- `expect`s in `cli/` cover the two one-sentence failures above.

## Documentation

- `docs/background.adoc`, "Run other programs" (how-to): "A tool that ships with the app"
  (the `helpers/` directory, `Cmd.helper`, the architecture rule, that a
  script is an asset).
- `docs/get-started.adoc`, the project layout, and `docs/ship.adoc`, "Package an app" (reference):
  `helpers/`,
  where it lands in the bundle, and that every helper is signed and
  notarized with the app.
- `docs/tool.adoc`, the environment table (reference): `ROC_ASSETS` also
  places `helpers/`.
- `docs/architecture-services.adoc`, "Other programs" (explanation): the bundle
  layout and the signing order.
- Release notes: "An app can ship programs in `helpers/` and run them with
  `Cmd.helper`."

## Examples

None in `examples/`. An example must build from its sources on any system,
and a helper is a compiled Mac program, so the working case lives in
`tests/apps/cmd`. The manual's worked use is a converter shipped with a
document app. If the `examples` area wants one, a helper written in Roc
for `basic-cli` and built by the example's own script is the candidate.

## Open questions

- `rcodesign sign` on a bundle may already sign nested programs. This was
  not verified. Recommendation: keep the explicit per-helper steps for
  `codesign`, and check `rcodesign`'s behaviour before adding steps for it.
- Should `helpers/` also accept a nested `.app` or an XPC service?
  Recommendation: no; command-line programs only.

## References

- roc-native-windows `platform/Cmd.roc` (`asset`); `docs/apps.adoc`, "Three
  common uses" and "Declare packaged assets".
- Placing content in a bundle:
  https://developer.apple.com/documentation/bundleresources/placing-content-in-a-bundle
- Creating distribution-signed code for the Mac:
  https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac
- `cli/Sign.roc`, `cli/Package.roc`, `cli/Universal.roc` (this repository).
