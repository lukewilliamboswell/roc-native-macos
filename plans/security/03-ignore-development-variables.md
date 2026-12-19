---
title: Make a Developer ID app ignore the ROC_ development variables
area: security
kind: feature
size: S
depends_on: ["Read the host's ROC_* variables once, into one Settings value", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/core/Settings.swift, host/app/App.swift, host/tests/SettingsTests.swift, cli/App.roc, cli/Package.roc, tests/star/tool/, scripts/bundle.roc, docs/tool.adoc, docs/ship.adoc, docs/architecture.adoc]
---

An app signed with a Developer ID reads none of the host's `ROC_*` variables, so a program that launches it cannot drive it or redirect what it reads and writes. A development build and a bare program keep every variable.

Today every build honours them, and the host never asks whether it is a distributed app. `ROC_SPEC` presses the app's controls, hands it any file by path and prints what its views show (`host/driver/Spec.swift:9-10`, `host/driver/Spec.swift:272`). `ROC_SAVE_DIR` makes a save write to a directory with no save panel (`host/effects/Files.swift:376-379`). `ROC_STORAGE_SUITE` opens any `UserDefaults` domain by name (`host/app/Boot.swift:51-53`), `ROC_ASSETS` replaces the directory the app loads its images, shaders and audio from (`host/elements/Assets.swift:27`), and `ROC_SURFACE_SHOTS` writes pictures of the app's surfaces to a directory (`host/drawing/SurfaceShaders.swift:534`). The recorder that "Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE" adds is one more: `ROC_HOST_OBSERVE=full,to=PATH` (and `--host-observe=full,to=PATH`) writes every turn the app takes to a file the launcher names.

macOS ties the consent a person gives to the signed app: access to Documents, or a sandbox's entitlements. A second program without that consent can start the app with `ROC_SPEC` set (`open --env ROC_SPEC=… --stdout FILE App.app`), have it open a protected file, and read what the app showed from its output. The hardened runtime already blocks the same route through `DYLD_*` variables unless an app asks for `com.apple.security.cs.allow-dyld-environment-variables`; these variables reopen it.

## Host work

The host already reads its `ROC_*` variables once into `Settings` ("Read the host's ROC_* variables once, into one Settings value"). This issue is one decision before `Settings` is constructed in `Main.main`: when development variables are locked, `Settings` is built from an empty dictionary and no `--host-observe` command-line argument is honoured, so every setting takes its default and no read site changes. `TMPDIR` (`host/workers/Workers.swift:276`) and app-declared `ROC_ENV_*` variables ("Read declared environment variables at boot, and set them in a spec", which stay separate) are unaffected. All host development switches (`ROC_SPEC`, `ROC_TRACE`, `ROC_HOST_OBSERVE`, `ROC_SAVE_DIR`, `ROC_STORAGE_SUITE`, `ROC_ASSETS`, `ROC_SURFACE_SHOTS`, etc.) are locked in distributed builds; a support build that needs tracing or captures uses an ad hoc package.

`Settings.allowsDevelopmentVariables(bundlePath:infoDictionary:)` is a pure function of two facts: whether the program runs from an `.app` bundle (`bundlePath.hasSuffix(".app")`) and whether `Info.plist` carries `RocDevelopmentVariables` as a strict boolean `true` (`(infoDictionary?["RocDevelopmentVariables"] as? Bool) == true`, rejecting missing, `false`, `0`, or string `"true"`). A bare program has no `.app` bundle and keeps the variables (`host/app/App.swift:91`). The decision runs once on the main thread before `Settings.current` is created.

When a locked app finds `ROC_SPEC` set (even to `""`) it prints one line on standard error, `roc-native-macos: ROC_SPEC is ignored in an app signed for distribution`, and runs as a normal app. The other locked variables and `--host-observe` are ignored without printing.

