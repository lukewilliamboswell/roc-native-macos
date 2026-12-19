---
title: Install the tool once with `roc install macos` and run it as `roc run macos`
area: tooling
kind: tooling
size: M
depends_on: ["Gate the platform on Roc 0.1.0 and keep the nightly run as a report"]
needs_roc_signals_release: no
touches: [cli/, scripts/release.roc, scripts/src/Release.roc, scripts/bundle.roc, .github/workflows/release.yml, sbom/tool.json, docs/get-started.adoc, docs/tool.adoc, docs/develop.adoc, docs/releasing.adoc, docs/contributing.adoc, README.md, examples/starter (the scaffold's workflow)]
---

An author installs the tool once, by a URL whose content hash Roc verifies, and then runs `roc run macos build` in any app's directory with no compile step. Today every app carries its own copy of a launcher: on this branch the author fetches `macos.roc` with `curl` from `releases/latest` (`README.md:32`), which names no version and is checked against nothing, and `init` copies that file into each new app (`cli/Init.roc:24`). Release 0.0.3 (commit `7646e47` on `main`) added a runnable installer, `roc run https://…/init-macos-<hash>.tar.zst init my-app`, which still writes a per-app `macos.roc`. Every command then goes through `roc macos.roc`, which Roc compiles, or takes from its cache, before the tool runs.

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

`roc install` and `roc run <name>` are in Roc 0.1.0, the compiler "Gate the platform on Roc 0.1.0 and keep the nightly run as a report" settles on. `roc install` downloads the bundle, verifies its BLAKE3 content hash, builds the app with `--opt=speed` once, and keeps the binary outside the package cache, scoped to the compiler version (`roc install --help`, Roc 0.1.0). The name `macos` is the author's choice; the manual uses it throughout, as the Windows manual uses `windows` (`roc-native-windows/docs/apps.adoc:13-31`).

Before 1.0 there is no compatibility path: the `macos.roc` launcher, the `init-macos` installer and `init`'s copy step go, and every sentence the tool prints says `roc run macos`.

## Tool work

- `cli/` becomes an app (`app [main!]` on basic-cli) that a release bundles whole, in place of a package plus a generated launcher (`cli/main.roc:1-10`, `scripts/src/Release.roc:189-198`). The release file is `macos-<version with underscores>-<hash>.tar.zst`, as Windows writes `windows-0_1_1-<hash>.tar.zst` so that Roc reads a URL under a dotted release tag (`roc-native-windows/docs/contributing.adoc:1284-1287`).
- `Init.plan` drops the `CopyOf("macos.roc")` step and the `NoToolToCopy` failure (`cli/Init.roc:24`, `cli/Init.roc:52-54`).
- The usage text, every `--help` page and every sentence of `MacOS.explain` name the command as `roc run macos` (`cli/MacOS.roc:119-413`). One constant holds the spelling.
- `cli/Workflow.roc` installs the tool in each job with `roc install macos <this release's URL>` before the first command, so the scaffolded workflow needs no file from the repository but the app.
- `scripts/release.roc -- tool` stages and bundles the app; the bundle's consumer test and `release -- test` install it into a temporary `ROC_INSTALL_DIR` with an empty `ROC_CACHE_DIR` and run `init`, `build`, `test`, `fuzz --check` and `ci package` as they do today (`docs/contributing.adoc:213-226`).
- The tool's size: the scaffold embeds the starter, whose assets are 2.8 MB (a 2.0 MB song and a 0.8 MB WAV), and release 0.0.3's tool package is 2.3 MB. `roc install` limits a package to 10 MB decompressed by default, which this fits.

## Host work

None.

## Modelling

Quint: none. This issue changes no host code.

roc-star: no new suite. The change is how the tool is packaged and named; the target in `tests/star/tool/correctness.roc` that checks `Command.explain` then also holds that no sentence names `macos.roc`.

## Tests

The `tool` stage of `check` keeps its three checks (`docs/contributing.adoc:410`). The bundle's consumer test and `release -- test` install the tool into a temporary `ROC_INSTALL_DIR` with an empty `ROC_CACHE_DIR` and drive it as a first user would. The release workflow's cross-compile jobs (Linux, Windows, no checkout) install it from the served candidate and build the starter.

## Documentation

- `docs/get-started.adoc` (tutorial: install, then `init`), `docs/tool.adoc`, "Commands" (reference), a new how-to, "Try a newer release", in `docs/develop.adoc`, and every command line in the chapters for app authors.
- `README.md`: the two install lines, and nothing more; the rest is in "Get started". `docs/contributing.adoc`, "The tool", and `docs/releasing.adoc` (how-to).
- Release notes: "Install the tool with `roc install macos <url>` and run `roc run macos <command>`. Delete `macos.roc` from an existing app."

## Examples

No app's code changes. The run line in each of the nine apps' `README.md`, and the workflow that ships with Music (`examples/starter`), say `roc run macos`.

## Open questions

- Whether the scaffold's assets should leave the tool and be downloaded by `init`, as Windows downloads `media-player-VERSION.bin` and checks its SHA-256 (`roc-native-windows/docs/apps.adoc:30-35`). I'd keep them embedded while the tool stays under 10 MB: `init` then works offline and has one fewer file to verify.

## References

- `roc-native-windows/docs/apps.adoc`, "Create and package Aurora" and "Try a newer release"
- `roc-native-windows/docs/contributing.adoc`, "Stage a release" (the first-user check with `ROC_INSTALL_DIR` and `ROC_CACHE_DIR`)
- https://github.com/lukewilliamboswell/roc-native-macos/releases/tag/0.0.3 (the runnable installer)
