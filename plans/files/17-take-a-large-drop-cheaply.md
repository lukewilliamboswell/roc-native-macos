---
title: Take a drop of thousands of files cheaply
area: files
kind: fix
size: M
depends_on: []
needs_roc_signals_release: no
touches: [platform/FileInternal.roc, platform/Files.roc, platform/HostEffects.roc, platform/Engine.roc, bench/app/, tests/apps/files/, tests/apps/workers/, platform/ServiceWire.roc, host/effects/FileService.swift, host/core/Requests.swift, examples/checksum/, docs/services.adoc]
---

A page can hold 4,096 files, and Checksum asks for the digest of each one in the turn that receives them. That turn is over its target, and on a busy Mac it can be a freeze to `findings`. No spec records that size any more, because its answers held input back far too long. `files-1000` records a quarter of it. The engine and the app's Roc take the larger part, applying one request for each file comes next, and layout is the smallest.

The drop of 4,096 files makes 45,881 allocations of 22.4 MB in all, which is 11 allocations and 5.4 KiB for each file. The cost follows the number of files, so nothing in it grows too fast. Each file costs too much.

## What is known

- Checksum used to build a new table for each drop. That turn made 41,759 allocations. Inserting each file makes more allocations, and yet the engine and Roc take less time. The capture must explain both.
- The table itself is a small part. Inserting 4,096 rows makes 4,154 allocations with roc-signals 0.10.0, and 58 with its commit 87d78c64.
- Each answer copies the table of files to change one row, and Roc 0.1.0 is the cause (`generic-record-write` in `UPSTREAM_COMPILER_BUGS.md`). `Table.update` by itself allocates nothing. The same write through a cell of the store copies the table once. Several writes in one turn each copy it again, so answers must share a write, and sharing a turn is not enough.
- The engine finds an answer's request in an index of its site. An answer copies the path to its own request there, so in a development build its bytes grow only with the logarithm of the requests that wait. In the builds that apps ship, an answer also copies the table of the requests in flight: 24,496 bytes with 64 in flight and 1,088,944 with 4,096 (`one-value-twice` in `UPSTREAM_COMPILER_BUGS.md`). One request for the whole drop avoids that without a write in place, and Checksum is the only app here that has thousands in flight.

## One request for many files

```roc
## One file's result. `index` is its place in the list that was asked for.
Digested : { index : U64, digest : Try(List(U8), FileError) }

## Ask for the SHA-256 digest of every file. The results come in lists, in the
## order in which the files finish, until each file has answered once.
sha256 : List(File) -> Engine.Ask(List(Digested), [Refused, Unavailable])
```

This replaces `File.sha256`: one file is a list of one, and is answered in one turn. It is a subscription (`delivery: Subscription`) whose last list ends it, so no engine change is needed. roc-native-windows has the digest of one file only, and gives each update of a stream its own turn. The form here is the one `workers/06` chose for streams: one turn takes everything that waits. That plan needs an `Ended` because a stream's length is unknown. Here it is known.

- **A bad file** gives `Err` in its own result, with the errors `FileError` has today. The others go on. The request itself fails only when the host refuses it.
- **A frame** holds the results that are ready when the page can take one. The first result asks for a pass, and results collect while a turn runs. A frame is at most one engine turn: the engine may let several share one. A pass is bounded, lays out once and returns to the run loop, so input runs before the next. The host has that pass for answers, and digests join it. No request sends several results that share a turn yet, so this plan tests that the host gives them to the page in order. There is no timer. A frame holds at most `N` results, and a capture sets `N` so that the turn stays under 10 ms.
- **Work at once:** all requests share the four places that digests have now, in the order asked. A second drop is a second request and waits for the first.
- **The end of a file's work** gives its descriptor back, whether it is digested or refused. Cancel of the request, the end of its site and the app closing drop the files that wait at once, and the running ones at their next step. A result that is ready but not sent is dropped with the request.
- **An empty list** ends at once with one empty answer, so the page never waits for a result that can't come.
- **One file taken off the list** while the request runs keeps its place in the request. It costs one descriptor until its digest ends, and the page ignores its result because the row is gone. A request that can drop a single file waits until an app needs it.
- **Checksum** applies a frame with one `entries.update` and one `tally.update`. Its `on_post` site lives in a scope keyed by the list's first id, so Clear cancels the work, which today runs on. `max_inflight` goes back to its default.

## Files that a job stores

Each file that a worker job stores wakes the main thread twice, in the bench `store-many`: once when the job parks and once when it goes on (`WaitBoard`, `workerReplied`). The two come at different times, so the shared pass of `workers/15` doesn't join them. The main thread needs to know only when a queued job can use the free place, or when the job is stopped or answers. Tell it then, and hold `main-wake` for a job that stores with nothing queued to a number that does not follow the files.

## Work

1. Record a drop of 4,096 files with sampled allocations, and give each of the allocations that remain for a file to its cause: the entry that is decoded, its handle, its row, its request, or the record of the request in the engine.
2. Remove what no file needs. A cause in the engine is fixed in roc-signals.
3. Build `sha256` over a list, move Checksum, `tests/apps/files` and `tests/apps/workers` to it, and remove the function for one file.
4. Extend the scenario `files` of `bench/app` with a drop of 16, 256 and 4,000 files whose digests are held until all are ready, so that the count of frames is the same on every run.

The page still takes the whole drop in one turn. Taking it in parts is a separate decision, made only if this plan does not reach its target.

## Performance

- **What can grow:** the files in one drop, the results in one frame, and the frames of one drop.
- **Record:** `files-32`, `many-files` and `files-1000` of Checksum, before and after.
- **Expected cost:** a fixed number of allocations and bytes for each file, each with a reason.
- **Look for:** a payload that grows by appending (`concat-reserve` in `UPSTREAM_COMPILER_BUGS.md`), a closure for each file that holds more than its file, a table written more than once for a frame, and a list of ready results copied for each one added.
- **Queries:** `allocations`, `turns`, `growth` and `findings`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] The turn that receives 4,096 files takes under 100 ms on a quiet Mac.
- [ ] The pull request lists the allocations that remain for each file, with the reason for each.
- [ ] The turn of Checksum's `files-32` that receives 32 files makes at most 1,561 allocations again, as it did before the page could hold thousands (1,959 since), or this plan names what the extra ones buy.
- [ ] In the turn of Checksum's `files-1000` that receives the files, adding the rows no longer costs more than starting the requests. `turns.effects_start_ns` holds the second. The rest of `engine_ns` and `apply_ns` is the first, and it is the larger one today.
- [ ] The count for each file is the same at 32, 300, 1,000 and 4,096 files, apart from the fixed cost of the turn.
- [ ] The pull request lists the bytes that a whole drop allocates at 32, 300, 1,000 and 4,096 files. The number of table writes equals the number of frames, and does not follow the files while results wait together.
- [ ] The scenario `files` of `bench/app` bounds the frames of a drop at 16, 256 and 4,000 files to the files divided by `N`, rounded up, and bounds the bytes of the whole drop.
- [ ] No frame's turn takes over 10 ms with 4,096 files, and a capture shows input handled between two frames.
- [ ] A request for an empty list answers once, with an empty list, and ends.
- [ ] A test ends the request in each way above and finds every descriptor closed.
- [ ] Not before Roc fixes `generic-record-write`: a frame allocates about the same bytes for each result at every size. Digests slower than a turn still arrive one to a frame, and each copies the table until then.
- [ ] A spec bounds the work of the turn, so that the count can't rise unseen, and the spec's limit for this turn is removed if it has one.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
