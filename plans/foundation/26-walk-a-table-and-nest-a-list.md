---
title: Walk a table, and nest a list in a row, without repeated work
area: foundation
kind: fix
size: M
depends_on: ["Make the template of a branch in a row once"]
needs_roc_signals_release: yes
touches: [platform/main.roc, examples/contacts, bench/app, docs/lists.adoc]
---

A search over a table costs what the rows it finds cost, and a list inside each row of another list costs what its own rows cost. Both changes are made in roc-signals, and no app changes its code.

Two costs are left after "Make the template of a branch in a row once". They are counted in builds of general functions, which are what the tool makes in every profile.

**`Table.fold` allocates for each row.** `TableCore.fold` gives the dictionary under the table a step of its own, which takes the row out of its entry and calls the step of the app. In the turn of a search in Contacts, that step makes 601 allocations, one a contact, which is most of the turn. Clearing the search makes 214 there.

**A list in a row makes its templates again for every outer row.** The template of an inner row, and of each branch in it, belongs to one inner list. So it is described, checked, compiled and sent once for each outer row, although it is the same each time. An outer row with one inner row that has a branch takes 76 allocations and 13,185 bytes to mount.

## The change

**The walk calls the app's step without a new value for each row.** First find out what is allocated. The gate `table-walk-scaling` already holds a walk that only reads to a constant number of allocations, and passes. It sums numbers, so the size of the state or what the step holds must make the difference. Then choose between giving the dictionary a step that needs no wrapper, and walking the entries by position. `OrderedTable.fold` gets the same check.

**The templates of an inner list belong to the outermost list.** They are kept where the templates of branches are kept, by the place of the inner list in the template of the outer row, and the first inner row that is shown makes them. They go when the outermost list goes, not with the outer row that made them. A list in a branch in a row takes part too.

What stays as it is: a list whose template function is made again with other values, such as one inside a `state`, if those values change what the template says. The engine's design states where that line is.

## Counts must stay right

A walk can start from its own table, as in `table.fold(table, |left, key, _| left.remove(key))`. Roc 0.1.0 can count one holder too few when a call gets one value twice ([`one-value-twice`](../../UPSTREAM_COMPILER_BUGS.md)), so the walk now keeps its table in a record of its own. A step without an allocation must not lose that: the walk still visits the rows that the table had, whatever the step writes, and gives back all it took. This is checked in the build that ships, `--opt=speed --specialize=no`, and not only in dev.

## Tests

- **`table-walk-scaling`** gets a walk whose state is larger than a number, and one whose step holds values. Both allocate the same at n and 4n rows. Its cases that write the table they walk stay, and the whole target runs in dev, size and `--opt=speed --specialize=no`.
- **`row-mount-scaling`** gets rows with an inner list, with and without a branch in its rows, at three numbers of outer rows. The allocations and command bytes of each further outer row are constant.
- **`row-cost`** gets an outer row with one inner row. Its limits are set from the measurement, with a reason for each allocation that remains.
- **`branch-templates`** has a list in a branch in its rows. It gets one directly in the row too, and outer rows that go while others stay. A page without templates must show the same after every event.
- **`structure`** keeps its count model right: a template is made once for each place, not once for each outer row.

## Performance

- **What can grow:** the rows of the table that is walked, the outer rows that are drawn, and the inner rows in each.
- **Record:** Contacts `no-match`, before and after, for the turn of the search and the turn that clears it. In `bench/app`, a list with a list in each row, at three sizes.
- **Expected cost,** in dev, counted in `no-match`:

| Turn | Allocations now | Expected |
|---|---|---|
| The search | 925 | 324 |
| Clearing it, which draws 64 rows | 5,259 | 5,045 |

- **What remains in clearing the search** isn't part of this plan. It is the reading of each row's signals through `map` and `field`, the texts that Contacts builds for its rows, and an iterator for each text that is written.
- **Command bytes:** clearing the search sends 16,889 now, and as many afterwards, because Contacts has no list in a row. In the new bench, a further outer row sends its values and no template.
- **Look for:** a copy of the table that a walk makes to be safe, a list of templates that is copied when one is added, and a template kept for an outermost list that has gone.
- **Queries:** `allocations`, `turns`, `growth`, and `compare` with a capture from before.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Done when

- [ ] A walk of a table or an ordered table allocates the same few times at every size, whatever its state and its step hold.
- [ ] A walk that writes the table it started from gives the model's rows in dev, size and the build that ships.
- [ ] The templates of an inner list are made once for the outermost list, and the engine's design says what is left out.
- [ ] The gates hold the allocations and command bytes for each outer row constant at three sizes.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
