---
title: Let an app register itself to launch at login
area: desktop
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Record the platform's wire numbers in one chapter of the manual", "Add Grants and refuse services an app did not declare", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate", "Validate logs of real host runs against the Quint models", "Develop inside an app bundle with `macos.roc dev --bundle`"]
needs_roc_signals_release: no
touches: [platform/LoginItem.roc, platform/Grants.roc, platform/GrantHost.roc, platform/main.roc, host/app/Grants.swift, host/effects/LoginItem.swift, host/effects/Effects.swift, host/driver/Simulated.swift, host/driver/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/services.adoc, docs/ui.adoc, docs/grants.adoc, docs/specs.adoc, docs/architecture-build.adoc, docs/wire-numbers.adoc, docs/architecture-services.adoc, models/login_item.qnt, host/tests/LoginItemModelTests.swift, tests/star/login_item/, docs/desktop.adoc, docs/index.adoc, docs/search-config.tsv, tests/apps/menubar]
---

An app can register itself with macOS to launch at login, read back whether the user later disabled it in System Settings, unregister itself, and open System Settings to Login Items. Today nothing in the host uses `ServiceManagement` (`host/interfaces.json`).

## Proposed API

```roc
## Register the app to start at login. Requires `Grants.login_item`.
LoginItem := [].{

	## `NeedsApproval` means the app is registered and the user must
	## approve it under System Settings > Login Items before it launches.
	State : [Off, On, NeedsApproval]

	## `NoBundle` means the program is not running from an `.app` bundle
	## with a `CFBundleIdentifier`.
	Error : [NotGranted, NoBundle, Failed, Refused]

	## Read the current login-item state from macOS without caching it,
	## because the user can change it in System Settings at any time.
	read : () -> Engine.Ask(State, Error)

	## Register the app as a login item and return the resulting state.
	enable : () -> Engine.Ask(State, Error)

	## Unregister the app and return the resulting state.
	disable : () -> Engine.Ask(State, Error)

	## Open System Settings at Login Items (helpful for `NeedsApproval`).
	open_settings : () -> Engine.Ask({}, [NotGranted, NoBundle, Failed, Refused])
}
```

In `platform/Grants.roc`:

```roc
	## Allow querying and registering this app as a macOS login item.
	login_item : Grant
```

```roc
Engine.on_post(
	cells.login_toggle.signal(),
	|wanted| match wanted {
		On => [LoginItem.enable()]
		Off => [LoginItem.disable()]
	},
	Engine.react(|_, result| match result {
		Ok(state) => [cells.login_state.set(state)]
		Err(_) => []
	}),
)
```

## Host work

`LoginItemService` (`host/effects/LoginItem.swift`, `@MainActor`) wraps `ServiceManagement` behind a `LoginRegistration` protocol (`LiveLoginRegistration` and `SimulatedLoginRegistration`) and registers in `ServiceTable` (`host/effects/Effects.swift`) with `Authority.grant(.loginItem, denied: .answer([253]))`.

`SERVICE_FX` (`32`) kinds and `Host.answer` tags (`terminal = 1`):

| Function | `kind` (`UInt16`) | Body | Answer tags |
|---|---|---|---|
| `read` | `234` | empty | `274` `LoginState(u8)`, `276` `LoginError(u8)` |
| `enable` | `235` | empty | `274` `LoginState(u8)`, `276` `LoginError(u8)` |
| `disable` | `236` | empty | `274` `LoginState(u8)`, `276` `LoginError(u8)` |
| `open_settings` | `237` | empty | `275` `LoginOk`, `276` `LoginError(u8)` |

`LoginState` bytes: `0` `Off`, `1` `On`, `2` `NeedsApproval`. `LoginError` bytes: `1` `NoBundle`, `2` `Failed`.

Every `LoginItemService` method checks `Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil` before calling `SMAppService`, so unbundled runs (`macos.roc dev`) answer `NoBundle`.

`read`, `enable`, and `disable` execute on a dedicated serial `DispatchQueue(label: "roc-native-macos.login-item", qos: .utility)` holding no Roc state, so rapid `enable` followed by `disable` reaches `SMAppService` strictly in order without blocking `@MainActor`. Results copy to plain Swift values, hop via `Task { @MainActor in ... }`, re-check `Requests` cancellation/reload, and answer via `Host.answer`.

