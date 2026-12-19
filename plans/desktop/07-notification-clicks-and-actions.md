---
title: Deliver notification clicks and action buttons to the app
area: desktop
kind: feature
size: M
depends_on: ["Post notifications with the user's permission", "Deliver the URLs and files macOS asks an app to open"]
needs_roc_signals_release: no
touches: [platform/Notifications.roc, host/Notifications.swift, host/App.swift, host/Simulated.swift, host/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/architecture.adoc, models/notifications.qnt, models/pending_events.qnt, host/tests/, tests/star/notifications/, examples/stopwatch, docs/desktop.adoc]
---

A notification can carry up to five buttons, and the app learns when the user clicks one, clicks the notification itself, or dismisses it, including when the click is what starts the app. After "Post notifications with the user's permission" a notification is shown and nothing comes back: that issue's delegate only decides presentation.

## Proposed API

Added to `Notifications`.

```roc
	## What clicking the button does to the app's windows: bring the app
	## forward, or leave it where it is and only tell it.
	Activation : [Foreground, Background]

	## A button on a notification. `id` comes back when it is clicked.
	Action := {
		id : Str,
		label : Str,
		activation : Activation ?? Foreground,
		emphasis : [Standard, Destructive] ?? Standard,
	}

	## What the user did with a notification the app posted.
	##
	## - `Activated`: a click on the notification (`Body`) or on one of
	##   its buttons (`Button(id)`), with the notification's `payload`.
	## - `Dismissed`: the user closed it with its close button. A
	##   notification that timed out or was swiped away is not reported.
	Event : [
		Activated({ tag : Str, group : Str, action : [Body, Button(Str)], payload : Str }),
		Dismissed({ tag : Str, group : Str }),
	]

	## Every event while the site that asked is mounted. An event that
	## arrived before the site mounted, such as the click that started
	## the app, is delivered first.
	events : () -> Engine.Ask(Event, [NotGranted, NoBundle, Refused])
```

`Props` gains `actions : List(Action) ?? []`, and `Field` gains `ActionId`, `ActionLabel`, `TooManyActions` and `DuplicateActionId`.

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

`Action`, `Event` and `events` keep Windows' shapes, so an app's handler reads the same. `Dismissed` loses its `reason`: macOS reports one kind of dismissal, the explicit one, where Windows tells a user's cancel from a timeout. `emphasis` is added for macOS's destructive button style.

An author lists the buttons on the notification, as on Windows. macOS wants them registered beforehand as a category; the host does that, and the author never names a category.

## Host work

In `host/Notifications.swift`.

For a notification with actions, the host makes a `UNNotificationCategory` whose identifier is a digest of the actions' ids, labels and options, with one `UNNotificationAction` each: `.foreground` for `Foreground`, `.destructive` for `Destructive`. `setNotificationCategories` replaces everything registered before, so the host registers a union. It reads the registered set with `getNotificationCategories` once, the first time a notification has actions, and keeps it in memory; sends that arrive while that read is in flight wait for it. From then on it adds the new category to the set in memory, registers the whole set, and only then adds the request. Two sends therefore never each register a set that lacks the other's category. Every category has the `.customDismissAction` option, so a dismissal is reported. The content's `categoryIdentifier` names the category.

The delegate gains `userNotificationCenter(_:didReceive:withCompletionHandler:)`. It copies the request identifier, thread identifier, action identifier and payload into a Swift value, calls the completion handler, and hops to the main queue. `UNNotificationDefaultActionIdentifier` becomes `Body`, `UNNotificationDismissActionIdentifier` becomes `Dismissed`, and any other identifier becomes `Button(id)`.

Events wait in a `PendingEvents` queue of at most 16, the type "Deliver the URLs and files macOS asks an app to open" adds, until the engine opens the `events` subscription, then go in order, one turn each through `Host.send`. `events` is Windows' kind 211, with answer tags 242 and 243, a request that stays open, and each event is a non-final frame. This is how a click that launched the app reaches it: the delegate is set in `applicationWillFinishLaunching`, the response arrives during launch, and the subscription opens at mount.

A `Background` action does not bring the app forward. If the app was not running, macOS starts it to deliver the response, and the window still opens as on any launch; keeping it off screen is the `visibility` prop of "Hide a window without closing it, and show it again".

`host/interfaces.json` gains, under UserNotifications, the classes `UNNotificationAction` and `UNNotificationCategory` and the constants `UNNotificationDefaultActionIdentifier` and `UNNotificationDismissActionIdentifier`.

The bundle declares nothing more, and the user is asked nothing more.

## Modelling

Quint: this issue extends `models/notifications.qnt` with categories and responses, and its event queue is the one `models/pending_events.qnt` already covers.

