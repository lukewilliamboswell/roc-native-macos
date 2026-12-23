---
title: Deliver worker answers in batches
area: workers
kind: refactor
size: S
depends_on: []
needs_roc_signals_release: yes
touches: [bench/app/, tests/apps/files/, docs/releases/0.0.4.adoc]
---

Answers that arrive together share an engine turn and a layout pass, and input runs between groups. What remains needs the engine's index of waiting requests, which the next move of the engine brings.

- **The list of a site.** An engine without the index copies the whole list of waiting requests for each answer that overtakes others, because of `generic-closure-write` in `UPSTREAM_COMPILER_BUGS.md`. With the index a write makes at most three copies of 216 bytes, and one more for four times as many requests.
- **What a reader holds.** An engine without the index keeps the reader of each answered request until the last request of its site has ended. A file or database that a reader holds then stays open as long.

One request can have several results waiting, as [a digest of many files](../files/17-take-a-large-drop-cheaply.md) will. The host already collects each of them. Test it with that plan, which is the first to send several results that share a turn.

## Tests

- The spec `answers` of `bench/app` has the answers of one watch arrive out of order, so that most overtake others.
- A spec has many requests of one site wait with a file each. After one answer, `expect-handles` is one lower at once.

## Performance

- **What can grow:** the requests of one site that wait together.
- **Record:** `answers` at 256, 1,024 and 4,096 answers, and `timers-together`.
- **Expected cost:** the page's allocated bytes for each answer grow only with the logarithm of the requests that wait.
- **Look for:** a list of the site copied for each answer.
- **Queries:** `growth`, `turns` and `findings`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] An answer writes its site's index of requests with at most three copies of 216 bytes, and one more for four times as many requests.
- [ ] The file that a request's reader holds closes with its answer.
- [ ] `timers-together` runs at the sizes of `timers`, or its text says what else holds it back.
- [ ] Its captures show that it is efficient, as "Performance" asks.
