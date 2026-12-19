---
title: Gate the platform on Roc 0.1.0 and keep the nightly run as a report
area: foundation
kind: tooling
size: M
depends_on: ["Move the scripts to Roc 0.1.0, Blueprint 0.15.0 and roc-automation 0.14.0"]
needs_roc_signals_release: no
touches: [Blueprint.roc, Blueprint.lock, cli/Workflow.roc, cli/MacOS.roc, .github/workflows/ci.yml, .github/workflows/release.yml, .github/workflows/nightly.yml, .github/actions/setup-roc-tooling/action.yml, AGENTS.md, README.md, docs/apps.adoc, docs/contributing.adoc]
---

After this change `blueprint run check` builds and tests the platform with Roc 0.1.0, the README tells an app author to install 0.1.0, and the workflow `macos.roc init` writes installs 0.1.0. Today the gate uses the nightly of the day (`AGENTS.md:11`; `docs/contributing.adoc:187-190`), and the README asks for "a current nightly or 0.1.0 RC1" (`README.md:21-22`). No current nightly can pass that gate. From `nightly-2026-12-11-af5c961` on, `roc build` prints 14 "duplicate definition" warnings from roc-cbor 0.6.3 and roc-parser 6.0.0-rc.5, the engine package's own dependencies, and exits 2. Roc 0.1.0 builds the same sources with no warnings.

## Host work

The Swift host does not change. The work is in `Blueprint.roc`, three workflows and two modules of the tool.

### The rule

The platform pins the latest versioned Roc release, and the gate runs on it. That release is 0.1.0 today.

`Blueprint.roc` has two compiler names:

- `roc-stable` is the pinned release. It runs the scripts and the gate.
- `roc-nightly` is the latest Roc nightly. Only the compatibility report uses it: a contributor gives a nightly that name to reproduce a failure the report shows.

The nightly compatibility run stays, once a day. It exists to support upstream compiler work and to report bugs to roc-lang/roc. A failing nightly never blocks work on the platform, and no second scheduled job runs `check` on `main` with a nightly. A release must work with the pinned release, and the release workflow proves that.

The pin moves when roc-lang/roc publishes a new numbered release, in one pull request: change the compiler value in `Blueprint.roc`, run `blueprint update`, change the scripts' `roc:` headers, fix what the gate reports, and change the version where `README.md` and `docs/apps.adoc` name it. The nightly report gives warning of what that pull request will meet. Release candidates are not taken.

### The evidence

The runs behind #14 show why. That issue has had two causes:

- From `nightly-2026-11-27-f79ae91` to `nightly-2026-12-09-43f9ac8`, `roc build examples/file-inspector/src/main.roc` exited 139, a compiler crash in the example Checksum replaces (runs 46073801823 to 48470151933).
- From `nightly-2026-12-11-af5c961`, the first example fails with the 14 warnings (runs 48729877609 to 50357299383). roc-signals' own release 0.10.1 fails the same way on the same nightlies ([roc-signals#333](https://github.com/lukewilliamboswell/roc-signals/issues/333)), so moving the engine pin does not fix it.

A checkout names the same engine package as release 0.0.3, so the gate's `build` stage meets the same warnings. No CI run on `main` since 25 November shows this directly.

On Roc 0.1.0 (released 30 November), three examples from the 0.0.3 examples archive (`about`, `file-inspector` and `workers`, as that release names them) each build with "0 errors and 0 warnings" on an Apple silicon Mac. I built them from the published archive on 19 December.

### The changes

