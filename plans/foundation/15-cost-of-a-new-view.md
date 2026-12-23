---
title: Give each new view a fixed, small cost
area: foundation
kind: fix
size: L
depends_on: []
needs_roc_signals_release: yes
touches: [platform/Ui.roc, platform/main.roc, host/elements/, bench/app/, tests/star/ui/, tests/apps/builders/, docs/ui.adoc, docs/architecture-views.adoc]
---

To mount a view, Roc builds a description that is thrown away in the same turn. The engine's part of that is small now, but `Ui.roc` still describes each view with attributes that nobody set. Once this lands, a view costs what its author wrote, and a gate keeps it there.

## What it costs today

The engine holds the cost of each part of a view in its gate `mount-cost`, with a limit for each lowering (`Scaling.mount_limits` in roc-signals). Its design says how it keeps them small ("Cost of a mounted view"). In a build with `--specialize=no`, which is how apps ship, a fixed attribute is held to 2 allocations and about 300 bytes. So a view costs mainly what its builder sends.

- **Defaults are sent.** A stack sends seven attributes that nobody set, and a button about as many. The host already uses the same values when an attribute is absent (`Host.configure` in `StackKind.swift`), and it applies each one that is sent. `Ui.text` leaves out most of its defaults.
- **Constants that are signals are mapped.** A prop such as `enabled` is a signal, and its default is a constant one, which each builder maps to a word.

`grid` in `bench/app` stops at 640 cells, because changing 1,600 in one turn is on the edge of a freeze.

## The change

- **Send only what was set.** Each builder leaves out an attribute whose value is its default, as `Ui.text` does. When a prop is a signal, the attribute is sent, because it can change. A constant signal counts as a fixed value: for that, `EngineHost` in roc-signals gets one function that says whether a signal is constant and gives its value.
- **State the defaults once.** The manual documents each default in `docs/ui.adoc`. The host must use that one for an absent attribute, also when it uses a view again for another row, where an absent attribute means the default and not what the last use left.

### Rejected

- **Compiling each page to a template, as rows are.** A row costs a few allocations because its template is built once and used many times. Most of a page is built once, so it would pay for the template and gain nothing.
- **Writing commands straight from the builders, with no description.** A builder runs before its parent, so the commands would come out in the wrong order. The engine also needs the description, to know what a branch reads before it mounts it.

## What a view may cost

The parts have their limits in the engine. A builder with every default sends at most one attribute besides those that name its content or its handlers, and makes one list of attributes, as each does already. Its limit is what it costs today, and each change that sends less lowers it. A dev build costs the same as one with `--opt=speed --specialize=no`.

## How the gates hold it

- **Each builder has a limit** in `tests/star/ui/BuilderCost.roc`: with every default, and with one prop set. A new builder joins the list, and the gate fails when one is missing.
- **In the bench, the scenario `views` mounts a page** of 16, 64 and 256 views of mixed kinds, changes them, removes them and makes them again. Mounting a page must not cost more for each view as the page grows. It is judged from captures, as every scenario is.

## Tests

- A screen in `tests/apps/builders` shows each builder that takes its props as a signal twice: once with every default, and once with a signal that varies and holds the same values, which are always sent. The spec compares the two. It stays, because it is what keeps the defaults of `Ui.roc` and of the host the same.
- A spec scrolls a list in which every second row sets a prop, so that a view that is used again shows no value of the row before.
- The specs of `tests/apps/builders` keep their trees and frames.
- `grid` in `bench/app` runs at 100, 400 and 1,600 cells again. A mount of 1,600 is no freeze any more, but changing them all is on the edge of one, and nearly all of that time is in the engine. A new cell costs 100 allocations and about 15,800 bytes, and a changed one 14 allocations and about 2,800 bytes. If changing them all is still on the edge when the other steps are done, it gets a plan of its own.
- A signal prop that starts at its default and changes, and one that returns to its default, both show in the view.

## Order

1. Defaults in `Ui.roc`, with the comparison screen and the list spec.
2. The constant signals, which need the engine function.
3. The larger grid.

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
  copied while building one element, and a view used again that shows a value
  of its last use.
- **Queries:** `turns`, `syncs` (`attr-apply`, `command-bytes`, `view-create`),
  `allocations` and `compare` with a capture from before each step.

The method is in [Show that it is
efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Done when

- [ ] Its captures show that it is efficient, as "Performance" asks: the pull
  request names the largest costs that remain with their reasons, and the best
  improvement left out.