`LiveLoginRegistration` imports `ServiceManagement` and calls `SMAppService.mainApp` directly in Swift (never using untyped `NSObject.perform` or hand-cast `objc_msgSend` function pointers for `registerAndReturnError:` / `unregisterAndReturnError:`, which is arm64 ABI undefined behavior). To avoid pulling in extra Swift enum witness symbols, map `SMAppService.mainApp.status.rawValue` directly (`0` `.notRegistered` -> `Off`, `1` `.enabled` -> `On`, `2` `.requiresApproval` -> `NeedsApproval`, `3` `.notFound` -> `Failed`). `enable` calls `try SMAppService.mainApp.register()`; an `alreadyRegistered` error (`kSMErrorAlreadyRegistered`) reads `status.rawValue` and answers `On` / `NeedsApproval` rather than `Failed`, while signature/system errors (such as an unsigned `.app`) map to `Failed`. `disable` calls `try SMAppService.mainApp.unregister()` and treats "not registered" cleanly by reading `status.rawValue`. `open_settings` calls `SMAppService.openSystemSettingsLoginItems()` on `@MainActor` (returning `Ok({})` via `Host.post`, or `Failed` if unsupported).

`ServiceManagement` joins `host/interfaces.json` with install name `/System/Library/Frameworks/ServiceManagement.framework/Versions/A/ServiceManagement` (evidence: `https://developer.apple.com/documentation/servicemanagement`) and the exact documented symbols emitted by the direct Swift `SMAppService.mainApp` calls as confirmed by the build's `nm -u` audit (`_OBJC_CLASS_$_SMAppService` and any documented public symbols reported, each citing its `developer.apple.com` page per `host/PROVENANCE.md`). No `Info.plist` key or entitlement is needed.

## Modelling

Quint: `models/login_item.qnt` models serialized utility-queue execution against cancellation and reload.

- State: `queue` (FIFO pending calls), `running` (active call on utility queue), `inFlight` (results posted from utility queue awaiting `@MainActor` hop), `asks` (open requests), `last` (system state), `answers`.
- Actions matching host transitions: `read(ask)`, `enable(ask)`, `disable(ask)`, `runNext(ask)`, `finishPosted(ask, state)`, `finishArrives(ask)`, `cancel(ask)`, `reload`.
- Invariants: `invFifoExecution` (at most one active call, started in FIFO arrival order), `invAtMostOneAnswerPerAsk`, `invNoAnswerAfterCancelOrReload`, `invAnswerMatchesPostedState`, `invStartedCallAlwaysFinishes` (queue never stalls even when cancelled).
- Witness runs: `enableThenDisableTest`, `userTurnsOffBehindAppTest`, `needsApprovalTest`, `alreadyRegisteredTest`, `reloadWithCallRunningTest`.

`host/tests/LoginItemModelTests.swift` replays Quint-generated traces, restates the five witnesses, and runs a seeded walk over `SimulatedLoginRegistration`.

Real-run capture validation ("Validate logs of real host runs against the Quint models"):

- Main-thread actions (`read`, `enable`, `disable`, `cancel`, `reload`, `finishArrives`) record on `@MainActor`.
- Utility-queue actions (`runNext`, `finishPosted`) record on the serial queue (`finishPosted` before the hop).
- `models/login_item.qnt` defines `restore`, `matches`, and integer state codes (`0, 1, 2`), bounded by `maxAsks`. Captures come from `tests/apps/menubar` specs (whose `SimulatedLoginRegistration` runs on the same serial utility queue) and threaded host tests.

roc-star: new family `tests/star/login_item/` (`correctness.roc` only, fixed-size payloads so no `perf.roc`): `State` and `Error` decoders round-trip all valid wire bytes and stay total over arbitrary byte lists.

## Tests

Spec mode runs `SimulatedLoginRegistration` starting at `Off`:

- `(login-item on)`, `(login-item needs-approval)`, and `(login-item off)` set simulated system state in setup or steps.
- `(stub-login-item failed)` forces the next `enable` or `disable` to answer `Failed`.
- `(expect-login-item on)` / `off` / `needs-approval` asserts the current simulated registration state.

`tests/apps/menubar` adds "Open at Login" in its status menu and specs covering `enable`, external change read back by `read`, `NeedsApproval` + `open_settings`, `(stub-login-item failed)`, `disable`, `NoBundle`, and `NotGranted`.

## Documentation

