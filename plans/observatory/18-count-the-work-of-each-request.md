---
title: Count the work of each request in the capture
area: observatory
kind: feature
size: M
depends_on: []
needs_roc_signals_release: no
touches: [host/core/Work.swift, host/observe/ObserveSchema.swift, host/observe/ObserveRecords.swift, host/observe/EffectRecords.swift, host/observe/ObserveWork.swift, host/driver/Spec.swift, host/effects/, host/tests/ObserveTests.swift, observatory/queries/, cli/Queries.roc, cli/Spec.roc, scripts/src/Spec.roc, tests/tool/observe_queries.py, tests/apps/files, bench/app, docs/captures.adoc, docs/observatory.adoc, docs/specs.adoc]
---

An author can see what a request did, and not only how long it took: how many directory entries it scanned, how many database steps it ran, how many bytes it copied. A spec can bound those counts at two sizes, so work that grows faster than its result fails the gate on any machine. Today `sync_work` counts the work of a window update, but a request to a service has a duration and an answer size alone, and `idle_work` counts AppKit's layout between updates, but the work of a request or of a timer is not counted at all.

Several plans add a service whose cost must be bounded. Each would otherwise add its own way to count. This plan adds one place, and each of those plans adds its names there.

## What a capture gains

**`request_work`.** One row for each `(request, op)` with a positive `count`, in the way that `sync_work` has them for a window update. `request` is the capture's own key for one use of a request, which the `effects` table gains as `request`, because `effect_id` is used again. A worker job has the same key. The rows are written with the row that ends the request, so they are kept or dropped together. A request that is cancelled has the counts of the work it did.

**More names in `idle_work`.** The table has one row for each window and stretch between updates, with AppKit's layout work. It takes the other work that the main thread does outside a turn, an update and a request: a timer that finds nothing to do, or a question AppKit asks. Work that belongs to no window has `window_id` 0.

What a capture says about threads, wakeups from idle, open handles and job memory comes from the worker plans, and this plan adds none of it: `threads_os` and `idle_wakeups` from "Let a worker job wait without holding a pool slot", `handles_live` from "Stream updates from a worker task to the page", handles by kind and `fds_open` from "Give a job's handles kinds, caps and a close when the job ends", and a job's peak from "Stop a job that outgrows its `memory_limit`". `idle_wakeups` says that the process woke, and `wake-without-turn` says which part of the host woke it for nothing.

| `op` | Where it is counted | Added by |
|---|---|---|
| `file-open`, `file-read-bytes` | `request_work` | this plan |
| `main-wake` | `request_work`: tasks that reached the main actor for this request | this plan |
| `wake-without-turn` | `idle_work`: a host timer or callback that ran and changed nothing | this plan |
| `entry-scan`, `entry-stat` | `request_work` | "Add folder handles: choose a folder, list it and open its children" |
| `database-step`, `database-prepare`, `database-row` | `request_work` | "Query SQLite databases from a worker job with `Sqlite`" |
| `request-bytes` | `request_work`: the bytes of the request as the page sent it | "Ask a prepared state by handle, without encoding its input again" |
| the work of a program a job runs | `request_work` | "Run other programs from a worker task with `Cmd`" |
| `menu-item-build`, `status-item-write` | `sync_work` | the menu and status item plans |
| `pasteboard-read`, `drop-validate` | `idle_work` in a drag or a menu, `request_work` for an ask | the pasteboard, paste and drag plans |
| `print-page`, `image-decode`, `png-encode` | `request_work` | the print, dock tile and pasteboard plans |
| `pcm-wait`, `pcm-frames`, `pcm-silent-frames`, `hid-report`, `hid-report-drop`, `process-read`, `counter-read` | `request_work` | the sound, HID and telemetry plans |
| `mark-decode`, `mark-draw` | `sync_work` for the page's own marks, `request_work` and `idle_work` for a drawing from a job | "Send a surface only the marks that changed" and "Build a large drawing in a worker job", whose index is in "Find, highlight and hide the marks of a large drawing" |
| `surface-draw`, `text-layout`, `dash-run`, `layer-draw`, `picture-bytes` | `idle_work`, by window | the drawing surface plans |
| `pick-test` | `idle_work`: outlines tested for the pointer | "Report which mark of a surface the pointer is over" |
| `a11y-element` | `sync_work`: accessibility elements created | "Reach a surface's pickable marks from the keyboard and VoiceOver" |
| `export-pixels`, `label-measure` | `request_work` | the export and label width plans |
| `access-start`, `access-stop` | `request_work` when a request does it, `idle_work` otherwise | "Let an app opt in to the App Sandbox" |
| `bookmark-write`, `bookmark-write-bytes` | `request_work` | "Reopen a chosen file after a relaunch with a bookmark" |
| `shader-compile`, `texture-upload`, `texture-upload-bytes` | `idle_work` | "Let a surface's shaders read textures of the app's own" |