In the tool, `App.info_plist` (`cli/App.roc:330`) takes a record with a closed tag `dev_vars : [AllowDevVariables, IgnoreDevVariables]` (no `Bool` flag): `build`, `run`, `test`, and ad hoc `package` (which the gate's `bundle` stage drives) pass `AllowDevVariables` and write `<key>RocDevelopmentVariables</key><true/>`. `package --sign` and `package --notarize` (`cli/Package.roc:60`) pass `IgnoreDevVariables` before signing, so the signature covers its absence. This is file writing only, so it works on Linux and Windows.

Nothing joins `host/interfaces.json`: the dictionary is read through `NSBundle`, which the host already uses for `bundlePath` (`host/app/App.swift:91`).

## Modelling

Quint. This issue adds no state machine and names no model: whether the variables are locked is decided once, on the main thread, from two facts that cannot change while the process runs, the bundle and its key, and nothing interleaves with it.

roc-star. The `tests/star/tool/correctness.roc` suite gains a target, `info-plist`, over generated metadata (names and copyright lines holding `&`, `<`, `>`, quotes and non-ASCII text) and the two kinds of build. It holds three properties: the key appears exactly once in a development plist and never in a Developer ID one; the two plists are byte-identical apart from that line; and every generated value appears escaped, so the plist's elements stay balanced. `info_plist` writes a fixed set of keys, so its cost is the length of the metadata and no workload is added to `perf.roc`.

## Tests

`host/tests/SettingsTests.swift` gains the four cases of the lock, and one that a locked `Settings` equals the one built from an empty dictionary whatever the environment holds.

`expect`s in `cli/App.roc` pin the plist text with and without the key, and one in `cli/Package.roc` checks that a Developer ID package asks for the plist without it.

The gate's `bundle` stage already runs the packaged, ad hoc sealed starter under a spec (`scripts/bundle.roc:237-239`), which still passes. It gains one check that needs no signing identity: copy the built app, remove the key from its `Info.plist`, start it with `ROC_SPEC` set and a ten-second limit, and require the line above and no `@done`.

## Documentation

- `docs/tool.adoc`, "Environment variables", reference: which builds read the variables, and that a Developer ID app reads none and says so once when `ROC_SPEC` is set.
- `docs/ship.adoc`, "Distribute it with a Developer ID", how-to: one step, test the ad hoc package under a spec before signing, because the signed app cannot be driven.
- `docs/architecture.adoc`, "Boot and lifecycle", explanation: the key, where the lock is decided, why consent attaches to the signed app, and the rule that no host code reads a `ROC_*` variable outside `Settings`.
- Release notes: "An app packaged with `--sign` or `--notarize` ignores the `ROC_*` variables."

## Examples

This ships with no example and no fixture of its own. No app shows it, and the gate's check uses the packaged starter the `bundle` stage already builds. An author learns it from "Distribute it with a Developer ID".

## Acceptance Criteria

- [ ] `Settings` ignores all host `ROC_*` variables and `--host-observe` when running inside a `.app` bundle whose `Info.plist` lacks `RocDevelopmentVariables == true` (printing the one-line `ROC_SPEC` notice on stderr when `ROC_SPEC` is set), while bare binaries and plists with `RocDevelopmentVariables == true` honour them.
- [ ] `App.info_plist` (`cli/App.roc`) takes `[AllowDevVariables, IgnoreDevVariables]` in a record argument; `build`, `run`, `test`, and ad hoc `package` emit `RocDevelopmentVariables`, while `package --sign` and `package --notarize` (`cli/Package.roc`) omit it before signing.
- [ ] `host/tests/SettingsTests.swift` covers all four `(bundle, key)` cases plus non-boolean plist values, `--host-observe` ignoring, and empty-env equivalence; `cli/App.roc` and `cli/Package.roc` `expect`s and `tests/star/tool/correctness.roc` (`info-plist`) pass.
- [ ] `scripts/bundle.roc` verifies that a packaged starter with `RocDevelopmentVariables` removed prints the stderr warning and ignores `ROC_SPEC` (no `@done` output) within 10 s.
- [ ] `blueprint run check` (every stage) and `blueprint run docs` (`docs/tool.adoc`, `docs/ship.adoc`, `docs/architecture.adoc`) pass.

## References

- `roc-native-windows`: `docs/security.adoc` ("Runtime policy tampering": command-line arguments, environment variables and files beside the executable cannot widen authority).
- https://developer.apple.com/documentation/security/hardened-runtime (`com.apple.security.cs.allow-dyld-environment-variables`)
- "Read declared environment variables at boot, and set them in a spec" covers the variables an app itself declares, which this issue does not touch.