- `docs/desktop.adoc`, "Open at login" (how-to): reflect live `State` rather than caching a preference, toggle via `enable`/`disable`, link `open_settings` for `NeedsApproval`, and use `macos.roc dev --bundle` to test bundled registration (`tests/apps/menubar`).
- `docs/services.adoc` ("LoginItem") and `platform/LoginItem.roc` doc comments: document `State`, `Error`, `NoBundle`, live reads, and `Grants.login_item`.
- `docs/grants.adoc`: add `Grants.login_item`.
- `docs/specs.adoc`, "Setup", "Steps", and "Expectations": document the login-item spec directives.
- `docs/architecture-services.adoc` ("LoginItem") and `docs/architecture-build.adoc`: document the serial utility queue, direct Swift `SMAppService.mainApp` calls (`status.rawValue` and why untyped `NSObject.perform`/`objc_msgSend` casts are forbidden), and Mermaid sequence diagram of `enable` followed by `disable`.
- `docs/wire-numbers.adoc`: record `SERVICE_FX` `234..237` and answer tags `274..276`.
- `docs/search-config.tsv`: add `LoginItem` entries.

Release notes: "New module `LoginItem`: register or check launch-at-login status behind `Grants.login_item`."

## Examples

Covered by `tests/apps/menubar` (and `docs/desktop.adoc` includes its source). None of the nine examples registers itself at login so user environments stay clean.

## Decisions

- **Call `SMAppService.mainApp` directly in Swift using `status.rawValue`**: Direct Swift calls avoid the arm64 ABI undefined behavior of untyped `NSObject.perform` or hand-cast `objc_msgSend` calls to `registerAndReturnError:`/`unregisterAndReturnError:`, while switching on `status.rawValue` keeps linked symbols minimal and cleanly catalogued in `host/interfaces.json`.
- **Support both ad-hoc and Developer ID `.app` bundles; map signature failures to `Failed`**: `SMAppService.mainApp` registers both ad-hoc and Developer ID bundles locally on macOS 15+ without special entitlements, while unsigned or invalidly signed bundles return a system error mapped cleanly to `Failed`.
- **Keep launch-at-login window visibility controlled by `presence: "menu_bar"` and `WindowProps.visibility`**: Menu bar apps already mount hidden without separate launch-at-login flags.

## Performance

- **What can grow:** Nothing a user can make large. There is one app and one state, so only repeated requests grow, and no three-size bench is needed.
- **Record:** The `tests/apps/menubar` login item specs, with a step that reads and toggles many times.
- **Expected cost:** 1 turn to ask and 1 to answer, 1 `effects` row each, and nothing while idle: the state is read when asked and never polled. `SMAppService` is called off the main thread. Heap is flat after the repeats.
- **Look for:** A timer or a read on every menu open to keep the state fresh, the call made on `@MainActor`, and a queue of requests that outlives a reload.
- **Queries:** `turns`, `effects`, `allocations` and `resources`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/LoginItem.roc` and `platform/Grants.roc` expose `State`, `Error`, `read`, `enable`, `disable`, `open_settings`, and `Grants.login_item`, using `()` for all zero-argument functions.
- [ ] `host/effects/LoginItem.swift` registers `SERVICE_FX` `234..237` with `Authority.grant(.loginItem, denied: .answer([253]))`, guards `SMAppService` with `.app` + `CFBundleIdentifier` check (`NoBundle`), calls `SMAppService.mainApp` directly in Swift using `status.rawValue` (never untyped `NSObject.perform`/`objc_msgSend` casts), runs `read`/`enable`/`disable` on a serial `.utility` queue, checks `Requests` cancellation after `@MainActor` hops, and answers via `Host.answer` tags `274..276`.
- [ ] `host/interfaces.json` adds `ServiceManagement` (`SMAppService`) with Apple doc provenance per `host/PROVENANCE.md`; `blueprint run build -- host --reproduce` passes.
- [ ] `models/login_item.qnt` (all 5 invariants, 5 witnesses, `restore`/`matches`), `host/tests/LoginItemModelTests.swift`, and capture validation on `tests/apps/menubar` pass in plain, ASan, and TSan runs.
- [ ] `tests/star/login_item/correctness.roc` and `tests/apps/menubar` login-item specs pass.
- [ ] `docs/desktop.adoc`, `docs/services.adoc`, `docs/grants.adoc`, `docs/specs.adoc`, `docs/architecture-services.adoc`, `docs/architecture-build.adoc`, `docs/wire-numbers.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- https://developer.apple.com/documentation/servicemanagement/smappservice
- https://developer.apple.com/documentation/servicemanagement/smappservice/register()
- https://developer.apple.com/documentation/servicemanagement/smappservice/status-swift.enum
