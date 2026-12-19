---
title: Move the scripts to Roc 0.1.0, Blueprint 0.15.0 and roc-automation 0.14.0
area: foundation
kind: tooling
size: M
depends_on: []
needs_roc_signals_release: no
touches: [Blueprint.roc, Blueprint.lock, scripts/, .github/workflows/, .github/actions/setup-roc-tooling/action.yml, docs/contributing.adoc]
---

The scripts under `scripts/` run on a Roc nightly from 22 November, and the shared tooling is two releases behind roc-native-windows. After this change they run on Roc 0.1.0, a numbered release, with roc-blueprint 0.15.0 and roc-automation tools 0.14.0, the versions the Windows platform pins (`roc-native-windows/Blueprint.roc:1-7`). Today `Blueprint.roc:27` names roc-blueprint 0.13.0, `Blueprint.roc:34` pins `nightly-2026-11-22-3350b1c` as `roc-stable`, `Blueprint.roc:63` and `:89` fetch roc-policy and roc-docs from tools-0.12.0, and the workflows use roc-automation's actions at commit `acc5efd` (20 November) in 22 places.

The rule this issue starts to apply: the platform pins the latest versioned Roc release, which is 0.1.0 today, as `roc-stable`. This issue moves the scripts to it, and "Gate the platform on Roc 0.1.0 and keep the nightly run as a report" moves the gate.

No app author sees this change. It comes first because the later tooling issues need what it brings: a `setup-roc-nightly` that installs a numbered release, and a Blueprint that can lock one.

## Host work

The Swift host does not change. The work is in `Blueprint.roc`, the scripts and the workflows.

What the three releases add, and what each changes in this repository:

| Part | New since tools 0.12.0 and Blueprint 0.13.0 | Effect here |
|---|---|---|
| Blueprint 0.15.0 | `Recipes.roc_release("0.1.0")` locks a numbered Roc release. Release binaries are named `blueprint-<system>-<version>`. | `roc-stable` is fetched with `Recipes.roc_release`. Anything that downloads the Blueprint binary by URL needs the new name. |
| `setup-blueprint` | Supports Blueprint 0.15.0, and can cache the binary and its downloads. | The action pin and the Blueprint release move in the same commit. |
| `setup-roc-nightly` | Its `nightly-tag` input also takes a release version such as `0.1.0`. Downloads retry. | `.github/actions/setup-roc-tooling/action.yml` keeps reading `tooling` from `Blueprint.roc` and passing it on. |
| roc-docs | `--repository-url`, S-expression highlighting, roc-pdf 0.4.0 with bold italic, a new site and PDF theme. | The `docs` task (`Blueprint.roc:150`) passes the repository URL. Spec listings in the manual are highlighted. The site and PDF change appearance. |
| roc-policy | `check-pins` reads the `roc-stable` pin from `Blueprint.roc` and checks each script's shebang, `roc:` header and package URLs against it. It needs no compiler. | One more command in the check's `pins` stage (`scripts/check_all.roc:159`). |
| `publish-build-inputs` | Schema v3 SBOM sidecars bound to each artifact. | `publish-link-inputs.yml` publishes them. No linker-input release is cut for this issue. When the one release that follows the feature work is published, confirm the lock it writes still has `"schema_version": 1`, as `link-inputs.lock.json` has today. |
| release-package | `render-notes`, `check-compiler-contracts`, prebuilt platform profiles. | Not adopted. `scripts/release.roc` does this work. |
| New actions | `fetch-build-inputs`, `restore-release-docs`. | Not adopted (see Decisions). |

The steps:

1. In `Blueprint.roc`, name the 0.15.0 platform, set `tooling = { compiler: "0.1.0" }`, fetch `roc-stable` with `Recipes.roc_release(tooling.compiler)`, and point roc-policy and roc-docs at tools-0.14.0. Run `blueprint update` to rewrite `Blueprint.lock`.
2. Change the `roc:` header of the ten scripts (`scripts/{audio_fixtures,build,bundle,check_all,link_inputs,lower_spec,record_demos,release,run,workflow}.roc`) from the nightly tag to `"0.1.0"`, fix whatever Roc 0.1.0 rejects in them, and format with `roc-stable fmt`. Their packages are basic-cli 0.28.1 and http 1.0.0, which the Windows scripts already run on 0.1.0 (`roc-native-windows/Blueprint.roc:28-29`).
3. Move every roc-automation `uses:` in `.github/` from `acc5efd` to `c554614bc0fe370558c10845ba94e9ef355fe11e`, the tools-0.14.0 commit.
4. Add `--repository-url https://github.com/lukewilliamboswell/roc-native-macos` to the `docs` task.
5. Add `roc-policy check-pins --root .` to the `pins` stage (`scripts/check_all.roc:159`), beside the existing `roc-policy check`, so any missing or mismatched script shebang, `roc:` header, or package URL fails the gate with a one-line diagnostic.

