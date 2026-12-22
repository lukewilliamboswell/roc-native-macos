---
title: Post notifications with the user's permission
area: desktop
kind: feature
size: L
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Add Grants and refuse services an app did not declare", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate", "Record the platform's wire numbers in one chapter of the manual", "Validate logs of real host runs against the Quint models"]
needs_roc_signals_release: no
touches: [platform/Notifications.roc, platform/Grants.roc, platform/GrantHost.roc, platform/main.roc, host/app/App.swift, host/app/Grants.swift, host/effects/Notifications.swift, host/effects/Effects.swift, host/driver/Simulated.swift, host/driver/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/services.adoc, docs/ui.adoc, docs/specs.adoc, docs/architecture-build.adoc, docs/wire-numbers.adoc, docs/architecture-services.adoc, docs/grants.adoc, docs/desktop.adoc, docs/index.adoc, docs/search-config.tsv, models/notifications.qnt, host/tests/NotificationsModelTests.swift, tests/star/notifications/, examples/stopwatch]
---

An app can request the user's permission to notify them, post a notification to Notification Center, replace it by tag, and dismiss it. Today the platform has no notification module (`platform/main.roc`) and the host links no notification framework (`host/interfaces.json`).

Clicks and action buttons land in "Deliver notification clicks and action buttons to the app". This issue ends at a visible notification.

## Proposed API

```roc
## Notification Center. Requires `Grants.notifications`.
Notifications := [].{

	## Whether the user lets this app notify them. `NotAsked` means the
	## system's prompt has never been shown.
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

	## The part of a notification or dismissal a check refused.
	Field : [Title, Subtitle, Body, Tag, Group, Payload]

	## - `PermissionNotAsked`: call `request_permission` first.
	## - `PermissionDenied`: the user declined, or turned it off later.
	## - `NoBundle`: the program is not running from an `.app` bundle
	##   with a `CFBundleIdentifier`.
	## - `InvalidContent(field)`: that field is empty when required, over
	##   its byte bound, or holds a forbidden character.
	SendError : [NotGranted, PermissionNotAsked, PermissionDenied, NoBundle, InvalidContent(Field), Failed, Refused]

	## Show the system's prompt the first time, and answer what the user
	## chose. Later calls answer the stored choice without prompting.
	request_permission : () -> Engine.Ask([Allowed, Denied], [NotGranted, NoBundle, Failed, Refused])

	## Read the user's current choice without prompting.
	read_permission : () -> Engine.Ask(Permission, [NotGranted, NoBundle, Refused])

	## Post (or replace by `tag`) a notification immediately.
	send : Props -> Engine.Ask({}, SendError)

	## Take down the notification with this non-empty `tag`.
	dismiss : Str -> Engine.Ask({}, [NotGranted, NoBundle, InvalidContent(Field), Refused])

	## Take down every notification of this non-empty `group`.
	dismiss_group : Str -> Engine.Ask({}, [NotGranted, NoBundle, InvalidContent(Field), Refused])

	## Take down every notification this app has posted.
	dismiss_all : () -> Engine.Ask({}, [NotGranted, NoBundle, Refused])
}
```

In `platform/Grants.roc`:

