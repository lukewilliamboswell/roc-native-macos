---
title: Take a drop of 4,096 files in less time
area: files
kind: fix
size: M
depends_on: []
needs_roc_signals_release: yes
touches: [platform/Engine.roc, examples/checksum/, host/elements/, host/window/, bench/app/]
---

The turn that takes a drop in Checksum is a freeze, with 32 files as with 4,096: in
a dev build it is well over the 10 ms a turn may take. It has two parts with causes
of their own. The turn of the first digests is still over the target with 4,096
files, and letting go of what the drop left behind is a part of it.

## Measure first

Before any design, record the drop of 32 and of 4,096 files in Checksum once in a build with `--opt=speed`. The times below come from a dev build. If the turn of 32 files is within its target there, drop the part about the layout, and drop the plan if that of 4,096 files is no freeze.

## What is known

- **The first layout of the list** is over the target by itself, and takes about as
  long with 32 files as with 4,096. The drop puts the list in place of the empty
  page, and only the rows in sight get views. So its cost doesn't follow the drop,
  and nobody has traced where it goes.
- **The engine's part** follows the files. It is the smaller part with 32 files and
  the larger one with 4,096. The turn allocates 309,632 bytes with 32 files,
  2,435,178 with 1,000 and 9,909,789 with 4,096. The app makes a row for each file
  and gives them all to `Table.apply` in one list, so the number of writes is known.
- `Table.apply` doesn't use that number. The table's two dictionaries, its rows and
  its record of the turn's changes, start small and double until all fit. Each step
  allocates new storage, copies the entries and frees the old storage. With 4,096
  files the last steps ask for 524,336 and 576,768 bytes.
- **The turn of the first digests** has two parts that follow the files, both seen in
  a recording of every allocation. The write to the table lets go of the record of
  the drop's changes, two blocks of 524,336 and 576,768 bytes that the table keeps
  until its next write (`TableCore.begin_changes`). And Roc's runtime visits a dead
  list of 4,096 items of 144 bytes, to let go of what each item holds, before it
  frees the list. That list was made as the drop's turn began. By reading, it is the
  drop's list of files: Checksum holds it in `asking`, and sets that to an empty list
  in this turn. Later answers do neither.
- That turn also evaluates 27 rows for the first time, with five readings of text
  each. Every answer writes 256 of the 4,096 rows.
- Every answer has a stretch in the engine without any allocation, just before the
  rows in sight are worked out. It is longer in the first answer. It may be a walk
  over all rows, such as those of `TableCore.fold_entries`, but nothing shows that yet.

This plan removes walks that aren't needed, and changes nothing in `fold`.

## Work

1. In roc-signals, let `Table.apply` make room for its writes first. A list of
   writes to keys that the table already has must not make it larger: Checksum's
   digests write 256 of 4,096 rows in each turn.
2. Name the stretch without allocations, and whether the drop's list is what
   `asking` held, from a recording. The spans of the recording may need one more for
   it. If all rows are walked where the rows in sight or the rows written are
   enough, walk only those.
3. Trace the first layout of the list with 32 files. Find what is laid out or
   measured more than once, and fix it at its source.
4. Lower the bounds of `files-1000`.

## Performance

- **What can grow:** The files of a drop, and so the rows written in one turn.
- **Record:** `files-32` and `files-1000` of Checksum, a drop of 4,096 files, and
  the table benches of roc-signals.
- **Expected cost:** One allocation for each dictionary, whatever the number of
  files, and time in proportion to the files. The layout costs the rows in sight.
- **Look for:** Storage that doubles while the number of writes is known, and a view
  measured again whose size did not change.
- **Queries:** `turns`, `syncs`, `allocations` and `growth`.

The method is in [Show that it is
efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] A capture of 4,096 files shows no dictionary that grows by steps in the turn
  of the drop.
- [ ] The turn of the first digests takes at most 10 ms with 4,096 files, or the pull
  request names what is left, and why.
- [ ] A write of 256 rows to a table of 4,096 asks for no more bytes than before.
- [ ] The turn of the drop takes at most 10 ms with 32 files. With 4,096 files the
  pull request names what is left, and why.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull
  request names the largest costs that remain with their reasons, and the best
  improvement it leaves out with why.
