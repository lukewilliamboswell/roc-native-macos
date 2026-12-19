---
title: Announce status changes to VoiceOver
area: accessibility
kind: feature
size: M
depends_on: [Read the accessibility tree in a spec with expect-accessible, Check host state machines with Quint models in the gate, Unit-test the Swift host in the check gate, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Views.swift, host/Accessibility.swift, host/Spec.swift, host/Dump.swift, host/interfaces.json, models/announcements.qnt (new), cli/Spec.roc, scripts/src/Spec.roc, tests/star/spec, tests/apps/builders, docs/ui.adoc, docs/specs.adoc, docs/architecture-views.adoc, docs/conventions.adoc, docs/accessibility.adoc, docs/contributing.adoc, host/tests/AnnouncementsModelTests.swift (new), examples/releases, examples/mandelbrot, examples/starter, cli/Bundle.roc]
---

An app can tell a VoiceOver user that something happened where they are not looking: a fetch failed, an export finished, three rows were removed. Today a text that changes on screen is silent. `Ui.text` makes an `NSTextField` label (`host/Views.swift:213-214`) and a new string only replaces its `stringValue` (`host/Views.swift:980-981`), and nothing in `host/` posts an accessibility notification. `examples/http-fetch`, which Releases (`examples/releases`) replaces, shows a request's outcome as a badge and a line of text (`examples/http-fetch/src/main.roc:70-71`), which a VoiceOver user finds only by going to look.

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

Ui.status_text(cells.outcome.signal(), {})

