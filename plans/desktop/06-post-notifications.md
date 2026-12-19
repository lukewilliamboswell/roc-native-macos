---
title: Post notifications with the user's permission
area: desktop
kind: feature
size: L
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Add Grants and refuse services an app did not declare", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate", "Record the platform's wire numbers in one chapter of the manual", "Validate logs of real host runs against the Quint models"]
needs_roc_signals_release: no
touches: [platform/Notifications.roc, platform/main.roc, host/Notifications.swift, host/App.swift, host/Simulated.swift, host/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/specs.adoc, docs/architecture-build.adoc, docs/wire-numbers.adoc, docs/architecture.adoc, models/notifications.qnt, host/tests/, tests/star/notifications/, examples/stopwatch, docs/desktop.adoc, docs/index.adoc]
---

An app can ask the user's permission to notify them, post a notification to Notification Center, replace it, and take it down again. Today the platform has no notification module (`platform/main.roc:25`) and the host links no notification framework (`host/interfaces.json` lists AppKit, Foundation, CoreGraphics, Metal, QuartzCore, AVFAudio, Accelerate, CoreAudio and AudioToolbox).

Clicks and action buttons are the next issue, "Deliver notification clicks and action buttons to the app". This one ends at a notification the user can see.

## Proposed API

```roc
## Notification Center. Requires `Grants.notifications`.
Notifications := [].{

	## Whether the user lets this app notify them. `NotAsked` means the
	## system's prompt has never been shown for it.
	Permission : [NotAsked, Allowed, Denied]

	## Whether the system's notification sound plays.
	Sound : [DefaultSound, Silent]

	## A notification. `tag` names it: sending the same tag again
	## replaces the one on screen, and an empty tag gets a fresh name.
	## `group` stacks related notifications together. `payload` comes
	## back with a click.
	Props := {
		title : Str,
		subtitle : Str ?? "",
		body : Str ?? "",
		tag : Str ?? "",
		group : Str ?? "",
		payload : Str ?? "",
		sound : Sound ?? DefaultSound,
	}

	## The part of a notification a check refused.
	Field : [Title, Subtitle, Body, Tag, Group, Payload]

	## - `PermissionNotAsked`: call `request_permission` first.
	## - `PermissionDenied`: the user said no, or turned it off later.
	## - `NoBundle`: the program is not running from an `.app`, which
	##   Notification Center needs to know whose notification it is.
	## - `InvalidContent(field)`: that field is over its bound or holds
	##   a character its rule forbids.
	SendError : [NotGranted, PermissionNotAsked, PermissionDenied, NoBundle, InvalidContent(Field), Failed, Refused]

	## Show the system's prompt the first time, and answer what the user
	## chose. Later calls answer the stored choice without a prompt.
	request_permission : () -> Engine.Ask([Allowed, Denied], [NotGranted, NoBundle, Failed, Refused])

	## What the user's choice is now, without a prompt.
	read_permission : () -> Engine.Ask(Permission, [NotGranted, NoBundle, Refused])

	send : Props -> Engine.Ask({}, SendError)

	## Take down the notification with this tag.
	dismiss : Str -> Engine.Ask({}, [NotGranted, NoBundle, InvalidContent(Field), Refused])

	## Take down every notification of this group.
	dismiss_group : Str -> Engine.Ask({}, [NotGranted, NoBundle, InvalidContent(Field), Refused])

	## Take down every notification this app has posted.
	dismiss_all : () -> Engine.Ask({}, [NotGranted, NoBundle, Refused])
}
```

```roc
Engine.on_post(
	cells.reminders_switched_on.signal(),
	|_| [Notifications.request_permission()],
	Engine.react(|_, result| match result {
		Ok(Allowed) => [cells.reminders.set(On)]
		Ok(Denied) | Err(_) => [cells.reminders.set(Off)]
	}),
)
```

The module keeps Windows' name and its `send`, `dismiss` and `dismiss_group`. The differences follow macOS.