When roc-lang/roc publishes its next numbered release, the pin moves in one pull request: change `tooling.compiler` in `Blueprint.roc`, run `blueprint update`, change the ten `roc:` headers (`check-pins` fails until they match), and fix what the gate then reports. Release candidates are not taken.

The Intel jobs keep `.github/actions/setup-roc-tooling`. Tools 0.14.0 publishes roc-policy and roc-docs for `aarch64-darwin` only, so Blueprint's `dev` environment still cannot be realised on `macos-15-intel` (`docs/contributing.adoc:453-458`).

## Modelling

Quint: none. This issue adds no host state machine; it changes which compiler and tools run the scripts.

roc-star: no new suite. The scripts' pure logic keeps the `expect`s it has, and the gate's `scripts` stage runs them on Roc 0.1.0. This issue is still a prerequisite for the suites. The roc-star README names Roc 0.1.0 as its compiler, so "Check pure Roc with roc-star correctness and performance suites" needs that release locked in `Blueprint.roc`.

## Tests

`blueprint run check` is the test. Its `pins` stage checks the new pin in every script header, its `scripts` stage runs the scripts' `expect`s on Roc 0.1.0, and every later stage runs through those scripts. Nothing here needs a device, and the only network use is the downloads the gate already makes.

`docs.yml` builds the manual with the new roc-docs. A reviewer reads the site and the PDF once for the theme change.

## Documentation

Note: pre-M1 #16 sections in `docs/contributing.adoc` ("Two compilers", "Blueprint tasks", and the release-bump steps) move to `docs/conventions.adoc` and `docs/releasing.adoc` in M1 #16 (`11-organise-the-manual.md`, governed by `plans/README.md`).

- `docs/contributing.adoc` (post-#16: `docs/conventions.adoc`): update "Two compilers" (`:185-193`) to state the rule for `roc-stable` on `0.1.0`, update the `docs` row in "Blueprint tasks" (`:161`), and link to the new how-to "Move to a new Roc release" (post-#16: `docs/releasing.adoc`).
- `docs/contributing.adoc`: update "Build the platform" (`:11`) to install Blueprint 0.15.0.
- The app author's chapters do not change.
- Release note: "Contributors: the scripts run on Roc 0.1.0, with roc-blueprint 0.15.0 and roc-automation tools 0.14.0."

## Examples

No home among the nine apps and no fixture. A tooling pin is nothing an app shows an author.

## Decisions

- **Pin Blueprint 0.15.0, not `0.16.0-rc.1`**: Use final release `0.15.0` (matching `roc-native-windows`); release candidates are not pinned.
- **Keep linker-input fetching in `scripts/build.roc`**: Do not adopt `actions/fetch-build-inputs` in CI so contributor Macs and CI execute the exact same verification code path.

## Acceptance Criteria

- [ ] `Blueprint.roc` pins roc-blueprint `0.15.0`, `tooling.compiler = "0.1.0"` via `Recipes.roc_release`, and roc-automation `tools-0.14.0` for `roc-policy` and `roc-docs`, with `Blueprint.lock` regenerated via `blueprint update`.
- [ ] All ten scripts in `scripts/` declare `roc: "0.1.0"`, compile/pass `roc-stable fmt`, and pass `roc-policy check-pins --root .` (which is enforced in `scripts/check_all.roc` `pins!`).
- [ ] All 22 `.github/` `roc-automation` action pins point to commit `c554614bc0fe370558c10845ba94e9ef355fe11e`.
- [ ] `Blueprint.roc` `docs` task includes `--repository-url https://github.com/lukewilliamboswell/roc-native-macos`; `link-inputs.lock.json` remains `"schema_version": 1`.
- [ ] `docs/contributing.adoc` (post-#16: `docs/conventions.adoc` and `docs/releasing.adoc`) documents the new pins and "Move to a new Roc release".
- [ ] `blueprint run check` and `blueprint run docs` pass on `macos-15`, and the Intel job passes via `.github/actions/setup-roc-tooling`.

## References

- `roc-native-windows/Blueprint.roc:1-7`, `:18`, `:65` (the same pins, and `--repository-url`)
- roc-automation releases [tools-0.13.0](https://github.com/lukewilliamboswell/roc-automation/releases/tag/tools-0.13.0) and [tools-0.14.0](https://github.com/lukewilliamboswell/roc-automation/releases/tag/tools-0.14.0)
- roc-blueprint releases [0.14.0](https://github.com/lukewilliamboswell/roc-blueprint/releases/tag/0.14.0) and [0.15.0](https://github.com/lukewilliamboswell/roc-blueprint/releases/tag/0.15.0)
- roc-automation `docs/policy.adoc` at tools-0.14.0, for `check-pins`
- [roc-star](https://github.com/lukewilliamboswell/roc-star), whose README names Roc 0.1.0
