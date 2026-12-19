---
title: Install the tool once with `roc install macos` and run it as `roc run macos`
area: tooling
kind: tooling
size: M
depends_on: ["Gate the platform on Roc 0.1.0 and keep the nightly run as a report"]
needs_roc_signals_release: no
touches: [cli/main.roc, cli/Init.roc, cli/Command.roc, cli/MacOS.roc, cli/Workflow.roc, cli/Bundle.roc, scripts/release.roc, scripts/src/Release.roc, scripts/bundle.roc, .github/workflows/release.yml, sbom/tool.json, docs/get-started.adoc, docs/tool.adoc, docs/develop.adoc, docs/releasing.adoc, docs/contributing.adoc, README.md, examples/starter (the scaffold's workflow)]
---

An author installs the tool once, by a URL whose content hash Roc verifies, and then runs `roc run macos build` in any app's directory with no compile step. Today every app carries its own copy of a launcher: the author fetches `macos.roc` with `curl` from `releases/latest` (`README.md:32`), which names no version and is checked against nothing, and `init` copies that file into each new app (`cli/Init.roc:24`). Release 0.0.3 (commit `7646e47` on `main`) added a runnable installer, `roc run https://…/init-macos-<hash>.tar.zst init my-app`, which still writes a per-app `macos.roc`. Every command then goes through `roc macos.roc`, which Roc compiles, or takes from its cache, before the tool runs.

## Proposed API

```sh
roc install macos https://github.com/lukewilliamboswell/roc-native-macos/releases/download/0.1.0/macos-0_1_0-<hash>.tar.zst
roc run macos init my-app
cd my-app
roc run macos dev
```

```sh
# Trying a newer release beside the one in use
roc install macos_next https://…/macos-0_2_0-<hash>.tar.zst
roc run macos_next test --check
```

`roc install` and `roc run <name>` ship in Roc 0.1.0 ("Gate the platform on Roc 0.1.0 and keep the nightly run as a report"). `roc install` downloads the bundle, verifies its BLAKE3 content hash, builds the app with `--opt=speed` once, and stores the binary outside the package cache, scoped to the compiler version (`roc install --help`, Roc 0.1.0). The name `macos` is the author's choice; the manual uses it throughout, as the Windows manual uses `windows` (`roc-native-windows/docs/apps.adoc:13-31`).

Before 1.0 there is no compatibility path: the per-app `macos.roc` launcher, the `init-macos` installer, and `init`'s copy step are removed, and every usage line and `Command.explain` sentence says `roc run macos`.

## Tool work

- `cli/` becomes an app (`app [main!]` on basic-cli) that a release bundles whole (`cli/main.roc` + `cli/*.roc`), replacing the package plus generated launcher (`cli/main.roc:1-10`, `scripts/src/Release.roc:189-198`). The release bundle is named `macos-<version with underscores>-<hash>.tar.zst`, as Windows writes `windows-0_1_1-<hash>.tar.zst` so Roc reads URLs under dotted release tags (`roc-native-windows/docs/contributing.adoc`).
- `Init.plan` (`cli/Init.roc:23-39`) drops the `CopyOf("macos.roc")` step, `NoToolToCopy` (`cli/Init.roc:52-54`), and `macos.roc` references in `Init.summary` and `expect`s. `init` now initializes apps directly in empty directories or `.` without requiring a local `macos.roc` file.
- Usage text, `--help` pages, and every `Command.explain` sentence name the command via one constant (`Command.tool_name = "roc run macos"`).
- `cli/Workflow.roc` installs the tool in each generated CI job with `roc install macos <this release's URL>` before the first command, so the scaffolded workflow runs without checking a launcher into the repo.
- `scripts/release.roc -- tool` stages and bundles the app, enforcing the `10 MiB` decompressed `roc install` limit (failing the build if `cli/` plus embedded `cli/Bundle.roc` assets exceed 10 MiB decompressed; starter assets are ~2.8 MB and 0.0.3's tool package is ~2.3 MB). `init-macos` generation is removed from `scripts/release.roc`.
- `scripts/bundle.roc -- --test` and `scripts/release.roc -- test` install the staged tool into a temporary `ROC_INSTALL_DIR` with an empty `ROC_CACHE_DIR` and run `init`, `build`, `test`, `star --check`, and `ci package` (cross-OS `build` and `package` still run on Linux and Windows without calling macOS programs).

## Host work

None.

## Modelling

Quint: none. This issue changes no host code.

roc-star: `tests/star/tool/correctness.roc` updates its `Command.explain` property to assert that every error sentence is one non-empty line and never references `macos.roc` (checking `roc run macos` instead).

## Tests

The `tool` stage of `check` keeps its three checks (`docs/conventions.adoc`, "The check gate"). `cli/Init.roc` `expect`s verify `Init.plan` omits `macos.roc` and succeeds without `macos.roc` on disk. `scripts/bundle.roc -- --test` and `scripts/release.roc -- test` install the tool into an isolated `ROC_INSTALL_DIR` with an empty `ROC_CACHE_DIR` and drive it as a first-time author. The release workflow's cross-compile jobs (Linux, Windows, no checkout) install it from the served candidate and build the starter. `scripts/release.roc -- tool` asserts total decompressed bundle size is `< 10 MiB`.

## Documentation

- `docs/get-started.adoc` (tutorial: `roc install macos`, then `roc run macos init`).
- `docs/tool.adoc`, "Commands" (reference), `docs/develop.adoc`, new how-to "Try a newer release", and every author-facing command line across `docs/` updated to `roc run macos`.
- `README.md`: the two install/run lines (`roc install macos`, `roc run macos init`).
- `docs/contributing.adoc`, "The tool", and `docs/releasing.adoc` (how-to) updated for bundling the app and dropping `init-macos`.
- Release notes: "Install the tool with `roc install macos <url>` and run `roc run macos <command>`. Delete `macos.roc` from an existing app."

## Examples

No app's code changes. The run line in each of the nine apps' `README.md`, and the workflow that ships with Music (`examples/starter`), say `roc run macos`. (`foundation/10-first-steps-in-suite.md` handles placing a runnable launcher inside the examples archive when `release-suite` runs.)

## Decisions

- **Keep starter assets embedded in the tool bundle**: Keep `examples/starter` assets embedded in `cli/Bundle.roc` while total decompressed tool size stays under `10 MiB` (enforced in `scripts/release.roc -- tool`). That lets `init` work offline with zero extra asset fetches or separate hash checks.

## Acceptance Criteria

- [ ] `cli/` compiles as a standalone `app [main!]` bundle (`macos-<ver>_<hash>.tar.zst`) under 10 MiB decompressed; `init-macos` and per-app `macos.roc` copying (`CopyOf("macos.roc")`, `NoToolToCopy`) are removed.
- [ ] Every help page, `Command.explain` error, `cli/Workflow.roc` template, and `Init.summary` uses `roc run macos`, and `macos.roc build` / `package` remain cross-OS.
- [ ] `scripts/bundle.roc -- --test` and `scripts/release.roc -- test` install into temporary `ROC_INSTALL_DIR` / empty `ROC_CACHE_DIR` and pass `init`, `build`, `test`, `star --check`, and `ci package`.
- [ ] `tests/star/tool/correctness.roc`, `cli/` `expect`s, `docs/`, `README.md`, and `examples/*/README.md` are updated; `blueprint run check` passes.

## References

- `roc-native-windows/docs/apps.adoc`, "Create and package Aurora" and "Try a newer release"
- `roc-native-windows/docs/contributing.adoc`, "Stage a release" (`ROC_INSTALL_DIR` and `ROC_CACHE_DIR` check)
- https://github.com/lukewilliamboswell/roc-native-macos/releases/tag/0.0.3 (prior runnable installer)
