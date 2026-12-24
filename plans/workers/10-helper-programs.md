---
title: Package and sign helper programs and run them with `Cmd.helper`
area: workers
kind: feature
size: M
depends_on: ["Run other programs from a worker task with `Cmd`", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Cmd.roc, platform/Grants.roc, platform/GrantHost.roc, host/core/GrantTable.swift, docs/grants.adoc, host/workers/HostedCmd.swift, host/elements/Assets.swift, host/core/Settings.swift, cli/App.roc, cli/Package.roc, cli/Archive.roc, cli/Sign.roc, cli/Universal.roc, cli/MacOS.roc, tests/star/tool/, tests/apps/cmd/, scripts/build.roc, docs/background.adoc, docs/get-started.adoc, docs/ship.adoc, docs/tool.adoc, docs/services.adoc, docs/architecture-services.adoc]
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
`arg_asset`, which this plan adds to `Cmd.Command`: it takes an asset's name and gives
the program its path, checked as a helper's name is.

`Grants.cmd` lists whole paths, and an author can't know the path of a program
inside the bundle. So this plan adds a list of names beside it:
`Grants.cmd({ programs: [], helpers: ["converter"] })`. A helper that isn't in the
list answers `NotGranted`, as a program does. `Grants.check` refuses a name that is
empty, `.` or `..`, or that has a `/`, a `\` or a NUL byte, so no such name can be
granted. The host looks up the granted name in `helpers/` and answers `NotFound` for
a file that is missing or that a symlink leads out of the directory (`realpath`).

## Host work

The tool (`cli/`). An app's `helpers/` directory sits at the top of the
app's directory beside `assets/`. All of this only reads and writes files
in pure Roc and `cli/` I/O, so `macos.roc build` works on Linux and
Windows without calling any macOS binary:

- `build` copies each regular file of `helpers/` to
  `Contents/Helpers/<name>` (Apple's "Placing content in a bundle" places
  helper tools in `Contents/Helpers`).
- `build` reads each helper's Mach-O header with the pure-Roc reader in
  `cli/Universal.roc`, stopping with one sentence in `MacOS.explain` when
  a helper is truncated, not Mach-O (`"helpers/run.sh is not a Mac program;
  ship a script in assets/ and run it with its interpreter"`), or lacks an
  architecture the app targets (`"helpers/converter is built for arm64
  only, and this app is universal"`).
- `package` marks files under `Contents/Helpers/` as `Program`
  (mode `0755`) in the zip beside `Contents/MacOS/` (`cli/Package.roc`,
  `cli/Archive.roc`).
- `Sign.sign` signs each helper in `Contents/Helpers/` before signing the
  bundle, with the same identity and (for Developer ID) hardened runtime
  and timestamp, since notarization checks every nested executable. When
  the App Sandbox (`security/06-app-sandbox.md`) is enabled, helper
  signing steps include the sandbox/inherit entitlement path defined
  there. The steps stay plain command lines in a list (`cli/Sign.roc`),
  one per helper, then the bundle.

The host (`host/workers/HostedCmd.swift`, `host/elements/Assets.swift`).
`Cmd.helper(name)` resolves inside the job's call, reading
`Settings.current.assetsDir` (`host/core/Settings.swift`, never calling
`getenv`) in the same search order assets use: `helpers/` beside the
directory `ROC_ASSETS` names when set; `Contents/Helpers` of the `.app`
bundle; `helpers/` beside a bare executable; and `helpers/` of the
current working directory for `macos.roc dev`. The resolved path (with
symlink containment verified inside the selected `helpers/` root) then
runs through `Cmd`'s `posix_spawn` start path unchanged.

No symbol joins `host/interfaces.json`. The app needs no entitlement. A
helper built for Apple silicon must be signed at least ad hoc to run,
which the linker that built it does.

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

- `docs/background.adoc`, "Run other programs" (how-to): "A tool that ships
  with the app" (`helpers/`, `Cmd.helper`, the architecture rule, and
  shipping scripts in `assets/`).
- `docs/services.adoc`, "Workers" > "Cmd" (reference): `Cmd.helper`, its
  names and its errors. `docs/grants.adoc`: `helpers` of `Grants.cmd`.
- `docs/get-started.adoc`, project layout, and `docs/ship.adoc`, "Package
  an app" (reference): `helpers/`, `Contents/Helpers`, and nested signing
  before notarization.
- `docs/tool.adoc`, environment table (reference): `ROC_ASSETS` also
  places `helpers/`.
- `docs/architecture-services.adoc`, "Other programs" (explanation):
  bundle layout, symlink containment, and signing order.
- Release notes: "An app can ship programs in `helpers/` and run them with
  `Cmd.helper`."

## Examples

None in `examples/`. An example must build from its sources on any system,
and a helper is a compiled Mac program, so the working case lives in
`tests/apps/cmd/`. The manual's worked use is a converter shipped with a
document app.

## Decisions

- **Keep explicit per-helper signing steps for `codesign` (and verify `rcodesign` separately)**:
  Always generate one signing step per `Contents/Helpers/*` binary before
  signing the outer bundle rather than relying on recursive bundle
  signing.
- **Accept command-line executables only in `helpers/`**: Do not support
  nested `.app` bundles or XPC services inside `helpers/`.

## Performance

- **What can grow:** Helpers in an app, their size and starts a second. A start must not grow with the number of helpers or their bytes.
- **Record:** The `(live-effects cmd)` spec that runs `echo-args`, and the roc-star suite `tests/star/tool/perf.roc`. Starts at scale are the process scenario of `bench/app` from the `Cmd` plan, so no new one.
- **Expected cost:** Resolving a name is a few file system calls on the job's thread and none on the main thread. `build` and `package` are linear in the helpers' bytes, the header check is constant, and signing is one step a helper. The pull request says what compiling and signing the helper add to a smoke run.
- **Look for:** Listing `helpers/` at each start. `build` reading a whole helper to check its header, or reading it twice.
- **Queries:** `workers` and `effects` for the start, and `compare` with a `Cmd.new` start of the same program.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Cmd.helper` in `platform/Cmd.roc` and `host/workers/HostedCmd.swift` starts only helpers that `Grants.cmd` lists (`NotGranted` for others), `Grants.check` refuses a name that isn't one component, a symlink out of the directory answers `NotFound`, and the host resolves `helpers/` using `Settings.current.assetsDir` and bundle layout.
- [ ] `cli/App.roc`, `cli/Universal.roc`, `cli/Package.roc`, `cli/Archive.roc`, and `cli/Sign.roc` copy `helpers/` to `Contents/Helpers/`, validate Mach-O architectures on any OS without calling macOS binaries, assign zip mode `0755`, and sign helpers before the bundle.
- [ ] `tests/star/tool/{correctness,perf}.roc` (`max_growth: Constant` Mach-O header read, `Linear` signing steps) and `cli/` `expect`s pass.
- [ ] `tests/apps/cmd/` builds `helpers/echo-args` via `scripts/build.roc` (never committed), passes `(live-effects cmd)` and fixture specs, and passes `bundle` zip-mode + `codesign --verify --strict` checks.
- [ ] `docs/` updates pass `blueprint run docs`, and `blueprint run check` passes.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- roc-native-windows `platform/Cmd.roc` (`asset`); `docs/apps.adoc`, "Three
  common uses" and "Declare packaged assets".
- Placing content in a bundle:
  https://developer.apple.com/documentation/bundleresources/placing-content-in-a-bundle
- Creating distribution-signed code for the Mac:
  https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac
- `cli/Sign.roc`, `cli/Package.roc`, `cli/Universal.roc` (this repository).
