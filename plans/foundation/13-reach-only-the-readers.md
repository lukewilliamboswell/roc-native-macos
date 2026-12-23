---
title: Make a write reach only what reads it
area: foundation
kind: fix
size: M
depends_on: []
needs_roc_signals_release: yes
touches: [platform/Engine.roc, platform/main.roc, host/abi/Engine.swift, host/observe/, observatory/queries/growth.sql, bench/app/tests/specs/, docs/observatory.adoc, docs/specs.adoc]
---

Changing one text costs the same on a page of 5,000 texts as on a page of 50. Today the engine evaluates only that text, but first it asks each of the 5,000 whether it reads what changed.

The change is made in roc-signals and reaches this repository with a release.

## The cause

The engine keeps the mounted page as blocks. A block is the elements an app builds together. It holds its readers in two lists: the *holes*, which are the changing texts and attributes, and the *children*, which are the nested sites such as `state`, `when`, `each` and table views. Each reader has a mask of the layers of state and the cells it reads.

When a write reaches a block, `refresh` in `engine/Core.roc` goes through both lists and tests every mask against the write. The work grows with the width of the block, whatever changed. roc-signals already states this: its gates `cell-turn cell-flat` and `cell-turn fan-out` allow time that grows linearly.

It happens on every turn that writes a cell, starting at the root block. A turn that writes no cell skips the root and starts at the block of the state it wrote.

This is separate from the copies in `UPSTREAM_COMPILER_BUGS.md`. Those cost bytes, and the compiler causes them. This test allocates nothing, so no count in a capture shows it today.

## Where else it happens

| Place | The same scan? |
|---|---|
| The block of a local `state`, of a `when` or `switch` branch, or of a `remount_on` body | Yes. All of them use `refresh`, so one fix covers them. |
| The rows of an `each` or a table view, when nothing in a row reads what changed | No. One mask for the whole site is tested, and no row is visited. |
| The same rows, when something in a row does read it | Partly. Every row is a reader, so visiting each one is right. But each visited row then tests every hole of its template (`settle`), so the work is rows times holes. |
| One row whose item changed | Yes, over the holes of that row's template. |
| A keyed selection | No. The site's index finds the rows. It then tests the template's holes in each of them. |

## A write also passes every cell before its own

The scan is not the only cost that follows the size of an app. A store is a record of cells, and `Cells.map2` in `engine/Core.roc` keeps their values as nested pairs: the first cell beside a pair of the second and all the rest. A write of a cell takes apart and rebuilds each pair around it, so it costs one step for each cell that stands before it in the record. A read of a cell follows the same pairs.

In a dev build each step of a write is one allocation of about 290 bytes. The benches show it. `bench/app` got one more cell for its database scenario, which the other scenarios never use, and the bounds of these benches rose:

| Bench | Allocations with the cell | and with eight more before all others |
|---|---|---|
| `list`, a selection | 87 to 88 | 96 |
| `paged`, a range | 247 to 248 | 256 |
| `far-paged`, a range | 152 to 153 | 161 |
| `range-300`, a click that writes two cells | 124 to 126 | 142 |

With the new cell at the end of the record, `list` and `range-300` pass their old bounds. `paged` doesn't, because it writes the cell that was last and now has one more pair around it. So the order in which an app lists its cells decides what a click costs, and an app can't know that.

The index below does not change this. A write must cost the same wherever its cell stands and however many cells the store has. Choose the store's shape in roc-signals by measuring. It has to keep what `map2` gives: the record builder, a group of cells inside another, and a type for each cell.

## What the engine keeps

**A block keeps an index from each layer or cell to the positions of its readers.** It is built once, when the block has mounted, and is not written again:

- A reader's mask is fixed when it mounts. When a `when` changes its branch, the site stays at its position with the same mask, which already covers both branches.
- Because no turn writes the index, a turn cannot make the compiler copy it.

`refresh` then takes the positions listed for each layer and cell in the write, and visits only those. It keeps three rules it has today:

- Readers run in their order in the block, holes before children, so the commands are the same bytes as now.
- A reader of two things that changed runs once. The lists are in order, so merging them gives both rules.
- A field whose text the browser or the host has just changed is visited even if nothing it reads was written. The block keeps the position of that hole in place of a mark on each hole.

The settle check still visits everything, because finding a missed reader is its purpose.

