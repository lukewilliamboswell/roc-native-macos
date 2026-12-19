---
title: Let an app register itself to launch at login
area: desktop
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Record the platform's wire numbers in one chapter of the manual", "Add Grants and refuse services an app did not declare", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate", "Validate logs of real host runs against the Quint models", "Develop inside an app bundle with `macos.roc dev --bundle`"]
needs_roc_signals_release: no
touches: [platform/LoginItem.roc, platform/main.roc, host/LoginItem.swift, host/Simulated.swift, host/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/specs.adoc, docs/architecture-build.adoc, docs/wire-numbers.adoc, docs/architecture.adoc, models/login_item.qnt, host/tests/, tests/star/login_item/, docs/desktop.adoc, docs/index.adoc, tests/apps/menubar]
---

An app can offer a "Launch at login" setting that works: it registers itself with macOS as a login item, reads back whether the user has since turned that off, and removes itself. Today nothing in the host touches login items, and the Service Management framework is not among the libraries it links (`host/interfaces.json`).

## Proposed API

```roc
## Whether macOS starts this app when the user logs in. Requires
## `Grants.login_item`.
LoginItem := [].{

	## `NeedsApproval` means the app is registered and the user must
	## allow it under Login Items in System Settings before it runs.
	State : [Off, On, NeedsApproval]

	## `NoBundle` means the program is not running from an `.app`,
	## which is what macOS registers.
	Error : [NotGranted, NoBundle, Failed, Refused]

	## The state now. Read it when showing the setting: the user can
	## change it in System Settings at any time.
	read : () -> Engine.Ask(State, Error)

	## Register the app, and answer the state that results.
	enable : () -> Engine.Ask(State, Error)

	## Remove the registration, and answer the state that results.
	disable : () -> Engine.Ask(State, Error)

	## Open System Settings at Login Items, for a `NeedsApproval` state.
	open_settings : () -> Engine.Ask({}, [NotGranted, Refused])
}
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

Windows has no module for this. The state is read from the system and never stored by the app, because the user can switch a login item off outside the app; `enable` and `disable` answer the state so the setting's checkbox follows what macOS did.

## Host work

A new `host/LoginItem.swift` uses `SMAppService.mainApp`, which is in macOS 13 and later; the platform's floor is 15 (`cli/Meta.roc:53-54`).

`read` maps `status`: `notRegistered` to `Off`, `enabled` to `On`, `requiresApproval` to `NeedsApproval`, and `notFound` to the error `Failed`. `enable` calls `register()` and `disable` calls `unregister()`; a thrown error answers `Failed`, except "already registered", which reads the status and answers it. `open_settings` calls `SMAppService.openSystemSettingsLoginItems()`.

Apple does not document which thread these calls need or how long they take. They talk to a system service, so the host runs them on one serial utility queue with nothing of Roc's in hand, and hops back with `DispatchQueue.main.async` to answer through `Host.send`. The queue is serial so that an `enable` followed at once by a `disable` reaches the system in that order. The four requests take new service kinds, recorded in the allocations chapter; Windows has none to keep. The framework sits behind a protocol, `LoginRegistration`, whose second implementation is the simulated one a spec uses.

As with notifications, a bare program answers `NoBundle` without calling the framework.

ServiceManagement joins `host/interfaces.json` as a library, in the form the catalog's other frameworks take: its install name, with Apple's documentation page for the framework (https://developer.apple.com/documentation/servicemanagement) as the evidence. Its one symbol is the class `SMAppService`, with its documentation page as evidence.

The bundle declares nothing. macOS lists the app under Login Items in System Settings, where the user can turn it off.

## Modelling

Quint: `models/login_item.qnt` covers requests in flight on the utility queue against each other.

- State: `queue`, the calls waiting in order; `running`, the call in progress; `inFlight`, the results posted on the utility queue and not yet run on the main thread; `asks`, the open requests; `last`, the state the system last reported; `answers`, each with the ask it went to.
- Actions, with the host's names: `read(ask)`, `enable(ask)`, `disable(ask)`, `runNext(ask)`, `finishPosted(ask, state)`, `finishArrives(ask)`, `cancel(ask)` and `reload`. What the user did in System Settings reaches the model only as the `state` a call reports.
- Invariants: calls run in the order they were asked, one at a time; each ask is answered at most once and never after a cancel or reload; an ask's answer is the state its own call posted; a call that has begun always finishes, cancelled or not, so the queue never stalls.
- Witness runs: `enableThenDisableTest`; `userTurnsOffBehindAppTest`, a later `read` answers `Off`; `needsApprovalTest`; `alreadyRegisteredTest`, an `enable` when on answers `On` and no error; `reloadWithCallRunningTest`.

`host/tests/LoginItemModelTests.swift` replays traces the model generates, restates the witness runs as cases of the same name, and runs a seeded walk, over the simulated registration.

The calls run on a utility queue, so the model is also validated from real runs, as "Validate logs of real host runs against the Quint models" sets out.

- The host records `read`, `enable`, `disable`, `cancel`, `reload` and `finishArrives` on the main thread, and `runNext` and `finishPosted` on the utility queue, the second before the hop.
- The one crossing is split in two, `finishPosted` and `finishArrives`. No thread here must never wait, so nothing is handed off through a ring.
- The model takes its bound, the open asks, as a constant and defines `restore` and `matches`. A state is recorded as 0, 1 or 2.
- Captures come from the specs of the fixture `tests/apps/menubar`, whose simulated registration runs its calls on the same serial queue the real one uses, and from the host test's threaded cases.

roc-star: a new family, `tests/star/login_item/`, with `correctness.roc` alone: a `State` and each error decode from the bytes a writer in the suite produced, and the decoder answers a tag for any bytes. There is no `perf.roc`: every request and answer is a few bytes of fixed size.

## Tests

A spec uses the simulated registration, which starts `Off`. `(login-item on)`, `(login-item needs-approval)` and `(login-item off)` set it, in setup or as a step, as the user would in System Settings. `(stub-login-item failed)` makes the next `enable` or `disable` answer `Failed`. `(expect-login-item on)` checks it.

The fixture `tests/apps/menubar` gains an "Open at Login" item in its status menu, and its spec covers enabling, a state changed behind the app's back and read again, a failure, and disabling.

## Documentation

`docs/desktop.adoc` is the "Work with the desktop" how-to chapter this area adds. The first of its issues to land creates it and includes it in `docs/index.adoc` at its row in the chapter map.


- `docs/desktop.adoc`, "Open at login" (how-to): show the setting from the state the system reports, switch it with `enable` and `disable`, and send the user to System Settings when the state is `NeedsApproval`, with the code shown in the chapter because no example registers itself. It says to develop with `roc macos.roc dev --bundle`, because a bare program answers `NoBundle`.
- `platform/LoginItem.roc`, doc comments (reference): the four functions, that the state is read whenever the setting is shown and never stored, and that the user can remove the login item in System Settings at any time.
- `docs/specs.adoc`, "Steps" and "Expectations" (reference): the three lines.
- `docs/architecture.adoc`, "Effects and threads" (explanation): the serial queue and the hop back, with a Mermaid sequence diagram of an `enable` followed at once by a `disable`. `docs/architecture-build.adoc`, "Linker inputs: no Apple SDK files" (explanation): ServiceManagement joins the libraries.
- `docs/wire-numbers.adoc`, "Service kinds" (reference): the four kinds.

Release notes: "New module `LoginItem`: an app can register itself to start at login, behind `Grants.login_item`."

## Examples

None. This issue ships with the fixture `tests/apps/menubar` and no example. The apps that open at login are the ones that live in the menu bar, and none of the nine is one; a stopwatch or an address book that started itself at login would be a nuisance. The how-to in `docs/desktop.adoc` carries the code a reader copies, taken from the fixture the gate runs.

## Open questions

- Whether an ad hoc signed bundle can register. `package` seals ad hoc without a Developer ID (`cli/Sign.roc:5-10`), and Apple's reference states no signing requirement. Try an ad hoc and a Developer ID bundle first; if one fails, name the failure in `Error`.
- Whether an app launched at login should start with its window hidden. I recommend leaving that to "Build menu bar apps that have no Dock icon": the apps that want login launch are mostly menu bar apps, which already start with no window.

## References

- Windows: none.
- https://developer.apple.com/documentation/servicemanagement/smappservice
- https://developer.apple.com/documentation/servicemanagement/smappservice/register()
- https://developer.apple.com/documentation/servicemanagement/smappservice/status-swift.enum
