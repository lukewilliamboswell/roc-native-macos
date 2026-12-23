---
title: Make every branch in a row once
area: foundation
kind: fix
size: M
depends_on: [Give each new view a fixed, small cost]
needs_roc_signals_release: yes
touches: [platform/Engine.roc, platform/main.roc, bench/app, examples/contacts]
---

A list makes a branch of its rows, from `Engine.when` or `Engine.switch`, once, and each row fills it in. Some branches still don't take part, and every row that shows one builds, checks and mounts it from nothing. This plan brings in those that real apps use. The change is made in roc-signals, and no app changes its code.

What a template does, and what stays outside, is in `engine/design.md` of roc-signals, "A branch in a row".

## What is still mounted in each row

In this order, because the first is common in apps and the last hardly occurs:

| In the branch | Why it is outside |
|---|---|
| A control that reports an edit, such as a checkbox or a text field | The engine compares an answer with what the control already shows. That value belongs to each row, and a filled-in branch has no place for it yet |
| A dialog or popover that is shown | A row keeps the order in which its own were shown, and those of a branch must take part in it |
| An observer of size or sight | It is registered with the page when it is mounted, and goes when its row goes. A template has no such step |
| A document key handler | The same |
| A view that reports to its parent element | The report names the parent, which is outside the branch |
| Several elements side by side, or nothing but another branch or a list | A branch is found and removed by its one element or text. `Ui.roc` has no builder that makes the first |
| More than 255 attributes, children or holes | A template counts in single bytes. No app has such a branch |

The last two rows stay outside unless an app needs them. The change that takes the others in says so in the design.

## Tests

- `structure` in roc-signals puts trees into the branches of rows and compares every element, attribute, property and event with a plain model. Each kind that comes in joins its trees.
- An edit in a branch of a row that the app refuses or changes is shown as `edited-fields` expects it of a row.
- The contract errors of a branch keep their words and their place.

## Performance

- **What can grow:** the rows drawn, the branches in a row, and what a branch holds.
- **Gate:** `mount-cost` in roc-signals holds one row with a branch to a limit. A control in a branch gets a part of its own.
- **Bench:** `branches` in `bench/app` gets a checkbox in one of its branches.
- **Look for:** a value kept for each row that only some branches need, and a list of controls searched for each event.
- **Queries:** `allocations`, `turns`, `growth`, and `compare` with a capture from before.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Done when

- [ ] A checkbox or a text field in a branch of a row is filled in from the list's template, and its edits are answered as in the row itself.
- [ ] Dialogs, popovers, observers, document keys and reports to the parent come in too, or the design says for each why it doesn't.
- [ ] The gate and the bench hold the cost of a row constant at three sizes.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