1. `Blueprint.roc`: the header comment that says `roc` is the latest nightly and is never pinned (`Blueprint.roc:15-20`) is rewritten to state the rule. A new `nightly` environment declares `roc-nightly` with `Expect`. Blueprint locks whatever it fetches, and a nightly changes daily, so the contributor installs that compiler and the environment expects it. No workflow uses the environment: the shared nightly workflow installs its own compiler.
2. `nightly.yml`, until "Adopt roc-automation's shared nightly workflow and show its badges" replaces it: the test job sets up its compilers with `.github/actions/setup-roc-tooling`, given the selected nightly, and runs `roc-stable scripts/release.roc -- test build/nightly` directly, outside the Blueprint environment. The Intel release job already works this way (`.github/workflows/release.yml:220-228`). Plain `roc` on that job's `PATH` is then still the nightly, so the report keeps testing it. If the job kept `blueprint run release -- test` (`.github/workflows/nightly.yml:96`), the pinned `roc` of the `dev` environment would come first and the report would silently test 0.1.0.
3. `ci.yml` stops resolving a nightly and installing it (`.github/workflows/ci.yml:84-86`, `:142-144`, `:170`). `release.yml` tests a candidate with the pinned release, so the release's `Bundle.roc` records "tested with Roc 0.1.0" (`scripts/release.roc:159-160`).
4. `cli/Workflow.roc`: the workflow `init` writes pins a compiler only when the release was tested with a nightly, and otherwise installs the latest nightly (`cli/Workflow.roc:22-25`, `:161-163`). A release tested with 0.1.0 would therefore give every new app a workflow that installs today's nightly, which does not build the platform. `Workflow.nightly` becomes a function that passes a release version through, and the scaffold's `setup-roc-nightly` reference moves to the tools-0.14.0 commit, the first that accepts `0.1.0` as its `nightly-tag`.
5. `cli/MacOS.roc:381`: the sentence for a missing compiler says "Install Roc 0.1.0" and drops "(or a later nightly)".
6. The `repository_policy` rule that nothing outside `scripts/` pins a compiler stays true: the pin is in `Blueprint.roc`, and no `.roc` file the platform ships names it.

What plain `roc` is inside the repository's environment is settled in `Decisions` below: `roc` stays in `dev` pinned to the same `0.1.0` release as `roc-stable`. The six changes above all hold under this rule.

#14 stays open as the nightly report's tracking issue. It closes when a platform release builds on the nightly of the day, which needs a roc-signals release whose engine package pins a roc-cbor and a roc-parser that compile without warnings there, followed by a release of this platform on that engine. This issue does not wait for either.

## Modelling

Quint: none. This issue adds no host state machine; it changes which compiler the gate runs.

roc-star: no new suite. `Workflow.nightly` is the only logic that changes, and its `expect`s (`cli/Workflow.roc:167-185`) are rewritten for the three inputs that matter: a nightly tag, a release version and `development`. The suites that "Check pure Roc with roc-star correctness and performance suites" adds are built with `roc build --fuzz` on Roc 0.1.0, so after this issue one pinned release builds the platform, the examples and the suites.

## Tests

`blueprint run check` on `macos-15` and the `Check on an Intel Mac` job, both with Roc 0.1.0, are the test. Every example's specs run in the `examples` stage, so the gate itself shows that each example builds and behaves the same on the release compiler. The gate also runs `roc test cli/main.roc` (`scripts/check_all.roc:205`), which runs `Workflow`'s `expect`s on the scaffolded workflow's text.

The `glue` stage compares the committed glue with what Roc 0.1.0 generates. #16 reports that `roc glue glue/SwiftGlue.roc` warns about a shadowed `hosted_swift` on `nightly-2026-12-11-af5c961` (`glue/SwiftGlue.roc:96` and `:464-465`). Check whether 0.1.0 emits that warning too; if so, rename the local binding in `glue/SwiftGlue.roc:96` and regenerate the glue so `0.1.0` builds with zero warnings.

One manual run of `nightly.yml` after the change shows that the report still builds with the nightly: its "Report the compilers" step prints both versions, and the build of the first example fails with the 14 warnings as it does today.

## Documentation

Note: pre-M1 #16 chapters (`docs/apps.adoc`, `docs/contributing.adoc`) map to post-#16 chapters (`docs/get-started.adoc`, `docs/develop.adoc`, `docs/ship.adoc`, `docs/conventions.adoc`, `docs/releasing.adoc`, `docs/contributing.adoc`) per `plans/foundation/11-organise-the-manual.md` and `plans/README.md`.

