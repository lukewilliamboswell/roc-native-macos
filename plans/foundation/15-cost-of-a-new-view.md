---
title: Give each new view a fixed, small cost
area: foundation
kind: fix
size: L
depends_on: [Make a write reach only what reads it]
needs_roc_signals_release: yes
touches: [platform/Ui.roc, platform/Engine.roc, platform/main.roc, host/elements/, host/tests/, bench/app/, tests/star/ui/, tests/apps/, UPSTREAM_COMPILER_BUGS.md, docs/ui.adoc, docs/architecture-views.adoc]
---

Counter shows 12 views. To mount them, Roc makes 899 allocations and asks for 173 KB, to send 2.7 KB of commands. Nearly all of it is thrown away in the same turn. Once this lands, a new view costs a few allocations and a few hundred bytes, and a gate keeps it there.

## What it costs today

Each figure is the cost of one more view on a page, counted by roc-star in a `--opt=dev` build. "General" is `--specialize=no`, which is the default. "Specialized" is `--specialize=yes`.

| View | Commands, bytes | General: allocations / bytes | Specialized: allocations / bytes |
|---|---|---|---|
| An element with no attributes | 30 | 13 / 2,511 | 2 / 271 |
| `Ui.text`, every default | 154 | 45 / 8,595 | 17 / 4,539 |
| `Ui.text`, one prop set | 183 | 54 / 9,195 | 21 / 4,595 |
| `Ui.vstack`, every default | 252 | 89 / 15,175 | 35 / 8,679 |
| `Ui.vstack`, one prop set | 253 | 89 / 15,175 | 35 / 8,679 |
| `Ui.text_s`, every default | 406 | 131 / 25,338 | 52 / 16,346 |
| `Ui.button`, every default | 348 | 112 / 25,004 | 45 / 17,100 |
| Counter, whole | 2,741 | 899 / 173,088 | 353 / 170,616 |

A stack costs the same with one prop set as with none, because it sends all seven either way. The cost follows the number of attributes, not the number of views.

The grid bench shows the same cost at size. `grid-60` mounts 3,600 cells, each with its own view, and that mount is a freeze. Its spec accepts it with a limit that names this plan.

## The causes

They are in order of size. Each was tried in a copy of the engine and of `Ui.roc`, and the figures below come from those trials.

1. **Each attribute's name is checked and built again, twice.** `resolve_attribute` in `engine/Core.roc` turns the name into bytes, lowers its case, makes a new string, checks its grammar and checks its namespace. It runs once in `check_element_attrs` and again in `mount_attr`. The element's own name goes through the same steps once. This is most of the allocations in a specialized build: without it a stack goes from 35 to 5.
2. **An attribute is 224 bytes wide, and its list is copied.** An attribute can be a fixed value, a signal or a pair of a handler and a signal, and every one takes the room of the largest. The signal forms hold the whole signal in the attribute, so every attribute, fixed ones too, is that wide, and each growth of a list copies it. `element_named` then copies each list by appending to an empty one, which grows it several times. `Ui.roc` joins two to four lists before that. This is most of the bytes: a stack asks for 7,680 bytes before it is mounted.
3. **Defaults are sent.** A stack sends seven attributes that nobody set. The host already uses the same values when an attribute is absent (`Host.configure` in `StackKind.swift`). `Ui.text` leaves out most of its defaults, which is why it costs half as much as a stack.
4. **Each element prepares error messages it does not need.** `mount_element` makes a closure for each check, to say where the element is if the check fails. The closures hold the whole description. With no checks at all, a general build makes 4 fewer allocations an element and asks for 1,392 fewer bytes.
5. **Each command is written through a closure**, which holds its operands. In a general build that is one allocation for each attribute and each element.

### A sixth cause, which is the compiler's

A page that uses a store can cost far more, as `bench/app` does. In a store of 13 cells, one more text that reads a cell costs 276 allocations, and one more button that writes a cell costs 338. When `cells` has a type annotation they cost 52 and 114.

The cause is in `UPSTREAM_COMPILER_BUGS.md`, "A top-level value with an open type is evaluated at every reference". Each use of `cells` builds the whole record again, so the cost grows with the number of cells times the number of uses. The examples have the annotation. `bench/app` and most apps in `tests/apps/` do not. This probably explains most of the 4,000 to 5,000 allocations of a bench page before its first item, but that page has not been measured with the annotation.

## The change

In roc-signals:

- **Fold a name's case once, when it is made.** `Web.AttrName` and `Web.Tag` keep whether their spelling is already lower case. A literal is checked while compiling, so an ordinary name costs nothing at mount. Resolve each attribute once, and use the result for both the checks and the command.
- **Make an attribute small.** Box the two paired forms, which few elements use. Keep a name's namespace and prefix in a box that only a qualified name has. Box the signal forms (`Dyn`, `PropertyV`, `Ref`) as well: in a specialized build that takes Counter from 74,706 to 34,954 bytes for 9 more allocations. Boxing the handler form saves another 3,144 bytes for 6 allocations: measure the starter before choosing.
- **Keep the author's list.** `element_named` uses the list it was given unless it holds a paired form.
- **Describe a place only when a check fails.** The checks answer what is wrong, and `mount_element` adds where.
- **Write an element, a text and a fixed attribute without a closure.**

In this repository:

