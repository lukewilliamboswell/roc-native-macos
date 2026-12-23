---
title: Report how far a file's digest has come
area: files
kind: feature
size: S
depends_on: []
needs_roc_signals_release: no
touches: [platform/FileInternal.roc, platform/Files.roc, host/effects/FileService.swift, host/effects/HttpService.swift, host/driver/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, models/effect_records.qnt, host/tests/, tests/star/files/, tests/apps/files, examples/checksum, bench/app, docs/services.adoc, docs/files.adoc, docs/specs.adoc, docs/architecture-services.adoc]
---

A person who checks a large download sees a bar that moves, and not only a spinner.
Today `File.sha256` answers once, at the end. The host reads the file in chunks of
64 KiB (`FileService.chunks`) and tells nobody how far it is.

## Proposed API

None is new. A digest supports the progress that an HTTP request has:

```roc
Engine.react(hashed).with_progress({ every_ms: 100 }, Engine.react_progress(|item, transfer| …))
```

`transfer.done` is the number of bytes digested, `transfer.total` is `Known` with the
length of the range, and `transfer.direction` is `Receiving`. A site without
`with_progress` costs what it does today.

## Host work

- `sha256` in `platform/FileInternal.roc` asks with `delivery: OneShotWithProgress`.
  The engine then sends the interval, at least 16 ms, with the request. The other file
  requests stay `OneShot`, and the host still refuses an interval for them.
- The digest's job keeps the bytes done in one atomic number. A chunk stores it and does
  nothing else: no post, no lock and no allocation.
- While a digest runs, a timer on the main thread reads that number once an interval and
  delivers it if it has changed. The timer starts when the digest gets its place, and not
  while it waits for one. It ends with the answer, a cancel or the teardown.
- HTTP and digests share the code that keeps a sample and delivers it at the interval.
  It moves out of `HttpService` and is not written twice.
- A digest that ends within the first interval sends no report. No report follows the
  answer.
- The capture records a report as `progress`, as it does for HTTP. `effect_records.qnt`
  allows it for a running digest.

## In a spec

`(http-progress …)` becomes a step that can name a pending digest too. The step answers
in place of the service, so the app can't tell. Nothing in the host asks whether a spec
runs.

## Tests

- A host test digests a file of many chunks with the clock held. It moves the clock by
  one interval and finds one report, whatever number of chunks was read.
- A cancel and a teardown between two reports send nothing more, and end the timer.
- The replay of `effect_records` covers a report before and after the start, and none
  after the end.

## Example

Checksum shows one bar for all its files: the bytes digested so far, of all their bytes.
At most four digests run at once, so the running ones fit in a small cell of their own.
A report doesn't write the table of files.

## Performance

- **What can grow:** the size of a file, the files digested at once, and how long a digest
  takes.
- **Record:** Checksum's `files-32` and `files-1000`, and a scenario in `bench/app` that
  digests a file of three sizes with the clock held.
- **Expected cost:** the reports follow the time and never the chunks read. With four
  digests at once and `every_ms: 100`, that is at most 40 small turns a second, each with
  the same work at every size of file and every number of files. Many small files send no
  report at all.
- **Look for:** a post for each chunk, a report that writes the table, a report that
  changes nothing on the screen, and a timer that runs on after its digest.
- **Queries:** `effects`, `turns`, `growth` and `allocations`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `with_progress` on a digest reports bytes done and the total, at most once an interval.
- [ ] The bench has the same number of reports at all three sizes for the same time, and
  the work of a report's turn is constant.
- [ ] The specs of Checksum with small files have the turns that they had before.
- [ ] No report comes after an answer, a cancel or a teardown.
- [ ] Checksum's bar moves in a spec, and the spec bounds the work of a report's turn.
- [ ] Its captures show that it is efficient, as "Performance" asks.
