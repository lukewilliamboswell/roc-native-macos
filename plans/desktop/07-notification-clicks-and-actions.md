---
title: Give a notification buttons that the app answers
area: desktop
kind: feature
size: S
depends_on: []
needs_roc_signals_release: no
touches: [platform/Notifications.roc, platform/App.roc, host/notifications, host/effects/OpenRequests.swift, host/driver/NotificationScript.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/services.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/architecture-services.adoc, docs/desktop.adoc, examples/todos]
---

A person can act on a notification without opening the app's window: "Done" and "In an Hour" on a reminder of To-Do. Today a click on a notification opens the app and reaches it as `NotificationClicked` of `App.events`. A notification has no buttons.

## Proposed API

`Notifications.Post` gets `buttons : List({ id : Str, label : Str }) ?? []`. `App.Event` gets the pressed button in the case that exists: `NotificationClicked({ tag : Str, button : [Body, Button(Str)] })`. There is no second subscription and no event for a notification that was closed.

An empty `id` or `label`, or an `id` that is there twice, is `Invalid`.

## Host work

macOS takes buttons only as a `UNNotificationCategory`, which has a name and is registered before the post. The host names a category after its buttons, reads the registered ones once, and registers a new one together with those. The buttons of an earlier run must still work after a restart, so read whether macOS keeps categories between launches, and register them again if not.

`NotificationListener` reads the action's identifier. The host puts a prefix before the app's `id`, so that none is taken for `UNNotificationDefaultActionIdentifier`. The click goes through `OpenRequests` as now.

A button that starts the app also opens its window. An app that does not want that starts with its window `Hidden` and shows it when it has nothing to answer.

## Tests

- Host tests with a centre of their own: the category is registered before the post, and two posts with other buttons keep both.
- `(click-notification "tag" "button")` in a spec, which fails when the notification has no such button.
- To-Do: "Done" completes the task and withdraws the reminder, also when it starts the app.

## Documentation

"Remind the person of something" in `docs/desktop.adoc`, "Notifications" in `docs/services.adoc` and `docs/architecture-services.adoc`, the step in `docs/specs.adoc`, and the body of kind 210 and tag 256 in `docs/wire-numbers.adoc`.

## Performance

- **What can grow:** the number of different sets of buttons. An app has a few.
- **Expected cost:** one more value in the click's turn. A post with a set that is registered registers nothing.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance

- [ ] A press on a button reaches the app once, also when it starts the app.
- [ ] The catalog has the new classes, each with Apple's page.
- [ ] `blueprint run check` passes.
