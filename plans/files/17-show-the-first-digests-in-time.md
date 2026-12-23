---
title: Show the first digests of a drop within a frame
area: files
kind: fix
size: S
depends_on: []
needs_roc_signals_release: no
touches: [examples/checksum/, host/elements/, bench/app/, UPSTREAM_COMPILER_BUGS.md]
---

Checksum takes the digests of a drop in frames of up to 256. The turn that
shows the first frame can take longer than the 10 ms a turn may take. With 32
files it is inside, with 1,000 it is at the limit and with 4,096 it is over. The
turns after it are well inside.

## What is known

- The first frame changes the text of every row in sight, and the later ones
  change rows that are not drawn. Part of the turn's time is layout of those
  rows. The rest is the engine, which writes the table and the text.
- The engine's part grows with the table. The first frame allocates 225,428 bytes
  with 32 files, 1,089,425 with 1,000 and 2,380,218 with 4,096. A later full frame
  allocates 598,515 with 1,000 and 1,314,876 with 4,096. So the first one
  allocates about a megabyte more than the next with 4,096 files, and nobody has
  traced it.
- The size of a frame is not the cause. A smaller frame changes the same rows.
- A drop has one request in flight, for 32 files and for 4,096. In the builds that
  ship, an answer copies the table of the requests in flight (`one-value-twice` in
  `UPSTREAM_COMPILER_BUGS.md`), so that copy has one entry here.
- A frame gives its rows to `Table.apply`, because each write in a loop would copy
  the table in the builds that ship.
- Each frame copies the table of files once, in dev builds and in the builds that
  ship, so its bytes follow the rows of the table as well as the results. Roc
  0.1.0 is the cause (`generic-record-write` in `UPSTREAM_COMPILER_BUGS.md`), and
  the copy stays while we use that version. Checksum gets no workaround. The
  later frames of 4,096 files stay well under 10 ms with the copy.

## Work

1. Record Checksum's `files-32` and `files-1000` with the layout and the engine
   of the day, and read the turn of the first answer.
2. Find what the first frame allocates that the next one doesn't, and remove what
   follows the table.
3. If its layout is still over its share, find what measures a row again whose
   text changed and whose size did not, and fix it there.
4. When a later Roc no longer copies the table, bound the bytes of
   a frame in `files-1000` by its results.

## Performance

- **What can grow:** The rows in sight, the results in one frame and the rows of
  the table.
- **Record:** `files-32` and `files-1000` of Checksum, a drop of 4,096 files, and `digests-4000` of
  `bench/app`, which has the frames without the rows.
- **Expected cost:** One layout pass in proportion to the rows in sight. No cost
  that follows the files of the drop, apart from the copy named above.
- **Look for:** A row measured more than once in a pass, and a row laid out
  whose size did not change.
- **Queries:** `turns`, `findings`, `allocations` and `growth`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] No turn that takes digests is over 10 ms with 32 or with 4,096 files.
- [ ] Not before the table is written in place: a frame allocates about the same
  bytes for each result at every size of the table, and a spec bounds them.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull
  request names the largest costs that remain with their reasons, and the best
  improvement left out.