- **Send only what was set.** Each builder leaves out an attribute whose value is its default, as `Ui.text` does. When a prop is a signal, the attribute is sent, because it can change. A constant signal counts as a fixed value.
- **State the defaults once.** The host must use the same default for an absent attribute. A host test mounts each builder with every default and again with each default written out, and compares the two views. Do not list the defaults in a third place.
- **Build one list.** A builder makes its attribute list once, with room for what it holds, and does not join lists. Buttons and boxes gain the most, and they send only what differs from the host's default.
- **Annotate `cells`** in `bench/app` and in the test apps, as the examples do, with a TODO that names the upstream issue.

### What the trial gave

All the changes above except the fourth in roc-signals. Only `vstack` and `hstack` left out their defaults, and list joins stayed in the other builders.

| View | General: allocations / bytes | Specialized: allocations / bytes |
|---|---|---|
| An element with no attributes | 12 / 2,489 | 0 / 241 |
| `Ui.text`, every default | 34 / 6,353 | 2 / 2,313 |
| `Ui.vstack`, every default | 12 / 2,553 | 0 / 305 |
| `Ui.button`, every default | 83 / 15,638 | 6 / 7,798 |
| Counter, whole | 617 / 104,354 | 81 / 74,706 |

The trial shows the size of each cause. It did not run the engine's tests, so it is not proof that the change is correct.

A general build still makes about 12 allocations for each element and 6 for each attribute sent. Apart from the closures in cause 4, these are values the compiler boxes to pass them between general functions. Sending fewer attributes is what reduces them.

### Rejected

- **Compiling each page to a template, as rows are.** A row costs a few allocations because its template is built once and used many times. Most of a page is built once, so it would pay for the template and gain nothing.
- **Writing commands straight from the builders, with no description.** A builder runs before its parent, so the commands would come out in the wrong order. The engine also needs the description, to know what a branch reads before it mounts it.

## What a view may cost

These are the limits for one more view, not counting what the app itself computes:

| Part | General: allocations / bytes | Specialized: allocations / bytes |
|---|---|---|
| An element | 12 / 2,600 | 1 / 350 |
| Each attribute sent | 6 / 900 | 0 / 350 |
| A fixed text | 3 / 700 | 0 / 250 |
| Each signal read or handler | set from the first measurement | set from the first measurement |

A list of attributes or of children adds one allocation. A builder with every default sends at most one attribute besides those that name its content or its handlers. When the change for cause 4 lands, lower the element's limit in general builds to 8 / 1,300.

## How the gates hold it

- **In roc-signals, a new gate `mount-cost`.** It mounts n and 2n copies of each part and takes the cost of one more: allocations, bytes and command bytes. It holds each to the table above. The limits differ by build, so they live in `Scaling.roc`, which knows the build it is judging. They are limits and not known defects. A lower count is reported, so that the limit can follow it down.
- **In this repository, the same measure for each builder**, in the `tests/star/ui` suite: each builder with every default, and with one prop set. A new builder joins the list, and the check fails when one is missing.
- **In the bench, a scenario that mounts views.** One command shows a page of 16, 64 and 256 views of mixed kinds, and the step declares `(expect-growth linear)`. Mounting a page must not cost more for each view as the page grows. It is judged from captures, as every scenario is.

Write the gates first, and see them fail on today's figures.

## Tests

- `grid-60` in the grid bench loses its limit.
- Every existing engine test, fuzz example and spec passes. The commands change only where a default is no longer sent.
- A name given in capitals still becomes lower case on an HTML element and stays as written on an SVG one. Two attributes that differ only in case are still refused where they are today.
- Each construction error keeps its text and its place.
- `grid` in `bench/app` runs at 100, 400 and 1,600 cells again. It stops at 640 because a mount of 1,600 cells is a freeze, and so is changing them all. Neither is the layout: the time is in the engine. A new cell costs 169 allocations and about 30,000 bytes, and a changed one about 18 allocations and 3,900 bytes. If changing them all is still a freeze once the mount is not, it gets a plan of its own.
- A signal prop that starts at its default and changes, and one that returns to its default, both show in the view.

## Order

1. The gates, and the annotation on `cells` in `bench/app`. The annotation is separate from the rest and can land first.
2. Names, the attribute list and its size, in roc-signals.
3. Defaults and single lists in `Ui.roc`, with the host test. This needs no engine release, and can land before step 2.
4. The places in error messages, and commands without closures.

## Performance

- **What can grow:** Views mounted at once and in a `when` branch or a new row,
  and attributes set on each. The cost of one more view must not depend on how
  many views the page has.
- **Record:** Counter's specs for ordinary use, and the mount scenario of "How
  the gates hold it" in `bench/app` at 16, 64 and 256 views. The roc-star
  `tests/star/ui` measure holds each builder.
- **Expected cost:** Allocations, bytes and command bytes for one more view
  stay within "What a view may cost", and mounting is `(expect-growth linear)`.
  A mounted page costs nothing while idle. Views created do not change with
  this plan.
- **Look for:** A default sent and then applied by the host, a list joined or
  copied while building one element, and a store's `cells` built again at each
  use.
- **Queries:** `turns`, `syncs` (`attr-apply`, `command-bytes`, `view-create`),
  `allocations` and `compare` with a capture from before each step.

The method is in [Show that it is
efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Done when

- [ ] A level of nesting costs the same bytes at any depth, and the mount in `depth.scm` of `bench/app` loses its limit. Today its allocations grow in proportion and their bytes faster. The cause is not known. Either something is copied that gets longer with the depth, or lists that double their capacity make it look so at the bench's three sizes. If it is the second, the sizes change and not the engine.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull
  request names the largest costs that remain with their reasons, and the best
  improvement left out.
