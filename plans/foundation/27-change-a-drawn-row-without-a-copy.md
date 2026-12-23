---
title: Change a drawn row without copying the others
area: foundation
kind: fix
size: S
depends_on: ["Change many views in one turn cheaply"]
needs_roc_signals_release: yes
touches: [platform/main.roc, docs/architecture-views.adoc]
---

A turn that changes one or two rows of a table view costs the same however many rows the view draws. A person who clicks through a long list that is drawn whole pays for the rows that change, and for no others.

The work is in roc-signals. This repository takes its release and checks what an app gains.

## What it costs today

The gate `view-selection-scaling` of roc-signals compares one turn at two sizes. In a build of general functions, such as `--opt=dev` and the `--opt=speed --specialize=no` that an app ships with, six of its cases are excused for asking for more memory with more rows drawn: `keyed`, `keyed-maybe`, `keyed-table`, `select-row`, `add-row` and `key-press`. Each evaluates one or two rows.

All six grow by the same 40 bytes for each drawn row, measured with `--opt=dev` between 1,536 and 6,144 rows and between 3,072 and 12,288. `key-press-scrolled` draws 40 rows of a table of any size and doesn't grow. So the cost follows the rows drawn and not the table, and the six probably have one cause.

`Scaling.known_defects` excuses them as a fault of the compiler, which copies a large value where it could change it in place. It has no excuse for a specialized build. The compiler may be the whole cause, but that hasn't been shown for these cases.

## The suspicion

The view may still hold the lists of its drawn rows while a turn writes them. A list that something else holds can't be changed in place, so the first write copies it.

"Change many views in one turn cheaply" found exactly that in a state: the site used one value of its captured record again after it had handed on its block. In a build of general functions this kept the whole record, and the write of one text copied all the texts of the block. It also looked like the compiler's copy, and it went away when the site moved the value first.

`view_inst` in `engine/Core.roc` has the same form. It takes its columns, its settings and its index of rows from one captured record, writes the columns, and uses the settings and the index again afterwards.

## The change

- **Find what holds the columns.** Take the later uses away one at a time in a copy of the engine, and see with which one the 40 bytes go.
- **Let go before the write.** Move what the view needs afterwards out of the record first, as a state does now. The rule is in `engine/design.md`: a site lets go of its block before it hands it on.
- **Look at the same form in `each_inst`**, which draws rows without a table.
- **If nothing in the engine holds them,** the compiler is the cause. Then a reproducer without the engine goes into the table of compiler limitations, and the excuse names it.

## Tests

- The six cases of `view-selection-scaling` pass in every build, without an excuse.
- Their entries leave `Scaling.known_defects`: the six of `view-selection-scaling`, and the six of the same names that begin with `view-selection`, which are the benches of the same turns.
- The other entries of that group are `view-window-scaling move`, `view-query-scaling together-kept`, `table-reclaim-scaling after-many-t` and `after-one`, and their benches. Those that pass as well leave with them.
- The models of the selection and of table views in roc-signals still agree with the page.

## Performance

- **What can grow:** Rows that a view draws. A turn that changes a few of them may not depend on how many there are.
- **Record:** The gate at both of its sizes, in dev, in size and in `--opt=speed --specialize=no`. In this repository, a scenario of `bench/app` that selects a row in a long list, before and after.
- **Expected cost:** The same bytes at every number of drawn rows, within the 64 that the gate allows. The evaluations and commands stay as they are.
- **Look for:** Another list of the view that is copied once the first is not, and a value that is boxed only to let go of it.
- **Queries:** `turns`, `allocations`, `growth`, and `compare` with a capture from before.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Done when

- [ ] The six cases pass in every build and have no entry in `Scaling.known_defects`, or a reproducer without the engine shows that the compiler makes the copy.
- [ ] The platform names the release of roc-signals that has the change.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
