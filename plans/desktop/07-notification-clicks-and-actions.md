---
title: Deliver notification clicks and action buttons to the app
area: desktop
kind: feature
size: M
depends_on: ["Post notifications with the user's permission", "Deliver the URLs and files macOS asks an app to open"]
needs_roc_signals_release: no
touches: [platform/Notifications.roc, host/effects/Notifications.swift, host/app/App.swift, host/driver/Simulated.swift, host/driver/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/services.adoc, docs/ui.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/architecture-services.adoc, docs/desktop.adoc, docs/search-config.tsv, models/notifications.qnt, models/pending_events.qnt, host/tests/NotificationsModelTests.swift, tests/star/notifications/, examples/stopwatch]
---

A notification can carry up to five action buttons, and the app learns when the user clicks a button, clicks the notification body, or closes the notification, including when that click launches the app. Today `Notifications` only posts notifications and sets presentation options (`willPresent`) with no click or action delivery.

## Proposed API

Added to `Notifications`.

```roc
	## Whether clicking the button brings the app forward or keeps it in
	## the background.
	Activation : [Foreground, Background]

	## Visual prominence for an action button.
	Emphasis : [Standard, Destructive]

	## A button on a notification. `id` (1 to 64 bytes of `[A-Za-z0-9._-]`)
	## returns in `Event.Activated` when clicked. `label` is 1 to 128
	## UTF-8 bytes without NUL.
	Action := {
		id : Str,
		label : Str,
		activation : Activation ?? Foreground,
		emphasis : Emphasis ?? Standard,
	}

	## What triggered `Activated`.
	Trigger : [Body, Button(Str)]

	## What the user did with a notification the app posted.
	##
	## - `Activated`: click on the notification body or one of its buttons,
	##   carrying the notification's `payload`.
	## - `Dismissed`: the user explicitly closed the notification. Automatic
	##   expiry or swipe-to-Notification-Center is not reported by macOS.
	Event : [
		Activated({ tag : Str, group : Str, action : Trigger, payload : Str }),
		Dismissed({ tag : Str, group : Str }),
	]

	## Deliver buffered and live notification events while the asking site
	## is mounted. Cold-launch clicks arrive first. Requires `Grants.notifications`.
	events : () -> Engine.Ask(Event, [NotGranted, NoBundle, Refused])
```

`Props` adds `actions : List(Action) ?? []`, and `Field` adds `ActionId`, `ActionLabel`, `TooManyActions`, and `DuplicateActionId`.

```roc
Engine.watch(
	Engine.const({}),
	|_| [Notifications.events()],
	Engine.react(|_, result| match result {
		Ok(Activated({ action: Button("done"), payload, .. })) => mark_done(payload)
		Ok(Activated({ action: Body, .. })) => [cells.window.set(Visible)]
		Ok(_) | Err(_) => []
	}),
)
```

`Notifications.roc` validates `actions` locally before building a request: at most 5 actions (`TooManyActions`), every `id` 1..64 bytes of `[A-Za-z0-9._-]` (`ActionId`), every `label` 1..128 UTF-8 bytes with no NUL (`ActionLabel`), and no duplicate `id` checked via `Dict` (`DuplicateActionId`). Errors follow fixed field order `[Title, Subtitle, Body, Tag, Group, Payload, TooManyActions, ActionId, ActionLabel, DuplicateActionId]`.

## Host work

In `host/effects/Notifications.swift` (all notification center calls guarded by the `.app` + `CFBundleIdentifier` bundle check from "Post notifications with the user's permission"):

When `send` has actions, the host builds a deterministic `UNNotificationCategory` identifier (SHA-256 hex digest of the canonical actions list) with `.customDismissAction` enabled and each `Action` mapped to a `UNNotificationAction` whose raw identifier is prefixed (`"btn:" + action.id`) so no user `id` can collide with `UNNotificationDefaultActionIdentifier` or `UNNotificationDismissActionIdentifier`. Options map `Foreground` -> `.foreground` and `Destructive` -> `.destructive`.