**A row template keeps one such index for the whole site**, over its holes. The rows share it, so it costs nothing for each row. The positions are worked out once for each different set of changes in a pass, and not again for each row.

**A narrow block keeps no index** and tests its readers as now. For a few readers the test is cheaper than the index. Choose the limit by measuring, and make it a constant, so that the work stays bounded.

Cells share 256 bits in a mask. With more cells than that, a write also visits the readers of a cell that shares its bit, as it does today. The index does not change this.

### Rejected

- **One index for the whole page.** It finds a reader without walking down to it, but every mount and disposal must then update it, and a removed row would cost a search. An index in each block is dropped with its block.
- **Splitting wide blocks into groups with a joined mask.** The work still grows with the width, only more slowly.

## What it costs

- **Memory.** Each reader takes 4 bytes for each layer or cell it reads, and each different layer or cell in the block takes one small entry. A block of 5,000 texts that each read one cell needs about 20 KB. The masks stay, for narrow blocks and for the settle check.
- **A site inside a row** has a broad mask, because it stands for everything a later branch may read. Layers deeper than the block cannot be in a write that reaches it, so the index leaves them out.
- **Mounting.** One more pass over a wide block's readers, in proportion to what they read. A narrow block pays only the check of its width.

Measure both in roc-signals' `boot-scaling`, `row-mount-scaling` and `row-width-scaling` gates before choosing the limit. Mounting must stay linear, and a page of narrow blocks must request no more bytes than now.

## How the gates count it

Add one counter to the engine's work record: **readers tested**, the number of readers whose mask a turn tested or whose position it took from an index. It covers holes, children and the holes of a row's template. It is added once after each loop, as evaluations are.

In roc-signals:

- `cell-turn cell-flat` and `cell-turn fan-out` change from `Linear` to `Constant`, and their fixed examples require the same count of readers tested at both sizes.
- A new case changes one row's item in a site whose template has many holes. The count must not follow the number of holes.
- A new case writes a cell that one hole of each row reads. The count must follow the rows, and not rows times holes.
- A case that writes several cells read by overlapping readers checks that each runs once and in order.
- A write and a read of the first and of the last cell, in stores of 8, 64 and 200 cells, must allocate the same and take the same number of steps. An app's cells are fixed when it is built, so each size is a store of its own.
- The fuzz targets compare the indexed pass with the scan, which stays in the code for narrow blocks: the same commands, evaluations and final page.

In this repository:

- The host does not read the work record today. It reads this one counter and records it with the turn, as `readers_tested` in the capture's `turns` table.
- `growth.sql` judges it as `readers-tested`, beside the counts it has. The steps that change one thing in `breadth.scm` and `depth.scm` already declare `(expect-growth constant)`, so they hold the fix without a new spec.
- Record the counter first, and see those steps fail before the index is written. If one passes, its page has no wide block, and the bench needs a scenario with many texts in one.

## Performance

- **What can grow:** Readers in one block, holes in a row template, rows,
  layers and cells, both those that a write changes and those that only stand
  before them in the store. A write of a fixed size must not depend on the width of any
  block. What the index costs is in "What it costs".
- **Record:** Counter's specs for ordinary use, and the breadth and depth
  scenarios in `bench/app` at three widths each, with one for many texts in one
  block. The roc-signals gates are in "How the gates count it".
- **Expected cost:** `readers-tested` for a write is the same at every width,
  as a `(expect-growth constant)` bound. Commands, turns and views do not
  change. Mount stays linear, a narrow block requests no more bytes than now
  and a turn does not allocate or write the index.
- **Look for:** An index built or copied during a turn, one index for each row
  where the template can share one, and positions merged into a new list for
  each write.
- **Queries:** `turns` (`readers_tested`, which this adds), `allocations` and
  `compare` against a capture from before the change. Until the counter is
  recorded, no capture shows this scan.

The method is in [Show that it is
efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Done when

- A write to one cell tests the same number of readers at every width in the roc-signals gates and in `bench/app`.
- A write to a cell costs the same wherever the cell stands in the store, and however many cells the store has.
- The commands of every existing spec and fuzz example are the same bytes as before.
- roc-signals' complexity budget no longer allows the width of a block under "Write a local state" and "Write a store cell".
- Its captures show that it is efficient, as "Performance" asks: the pull
  request names the largest costs that remain with their reasons, and the best
  improvement left out.