- `AGENTS.md`, "The gate": the first sentence names the pinned Roc release where it says "a current Roc nightly".
- `README.md:21-22`, and `docs/apps.adoc` ("Get started" line 13, "Hot reloading" line 545; post-#16: `docs/get-started.adoc` and `docs/develop.adoc`): tell authors to install Roc 0.1.0, and add one sentence noting the daily nightly compatibility run with a link to #14 ("Adopt roc-automation's shared nightly workflow and show its badges" later replaces that link with the badge).
- `docs/apps.adoc`, "Let GitHub release it" (post-#16: `docs/ship.adoc`): state that the scaffolded workflow installs the Roc release the platform was tested with.
- `docs/contributing.adoc`, "Two compilers" (lines 185-193; post-#16: `docs/conventions.adoc`): explain the pin rule and the two compiler names (`roc-stable` and `roc-nightly`), linking to "Move to a new Roc release" (post-#16: `docs/releasing.adoc`).
- `docs/contributing.adoc`, "Nightly compatibility" (lines 651-663; post-#16: `docs/releasing.adoc`): explain what the report is for and that it never blocks merges or releases; move reporting steps to "Reporting" (line 767; post-#16: `docs/contributing.adoc`) and link to it.

Release note: "The platform is built and tested with Roc 0.1.0. Install that release. The workflow `macos.roc init` writes installs it too."

## Examples

No home among the nine apps and no fixture: no app's code changes. The compiler is named in the repository's `README.md` and in `docs/apps.adoc` only. Each app's `README.md`, which "Set the bar for examples and check its layout rules in the gate" adds, links to "Get started" for the compiler and names no version, so the pin moves in one place.

## Decisions

- **Pin `roc` in `Blueprint.roc`'s `dev` environment to `0.1.0` alongside `roc-stable`**: Fetch both `roc-stable` and `roc` from the shared `tooling.compiler` (`0.1.0`) via `Recipes.roc_release` (removing `"roc"` from `Expect`), matching `roc-native-windows/Blueprint.roc:18-19`. This keeps every script call site (`scripts/check_all.roc`, `scripts/bundle.roc`, `scripts/release.roc`) and every documented author/contributor command line unchanged, while `.github/actions/setup-roc-tooling` installs `0.1.0` under both names on Intel Macs and the separate unreferenced `nightly` environment remains available to reproduce upstream regressions.

## Acceptance Criteria

- [ ] `Blueprint.roc` pins both `roc` and `roc-stable` in `dev` to `0.1.0` via `Recipes.roc_release`, removes `"roc"` from `Expect`, adds the unreferenced `nightly` environment (`Expect(["roc-nightly"])`), and updates `Blueprint.lock`.
- [ ] `ci.yml` and `release.yml` test with pinned Roc `0.1.0` (recording `"tested with Roc 0.1.0"` in released `Bundle.roc`), while `.github/workflows/nightly.yml` invokes `roc-stable scripts/release.roc -- test build/nightly` directly outside `blueprint run` so `roc` on `PATH` remains the selected nightly.
- [ ] `cli/Workflow.roc` (`Workflow.nightly`) passes a release version (`0.1.0`) or `nightly-...` tag through and produces `""` only for `"development"`, using the `tools-0.14.0` `setup-roc-nightly` SHA, with `expect`s covering all three inputs and `cli/Bundle.roc` regenerated via `blueprint run check -- tool --update`.
- [ ] `cli/MacOS.roc:381` (`RocMissing`) asks for `Roc ${Bundle.roc_version}` without `(or a later nightly)`, and `glue/SwiftGlue.roc` compiles cleanly on `0.1.0` with no shadow warning on `hosted_swift`.
- [ ] `AGENTS.md`, `README.md`, and manual chapters (pre-#16 and post-#16 paths per `plans/README.md`) reflect `0.1.0`.
- [ ] `blueprint run check` passes on `macos-15` and the Intel CI job, and a manual dispatch of `nightly.yml` verifies `roc` resolves to the selected nightly.

## References

- #14, and its runs [46073801823](https://github.com/lukewilliamboswell/roc-native-macos/actions/runs/46073801823), [48729877609](https://github.com/lukewilliamboswell/roc-native-macos/actions/runs/48729877609) and [50357299383](https://github.com/lukewilliamboswell/roc-native-macos/actions/runs/50357299383)
- #16, for the `hosted_swift` warning
- [roc-signals#333](https://github.com/lukewilliamboswell/roc-signals/issues/333)
- `roc-native-windows/Blueprint.roc:5`, `:11-19` (both names fetched as release 0.1.0)
- roc-automation `actions/setup-roc-nightly/action.yml` at tools-0.14.0: `nightly-tag` takes a nightly tag or a release version such as `0.1.0`, and the `roc` output is the installed compiler's path
- roc-automation `docs/environment.adoc` at tools-0.14.0, which keeps bare `roc` as the latest nightly; this repository's rule differs for the gate
