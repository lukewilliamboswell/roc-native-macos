---
title: Release one held answer in a spec and keep the others
area: tooling
kind: feature
size: S
depends_on: ["Take a drop of thousands of files cheaply"]
needs_roc_signals_release: no
touches: [cli/Spec.roc, scripts/src/Spec.roc, host/driver/Simulated.swift, host/driver/StoredFileScript.swift, host/workers/WorkPool.swift, host/effects/WorkService.swift, host/effects/FileService.swift, host/effects/FileDigests.swift, host/tests/, tests/apps/workers/, bench/app/, examples/mandelbrot/, docs/specs.adoc, docs/background.adoc]
---

A person types in a search field. The first search is slow, and the answer to the second
comes before it. An app that shows whatever arrives last then shows the wrong rows. This
happens in real apps, and today no spec can make it happen: `(await-work)` gives all held
answers in the order in which the app asked, and before the hold their order depends on
the Mac.

## Proposed form

`(await-work N)` releases the answer to one request and keeps the others held.

```
(hold-answers)
(fill (text-field) "a")     ; the slow search
(fill (text-field) "ab")    ; the newer one
(await-work 2)              ; only the newer one is answered
(expect-visible (text "Results for ab"))
(await-work)                ; now the slow one, and the hold ends
(expect-visible (text "Results for ab"))
```

- **What N counts:** the open requests that the hold covers, from 1, in the order in which
  the app asked. Worker jobs and file digests are in one row, because their ids come from
  one rising count. An answered or cancelled request leaves the row, and those after it
  move up.
- **What is open:** a request counts until its last answer is given. One that has failed
  or timed out counts like any other.
- **What it waits for:** the step waits until that request has ended, gives the app its
  answer, and waits for nothing else. The hold stays on for the others and for requests
  that the app makes later. The plain `(await-work)` releases the rest and ends the hold,
  as it does now.
- **A digest request** can cover many files and have several answers. The step gives all
  of them and waits until the request has ended.
- **A stream** need not end. The step waits until its job has ended, has no more room or
  sleeps by the held clock. It gives what the job has sent, and the stream stays open and
  held.

Each mistake is one sentence:

- No hold is on.
- There is no such request. The sentence lists the open ones in order with the names of
  their tasks, so that the author sees which number they wanted: `(await-work 3) found 2
  open requests: 1 app/search, 2 file digests`. It names the first 20 and says how many
  more there are. A digest has no task, so it is called `file digests`.
- The request can't end because it waits for something that the spec holds, such as the
  clock. The sentence names what it waits for.

## Host work

- The host finds the request in the row and gives its answer through the code that
  releases all of them. The app and the pool can't tell the two apart.
- Jobs are held in the pool's `HeldAnswers`, and digests by the file service. The row
  merges both by request id. It leaves out a cancelled digest, which stays in the file
  service's list until the next `(await-work)`.
- A digest has its own gate, so one can open while the others stay shut. Today the
  `await-work` step ends the hold on digests, and this form must not.

## Tests

- **The spec proves that it can catch the fault.** An app in `tests/apps/workers` searches
  in two ways: one shows whatever answer comes last, and the other checks which search
  the answer belongs to. The same steps run on both. The first must show the old rows
  after the late answer, and the second must not.
- Mandelbrot's `stream` spec releases the preview, pans while the sharper bands are
  held, and finds that the pan has a turn of its own and the new picture is drawn.
- A third spec releases in the order of the requests, and both ways show the right rows.
- A host test holds a job, a digest of more than 256 files, a stream and a failed job, and
  releases each of the four first in turn. The others get nothing until their own step.
- A request cancelled under the hold leaves the row, and N then names the one after it.
- Each error has a test that reads its sentence.

`docs/specs.adoc` describes the form, and `docs/background.adoc` shows how to test a search
that is overtaken.

## Performance

- **What can grow:** the open requests that a hold covers, and the answers released one by
  one.
- **Record:** a spec on the scenario `answers` of `bench/app` that holds 32, 128 and 512
  answers and releases the last one first.
- **Expected cost:** one release makes the turn that its answer makes without a hold.
  Finding it looks once at each open request. The app's own runs pay nothing, because
  only a spec holds answers.
- **Look for:** a release that gives, copies or removes other answers, and a turn for a
  request that stays held.
- **Queries:** `growth`, `turns` and `workers`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] A spec can answer a later request before an earlier one, for jobs, digests and streams.
- [ ] The spec fails on an app that lets a late answer replace a newer one, and passes on one
  that guards against it.
- [ ] A wrong N lists the open requests in order with their tasks.
- [ ] `(await-work)` without a number does what it did.
- [ ] The change is only in the driver and in what holds answers for it, and the app sees
  nothing new.
- [ ] Its captures show that it is efficient, as "Performance" asks.