Because `setNotificationCategories` replaces all registered categories, the host reads `getNotificationCategories` once on first need (queuing concurrent action-bearing `send`s while that read is in flight), merges the new category into the in-memory set, persists the action descriptors under a bounded `UserDefaults.standard` table (at most 64 most recent categories, LRU-evicted) so buttons on notifications outliving a launch re-register in `applicationWillFinishLaunching`, calls `setNotificationCategories(union)`, and only then calls `add(_:)`.

`nonisolated func userNotificationCenter(_:didReceive:withCompletionHandler:)` lives on the dedicated `nonisolated` `Sendable` `NotificationCenterDelegate` helper (installed on bundled apps in `applicationWillFinishLaunching`, avoiding Swift 6 `exit 133` traps on UserNotifications' background XPC queue). Because Objective-C's `completionHandler: @escaping () -> Void` is non-`@Sendable` and fails to compile under Swift 6 if captured directly in a `@Sendable` closure or `Task`, wrap it in `nonisolated final class OnceCompletion: @unchecked Sendable` backed by `Synchronization.Mutex<(() -> Void)?>` whose `callOnce()` atomically takes the closure (`nil`ing the slot under the mutex) and invokes it at most once (safe because `UserNotifications` allows calling the completion handler once from any thread). Inside the `nonisolated` callback, extract plain `Sendable` strings (`tag`, `group`, `actionId`, and `userInfo["payload"] as? String ?? ""`), wrap `completionHandler` in `OnceCompletion`, and hop to `@MainActor` via `MainActorHop.post`. On `@MainActor`, `UNNotificationDefaultActionIdentifier` maps to `Body`, `UNNotificationDismissActionIdentifier` maps to `Dismissed`, and `"btn:" + id` strips the prefix into `Button(id)`.

Events queue into a `PendingEvents<NotificationEvent>` (cap 16, reused from "Deliver the URLs and files macOS asks an app to open") until `Notifications.events` (`SERVICE_FX` `kind` `211`, `Authority.grant(.notifications, denied: .answer([253]))`, `Host.answer` `terminal = 0` tags `242` `Activated` and `243` `Dismissed`) subscribes. Cold-launch clicks queued during `applicationWillFinishLaunching` drain FIFO, one `@MainActor` turn each through `TurnQueue`. `once.callOnce()` is invoked **after** the `@MainActor` delivery turn finishes (rather than before Roc runs, so background actions finish their Roc turn before macOS finishes handling the notification response), with a fallback timeout and `quit`/`teardown` flush also calling `once.callOnce()` so `completionHandler` always runs **exactly once** even if no subscriber mounts or the app exits first. `reload()`, `CANCEL`, and `teardownEffects` drop old subscription generations so late deliveries never reach the new engine.

Cold-launch window suppression for `Background` actions: when a `Background` action launches a closed app, macOS starts the process without activating it, while window creation still follows `WindowProps.visibility` ("Hide a window without closing it, and show it again"). An app whose window defaults to `Visible` will still order a window open behind the active app unless it starts with `visibility: Hidden` (for example a menu-bar app or a window whose initial visibility stays hidden until explicitly shown). This behavior is documented explicitly in `docs/services.adoc` and `docs/desktop.adoc`.

`host/interfaces.json` adds under `UserNotifications`: `UNNotificationAction`, `UNNotificationCategory`, `UNNotificationDefaultActionIdentifier`, and `UNNotificationDismissActionIdentifier` (each citing its `developer.apple.com` page).

## Modelling

Quint: extends `models/notifications.qnt` with category registration and response callbacks (`models/pending_events.qnt` already covers the queue).

- State added: `registered` (categories in the center), `known` (host in-memory union), `responses` (each click/dismissal with completion-handler call count), `running` (`Launching`, `Running`, `Quitting`).
- Actions added: `sendWithActions(ask, tag, category)`, `categoriesPosted`, `categoriesArrive`, `registerUnion(category)`, `responsePosted(tag, action)`, `responseArrives`, `launchByClick`, `quit`.
- Invariants: every request with actions has its category in `registered` before `add`; a registered category is never overwritten by a concurrent registration; every `response` calls `completionHandler()` exactly once; responses arriving after `quit` deliver zero turns; each response delivers to Roc at most once.
- Witness runs: `twoSendsDifferentActionsTest`, `launchByClickTest`, `clickWhileQuittingTest`.

`host/tests/NotificationsModelTests.swift` adds the new actions and witnesses, and capture validation records `responsePosted` (on the `nonisolated` XPC callback after extracting `Sendable` strings and before the `@MainActor` hop), `responseArrives` (finishing the `@MainActor` turn and firing the one-shot `completionHandler()`), `categoriesPosted`, and `categoriesArrive` from Stopwatch specs and threaded host tests. `models/pending_events.qnt` remains replay-only because `PendingEvents` is touched only on `@MainActor`.

roc-star: extends `tests/star/notifications/` (`correctness.roc`):

- Up to 5 valid actions round-trip in order through request encode/decode; 6 actions return `InvalidContent(TooManyActions)`; duplicate IDs return `InvalidContent(DuplicateActionId)`; invalid ID or empty/oversized label return `InvalidContent(ActionId)` / `InvalidContent(ActionLabel)`, all with zero request bytes built.
- `Event` wire decoder round-trips `Activated` and `Dismissed` preserving button `id` and `payload` byte-for-byte, and is total over arbitrary bytes.

`examples/stopwatch/tests/star/correctness.roc` checks that `Countdown` Repeat resets to the configured duration and `+1 Minute` adds 60 seconds from any state.

## Tests

Spec steps and setup in `cli/{Spec,SpecRun}.roc`, `scripts/src/{Spec,SpecRun}.roc`, and `host/driver/{Spec,Simulated}.swift`:

- `(activate-notification "tag" body)` or `(activate-notification "tag" "done")` simulates a click (fails the spec if no posted notification matches `"tag"` or button `"done"`).
- `(dismiss-notification "tag")` simulates an explicit close.
- `(launch-notification "tag" "done" :payload "...")` in setup queues a cold-launch click before mount.

Specs in Stopwatch cover button activation (`Repeat`, `+1 Minute`), body activation bringing the window forward, explicit dismissal, cold-launch click delivery, 6-action refusal (`TooManyActions`), and `NotGranted` / `NoBundle`.

## Documentation

- `docs/desktop.adoc`, "Notify the user": add a section on action buttons and `Notifications.events` using Stopwatch's Repeat and +1 Minute handlers, including cold-launch window visibility behavior for `Background` actions.
- `docs/services.adoc` ("Notifications") and `platform/Notifications.roc` doc comments: document the 5-button cap, `Foreground` vs `Background` (including cold-launch window suppression depending on `WindowProps.visibility`), cold-launch click delivery, explicit-only `Dismissed`, `payload` persistence across restarts, and `Action` validation bounds.
- `docs/specs.adoc`, "Setup" and "Steps": document the three notification interaction forms.
- `docs/architecture-services.adoc`, "Notifications": explain category digesting, serialized union registration, `UserDefaults` category persistence (cap 64), `"btn:"` prefix isolation, and delegate threading (`OnceCompletion` backed by `Synchronization.Mutex` + `MainActorHop.post`).
- `docs/wire-numbers.adoc`: record `SERVICE_FX` `211` and answer tags `242`, `243`.
- `docs/search-config.tsv`: add `Notifications.events` and `Action`.

Release notes: "`Notifications` gains up to five action buttons per notification and `Notifications.events` for clicks and dismissals."

## Examples

Stopwatch (`examples/stopwatch`) adds Repeat and +1 Minute `Background` buttons to its "Timer done" notification, and opens the Timer tab when the notification body is clicked. Comments explain why `Notifications.events` is mounted at the root to catch cold-launch clicks.

## Decisions

- **Wrap `completionHandler` in `OnceCompletion` (`Synchronization.Mutex`) and invoke it after the `@MainActor` turn**: `UNUserNotificationCenterDelegate`'s Objective-C `completionHandler` is non-`@Sendable` and cannot cross Swift 6 concurrency boundaries directly, while calling it from the `nonisolated` callback before Roc runs lets macOS finish or suspend a background-action launch before the app processes the click. Wrapping it in `nonisolated final class OnceCompletion: @unchecked Sendable` backed by `Synchronization.Mutex<(() -> Void)?>` (safe because `UserNotifications` allows calling the completion handler once from any thread), hopping via `MainActorHop.post`, and invoking `callOnce()` after the `@MainActor` turn finishes (with fallback timeout and `quit`/`teardown` flush) satisfies Swift 6 strict concurrency while guaranteeing `completionHandler` runs exactly once.
- **Enforce a five-action maximum per notification**: Keeping the cap at 5 preserves cross-platform compatibility with Windows notifications while matching practical Notification Center UI limits.
- **Persist up to 64 registered categories in `UserDefaults`**: Re-registering cached categories during `applicationWillFinishLaunching` ensures action buttons on notifications from a previous run work if the user clicks them after the app restarts.
- **Defer text-reply actions (`UNTextInputNotificationAction`) out of scope**: Adding an inline reply text field changes `Activated` across both macOS and Windows and belongs in a separate plan.

## Performance

- **What can grow:** Action buttons (at most 5), distinct action sets (at most 64 kept), queued events (at most 16) and clicks. A click must not depend on the number of notifications or categories.
- **Record:** Stopwatch's interaction specs, and a scenario in `bench/app` that sends with 1, 16 and 64 distinct action sets and activates them.
- **Expected cost:** 1 turn for each event and none while idle. A send with a set already known registers nothing and writes no preference. The categories are read from the system once in a run. The fallback timer exists only while a completion handler is held.
- **Look for:** Registering and persisting the whole category table on every send, hashing and sorting it again each time, and a fallback timer that stays scheduled after the handler ran.
- **Queries:** `turns`, `effects`, `allocations` and `slow_ticks` for the launch that re-registers the categories.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Notifications.roc` exposes `Activation`, `Emphasis`, `Action`, `Trigger`, `Event`, `events : () -> Engine.Ask(Event, [NotGranted, NoBundle, Refused])`, and `Props.actions`, validating `<= 5` actions, `id`, `label`, and duplicate IDs locally.
- [ ] `host/effects/Notifications.swift` implements `userNotificationCenter(_:didReceive:withCompletionHandler:)` on the `nonisolated` `Sendable` delegate (extracting plain `Sendable` strings, wrapping the non-`@Sendable` `completionHandler` in `nonisolated final class OnceCompletion: @unchecked Sendable` backed by `Synchronization.Mutex<(() -> Void)?>`, and hopping to `@MainActor` via `MainActorHop.post`), invokes `once.callOnce()` after the `@MainActor` turn finishes with fallback timeout and `quit`/`teardown` guards, registers `SERVICE_FX` `211` (`Authority.grant(.notifications, denied: .answer([253]))`, tags `242`/`243`), isolates action IDs with `"btn:"`, serializes union category registration, persists up to 64 categories in `UserDefaults`, and delivers buffered events FIFO through `PendingEvents` + `TurnQueue`.
- [ ] `host/interfaces.json` adds the four `UserNotifications` symbols with Apple doc provenance; `blueprint run build -- host --reproduce` passes.
- [ ] `models/notifications.qnt` (extended invariants and witnesses), `host/tests/NotificationsModelTests.swift`, and capture validation on Stopwatch specs pass in plain, ASan, and TSan runs.
- [ ] `tests/star/notifications/correctness.roc`, `examples/stopwatch/tests/star/correctness.roc`, and Stopwatch notification interaction specs pass.
- [ ] `docs/desktop.adoc`, `docs/services.adoc`, `docs/specs.adoc`, `docs/architecture-services.adoc`, `docs/wire-numbers.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `roc-native-windows/platform/Notifications.roc` (`Action`, `Event`, `events`), `roc-native-windows/host/src/notifications.rs`.
- https://developer.apple.com/documentation/usernotifications/declaring-your-actionable-notification-types
- https://developer.apple.com/documentation/usernotifications/unnotificationactionoptions
- https://developer.apple.com/documentation/usernotifications/unnotificationcategoryoptions
- https://developer.apple.com/documentation/usernotifications/unnotificationdismissactionidentifier
- https://developer.apple.com/documentation/usernotifications/unusernotificationcenterdelegate