A name says what one unit of work is and never where the code is. The names are one Swift enumeration, `WorkOp` in `host/core/Work.swift`, so a query, a spec and the manual spell them alike.

## Host work

A service counts with `request.count(.entryScan, by: n)` on the `ObservedEffect` it already carries. A background queue or a worker adds to a small counter that its request owns, and hands the total over with its result. Nothing is shared between threads while the work runs, and nothing is recorded for each unit. With no capture and no spec that asks for counts, the call returns at once.

`expect-work` reads these names too. Its action ends at the assertion, and the requests that ended since the action started belong to it, so `(await-work)` before the assertion includes them:

```scheme
(click (button "Next page"))
(await-work)
(expect-work (entry-stat <= 64) (entry-scan = 0))
```

The `effects` query gains a section with each kind's counts for one request, at the median and the largest. `idle_work` shows the new names. `growth` and `compare` read `request_work` as they read `sync_work`. The schema's version goes up by one.

## Modelling

Quint: none. A count is a total that travels with a result, and `models/effect_records.qnt` already checks that a result is recorded once.

roc-star: none. The tool's parser takes a counter's name from one list, which its `expect`s cover.

## Tests

- `host/tests/ObserveTests.swift`: the counts of a request end with it, a cancelled request keeps what it did, an id that is used again starts at zero, and a dropped request drops its counts.
- `tests/apps/files`: reading one file is one `file-open`, whatever the number of files held.
- `tests/tool/observe_queries.py`: each query on a capture that has the new tables, and on one with none of their rows.
- A bench scenario that wastes work on purpose, such as a file opened twice for one read, fails its bound.

## Documentation

- `docs/captures.adoc` (reference): the table, and the list of names, beside "Native work".
- `docs/specs.adoc` (reference): `expect-work` for requests.
- `docs/observatory.adoc` (how-to): find a request that does more than its result needs.
- Release notes: "A capture counts the work of each request, and `expect-work` bounds it."

## Performance

- **What can grow:** requests, units of work in one request, and timers that fire. The cost of a count must not depend on what it counts.
- **Record:** the file specs of `tests/apps/files` and the `handles` and `jobs` scenarios of `bench/app` at their three sizes, before and after.
- **Expected cost:** one addition for each batch of work and one small row for each name a request used. No allocation in Roc, no main thread wake and no lock for a count. An app that records nothing pays one comparison.
- **Look for:** a row for each unit, a dictionary built for each request, and a count published to the main actor while the work runs.
- **Queries:** `compare`, `effects`, `idle_work` and `health` for the recorder's own bytes.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `request_work` is in the capture and `idle_work` has the new names, with this plan's counted, and every query of the pack runs on a fresh capture and on one without their rows.
- [ ] `expect-work` bounds a request's counts, and a spec that wastes an open on purpose fails with one sentence that names the count.
- [ ] `docs/captures.adoc`, `docs/specs.adoc` and `docs/observatory.adoc` describe them, and `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
