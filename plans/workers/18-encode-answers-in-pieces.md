---
title: Encode what a job answers without copying what is already written
area: workers
kind: fix
size: M
depends_on: []
needs_roc_signals_release: yes
touches: [platform/Wire.roc, platform/Worker.roc, platform/main.roc, examples/contacts/, bench/app/, tests/star/services/, docs/services.adoc, docs/architecture-services.adoc, UPSTREAM_COMPILER_BUGS.md]
---

After this change a job can answer with a plain list of records of any length,
at a cost in proportion to the list. Today each text in an answer copies
everything written before it, so 3,000 rows of five texts request over 4 GB in
the build that ships. The same encoder writes a job's input and a stream's
updates, and an input is encoded on the main thread.

## What it costs today

Allocations and bytes for one more item, with Roc 0.1.0 and `--opt=speed
--specialize=no`, which is how an app ships. A row has five short texts:

| | A text, in 100 to 300 | A row, in 100 to 300 | A row, in 1,000 to 3,000 |
|---|---|---|---|
| Engine at c0a52dae | 8 / 5,131 | 143 / 180,863 | not measured |
| Without the sorting | 6 / 4,971 | 32 / 171,314 | about 2,000,000 bytes |
| Output in pieces | 2 / 1,378, in 1,000 to 9,000 | not measured | 10 / 3,380 |

The last line is a small encoder with pieces of 1 KiB. It wrote the same bytes
for the rows as `WireCodec`. The 2,000,000 bytes were measured with one more
layer of functions removed, which hardly changes bytes. `--opt=dev` is about the same. With
specialization, a whole encode is 1 or 2 allocations, but Roc 0.1.0 can't ship
an app that way (`specialized-wrong-write`).

The eight allocations of a text are:

- two for sorting keys, in a second pass over the output that also runs when it
  has no map;
- one for the functions that `WireCodec` puts around each of roc-cbor's;
- three that go when roc-cbor carries no state for its caller. The likely cause
  is that the type of that state is a type variable there, which a build that is
  not specialized puts in a box;
- two that any derived encoder makes: a function for the item, and the copy of
  the output ([roc#13667](https://github.com/roc-lang/roc/issues/13667)).

The state of a derived encoder arrives shared, so its append copies the list.
That can't be avoided on 0.1.0. How much is in that list can.

## The change

1. **Sort only what is compared.** The engine commit "Sort a worker payload's
   keys only where bytes are compared" does this. Here, a preparation's `send`
   in `platform/Worker.roc` calls `encode_key_with_handles`, since the host
   compares an input that isn't kept by its bytes. All other calls stay.
2. **Write in pieces.** `WireCodec` in roc-signals gets a writer of its own, in
   place of roc-cbor's carried one. Its state is a concrete record: a short
   tail, the full pieces before it as a linked list, and what `Held` has now.
   An item that finds the tail over 1 KiB closes it and starts another. The
   pieces are joined once, at the end. An append then copies 1 KiB at most, or
   the item itself when that is longer.
3. **Keep roc-cbor for the format.** It still reads and checks every payload. The
   writer needs only heads, text, byte strings and numbers. If roc-cbor offers
   no function that appends one number to a list, ask for that there, and don't
   write a second encoder of floats.
4. **Let Contacts send its list.** `Contact.Batch` exists only because of the
   copy. Remove it, and send `List(Contact)`, unless Contacts keeps its book in
   SQLite by then.

`Enc` and `Items` stay opaque, and what an app writes by hand stays the same.
The writer counts items as roc-cbor's does, so a wrong count still stops with
the task's name.

A `TODO` at the pieces links roc#13667. The compiler fix is in no numbered
release yet, and a later nightly still copied for a list of records. When a
release copies neither, one list takes the place of the pieces.

## Tests

- roc-signals: `wire-encode-scaling` passes for all five shapes without its
  entries in `Scaling.known_defects`, and its limits for a row go down to what
  is counted. The `wire` property and the pinned bytes stay as they are. Texts
  just under, at and over a piece, and one longer than several pieces, come back
  equal.
- `tests/star/services`: `worker-message-encode` declares `max_growth: Linear`
  for records.
- `bench/app`: a scenario `answers`, in which one job answers with 100, 1,000
  and 10,000 records and the page shows how many there are. Each step declares
  `(expect-growth linear)`, and the job's bytes are bounded by `linear` too.

## Documentation

- `docs/services.adoc`: a job may answer with a list of records. Take out advice
  that exists because of the copy.
- `docs/architecture-services.adoc`: how a payload is written, and which one is
  sorted.
- `UPSTREAM_COMPILER_BUGS.md`: `record-list-codec` names the pieces as its
  workaround and loses the part about Contacts.

## Performance

- **What can grow:** the items of an input, an answer or an update, the fields of
  each, their length, and the depth of lists in lists. Allocations and bytes for
  an item must not depend on how many come before it.
- **Record:** `answers` and `kept` in `bench/app`, in `--opt=dev` and once as an
  app ships. For ordinary use, the import of Contacts and the decode of Releases.
- **Expected cost:** 2 allocations for a text and about 10 for a row of five,
  with at most two pieces' bytes for each. An answer of `kept`, 100 texts, goes
  from 815 allocations to about 215.
- **Look for:** a piece copied again when the pieces are joined, a tail that stays
  long after a long text, and a box around the state in a list within a record.
- **Queries:** `workers` (`alloc_calls`, `alloc_bytes` of each task),
  `allocations`, `growth`, and `compare` with a capture from before.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Done when

- [ ] The tests above pass, and no known defect is listed for `WireCodec`.
- [ ] A job that answers with 10,000 records makes the same allocations for each
      as one that answers with 100, in the build that ships.
- [ ] Contacts has no codec of its own for its list, or keeps the book in SQLite.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull
      request names the largest costs that remain with their reasons, and the
      best improvement left out.