```roc
	## Allow requesting notification permission and posting/dismissing local notifications.
	notifications : Grant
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

Field validation runs in pure Roc before any request crosses the wire, checking in fixed order `[Title, Subtitle, Body, Tag, Group, Payload]` so multiple invalid fields deterministically report the first:

- `title`: 1 to 256 UTF-8 bytes (cannot be empty), rejecting NUL (`0x00`) and control bytes (`< 0x20` or `0x7F`).
- `subtitle`: 0 to 256 UTF-8 bytes, no NUL `0x00`.
- `body` and `payload`: 0 to 1,024 UTF-8 bytes each, no NUL `0x00`.
- `tag` and `group`: 0 to 64 bytes in `Props`; if non-empty, every byte must match `[A-Za-z0-9._-]`. In `dismiss(tag)` and `dismiss_group(group)`, an empty string is refused as `InvalidContent(Tag)` / `InvalidContent(Group)` so `dismiss("")` never silently matches nothing.

`Notifications` drops Windows' `app_id` (bundle identifier comes from `macos.json`), `attribution`, `suppress_popup`, `expiration`, `app_logo`, `scenario`, and `hero_image`, adds `subtitle`, and requires explicit `request_permission` before `send` so an app never triggers an unprompted permission alert.

## Host work

`NotificationsService` (`host/effects/Notifications.swift`, `@MainActor`) accesses Notification Center through a protocol `NotificationCentre` with two implementations: `LiveNotificationCentre` wrapping `UNUserNotificationCenter.current()`, and `SimulatedNotificationCentre` for specs and model tests. `ServiceTable` gates all requests with `Authority.grant(.notifications, denied: .answer([253]))`.

**Bundle guard (`NoBundle`)**: Calling `UNUserNotificationCenter.current()` from an unbundled binary without a `CFBundleIdentifier` throws an Objective-C `NSInternalInconsistencyException` and aborts. Both `AppDelegate.applicationWillFinishLaunching` (when setting the center's delegate) and every `NotificationsService` method check `Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil` **before** touching `UNUserNotificationCenter.current()`. Bare runs (`macos.roc dev`) and unit tests without a bundle answer `NoBundle` cleanly instead of crashing.

On bundled runs:

- `request_permission` calls `requestAuthorization(options: [.alert, .sound])` and maps errors (such as an unsigned bundle rejected by macOS) to `Failed` rather than crashing.
- `read_permission` calls `getNotificationSettings` and maps `.notDetermined` -> `NotAsked`, `.denied` -> `Denied`, `.authorized` / `.provisional` -> `Allowed`.
- `send` reads `getNotificationSettings` first (`PermissionNotAsked` or `PermissionDenied` if not allowed), constructs `UNMutableNotificationContent` (`title`, `subtitle`, `body`, `threadIdentifier` from `group`, `userInfo: ["payload": payload]`, `.default` or `nil` sound), assigns `tag` (or a generated UUID if empty) as the `UNNotificationRequest` identifier with `trigger: nil`, and calls `add(_:withCompletionHandler:)`.
- `dismiss` calls `removeDeliveredNotifications(withIdentifiers: [tag])`.
- `dismiss_group` reads `getDeliveredNotifications`, filters by `request.content.threadIdentifier == group`, and removes matching identifiers.
- `dismiss_all` calls `removeAllDeliveredNotifications()`.

The six `SERVICE_FX` (`32`) kinds and `Host.answer` tags (`terminal = 1`):

| Function | `kind` (`UInt16`) | Body | Answer tags |
|---|---|---|---|
| `send` | `208` | `title:str subtitle:str body:str tag:str group:str payload:str sound:u8` | `240` `Ok`, `241` `Error(u8)` |
| `dismiss` | `209` | `tag:str` | `240` `Ok`, `241` `Error(u8)` |
| `dismiss_group` | `210` | `group:str` | `240` `Ok`, `241` `Error(u8)` |
| `read_permission` | `212` | empty | `244` `Permission(u8)`, `241` `Error(u8)` |
| `request_permission` | `213` | empty | `244` `Permission(u8)`, `241` `Error(u8)` |
| `dismiss_all` | `214` | empty | `240` `Ok`, `241` `Error(u8)` |

(`kind` `211` and answer tags `242`, `243` are reserved for `Notifications.events` in the follow-up plan.) Error `u8` codes on tag `241`: `1` `PermissionNotAsked`, `2` `PermissionDenied`, `3` `NoBundle`, `4` `Failed`.

`UNUserNotificationCenter` completion handlers run on arbitrary background queues. Every handler copies plain Swift values, hops via `Task { @MainActor in ... }` (`DispatchQueue.main.async`), re-checks `Requests` generation / `asks[id]` (dropping if cancelled, torn down, or reloaded), and answers via `Host.answer`.

`AppDelegate.applicationWillFinishLaunching` sets a dedicated `nonisolated final class NotificationCenterDelegate: NSObject, UNUserNotificationCenterDelegate, Sendable` helper on `UNUserNotificationCenter.current()` when bundled, before `applicationDidFinishLaunching` finishes. Putting `UNUserNotificationCenterDelegate` on a `nonisolated` `Sendable` helper (rather than directly on `@MainActor AppDelegate`, or else marking `willPresent` explicitly `nonisolated`) is required under Swift 6 because `UserNotifications` invokes delegate callbacks on a background XPC queue and Swift 6's actor-isolation assertion crashes with `exit 133` if the method is `@MainActor`-isolated. Its `nonisolated func userNotificationCenter(_:willPresent:withCompletionHandler:)` passes `[.banner, .list, .sound]` directly so notifications show while the app is frontmost, and any callback forwarding data to `@MainActor` extracts plain `Sendable` strings before hopping via `Task { @MainActor in ... }`.

`UserNotifications` joins `host/interfaces.json` with install name `/System/Library/Frameworks/UserNotifications.framework/Versions/A/UserNotifications` (evidence: `https://developer.apple.com/documentation/usernotifications`) and classes `UNUserNotificationCenter`, `UNMutableNotificationContent`, `UNNotificationRequest`, `UNNotificationSound` (plus any ObjC/protocol symbols reported by the `nm -u` build audit, each citing its `developer.apple.com` page per `host/PROVENANCE.md`). No `Info.plist` key or entitlement is needed for local notifications.