Permission is explicit. Windows shows a toast without asking; macOS shows nothing until the user has agreed, and prompts once. So there is `request_permission`, and `send` never prompts: Apple's guidance is to ask when the user can see why, and a prompt raised by a background reminder is the opposite. Windows' `status`, with its five Windows policy states, becomes `read_permission` with three.

There is no `app_id`. The bundle identifier from `macos.json` is the identity, so `Grants.notifications` takes no argument.

`tag` alone names a notification, because macOS replaces by request identifier; Windows needs `tag` and `group` together. `dismiss` therefore takes a tag.

Windows' `attribution`, `suppress_popup`, `expiration` and `app_logo` are dropped: Notification Center has no attribution line and no expiry, and it always shows the app's icon. `scenario` and `hero_image` are left for a later issue; their nearest macOS forms are the interruption level and an attachment. `subtitle` is added, which macOS has.

The text bounds are Windows': `title` and `subtitle` 256 bytes, `body` and `payload` 1,024, `tag` and `group` 64 bytes of `[A-Za-z0-9._-]`. Roc checks them before the request is built.

## Host work

A new `host/Notifications.swift` reaches Notification Center through a protocol, `NotificationCentre`, with two implementations: one over `UNUserNotificationCenter.current()` and the simulated one a spec uses. The bookkeeping of open requests sits above the protocol, so a host test drives it with the simulated centre.

The center is touched only when the main bundle has an identifier and its path ends in `.app`, the test `AppDelegate.reloads` already makes (`host/App.swift:91`). Otherwise every request answers `NoBundle`. A bare program has no bundle identifier for the center to file notifications under, and `roc macos.roc dev` runs one.

`request_permission` calls `requestAuthorization(options: [.alert, .sound])`. `read_permission` calls `getNotificationSettings` and maps `notDetermined` to `NotAsked`, `denied` to `Denied`, and `authorized` and `provisional` to `Allowed`. `send` reads the settings first, so it can answer `PermissionNotAsked` or `PermissionDenied`, then builds a `UNMutableNotificationContent` (`title`, `subtitle`, `body`, `threadIdentifier` from `group`, `userInfo` holding `payload`, `sound`) and adds a `UNNotificationRequest` with the tag as its identifier and no trigger, which delivers at once. `dismiss` calls `removeDeliveredNotifications(withIdentifiers:)`. `dismiss_group` reads `getDeliveredNotifications`, keeps those whose thread identifier matches, and removes them. `dismiss_all` calls `removeAllDeliveredNotifications`.

The requests are service requests in Windows' notification range: kinds 208 to 212 and answer tags 240 to 244, with `read_permission` on Windows' status kind 212 and one new kind for `request_permission`, all recorded in the allocations chapter.

Apple documents that the center's completion handlers may run on a background thread. Each handler copies what it needs into plain Swift values, hops with `DispatchQueue.main.async`, and answers through `Host.send`. Nothing Roc owns leaves the main thread.

The host sets the center's delegate in `applicationWillFinishLaunching`, before launch finishes as Apple requires, and implements `userNotificationCenter(_:willPresent:withCompletionHandler:)` to answer `[.banner, .list, .sound]`. That method decides how a notification is presented while the app is frontmost, and a banner then matches what a Windows toast does.

