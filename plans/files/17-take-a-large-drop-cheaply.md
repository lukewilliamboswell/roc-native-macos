---
title: Take a drop of thousands of files cheaply
area: files
kind: fix
size: M
depends_on: []
needs_roc_signals_release: no
touches: [platform/FileInternal.roc, platform/ServiceWire.roc, host/effects/Files.swift, host/core/Requests.swift, examples/checksum/, docs/services.adoc]
---

A page can hold 4,096 files, and Checksum asks for the digest of each one in the turn that receives them. That turn is over its target, and on a busy Mac it can be a freeze to `findings`. The spec `examples/checksum/tests/specs/report-frees-its-file.scm` records it. The engine and the app's Roc take the larger part, applying one request for each file comes next, and layout is the smallest.

It makes 45,881 allocations of 22.4 MB in all, which is 11 allocations and 5.4 KiB for each file. The cost follows the number of files, so nothing in it grows too fast. Each file costs too much.

## What is known

- `put_range` in `platform/FileInternal.roc` appends to a payload that starts empty or with one byte, so each request allocates its payload several times. The size is known in advance, so the payload is allocated once.
- Checksum used to build a new table for each drop. That turn made 41,759 allocations. Inserting each file makes more allocations, and yet the engine and Roc take less time. The capture must explain both.
- The table itself is a small part. Inserting 4,096 rows makes 4,154 allocations with roc-signals 0.10.0, and 58 with its commit 87d78c64.
- Each answer copies the table of files to change one row. With 4,096 files an answer allocates 1,345 KiB, and with 32 about 64 KiB. All the answers of a drop together therefore cost more than in proportion to its files. Whether the table, its cell or a closure over it makes the copy is not known. `UPSTREAM_COMPILER_BUGS.md` has a compiler bug in which a closure over a table copies it.

## Work

1. Give each payload in `FileInternal` its full size when it is made.
2. Record the spec with sampled allocations, and give each of the allocations that remain for a file to its cause: the entry that is decoded, its handle, its row, its request, or the record of the request in the engine.
3. Remove what no file needs. A cause in the engine is fixed in roc-signals.
4. Find what copies the table for an answer, and change the row in place.

The page still takes the whole drop in one turn. Taking it in parts is a separate decision, made only if this plan does not reach its target.

## Performance

- **What can grow:** the files in one drop, and the requests that one turn starts.
- **Record:** `files-32`, `many-files`, `files-1000` and `report-frees-its-file` of Checksum, before and after.
- **Expected cost:** a fixed number of allocations and bytes for each file, each with a reason.
- **Look for:** a payload that grows by appending, a closure for each request that holds more than its file, and a record copied for each request.
- **Queries:** `allocations`, `turns`, `growth` and `findings`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] The turn that receives 4,096 files takes under 100 ms on a quiet Mac.
- [ ] The pull request lists the allocations that remain for each file, with the reason for each.
- [ ] The turn of Checksum's `files-32` that receives 32 files makes at most 1,561 allocations again, as it did before the page could hold thousands (1,959 since), or this plan names what the extra ones buy.
- [ ] The count for each file is the same at 32, 300, 1,000 and 4,096 files, apart from the fixed cost of the turn.
- [ ] An answer allocates about the same bytes with 32, 300, 1,000 and 4,096 files.
- [ ] A spec bounds the work of the turn, so that the count can't rise unseen, and the spec's limit for this turn is removed if it has one.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