- State added: `registered`, the categories the centre holds; `known`, the host's copy in memory; `responses`, each click or dismissal the centre reported with how many times its completion handler was called; `running`, whether the app is launching, running or quitting.
- Actions added, with the host's names: `sendWithActions(ask, tag, category)`, `categoriesPosted`, `categoriesArrive`, `registerUnion(category)`, `responsePosted(tag, action)`, `responseArrives`, `launchByClick` and `quit`.
- Invariants: when a request with actions is added, its category is in `registered`; a category once registered is never lost to a later registration; every response has its completion handler called exactly once, whether or not an engine is there to hear it; a response that arrives while the app quits delivers no turn; a response is delivered to the app at most once.
- Witness runs: `twoSendsDifferentActionsTest`, two sends with different buttons while the first read of the categories is in flight leave both categories registered; `launchByClickTest`, the click that started the app is the first event the subscription hears; `clickWhileQuittingTest`.

`host/tests/NotificationsModelTests.swift` gains the same actions and witnesses.

The additions are validated from real runs with the rest of the model, because the centre calls the response delegate and the categories handler off the main thread. The host records `responsePosted` on the delegate's thread, after it has copied the response and called the completion handler and before the hop, and `responseArrives` on the main thread; `categoriesPosted` and `categoriesArrive` split the one read of the registered set the same way. The buttons and categories are recorded as small integers. Captures come from Stopwatch's specs that press a notification's button, whose simulated centre delivers the response on its own queue. `models/pending_events.qnt` stays replay only, since the queue is touched only after the hop.

roc-star: this issue extends `tests/star/notifications/`. `correctness.roc` gains: a list of up to five actions with distinct ids round-trips in order; a sixth action answers `InvalidContent(TooManyActions)` and two equal ids `InvalidContent(DuplicateActionId)`, each with no request built; an `Event` decodes from the bytes a writer in the suite produced, and a button's id comes back byte for byte. It adds no workload to `perf.roc`: a notification has at most five actions, so there is no size to grow.

`examples/stopwatch/tests/star/correctness.roc` gains one property of `Countdown`: after Repeat the countdown runs for its original duration, and after +1 Minute for 60 seconds, from any earlier state.

## Tests

The simulated centre gains two steps: `(activate-notification "tag" body)` or `(activate-notification "tag" "done")` delivers a click, and `(dismiss-notification "tag")` a dismissal. Both fail when no posted notification has that tag, or when it has no such button. `(launch-notification "tag" "done" :payload "…")` in setup queues a click before mount. These are Windows' `activate-toast` and `dismiss-toast`, renamed for what macOS calls them.

A spec covers a button, the body, a dismissal, a launch by click, and a send with six actions answering `InvalidContent(TooManyActions)`.

## Documentation

- `docs/desktop.adoc`, "Notify the user" (how-to): a part on buttons, which adds two actions to a notification and handles `Notifications.events`, with Stopwatch's Repeat and +1 Minute as the code. It walks through restarting a timer from the notification while another app stays in front.
- `platform/Notifications.roc`, doc comments (reference): the limit of five buttons, what `Foreground` and `Background` do to the app's windows, that a click can start the app and is then the first event, that only an explicit close is reported as `Dismissed`, and that the `payload` is how the app knows what a notification was about after a restart.
- `docs/specs.adoc`, "Steps" and "Setup" (reference): the three lines.
- `docs/architecture.adoc`, "Effects and threads" (explanation): how categories are derived and registered, and the response delegate's place in the diagram of a notification's life.

Release notes: "`Notifications` gains action buttons and `Notifications.events`, which reports clicks and dismissals."

## Examples

Stopwatch (`examples/stopwatch`) carries it. Its "Timer done" notification gains two buttons, Repeat and +1 Minute, which act without bringing the app forward, and a click on the notification itself opens the window on the Timer tab.

A reader learns from the code how a button's `id` and the notification's `payload` come back in one event, and why the handler is a subscription mounted at the root: a click can be the thing that started the app. Stopwatch's `README.md` needs no new line; the how-to it links to gains the part on buttons.

## Open questions

- Whether to keep the five-button bound. The Apple pages cited below state no limit on a category's actions. I recommend keeping five so a notification written for one platform is valid on the other.
- Whether categories registered in one launch still show their buttons on notifications that outlive it. The documentation does not say. If they do not, the host also stores the set in `UserDefaults` and registers it at launch; check this before choosing.
- A text reply action (`UNTextInputNotificationAction`). I recommend a later issue: it adds a payload to `Activated` and Windows has no field for it yet.

## References

- Windows: `platform/Notifications.roc` (`Action`, `Event`, `events`), `host/src/notifications.rs`, `docs/guide-desktop-integration.adoc` (the toast steps under "Test desktop integrations").
- https://developer.apple.com/documentation/usernotifications/declaring-your-actionable-notification-types
- https://developer.apple.com/documentation/usernotifications/unnotificationactionoptions
- https://developer.apple.com/documentation/usernotifications/unnotificationcategoryoptions
- https://developer.apple.com/documentation/usernotifications/unnotificationdismissactionidentifier
- https://developer.apple.com/documentation/usernotifications/unusernotificationcenterdelegate
