---
title: Announce status changes to VoiceOver
area: accessibility
kind: feature
size: M
depends_on: [Read the accessibility tree in a spec with expect-accessible, Check host state machines with Quint models in the gate, Unit-test the Swift host in the check gate, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/core/Announcer.swift (new), host/window/Views.swift, host/driver/Accessibility.swift, host/driver/Spec.swift, host/driver/Dump.swift, host/app/Host.swift, host/window/WindowHost.swift, host/interfaces.json, models/announcements.qnt (new), cli/Spec.roc, scripts/src/Spec.roc, tests/star/spec, tests/apps/builders, docs/ui.adoc, docs/specs.adoc, docs/architecture-views.adoc, docs/conventions.adoc, docs/accessibility.adoc, docs/releasing.adoc, docs/search-config.tsv, host/tests/AnnouncementsModelTests.swift (new), examples/releases, examples/mandelbrot, examples/starter, cli/Bundle.roc]
---

An app can tell a VoiceOver user that something happened where they are not looking: a fetch failed, an export finished, three rows were removed. Today a text that changes on screen is silent. `Ui.text` makes an `NSTextField` label (`host/window/Views.swift`), a new string only replaces its `stringValue`, and nothing in `host/` posts an accessibility notification. Releases (`examples/releases`, replacing `examples/http-fetch`) shows a request's outcome as a badge and a line of text, which a VoiceOver user finds only by navigating to it.

## Proposed API

```roc
## Whether a status text speaks when it changes, and how urgently.
Announcement : [Quiet, Polite, Assertive]

StatusTextProps := {
	announcement : Announcement ?? Polite,
	text : TextProps ?? {},
}

## A text that stays on screen and is spoken when its message changes,
## without moving focus.
status_text : Signal(ctx, Str), StatusTextProps -> Elem(ctx)

## How soon an announcement is spoken.
Politeness : [Polite, Assertive]

## One spoken message. A new `seq` speaks, even when the text repeats; an
## empty text speaks nothing.
AnnouncementEvent := {
	seq : U64,
	text : Str,
	politeness : Politeness ?? Polite,
}

## Speaks each new event. Draws nothing and takes no space.
announce : Signal(ctx, AnnouncementEvent) -> Elem(ctx)

announcement_word : Announcement -> Str
politeness_word : Politeness -> Str

Ui.status_text(cells.outcome.signal(), {})

Ui.announce(cells.exported.map(|n| { seq: n.count, text: "Export finished" }))
```

The names and shapes match Windows (`roc-native-windows/platform/Ui.roc:854-882`, `roc-native-windows/platform/FluentLayout.roc:237-254`), so an app's announcements port directly. Two fields of the Windows event (`kind` and `activity`) are omitted because AppKit's announcement notification takes only a text string and a priority level.

`status_text` is for a message that stays visible. `announce` is for one with nothing to show, or for a message that repeats with a new `seq`. `Polite` waits for VoiceOver to finish what it is saying; `Assertive` interrupts, and is for an error the user must act on.

## Host work

- `ui-status-text` is a label built like `ui-text` with an `announcement` attribute (`quiet`, `polite`, `assertive`; `quiet` speaks nothing). When its text changes after mount and is non-empty (not blank/whitespace-only), the host queues an announcement. A `status_text` that mounts with text already set stays silent at mount so an app does not chatter at launch; changing `announcement` without changing text also speaks nothing.
- `ui-announce` is a hidden, zero-sized view (like `ui-shortcut` in `host/window/Views.swift`) with `seq`, `text`, and `politeness` attributes (`polite` or `assertive`). Mounting with non-empty text (or receiving a new `seq` with non-empty text) queues an announcement; blank/whitespace-only text speaks nothing.
- At the end of `Host.apply`, after `sync()` (`host/app/Host.swift`), on `@MainActor`, `Announcer` flushes queued messages in deterministic element/command order (capped at 32 announcements per batch to bound runaway loops) via `NSAccessibility.post(element: targetWindow, notification: .announcementRequested, userInfo: [.announcement: text, .priority: level])`. `targetWindow` resolves via `Host.window(of: element).window` (falling back to `NSApp.mainWindow` or primary window if detached). `Polite` maps to `NSAccessibilityPriorityLevel.medium` (`50`) and `Assertive` to `.high` (`90`). Apple's docs state `.announcementRequested` is a no-op when VoiceOver is off, so the host posts unconditionally.
- A batch that changes one `status_text` multiple times announces only its final non-empty message.
- `Announcer` lives in `host/core/Announcer.swift` (Foundation-only, passing `Build.core_import_check`) with the model's action names as its methods and a `post: (UInt32, String, Politeness) -> Void` closure, so `AnnouncementsModelTests` can step it without AppKit.

