---
title: Pass a record between a page and a job with fewer allocations
area: workers
kind: fix
size: M
depends_on: []
needs_roc_signals_release: yes
touches: [roc-signals (engine/WireCodec.roc, fuzz/wire/, fuzz/wire-encode-scaling/, scripts/), platform/main.roc]
---

A page encodes a job's input and decodes its answer on the main thread, so each record that crosses delays a click. Both cost more for each record than they need to. Encoding comes first, because it is the larger half.

Counts of `payloads` in `bench/app`, for records of five texts. They are the same in a development build and in the build that apps ship with (`--opt=speed --specialize=no`).

| For each record | Allocations | Bytes requested |
|---|---|---|
| Encoding | 20 | 6,400 |
| Decoding | 6 | 860 |

The turn of the click has one allocation more for each record, which is the app's own list.

## Encoding

### What happens now

`WireCodec` appends to the end of what it has written, the `tail`, which holds up to 256 bytes before it becomes a piece. A derived encoder of Roc 0.1.0 passes its state on shared ([roc#13667](https://github.com/roc-lang/roc/issues/13667)), so the first append of each step copies the tail. A record of `k` fields makes `3k + 5` allocations. We counted records of one, two and four fields, with numbers and with texts, and traced the callers for a record of four numbers:

| Allocations | For a record of five | What they are |
|---|---|---|
| `2k + 1` | 11 | Copies of the tail, of up to 520 bytes: one for the record's head, one for each field's name and one for each value. They are more than half of the bytes. |
| `k` | 5 | A block for each field, most likely the closure that writes its value. It grows with the number of fields, as it would if it holds the whole record. |
| 4 | 4 | Blocks of 80 to 304 bytes for the item of the list and for the record. One is a closure. The code that makes the others finds out at run time what type it handles. |

### The change

Write a name together with its value, so that one append copies the tail for both. `add_field` keeps the name in the state, and the writer of the value puts it before the value. A record's head waits in the same way for its first field, as the head of a list already waits for its first item (`Later`). A container without items writes its head when it closes. That leaves `k` copies. This has not been tried.

A name that waits is a `Str` that the program already holds, so keeping it should allocate nothing. The bytes stay the same. The places and the counts in `Held` are checked as before, and an encoder written by hand that keeps an old state is still found out.

Then try pieces shorter than 256 bytes. Each copy gets smaller, and each piece costs an allocation. Keep the length that requests the fewest bytes without making more allocations for each record than below.

The other blocks are made by code that the compiler generates. They stay until apps can ship with `--specialize=yes`. `specialized-crashes` in `UPSTREAM_COMPILER_BUGS.md` says why they cannot now.

### Tests

The bytes of every type in the driver's `wire` target are those of before, in a development build, in the build that apps ship with and in a specialized one. Fixed examples hold what waits: an empty record, list, dictionary and tag, each alone and as a field's value; a record as the first field of a record; a handle and a byte string as a value; a name of 24 bytes or more, and one that fills a piece exactly. An encoder written by hand that adds a name twice, or none, is refused as today.

## Decoding

### What happens now

The engine's `WireCodec` reads a payload with roc-cbor and refuses fields that the type doesn't have (`unknown_fields: Reject`). With that option, `Cbor.parse_record_field` leaves its short path. For each field it checks the name's UTF-8, makes an iterator with `FieldNames.for_size`, and compares names until one is equal. The iterator is an allocation. Without the option, roc-cbor hands the name to the derived parser (`TryField`), which matches it and allocates nothing.

Counts from `worker-message-decode` in `tests/star/services/perf.roc`, in the build that apps ship with, for records of three fields and 66 bytes:

| | For each record |
|---|---|
| Instructions | 20,500 |
| Allocations | 4, of which 3 are the iterators |
| Bytes requested | 440, of which 264 are the iterators |

`Cbor.parse_record_field` and what it calls take about a third of the samples of the profile.

### The change

The change is in the engine's `WireCodec`. roc-cbor stays as it is.

- Open the reader with `unknown_fields: Skip`. roc-cbor then takes its short path and answers `TryField` with the name.
- Refuse in `WireCodec.Format.skip_record_field`, which now passes the entry on to roc-cbor. It answers `Cbor.invalid_value` instead.
- Leave the other options alone. `duplicate_keys` stays `Reject`, and there are no `Camel` names, `null_as_absent` or tags to ignore, so nothing else can be skipped.

In Roc 0.1.0 the parser that the compiler derives for a record calls `skip_record_field` in one case only: no field has the name. That holds for both ways that the compiler builds one (`postcheck/boxy/codec.zig` and `postcheck/monotype/lower.zig`). So counting the fields that were read is not needed. The refusal then depends on code that the compiler generates. The tests below hold it.

The error now names the position of the value and not of its key. No code reads that position, because the platform treats any refusal as a broken contract.

A parser written by hand that calls `skip_record_field` on purpose is refused after this, where it skipped an entry before. That is stricter, and nothing here or in roc-signals does it.

### Tests

A record must never be accepted that is refused today. Each case below is a test that runs in a development build and in the build that apps ship with (`--opt=speed --specialize=no`), in every check of roc-signals. Both use the parser of `codec.zig`, compiled in two ways. The one of `lower.zig` is in builds with `--specialize=yes`, which the driver makes at speed, so run the cases there too. Write them once, as fixed examples of the driver's `wire` target, and have the driver build that target for each. A new Roc release then cannot change the generated code without a failing test. Each of these is refused before and after the change:

- An unknown field that is first, in the middle or last, and one that is the only entry.
- An unknown field beside all of the known ones, and in place of an optional one.
- An unknown field in a record inside a list, a dictionary's value, a tag's payload and another record.
- A name that differs from a field only in case, by one character, or by being longer than 255 bytes, and an empty name.
- A name that is not UTF-8, a key that is not text, and a known field that comes twice.
- A record that lacks a required field and has an unknown one.

The `wire` target already encodes each value that it reads from random bytes again and compares the bytes, so a field that was skipped fails there. Run its random inputs once. The limits of `wire-encode-scaling` go down, for writing and for reading.

## Performance

- **What can grow:** Records in an input or an answer, and fields in a record.
- **Record:** `payloads` in `bench/app` at its three sizes, before and after.
- **Expected cost:** At most `2k + 4` allocations for each record of `k` fields that is written, and one for each record read, whatever its number of fields.
- **Look for:** Copies of the tail in the turn that sends the input, and an allocation for each field in the turn that applies the answer.
- **Queries:** `allocations`, `workers`, `growth`, and `compare` between the two recordings.

The method is in [Show that it is
efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Done when

- [ ] Writing a record of five texts takes at most 14 allocations and 4,500 bytes, where it takes 20 and 6,400 now.
- [ ] Reading that record takes one allocation and at most 450 bytes, and one of ten fields takes no more allocations than one of three.
- [ ] The bytes of a payload are the same as before.
- [ ] Every case under the tests of decoding is refused in a development build, in the build
  that apps ship with and in a specialized one, and roc-signals' check runs all three.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull
  request names the largest costs that remain with their reasons, and the best
  improvement left out.
