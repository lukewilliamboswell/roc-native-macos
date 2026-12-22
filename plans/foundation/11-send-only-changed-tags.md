---
title: Send only the tag that changed
area: foundation
kind: fix
size: S
depends_on: []
needs_roc_signals_release: to be decided
touches: [host, platform/Ui.roc, bench/app, docs/ui.adoc]
---

Adding or removing one tag in a `Ui.token_field` costs the same however many tags it holds. Today each edit sends every tag in both directions.

`bench/app`'s `tags` scenario adds one tag to a field of 16, 64 and 256:

| Count | 16 | 64 | 256 |
|---|---|---|---|
| `payload-bytes`, from the host to Roc | 91 | 379 | 1,687 |
| `command-bytes`, from Roc to the host | 143 | 431 | 1,739 |
| `allocations` | 89 | 187 | 571 |
| `allocated-bytes` | 16,708 | 40,460 | 136,788 |

Removing one tag costs nearly the same as adding one.

## The change

The host sends the tags added and removed, and does not take back a list it already shows. It is the same kind of edit as in [Send only what changed when a person types](../ui/text-edits.md), which an app may accept, refuse or rewrite.

## Tests

`bench/app/tests/specs/tags.scm` already declares both steps `(expect-growth constant)`. Remove its two `growth` limits.

## Performance

- **What can grow:** the tags in a field, the length of a tag, and the fields on a page. Adding or removing one tag must not depend on the tags already there. Replacing the whole list from the app may cost in proportion to it.
- **Record:** `bench/app`'s `tags` scenario at 16, 64 and 256 tags, and Contacts' `tags.scm`.
- **Expected cost:** one turn for each edit. `payload-bytes` and `command-bytes` follow the length of the tag that changed, and `allocations` and `allocated-bytes` are the same at each size. `expect-growth constant` judges all four. An edit that the app accepts as it is sends nothing back.
- **Look for:** the host sending its list back after an edit it already shows, the engine comparing every tag to find the one that changed, and AppKit making every token again for one.
- **Queries:** `growth`, `turns` and `syncs`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance criteria

- [ ] The tests above pass, and the limits that name this plan are gone.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