Catalog (`host/interfaces.json`, per `host/PROVENANCE.md`): four symbols join AppKit's entry with Apple developer documentation URLs as evidence:
- `_NSAccessibilityPostNotificationWithUserInfo` (`https://developer.apple.com/documentation/appkit/nsaccessibilitypostnotificationwithuserinfo(_:_:_:)`)
- `_NSAccessibilityAnnouncementRequestedNotification` (`https://developer.apple.com/documentation/appkit/nsaccessibility/notification/announcementrequested`)
- `_NSAccessibilityAnnouncementKey` (`https://developer.apple.com/documentation/appkit/nsaccessibility/notificationuserinfo/announcement`)
- `_NSAccessibilityPriorityKey` (`https://developer.apple.com/documentation/appkit/nsaccessibility/notificationuserinfo/priority`)
(Plus any Swift overlay symbol reported by `nm -u` during `blueprint run build -- host`.)

## Modelling

Quint: `models/announcements.qnt`, replay only: every transition runs synchronously on `@MainActor` in `applyAttr` or at `endBatch`. The machine handles arbitrary attribute arrival order within a batch (`text` before `seq` or `seq` before `text`).

- Bounds are constants of `module announcements_rules`: two elements, three texts, and three `seq` values in simulation.
- State: for each element, `mounted`, `kind` (`StatusText` or `Announce`), `lastSeq`, `text`, `politeness`, and `lastSpoken`; `queue`, messages pending at batch end; `posted`, ordered log of posted `(element, text, politeness)`.
- Actions, with `Announcer`'s method names: `mount(element, kind)`, `setText(element, text)`, `setSeq(element, seq)`, `setPoliteness(element, level)`, `forget(element)`, `endBatch` (flush after `sync`), and `reload`. `step` calls each directly inside `any { … }` with matching `nondet` parameter names.
- Invariants in `allInvariants`: `invOncePerTurn` (at most one message per element at `endBatch`); `invFinalValues` (posted message uses text and politeness as of `endBatch`); `invSilentMount` (`StatusText` posts nothing in its mounting batch); `invNoEmpty` (empty/whitespace text never posts); `invSeqOnce` (one `seq` posts at most once); `invNothingAfterForget` (forgotten elements drop queued messages).
- Witnesses: `seqBeforeTextTest`, `textBeforeSeqTest`, `changedTwiceTest`, `mountWithMessageTest` (`StatusText` silent, `Announce` with error text speaks), `forgetInSameBatchTest`, `quietTest`.
- Host test: `host/tests/AnnouncementsModelTests.swift` replays generated traces against `Announcer`, verifies all six witnesses, and runs a 200-element seeded walk.

roc-star: `tests/star/spec/correctness.roc` gains target `announcement-forms` (`expect-announcement` and `expect-announcements` AST/parsing/judging with closed tags `[Polite, Assertive]` and arbitrary UTF-8 strings). `tests/star/spec/perf.roc` gains a workload judging against `n` announcements (`n` from 16 to 4,096, `max_growth: Linear`). `platform/Ui.roc` includes `##`-documented `expect`s for `announcement_word`, `politeness_word`, and attribute emission on both builders.

## Tests

A spec cannot hear VoiceOver, and the notification does nothing when it is off. So in a driven run the host keeps the list of what it posted, numbered from 1 in the order posted, as it numbers held effects (`docs/specs.adoc`, "Effects"), and a spec reads the list. This is the spec runner's own observation, printed for an expectation like any other; it adds no recorder and no variable.

```scheme
(fill (text-field "Repository") "roc-lang/rock")
(submit (text-field "Repository"))
(stub-http "missing" :status 404 :body "{}")
(run-effect 1)
(expect-announcement 1 "No repository named roc-lang/rock" :politeness polite)
(expect-announcements 1)
```

- Releases (`examples/releases`): the spec above, one for each of its other outcomes, and one that expects no announcement at launch from its mounted status line.
- Mandelbrot (`examples/mandelbrot`): one announcement when a picture's bands have all arrived, and none while they arrive.
- Music (`examples/starter`): no announcement at launch, though its notice line mounts with a message, and one, "Cleared the queue.", after the queue is cleared.
- `tests/apps/builders`: `Quiet` posts nothing; a repeated `seq` posts once; an `Assertive` event is listed as such.
- A dump prints `(status-text "…")`, and `expect-accessible` shows it as static text.
- `cli/Spec.roc` parses the two expectations, with `expect`s, and is copied to `scripts/src/Spec.roc`.

## Documentation