Ui.announce(cells.exported.map(|n| { seq: n.count, text: "Export finished" }))
```

The names and shapes are Windows' (`roc-native-windows/platform/Ui.roc:854-882`, `roc-native-windows/platform/FluentLayout.roc:237-254`), so an app's announcements port unchanged. Two fields of the Windows event are dropped, `kind` and `activity`: they fill UI Automation's notification arguments, and AppKit's announcement has a text and a priority only.

`status_text` is for a message that stays visible. `announce` is for one with nothing to show, or for a message that would repeat. `Polite` waits for VoiceOver to finish what it is saying; `Assertive` interrupts, and is for an error the user must act on.

## Host work

- `ui-status-text` is a label built as `ui-text` is, with an `announcement` attribute. When its string changes after it mounted, and is not empty, the host queues an announcement. A status text that mounts with its message already set says nothing, so an app launching does not talk; an author who shows an error by mounting a node uses `Ui.announce`.
- `ui-announce` is a hidden, zero-sized view, as `ui-shortcut` is (`host/Views.swift:262-265`), with `seq`, `text` and `politeness` attributes. A changed `seq` with a non-empty text queues an announcement.
- At the end of `apply`, after the batch's `sync()` (`host/Host.swift:228`, `host/Views.swift:883`), on the main thread, the host posts each queued message once: `NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: text, .priority: level])`. `Polite` is `NSAccessibilityPriorityLevel.medium` and `Assertive` is `.high`. Apple's documentation posts to the app's main window and says the notification does nothing when VoiceOver is off, so the host posts unconditionally.
- A turn that changes one status text twice announces its last message.
- The queue and its rules are one type, `Announcer`, in `host/Accessibility.swift`, with the model's action names as its methods and the call to `NSAccessibility.post` behind a closure, so a test can step it and read what it would post.

Catalog: four symbols join AppKit's entry in `host/interfaces.json`, each a reviewed edit with its documentation page as evidence: the function `NSAccessibilityPostNotificationWithUserInfo` and the constants `NSAccessibilityAnnouncementRequestedNotification`, `NSAccessibilityAnnouncementKey` and `NSAccessibilityPriorityKey`. The build's audit names the exact set the Swift calls reference. AppKit is already in the catalog.

## Modelling

Quint: `models/announcements.qnt`, under "Check host state machines with Quint models in the gate". It is replay only: every transition is on the main thread, in `applyAttr` or at the end of `apply`. The machine is small, and it is worth a model because a batch delivers an element's attributes one command at a time in no promised order, and the host must speak once from the turn's final values.

- Bounds are constants of `module announcements_rules`: two elements, three texts and three `seq` values in simulation.
- State: for each announcing element, `mounted`, `lastSeq`, `text`, `politeness` and `lastSpoken`; `queue`, the messages waiting for the end of the batch; `posted`, the list of what was posted.
- Actions, with `Announcer`'s method names: `mount(element)`, `setText(element, text)`, `setSeq(element, seq)`, `setPoliteness(element, level)`, `forget(element)`, `endBatch` (the flush after `sync`), and `reload`. `step` calls each one directly inside `any { … }`, with every `nondet` named as the parameter it fills.
- Invariants, joined in `allInvariants`. `invOncePerTurn`: `endBatch` posts at most one message for each element. `invFinalValues`: a posted message carries the element's text and politeness as they stand at `endBatch`, whatever order the batch set them in. `invSilentMount`: a status text posts nothing in the batch that mounts it. `invNoEmpty`: an empty text is never posted. `invSeqOnce`: one `seq` value posts at most once. `invNothingAfterForget`: a forgotten element's queued message is dropped.
- Witness runs to keep: `seqBeforeTextTest` and `textBeforeSeqTest` (both post the new text once), `changedTwiceTest` (the last message is posted), `mountWithMessageTest` (silent), `forgetInSameBatchTest`, `quietTest`.
- Host test: `host/tests/AnnouncementsModelTests.swift`. It replays the model's generated traces against `Announcer` and compares what it would post with the trace's `posted`; it restates the six witnesses as cases of the same names; and it runs a seeded walk over two hundred elements.

roc-star: `tests/star/spec/correctness.roc` gains a target `announcement-forms`. `expect-announcement` with a generated text and politeness prints and parses back to itself, and judging it against a generated list passes exactly when entry `N` has that text and politeness. `tests/star/spec/perf.roc` gains a workload judging against a list of `n` announcements, `n` from 16 to 4,096, with `max_growth: Linear`. The two builders pass their fields to attributes and have an `expect` each.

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

- `docs/ui.adoc`, reference: `status_text` and `announce` in the builders table, their props, and the two politeness levels.
- `docs/specs.adoc`, reference: "Expectations" gains `expect-announcement` and `expect-announcements`, with the sentence that a driven run lists what a real run would speak.
- `docs/architecture-views.adoc`, explanation: the two elements, their attributes, and the flush at the end of a batch.
- `docs/accessibility.adoc`, how-to: a new section "Tell VoiceOver what changed", with when to announce, when to stay quiet, and the rule that `Assertive` is for an error the user must act on.
- `docs/contributing.adoc`, how-to: "Accessibility by hand" gains a step: turn VoiceOver on, load a repository that does not exist in Releases, and hear the sentence once. `docs/conventions.adoc`, reference: rule 5 of "What a builder must meet" is written here.
- An author is told that a status text is silent when it mounts, that nothing is spoken with VoiceOver off, and that a new `seq` is what makes `announce` speak.
- Release notes: "`Ui.status_text` and `Ui.announce` tell VoiceOver about a change without moving focus. Specs gain `expect-announcement`."

## Examples

Three apps show this, and no new one is needed.

- Releases (`examples/releases`): every outcome is already a sentence with a next step, and its status line becomes a `Ui.status_text`. A VoiceOver user who presses Return in the repository field hears "No repository named roc-lang/rock", or that the releases have loaded, without leaving the field. The comment on the status line says why it is `Polite` and why it stays mounted.
- Mandelbrot (`examples/mandelbrot`): its status line changes many times a second while bands arrive, so it stays `Quiet`, and a `Ui.announce` speaks once when the picture is complete ("Drawn by 8 jobs"). The comment says why a count that climbs is never read aloud, which is the judgement a reader needs for any progress display.
- Music (`examples/starter`): its notice line, a `Ui.text` under the transport (`examples/starter/src/Player.roc:51`), becomes a `Ui.status_text`. "Cleared the queue.", "The queue has finished." and "The song could not be played" are then heard when they appear (`examples/starter/src/Store.roc:323`, `403`, `406`), and the hint it shows at launch is not, because a status text is silent when it mounts. Music is what `macos.roc init` writes, so `cli/Bundle.roc` is regenerated.

Releases and Mandelbrot are added by "Replace http-fetch with Releases, a browser of a project's releases" and "Replace workers with Mandelbrot, a fractal explorer". This issue does not wait for them: whichever lands second makes the change in that app.

The cases with no home in an app, `Assertive` and a repeated message, are in the fixture `tests/apps/builders`.

## Open questions

- Should a `Ui.progress` bar or a `Ui.busy` indicator announce when it finishes? I recommend not building that in. An author composes it with `Ui.announce`, and the audit says what VoiceOver already reads for a progress indicator.
- With more than one window, which window posts? The window holding the element. That waits on the windows work and changes nothing here.

## References

- `roc-native-windows/platform/Ui.roc` (`status_text`, `announce`), `roc-native-windows/platform/FluentLayout.roc` (`Announcement`, `AnnouncementEvent`), `roc-native-windows/docs/accessibility.adoc` ("Labels, graphics, and announcements").
- https://developer.apple.com/documentation/appkit/nsaccessibility-swift.struct/post(element:notification:userinfo:)
- https://developer.apple.com/documentation/appkit/nsaccessibility-swift.struct/notification/announcementrequested
- https://developer.apple.com/documentation/appkit/nsaccessibilityprioritylevel