## Modelling

Quint: `models/notifications.qnt` covers open requests against asynchronous `NotificationCentre` callbacks and app lifecycle.

- State: `asks` (open requests waiting on settings, authorization, or add), `inFlight` (callbacks posted on centre thread awaiting `@MainActor` hop), `posted` (map from `tag` to notification), `generation`, `answers`.
- Actions matching host transitions: `requestPermission(ask)`, `authorizationPosted(ask, granted)`, `authorizationArrives(ask)`, `send(ask, tag)`, `settingsPosted(ask, status)`, `settingsArrive(ask)`, `addPosted(ask, accepted)`, `addCompletes(ask)`, `dismiss(tag)`, `cancel(ask)`, `reload`, `quit`.
- Invariants: `invAtMostOneAnswerPerAsk`, `invNoAnswerAfterCancelOrReload`, `invAnswerMatchesPostedCallback`, `invSendNeverPrompts`, `invOkImpliesAllowedAndAccepted`, `invUniqueTagInPosted`.
- Witness runs: `twoAsksOnePromptTest`, `replaceByTagTest`, `deniedAfterReadTest`, `quitWithAddInFlightTest`, `reloadWhilePromptUpTest`.

`host/tests/NotificationsModelTests.swift` replays Quint-generated traces, restates the five witnesses, and runs a seeded walk over `SimulatedNotificationCentre`.

Real-run capture validation ("Validate logs of real host runs against the Quint models"):

- Main-thread transitions (`requestPermission`, `send`, `dismiss`, `cancel`, `reload`, `quit`, `authorizationArrives`, `settingsArrive`, `addCompletes`) record on `@MainActor`.
- Centre-thread transitions (`settingsPosted`, `authorizationPosted`, `addPosted`) record on the callback thread before hopping. Every callback crossing is split into `Posted` / `Arrives`.
- Constants (`maxAsks`, `maxPosted`) are emitted in `Observe.snapshot`, `restore` and `matches` are defined in `models/notifications.qnt`, and tags map to small integers. Captures come from Stopwatch specs and threaded host tests (the simulated centre executes callbacks on a dedicated serial queue to mirror real thread crossings).