- `docs/ui.adoc` (reference): `status_text`, `announce`, `Announcement`, `StatusTextProps`, `Politeness`, and `AnnouncementEvent`; add them to `docs/search-config.tsv`.
- `docs/specs.adoc` (reference): "Expectations" gains `expect-announcement` and `expect-announcements`, noting that driven runs record what a real run would speak.
- `docs/architecture-views.adoc` (explanation): the two elements, their attributes, `WindowHost` routing, and the end-of-batch `Announcer` flush.
- `docs/accessibility.adoc` (how-to): a new section `[#tell-voiceover-what-changed]`, covering when to announce, when to stay quiet, and reserving `Assertive` for urgent errors.
- `docs/releasing.adoc` ("Checks by hand" > `[#accessibility-by-hand]`): add a step: turn VoiceOver on, load a non-existent repository in Releases, and hear the sentence once. `docs/conventions.adoc` ("What a builder must meet"): write rule 5, and add `models/announcements.qnt` to "The models".
- Release notes: "`Ui.status_text` and `Ui.announce` tell VoiceOver about a change without moving focus. Specs gain `expect-announcement`."

## Examples

Three apps show this, and no new one is needed.

- Releases (`examples/releases`): every outcome is already a sentence with a next step, and its status line becomes a `Ui.status_text`. A VoiceOver user who presses Return in the repository field hears "No repository named roc-lang/rock", or that the releases have loaded, without leaving the field. The comment on the status line says why it is `Polite` and why it stays mounted.
- Mandelbrot (`examples/mandelbrot`): its status line changes many times a second while bands arrive, so it stays `Quiet`, and a `Ui.announce` speaks once when the picture is complete ("Drawn by 8 jobs"). The comment says why a count that climbs is never read aloud, which is the judgement a reader needs for any progress display.
- Music (`examples/starter`): its notice line, a `Ui.text` under the transport (`examples/starter/src/Player.roc:51`), becomes a `Ui.status_text`. "Cleared the queue.", "The queue has finished." and "The song could not be played" are then heard when they appear (`examples/starter/src/Store.roc:323`, `403`, `406`), and the hint it shows at launch is not, because a status text is silent when it mounts. Music is what `macos.roc init` writes, so `cli/Bundle.roc` is regenerated.

Releases and Mandelbrot are added by "Replace http-fetch with Releases, a browser of a project's releases" and "Replace workers with Mandelbrot, a fractal explorer". This issue does not wait for them: whichever lands second makes the change in that app.

The cases with no home in an app, `Assertive` and a repeated message, are in the fixture `tests/apps/builders`.

## Decisions

- **Keep progress and busy indicators silent by default**: Authors compose `Ui.announce` when completion matters, while VoiceOver reads standard `NSProgressIndicator` state directly.
- **Post announcements on the element's `WindowHost` window**: Multi-window apps pass `Host.window(of: element).window` to `NSAccessibility.post`, falling back to `NSApp.mainWindow` or primary window if detached.

## Acceptance Criteria

- [ ] `platform/Ui.roc` adds `Announcement`, `StatusTextProps`, `status_text`, `Politeness`, `AnnouncementEvent`, and `announce` with `expect`s.
- [ ] `host/core/Announcer.swift` (Foundation-only, passing `Build.core_import_check`) and `host/window/Views.swift` / `host/app/Host.swift` / `host/driver/Dump.swift` implement `ui-status-text` (silent at mount) and `ui-announce` (speaks on non-empty mount or new `seq`, ignores blank/whitespace text, caps at 32 per flush, routes to `Host.window(of:).window`).
- [ ] `host/interfaces.json` records `_NSAccessibilityPostNotificationWithUserInfo`, `_NSAccessibilityAnnouncementRequestedNotification`, `_NSAccessibilityAnnouncementKey`, and `_NSAccessibilityPriorityKey` with Apple documentation evidence per `host/PROVENANCE.md`, and `blueprint run build -- host` passes symbol audit.
- [ ] `models/announcements.qnt` passes `quint test` and `quint run --mbt` (all invariants and 6 witnesses), and `host/tests/AnnouncementsModelTests.swift` replays them cleanly in plain, ASan, and TSan builds.
- [ ] `cli/Spec.roc` (copied to `scripts/src/Spec.roc`) and `tests/star/spec/{correctness,perf}.roc` (`announcement-forms`, `Linear` up to 4,096) pass; `examples/{releases,mandelbrot,starter}`, `tests/apps/builders`, `cli/Bundle.roc`, `docs/`, and `blueprint run check` pass.

## References

- `roc-native-windows/platform/Ui.roc` (`status_text`, `announce`), `roc-native-windows/platform/FluentLayout.roc` (`Announcement`, `AnnouncementEvent`), `roc-native-windows/docs/accessibility.adoc` ("Labels, graphics, and announcements").
- https://developer.apple.com/documentation/appkit/nsaccessibility-swift.struct/post(element:notification:userinfo:)
- https://developer.apple.com/documentation/appkit/nsaccessibility-swift.struct/notification/announcementrequested
- https://developer.apple.com/documentation/appkit/nsaccessibilityprioritylevel
