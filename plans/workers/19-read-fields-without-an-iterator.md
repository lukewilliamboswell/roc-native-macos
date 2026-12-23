---
title: Read a record of a worker payload without an iterator for each field
area: workers
kind: fix
size: S
depends_on: []
needs_roc_signals_release: yes
touches: [roc-signals (engine/WireCodec.roc, fuzz/wire/, scripts/), platform/main.roc]
---

A page reads a long answer with one allocation for each record, where it now makes one more for each field. The page decodes an answer on the main thread, so this work delays a click.

## What happens now

The engine's `WireCodec` reads a payload with roc-cbor and refuses fields that the type doesn't have (`unknown_fields: Reject`). With that option, `Cbor.parse_record_field` leaves its short path. For each field it checks the name's UTF-8, makes an iterator with `FieldNames.for_size`, and compares names until one is equal. The iterator is an allocation. Without the option, roc-cbor hands the name to the derived parser (`TryField`), which matches it and allocates nothing.

Counts from `worker-message-decode` in `tests/star/services/perf.roc`, in the build that apps ship with, for records of three fields and 66 bytes:

| | For each record |
|---|---|
| Instructions | 20,500 |
| Allocations | 4, of which 3 are the iterators |
| Bytes requested | 440, of which 264 are the iterators |

`Cbor.parse_record_field` and what it calls take about a third of the samples of the profile.

## The change

The change is in the engine's `WireCodec`. roc-cbor stays as it is.

- Open the reader with `unknown_fields: Skip`. roc-cbor then takes its short path and answers `TryField` with the name.
- Refuse in `WireCodec.Format.skip_record_field`, which now passes the entry on to roc-cbor. It answers `Cbor.invalid_value` instead.
- Leave the other options alone. `duplicate_keys` stays `Reject`, and there are no `Camel` names, `null_as_absent` or tags to ignore, so nothing else can be skipped.

In Roc 0.1.0 the parser that the compiler derives for a record calls `skip_record_field` in one case only: no field has the name. That holds for both ways that the compiler builds one (`postcheck/boxy/codec.zig` and `postcheck/monotype/lower.zig`). So counting the fields that were read is not needed. The refusal then depends on code that the compiler generates. The tests below hold it.

The error now names the position of the value and not of its key. No code reads that position, because the platform treats any refusal as a broken contract.

A parser written by hand that calls `skip_record_field` on purpose is refused after this, where it skipped an entry before. That is stricter, and nothing here or in roc-signals does it.

Encoding is not part of this plan. `specialized-crashes` in `UPSTREAM_COMPILER_BUGS.md` says why it stays expensive.

## Tests

A record must never be accepted that is refused today. Each case below is a test that runs in a development build and in the build that apps ship with (`--opt=speed --specialize=no`), in every check of roc-signals. Both use the parser of `codec.zig`, compiled in two ways. The one of `lower.zig` is in builds with `--specialize=yes`, which the driver makes at speed, so run the cases there too. Write them once, as fixed examples of the driver's `wire` target, and have the driver build that target for each. A new Roc release then cannot change the generated code without a failing test. Each of these is refused before and after the change:

- An unknown field that is first, in the middle or last, and one that is the only entry.
- An unknown field beside all of the known ones, and in place of an optional one.
- An unknown field in a record inside a list, a dictionary's value, a tag's payload and another record.
- A name that differs from a field only in case, by one character, or by being longer than 255 bytes, and an empty name.
- A name that is not UTF-8, a key that is not text, and a known field that comes twice.
- A record that lacks a required field and has an unknown one.

The `wire` target already encodes each value that it reads from random bytes again and compares the bytes, so a field that was skipped fails there. Run its random inputs once. The limits of `wire-encode-scaling` for reading go down.

## Performance

- **What can grow:** Records in an answer, and fields in a record.
- **Record:** `payloads` in `bench/app` at its three sizes, before and after.
- **Expected cost:** One allocation for each record read, whatever its number of fields. Encoding stays as it is.
- **Look for:** An allocation for each field in the turn that applies the answer.
- **Queries:** `allocations`, `workers`, `growth`, and `compare` between the two recordings.

The method is in [Show that it is
efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Done when

- [ ] Reading a record allocates the same for three fields as for ten.
- [ ] Every case under "Tests" is refused in a development build, in the build
  that apps ship with and in a specialized one, and roc-signals' check runs all three.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull
  request names the largest costs that remain with their reasons, and the best
  improvement left out.
