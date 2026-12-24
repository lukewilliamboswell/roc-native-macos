---
title: Let an app register itself to launch at login
area: desktop
kind: feature
size: M
depends_on: ["Hide a window without closing it, and show it again"]
needs_roc_signals_release: no
touches: [platform/LoginItem.roc, platform/Boot.roc, platform/Grants.roc, platform/GrantHost.roc, platform/main.roc, host/effects/LoginItem.swift, host/effects/Effects.swift, host/app/App.swift, host/driver/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, host/tests, tests/apps/windows, docs/services.adoc, docs/grants.adoc, docs/security.adoc, docs/specs.adoc, docs/desktop.adoc, docs/architecture-services.adoc, docs/wire-numbers.adoc, docs/search-config.tsv]
---

**Waits for the trial.** Apple's pages don't say what macOS does in the cases below, and three parts of the design follow from it. A small app tries them on a real Mac, with the user at it and one logout. Don't write the host before its answers are here.

A person can choose in an app that it opens when they log in, and the app shows what macOS has decided. Today an app can't ask macOS for this.

## What the trial must answer

| Question | What follows from it |
|---|---|
| What is the state before the app was ever registered, and after the person turned it off or removed it in System Settings? | `notFound` reads as `Off` in `state()` |
| Does an ad hoc signed app in Applications register at all, and what does macOS answer if not? | `Unavailable` |
| Is a disk image a read-only volume to the app? | `NotInstalled` |
| Is the app told that it was started at login? The sign that is known is `keyAELaunchedAsLogInItem` in the Apple event that opens the app. | `Boot.started`. Without a sign it is left out, and nothing guesses from the time or the parent process |
| Is a window that opens at login in front of others? | Whether the host has to do anything about it |
| What becomes of the entry when the app is moved, or replaced by a build with another ad hoc signature? | What the manual promises. Until then it promises nothing |

A translocated app is not in the trial. Apple's Technical Note TN2206 says that macOS runs it from a read-only place.

## API

`LoginItem`, with `Grants.login_item`:

```roc
## `NeedsApproval`: macOS starts the app only once the person has allowed it in System Settings.
State : [Off, On, NeedsApproval]

state : () -> Engine.Ask(State, [NotGranted, NoBundle, Refused])
enable : () -> Engine.Ask(State, [NotGranted, NoBundle, NotInstalled, Unavailable, Refused])
disable : () -> Engine.Ask(State, [NotGranted, NoBundle, Unavailable, Refused])
open_settings : () -> Engine.Ask({}, [NotGranted, NoBundle, Unavailable, Refused])
```

- `enable` and `disable` answer what macOS says afterwards, not what was asked. They run in the order asked, and go on when the view that asked is removed. `state` can be cancelled.
- `Unavailable`: macOS did not do it. After `enable`, `notFound` is this too.
- `NoBundle`: the program runs outside a bundle, as with `dev`.
- `NotInstalled`: the app runs from a read-only volume, such as a disk image or a translocated copy, or from `dev --bundle`. The remedy for the person is one sentence: move the app to Applications and open it there. An app elsewhere on the disk is not refused.
- `Boot` gets `started : [Normally, AtLogin] ?? Normally`, a section of the platform's own that only a launch has. An app without a window in front starts with `visibility: Hidden` then, so nothing flashes. A link or a notification that starts the app is `Normally`, and so is a reload in `dev`.

macOS owns the state, and the person can change it outside the app. So an app keeps no copy as a setting. It reads at mount and in the window's `on_activate`, which is when the person comes back from System Settings. Nothing polls. While the window is hidden the state of a menu can be old, so an item asks for what its title says, `enable` or `disable`, and never for the other one.

## Host

- A serial queue off the main thread makes the calls to `SMAppService.mainApp`, in order. Requests that were cancelled or reloaded get no answer.
- `dev --bundle` is `Settings.current.development` in a bundle. It needs no new key. Its builds each have another signature, so each could leave an entry on the author's Mac, and `dev` says so in a sentence. `run` and `build` are signed ad hoc as well, and the manual says that their entries can pile up too.
- At a start at login the host does not call `NSApp.activate()`. A click on the Dock icon gives `Reopened`.
- `ServiceManagement` is a new library in `host/interfaces.json`. Each symbol that the build's audit names cites its page of Apple's documentation. `SMAppService` is there since macOS 13, so it needs no weak link.
- `Settings` chooses the live or the simulated registration, as for the clipboard. A spec and a host test always get the simulated one, so no check can register anything.

## Tests

- **Spec steps:** `(login-item on)`, `off` and `needs-approval` for what the person does in System Settings, `(fail-login-item)`, `(expect-login-item …)`, and `(started-at-login)` in the setup.
- **Specs:** on, off and needs approval. A change in System Settings while the app runs. A failure of each of the two changes. `NoBundle` and `NotInstalled`. A start at login with the window hidden from the first moment, which `(reopen)` and the status item bring back.
- **Host tests:** the order of the calls, a cancel and a reload while one runs.

The calls are plain first in, first out, so there is no Quint model and no roc-star family.

## Example and manual

None of the examples has a reason to open at login: macOS shows the reminders of To-Do also when it isn't running, and a stopwatch starts nothing by itself. The fixture is `tests/apps/windows`, which has a status item and can start with its window hidden. `Repo.fixture_only` gives this reason.

- `docs/desktop.adoc`, "Open at login", includes the fixture's source: call `enable` only when the person asks for it, offer `open_settings` for `NeedsApproval`, and try it with a packaged app.
- `docs/services.adoc`, `docs/grants.adoc`, `docs/specs.adoc`, `docs/wire-numbers.adoc`, and the sandbox table in `docs/security.adoc`, *not checked*.

## Performance

Nothing here grows with the user's data: one app has one state. A request is one turn to ask and one for the answer, and nothing runs while idle. The spec that changes the state twice holds the number of turns.

## Acceptance

- [ ] The trial's answers are in the manual or in the commit text, and the design above agrees with them.
- [ ] The specs and host tests above pass, and no check registers anything on the Mac that runs it.
- [ ] A person has turned it on and off once with a packaged app.
