---
title: End a quit only when the person has answered for every edit
area: workers
kind: fix
size: M
depends_on: []
needs_roc_signals_release: no
touches: [host/app/QuitWait.swift, host/app/WindowLifecycle.swift, host/effects, host/observe, host/tests, models/quit_saves.qnt, models/window_ownership.qnt, platform/App.roc, cli/Spec.roc, scripts/src/Spec.roc, tests/apps/workers, examples/contacts, examples/starter, cli/Bundle.roc, docs/services.adoc, docs/architecture-services.adoc, docs/specs.adoc, docs/windows.adoc]
---

A quit ends the app only when the person has answered for every edited window, and has heard of every save that failed. This holds also if the author of the app forgot a case. Today the app has to see to it by itself.

## What went wrong in Contacts

Contacts saves in jobs with `on_quit: Finish`. Three rounds of review found these ways to lose text at a quit, all in the app's code:

| What happened | Who can rule it out |
|---|---|
| The save failed, timed out or crashed during the quit. The host waited for the job, but not for anybody to read how it ended | The host. This plan |
| The card with the text had closed, so no window was left to show the failure | The host. This plan |
| Two posts to one outbox in one turn stopped the app | The engine, which will keep every post of a turn |
| No spec could show an import whose job is lost, so that path was only read | The harness. This plan |
| A save failed before the quit, and the leave guard didn't count it | The app. Only it knows whether it tries again |
| Quit Anyway answered an alert that was up while somebody typed in another window | The host. This plan |
| The window that lists failed saves was asked before a card whose save could still fail | The app, by which window it marks as edited |

## The change

The host does for a job what it does for a file that couldn't be written. While a quit waits, a job with `on_quit: Finish` counts as failed when it answers `Err`, crashes, or reaches its time or memory limit. The host gives the page its answer first. When everything has ended, an alert names the failure and offers to stay or to quit anyway. A window that the app opens in the turn of that answer comes before the alert.

- An app that shows the failure itself sends `App.cancel_quit` or presents its own alert in that turn. The host then shows none.
- A job that the page cancelled hasn't failed.
- `Err` is a failure only for a job with `on_quit: Finish`, which the manual keeps for jobs that save. An app that puts a failed save into `Ok`, as Contacts does with its book, still needs its guard. The manual says so.
- After the last window has closed there is nothing to stay in, so the alert only says what was lost, as for files.

In a spec there is no alert, and the app stays open, as for a file.

A new step, `(end-job N :timeout)` or `(end-job N :crash)`, gives the page this end in place of the job's own answer. The job still runs to its end, so a spec can show both that its work was kept and that the page didn't hear of it.

## Nothing edited goes without an answer

Nothing that is marked as edited disappears before the person has answered for it. Today `App.quit_now` passes every guard, so a window that became edited while the question was up is lost without a word.

**What an answer covers.** The command answers for the window that the quit asked, and only in this quit. The app may send it from anywhere, also after a save, because the host knows which window it asked. Every other edited window is asked first. That holds for one that was never asked, one that became edited later, and one that opened during the quit. If the person types or clicks in a window after its answer and it is still edited, the answer no longer counts and the window is asked again.

**Without a quit.** When the person closes a window, its handler can ask the same question. The command then begins a quit in which that window has its answer: the last one that got a request to close and is still open. If there is none, no window is answered for.

**Text without a label.** When the app removes a label or its row while the person types in it, the window shows the text in a sheet (`host/window/LostEdit.swift`), and no quit passes that. One way past it is left: the page closes its last window itself. The app then ends, and the text is gone. A window with such a sheet counts as edited here too, so it stays open until the person has copied or discarded the text, and the app ends after that.

**To discard text**, an app marks the window as unedited. That is one visible line in its code.

**The host's own alerts** follow the rule too. Quit Anyway in the alert about a file or a failed save answers for those, and an edited window is asked after it. A leave guard without an edited window is passed by the answer, as today. Only a fatal error and the end of a spec go past an edited window.

**The two commands stay, and one gets another name.** `App.quit` begins a quit and answers for nothing. If one command did both, a Quit item in the app's own menu, chosen while an alert is up, would discard the text. If only `App.quit` stayed, an app would have to mark its window as unedited to answer. When the person then cancels at the next window, that mark would be wrong, and the next quit would lose the text. So the host keeps the answer, and it ends with the quit. But the second command no longer quits now, so `App.quit_now` becomes `App.continue_quit`, the counterpart of `App.cancel_quit`. The old name goes.

`WindowLifecycle.round`, the windows that were open when the quit first asked, gives way to the windows that have been answered for.

## Tests

- **Model:** `models/quit_saves.qnt` gets a job that fails. No quit ends the app after a failed save before the person or the app has answered it. `models/window_ownership.qnt` gets the answers and this invariant: no quit ends while a window is edited and not answered for. It replaces `invForcedQuitNeverHeld` for this command, and keeps it for a fatal error and the end of a spec. Answers end with their quit.
- **Host tests:** `QuitWaitTests` with each kind of end, an answer that opens a window, one that cancels the quit, and a failure after the last window closed. `WindowOwnershipModelTests` replays the model, with a window that becomes edited after the question, and one that is typed in after its answer.
  `LostEditTests.pageThatClosesItsWindowEnds` says what happens today and changes with this: the page removes its only window while the sheet is open, and the text stays.
- **Specs:** in `tests/apps/workers`, a failed save during a quit in an app without a guard. In Contacts, an import that is lost, asked again and found kept. Its spec `quit-typed-late` stays as it is, and `quit_anyway` in the app loses its branch for text typed meanwhile.

## Performance

Nothing here grows with the user's data. A quit looks at each job that saves once, when it ends, and at each edited window once for each answer. A quit without a failure or a late edit makes the same turns as today. The captures of the specs show it with the query `turns`, before and after. No other work changes.

## Done when

- [ ] An app without a leave guard stays open after a save fails during a quit, and a spec says so for `Err`, a crash and a timeout.
- [ ] A spec of Contacts shows an import whose answer was lost.
- [ ] No quit ends while a window is edited and not answered for. The model holds it as an invariant, and specs show it for text typed while the question is up.
- [ ] A page that closes its last window while a sheet holds the text of a removed label doesn't end the app before the person has answered the sheet.
- [ ] `App.quit_now` is gone, and the starter, Contacts and the manual use `App.continue_quit`.
- [ ] The manual says in one place what the host watches at a quit and what stays with the app.
