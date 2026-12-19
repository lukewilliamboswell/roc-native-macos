---
title: Develop inside an app bundle with `macos.roc dev --bundle`
area: tooling
kind: feature
size: M
depends_on: ["Choose a build profile with `--profile dev`, `size` or `speed`", "Make a Developer ID app ignore the ROC_ development variables", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [cli/App.roc, cli/Dev.roc (new), cli/Command.roc, cli/MacOS.roc, host/app/App.swift, docs/develop.adoc, docs/tool.adoc, docs/architecture.adoc]
---

An author working on a feature that macOS gives only to a bundled app, such as notifications, a URL scheme, a document type or a menu bar app with no Dock icon, keeps a fast edit loop: `roc macos.roc dev --bundle` builds a development `.app` in seconds, runs it, and rebuilds and relaunches it on Command-R. Today `dev` runs a bare program with no `Info.plist`, so `macos.json`, the icon and the bundle identifier do not apply (`docs/develop.adoc`), and the only bundled run is `roc macos.roc run`, which builds both architectures through LLVM (`cli/App.roc:128`, `:135`) and has no reload. Several roadmap issues answer `NoBundle` or stay inactive under bare `dev` without this.

## Proposed API

```sh
roc macos.roc dev            # bare program, hot reloading in place
roc macos.roc dev --bundle   # .macos/dev/<name>.app; Command-R rebuilds and relaunches
```

```roc
## Where `dev` runs the app.
DevHome : [Bare, Bundled]

## Pure state transition for the `dev --bundle` build/relaunch loop.
DevOutcome : [InitialBuild, Exited(I32), Signaled(I32), Built, BuildFailed]
DevBinary : [NoPriorBuild, HasPriorBuild]
DevAction : [BuildAndRun, BuildAndRelaunch, RelaunchPrior, StopWith(I32)]

step : { outcome : DevOutcome, prior : DevBinary } -> DevAction
```

Plain `dev` (`Bare`) stays the default: Roc's development backend swaps new code into the running process, preserving window state and storage (`docs/develop.adoc`, "Reload as you save"). Because Roc's watcher cannot run inside a `.app` bundle, `--bundle` (`Bundled`) trades in-place reload for a build-and-restart loop using exit status `82`, matching the Windows reload loop (`roc-native-windows/docs/apps.adoc`, "Reload during development").

Local storage (`UserDefaults.standard` under the bundle identifier) persists across `--bundle` restarts. Session storage, window placement, and in-flight jobs or connections start fresh.

## Host work

- A development bundle is one whose `Info.plist` carries `RocDevelopmentVariables` (`security/03-ignore-development-variables.md`). In a development bundle, `host/app/App.swift` adds the `Rebuild and Reload` menu item (`Command-R`), previously restricted to bare binaries (`AppDelegate.reloads`).
- Under `ROC_SPEC`, `(reload)` remounts the engine in place (`AppDelegate.reload`) so existing spec expectations remain deterministic without exiting the spec process.
- Outside `ROC_SPEC`, `Rebuild and Reload` in a development bundle flushes `UserDefaults.standard`, runs `host.stop()` (tearing down timers, HTTP requests, file jobs, workers, and `roc_engine_drop`) so nothing leaks or outlives the process, and exits with status `82` (`NSApplication.terminate` / `exit(82)`).
- `@MainActor` only. No new symbol joins `host/interfaces.json`.

## Tool work

A new pure module `cli/Dev.roc` drives the loop (`step`) and accepts the same metadata flags (`--version`, `--name`, etc.), `--config` (`tooling/10`), and `--platform` (`tooling/11`) that `run` accepts (whereas bare `dev` continues to refuse metadata flags). `dev --bundle` refuses non-Mac hosts with `NotAMac({ command: "dev", ... })` in one sentence via `Command.explain`.

On macOS, `dev --bundle`:
1. writes `.macos/dev/<name>.app` with `Info.plist` (including `RocDevelopmentVariables`), the app icon, and copied `assets/`;
2. compiles `src/main.roc` for the host Mac's native architecture only using the `Dev` profile (`--opt=dev`) into a staging binary `.macos/dev/<name>-next`, moving it atomically into `Contents/MacOS/<name>` only on `Exited(0)`;
3. runs `Contents/MacOS/<name>` with inherited stdin/stdout/stderr;
4. on `Exited(82)`, loops to step 1 (re-writing `Info.plist`/`assets/` if changed) and rebuilds: if the rebuild succeeds, runs the new binary; if the rebuild fails (`BuildFailed`) and a prior build exists (`HasPriorBuild`), prints Roc's errors on stderr and relaunches the last good binary (`RelaunchPrior`); if the initial build fails (`NoPriorBuild`), prints Roc's errors (explained via `Command.explain` if needed) and stops non-zero (`StopWith(1)`); on any exit status other than `82` or signal, stops with that exit code (`StopWith(code)`).

## Modelling

Quint: none. The host side is a single synchronous exit status on `@MainActor`; nothing interleaves across processes.

roc-star: `tests/star/tool/correctness.roc` runs a `Model` search over `Dev.step` with events `Built`, `BuildFailed`, `Exited(82)`, `Exited(other)`, and `Signaled(sig)`. Invariants: a failed build never launches a new binary (`NoPriorBuild` stops non-zero, `HasPriorBuild` relaunches prior); the loop terminates only on initial build failure or exit status `!= 82`; and `Exited(82)` never exits the loop directly. Constant work per step, so no performance workload is needed.

## Tests

A host unit test in `host/tests/` verifies that `Rebuild and Reload` in a bundle with `RocDevelopmentVariables` requests exit status `82` (after flushing storage and stopping the host), while under `ROC_SPEC` it remounts in place. `expect`s in `cli/Dev.roc` and `cli/Command.roc` cover `Dev.step`, initial-build failure exit, metadata/`--config`/`--platform` flags with `--bundle`, and non-Mac refusal. `scripts/bundle.roc -- --test` on macOS verifies `.macos/dev/<name>.app` contains `RocDevelopmentVariables`, the icon, and a single native slice. Manual check in `docs/checking.adoc` / `docs/releasing.adoc` verifies pressing Command-R in a running bundle persists `UserDefaults` across relaunch.

## Documentation

- `docs/develop.adoc`, "Reload as you save" (how-to): add "Develop inside the bundle" explaining when `--bundle` is needed (`Info.plist`, bundle ID, URL schemes, notifications), what persists across reloads vs bare `dev`, and why the two modes use separate `UserDefaults` domains.
- `docs/tool.adoc`, "Commands" (reference): add `--bundle` and its accepted flags to `dev`.
- `docs/architecture.adoc`, "Boot and lifecycle" (explanation): document exit status `82` and `Rebuild and Reload`.
- Release notes: "`macos.roc dev --bundle` runs the app from a development bundle, for features that need one."

## Examples

No app code changes and no fixture. Bundle-only features live in Stopwatch (`examples/stopwatch`: notifications and status item), To-Do (`examples/todos`: URL schemes), and Checksum (`examples/checksum`: document types and open requests), whose how-tos in `docs/desktop.adoc` run with `dev --bundle`.

## Decisions

- **Title the menu item "Rebuild and Reload" in a development bundle**: A development bundle opened directly from Finder quits cleanly with status 82 on Command-R rather than adding a separate environment variable solely to hide or change the menu item.
- **Keep bare `dev` as the default**: Bare `dev` supports in-place hot reloading without restarting; `--bundle` stays opt-in for apps testing bundle metadata or system integration.
- **Spawn `Contents/MacOS/<name>` directly in `dev --bundle`**: Direct execution preserves inherited stdio and exact exit status `82`; `desktop/04-deliver-open-requests.md` will evaluate `open -W` only if Launch Services URL/file delivery requires it.

## Acceptance Criteria

- [ ] `cli/Dev.roc` and `cli/Command.roc` support `dev --bundle` with metadata flags, `--config`, and `--platform`, stage `.macos/dev/<name>.app` atomically using `--opt=dev` for the native architecture, loop on exit status `82`, relaunch the prior binary if a rebuild fails, and stop cleanly on initial build failure or non-Mac hosts.
- [ ] `host/app/App.swift` exposes `Rebuild and Reload` in bundles containing `RocDevelopmentVariables`, flushes storage and runs `host.stop()` before exiting `82`, and remounts in place under `ROC_SPEC`.
- [ ] `tests/star/tool/correctness.roc` (`Model` search on `Dev.step`), `cli/Dev.roc` / `Command.roc` `expect`s, host unit tests, and `scripts/bundle.roc -- --test` pass.
- [ ] `docs/develop.adoc`, `docs/tool.adoc`, and `docs/architecture.adoc` are updated; `blueprint run check` passes.

## References

- `roc-native-windows/docs/apps.adoc`, "Reload during development"
- `docs/develop.adoc` ("Reload as you save"), `docs/conventions.adoc` (separate `UserDefaults` domains)