roc-star: new family `tests/star/notifications/` over `Notifications`.

`correctness.roc` checks:

- Valid `Props` round-trip through wire encode/decode verbatim.
- Any out-of-bounds or invalid-character field returns `InvalidContent(field)` locally without building a request; two invalid fields always return the first in `[Title, Subtitle, Body, Tag, Group, Payload]`.
- `tag` and `group` in `send` accept `""` or `1..64` bytes of `[A-Za-z0-9._-]`; `dismiss` and `dismiss_group` reject `""`.
- All answer decoders are total over arbitrary bytes.

`perf.roc` checks `max_growth: Linear` in `body` byte length (64 to 1,024 bytes).

Stopwatch's `logic/` module adds pure `Countdown` -> `Notifications.Props` formatting, and `examples/stopwatch/tests/star/correctness.roc` verifies that arbitrary user-entered timer names always produce valid `Props` with a deterministic `tag` (so repeated timers replace their prior notification).

## Tests

Specs use `SimulatedNotificationCentre` starting at `NotAsked`:

- `(notification-permission allowed)` / `denied` / `not-asked` in setup or steps set system state;
- `(answer-permission allow)` / `deny` stages the next prompt response (without a staged answer, `request_permission` stays pending);
- `(expect-notification "tag" :title "..." :body "...")` and `(expect-notification-count N)` assert delivered notifications.

Specs in Stopwatch cover send-before-ask (`PermissionNotAsked`), prompt -> allow -> send, replace by tag, `dismiss` / `dismiss_group` / `dismiss_all`, `PermissionDenied`, `NotGranted`, and `NoBundle` under unbundled test runs. `expect`s in `platform/Notifications.roc` check every validation rule and wire codec.

## Documentation

- `docs/desktop.adoc`, "Notify the user" (how-to): request permission on explicit user action, post a notification, handle denial gracefully (Stopwatch timer), and develop with `macos.roc dev --bundle` so `NoBundle` does not trigger.
- `docs/services.adoc`, "Notifications" (reference), and `platform/Notifications.roc` doc comments: document permission lifecycle, explicit `request_permission`, immediate delivery, tag replacement, group stacking, `NoBundle`, and every field bound.
- `docs/grants.adoc`: add `Grants.notifications`.
- `docs/specs.adoc`: document the four notification setup/step/expectation forms.
- `docs/architecture-services.adoc` ("Notifications"): delegate setup before launch finishes, dedicated `nonisolated` `Sendable` `NotificationCenterDelegate` (avoiding Swift 6 XPC-queue `@MainActor` traps), bundle guard, `NotificationCentre` protocol, and Mermaid sequence diagram of `send`.
- `docs/architecture-build.adoc`: add `UserNotifications` to the catalog library list.
- `docs/wire-numbers.adoc`: record `SERVICE_FX` `208..210`, `212..214`, and answer tags `240`, `241`, `244`.
- `docs/search-config.tsv`: add `Notifications` entries.

Release notes: "New module `Notifications`: request permission and post or dismiss local notifications behind `Grants.notifications`."

## Examples

Stopwatch (`examples/stopwatch`) requests notification permission on the user's first Start in the Timer tab (never at launch), displays a quiet note when denied while keeping the timer working in the window, and posts a tagged "Timer done" notification when reaching zero. Comments mark the permission site, denial state, and deterministic replacement `tag`. Stopwatch's `README.md` adds a link to the how-to.

## Decisions