UserNotifications joins `host/interfaces.json` as a library, in the form the catalog's other frameworks take: its install name, with Apple's documentation page for the framework (https://developer.apple.com/documentation/usernotifications) as the evidence. Its symbols are the classes `UNUserNotificationCenter`, `UNMutableNotificationContent`, `UNNotificationRequest` and `UNNotificationSound`, each with its own documentation page as evidence.

The bundle declares nothing new: local notifications need no `Info.plist` key and no entitlement under the hardened runtime. The user is asked once, by the system's prompt, and can change the answer in System Settings at any time.

## Modelling

Quint: `models/notifications.qnt` covers open requests against the centre's callbacks and the app's lifetime. The Windows model `roc-native-windows/models/toast_timers.qnt` is precedent for the file's form only: it models the timers of the toast cards the Fluent dashboard draws in its window, and macOS draws and times its own notifications.

- State: `asks`, each open request with what it waits for (the settings, the user's answer, the centre); `inFlight`, the callbacks posted on the centre's thread and not yet run on the main thread; `posted`, tag to notification; `generation`, the engine's; `answers`, each with the ask and generation it went to.
- Actions, with the host's names: `requestPermission(ask)`, `authorizationPosted(ask, granted)`, `authorizationArrives(ask)`, `send(ask, tag)`, `settingsPosted(ask, status)`, `settingsArrive(ask)`, `addPosted(ask, accepted)`, `addCompletes(ask)`, `dismiss(tag)`, `cancel(ask)`, `reload` and `quit`. What the user chose and what the system holds reach the model only as the arguments of the posted actions.
- Invariants: each ask is answered at most once; no answer reaches a cancelled ask or an engine a reload replaced; an ask's answer is the value its own callback posted; `send` never calls for authorization; `send` answers `Ok` only when the settings it read said allowed and the centre took the request; one tag has at most one posted notification.
- Witness runs: `twoAsksOnePromptTest`; `replaceByTagTest`; `deniedAfterReadTest`, the settings say allowed and the centre then refuses the add; `quitWithAddInFlightTest`, the notification is posted and its late callback is dropped; `reloadWhilePromptUpTest`.

`host/tests/NotificationsModelTests.swift` replays traces the model generates, restates the witness runs as cases of the same name, and runs a seeded walk, over the simulated centre.

The centre calls its completion handlers on a thread of its own, so the model is also validated from real runs, as "Validate logs of real host runs against the Quint models" sets out.

- The host records `requestPermission`, `send`, `dismiss`, `cancel`, `reload`, `quit` and the three arriving actions on the main thread, and the three posted actions on the centre's callback thread, each before the hop.
- Every callback is split in two: `settingsPosted` and `settingsArrive`, `authorizationPosted` and `authorizationArrives`, `addPosted` and `addCompletes`. No thread here must never wait, so nothing is handed off through a ring.
- The model takes its bounds, the open asks and the posted tags, as constants and defines `restore` and `matches`. Tags are recorded as small integers.
- Captures come from the specs of Stopwatch (`examples/stopwatch`) that notify, and from the host test's threaded cases. The simulated centre calls back on a serial queue of its own, as the real one calls back off the main thread, so a spec's capture holds real crossings.

roc-star: a new family, `tests/star/notifications/`, over the staged `Notifications` module.

`correctness.roc` holds these properties:

- `Props` within every bound encode to bytes that a decoder in the suite reads back to the same fields.
- With one field over its bound or holding a forbidden character, `send` answers `InvalidContent` naming that field and builds no request. With two bad fields it names the first in the order `Field` lists them.
- An empty `tag` is accepted, and a `tag` or `group` is accepted exactly when it is 1 to 64 bytes of `[A-Za-z0-9._-]`.
- Each answer decoder answers a tag for any bytes.

`perf.roc`: validation and encoding together are `Linear` in the body's bytes, over 64, 128, 256, 512 and 1,024 bytes.

Stopwatch's `logic/` package, which "Polish stopwatch into a stopwatch and a timer" adds, gains the function that turns a finished countdown into a notification's `Props`. `examples/stopwatch/tests/star/correctness.roc` gains: for any timer name a user can type, the props pass every `Notifications` bound, and the same countdown always gives the same `tag`, so a repeated timer replaces its own notification. It adds no workload.

## Tests

A spec has no Notification Center. The host uses the simulated centre: a permission state that starts at `NotAsked`, and the list of posted notifications.

- `(notification-permission allowed)` in setup or as a step sets the state; `denied` and `not-asked` likewise.
- `(answer-permission allow)` or `(answer-permission deny)` stages the user's answer to the next `request_permission`. With none staged, the request stays pending, as it would while the prompt is up.
- `(expect-notification "tag" :title "…" :body "…")` holds when a posted notification has that tag and those fields.
- `(expect-notification-count N)` counts the posted ones.

A spec covers a send before asking, asking and being allowed, a send, a replacement by tag, each dismissal, and a denial. `expect`s in `Notifications.roc` cover the encoding, every bound and every answer.

## Documentation

`docs/desktop.adoc` is the "Work with the desktop" how-to chapter this area adds. The first of its issues to land creates it and includes it in `docs/index.adoc` at its row in the chapter map.

- `docs/desktop.adoc`, "Notify the user" (how-to): ask for permission at a moment the user can see why, send, and handle a denial, with Stopwatch's timer as the code. It walks through starting a short timer, answering the prompt, switching to another app and seeing the notification, then turning notifications off in System Settings and seeing the app's note. It says to develop with `roc macos.roc dev --bundle`, because a bare program answers `NoBundle`.
- `platform/Notifications.roc`, doc comments (reference): that nothing shows until the user has agreed and that `send` never prompts; that the user can change the answer at any time, so `PermissionDenied` can follow an earlier `Ok`; that a notification is delivered at once, with no scheduling; that `tag` replaces and `group` stacks; and the bounds of each field.
- `docs/specs.adoc`, "Steps", "Expectations" and "Setup" (reference): the four lines.
- `docs/architecture.adoc`, "Effects and threads" (explanation): the delegate set before launch finishes, the `NotificationCentre` protocol, and a Mermaid sequence diagram of one `send`: the turn, the settings callback on the centre's thread, the hop, the add, its callback and the answer.
- `docs/architecture-build.adoc`, "Linker inputs: no Apple SDK files" (explanation): UserNotifications joins the list of libraries.
- `docs/wire-numbers.adoc`, "Service kinds" and "Service answer tags" (reference): the notification range.

Release notes: "New module `Notifications`: ask the user's permission and post notifications, behind `Grants.notifications`."

## Examples

Stopwatch (`examples/stopwatch`) carries it. "Polish stopwatch into a stopwatch and a timer" builds the Timer tab and its `Countdown`; this issue adds only what happens at zero when the user is elsewhere: Notification Center shows "Timer done" with the timer's name. The first Start asks for permission, with a line under the button that says why, and a denied permission shows as a note with the timer still working in the window.

A reader learns from the code where to ask (on the user's first Start, never at launch), how a denial is kept as state the view shows, and how a stable `tag` makes a repeated timer replace its notification. Comments mark each of the three. Stopwatch's `README.md` gains one line that links to the how-to.

## Open questions

- Whether an ad hoc signed bundle may post. `package` seals a bundle ad hoc when there is no Developer ID (`cli/Sign.roc:5-10`), and Apple's documentation states no signing requirement. The first task of this issue is to try all three: unsigned, ad hoc and Developer ID. If one cannot post, the host answers a named error for it and the manual says so.
- Whether `send` should prompt on first use. I recommend not: an explicit `request_permission` keeps the prompt where the app chose to put it.
- Whether `request_permission` should also ask for the Dock badge. I recommend leaving the badge to a later issue that also adds a way to set it.

## References

- Windows: `platform/Notifications.roc`, `host/src/notifications.rs`, `host/crates/host-desktop/src/toast_xml.rs`, `platform/Grants.roc` (`notifications`), `docs/guide-desktop-integration.adoc` ("Windows Action Center notifications").
- https://developer.apple.com/documentation/usernotifications/unusernotificationcenter
- https://developer.apple.com/documentation/usernotifications/asking-permission-to-use-notifications
- https://developer.apple.com/documentation/usernotifications/unusernotificationcenter/requestauthorization(options:completionhandler:)
- https://developer.apple.com/documentation/usernotifications/unnotificationrequest/init(identifier:content:trigger:) for replacement by identifier.
- https://developer.apple.com/documentation/usernotifications/unusernotificationcenterdelegate