- **Support ad-hoc and Developer ID `.app` bundles; map unsigned errors to `Failed`**: `UNUserNotificationCenter` requires a `.app` bundle with `CFBundleIdentifier` (`NoBundle` otherwise). Both ad-hoc (written by `macos.roc build`/`package` when `codesign` is available) and Developer ID bundles can post locally on macOS 15+, while any OS authorization/delivery failure returns `Failed` instead of crashing.
- **Host `UNUserNotificationCenterDelegate` on a dedicated `nonisolated` `Sendable` helper**: `UserNotifications` invokes `willPresent` and `didReceive` on a background XPC queue, where `@MainActor`-isolated delegate methods crash with `exit 133` under Swift 6. Isolating the delegate in a `nonisolated` `Sendable` helper that extracts plain `Sendable` strings before hopping via `Task { @MainActor in ... }` keeps Swift 6 strict concurrency sound.
- **Require explicit `request_permission` rather than auto-prompting on `send`**: Keeping permission prompts separate lets the app ask only when the user takes a clear notification-related action.
- **Leave Dock badge authorization out of `request_permission`**: Requesting `.alert` and `.sound` alone avoids asking for unused Dock badge privileges.

## Performance

- **What can grow:** Notifications sent a second, notifications delivered and not yet dismissed, and the length of each field. A send must not depend on how many are delivered.
- **Record:** Stopwatch's notification specs, and a scenario in `bench/app` that sends and dismisses 1, 32 and 256 notifications.
- **Expected cost:** 1 turn to ask and 1 to answer for each request, 1 settings read for each `send`, and no polling: permission is read only when asked. A countdown posts once, at zero. `dismiss_group` reads the delivered list once. A field refused in Roc makes no effect.
- **Look for:** `Props` built or `send` called on every timer tick, one removal call for each notification of a group, and a permission read before every frame or render.
- **Queries:** `turns`, `effects` and `allocations`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Notifications.roc` and `platform/Grants.roc` expose `Permission`, `Sound`, `Props`, `Field`, `SendError`, `request_permission`, `read_permission`, `send`, `dismiss`, `dismiss_group`, `dismiss_all`, and `Grants.notifications`, validating all field lengths/characters locally before sending `SERVICE_FX` `208..210`, `212..214`.
- [ ] `host/effects/Notifications.swift` and `host/app/App.swift` guard `UNUserNotificationCenter.current()` with a `.app` + `CFBundleIdentifier` check (`NoBundle` otherwise), attach a dedicated `nonisolated` `Sendable` `UNUserNotificationCenterDelegate` helper (extracting plain `Sendable` strings before any `Task { @MainActor in ... }` hop so Swift 6 never traps with `exit 133` on the XPC callback queue), register `Authority.grant(.notifications, denied: .answer([253]))`, hop async callbacks safely to `@MainActor` with `Requests` cancellation checks, and answer via `Host.answer` tags `240`, `241`, `244`.
- [ ] `host/interfaces.json` adds `UserNotifications` and its classes with Apple doc provenance; `blueprint run build -- host --reproduce` passes.
- [ ] `models/notifications.qnt` (all 6 invariants, 5 witnesses, `restore`/`matches`), `host/tests/NotificationsModelTests.swift`, and capture validation on Stopwatch specs pass in plain, ASan, and TSan runs.
- [ ] `tests/star/notifications/{correctness,perf}.roc` (`max_growth: Linear`), `examples/stopwatch/tests/star/correctness.roc`, and Stopwatch notification specs pass.
- [ ] `docs/desktop.adoc`, `docs/services.adoc`, `docs/grants.adoc`, `docs/specs.adoc`, `docs/architecture-services.adoc`, `docs/architecture-build.adoc`, `docs/wire-numbers.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `roc-native-windows/platform/Notifications.roc`, `roc-native-windows/host/src/notifications.rs`, `roc-native-windows/platform/Grants.roc` (`notifications`).
- https://developer.apple.com/documentation/usernotifications/unusernotificationcenter
- https://developer.apple.com/documentation/usernotifications/asking-permission-to-use-notifications
- https://developer.apple.com/documentation/usernotifications/unusernotificationcenter/requestauthorization(options:completionhandler:)
- https://developer.apple.com/documentation/usernotifications/unnotificationrequest/init(identifier:content:trigger:)
- https://developer.apple.com/documentation/usernotifications/unusernotificationcenterdelegate
