---
title: Let a post wait for a free request slot
area: foundation
kind: feature
size: M
depends_on: []
needs_roc_signals_release: yes
touches: [platform/Engine.roc, host/core/Requests.swift, host/effects/Effects.swift, host/app/QuitWait.swift, host/driver/, host/observe/, observatory/queries/, models/service_requests.qnt, cli/Spec.roc, bench/app/, tests/apps/workers/, examples/checksum/, docs/services.adoc, docs/files.adoc, docs/specs.adoc, docs/captures.adoc]
---

A program may have 32 requests in flight. The engine answers one more with
`Refused`, also when a click or a drop asked for it. An app that doesn't expect
that loses what the user did, and most apps don't: of the examples, only
Checksum keeps a queue of its own. After this change the engine keeps such a
request until a slot is free, so that
[input is never dropped](../../docs/conventions.adoc#never-drop-user-input) by
the limit.

## What changes for an app

Only posts wait. A post is what `on_post` and `on_post_by` send, and it stands
for something that the user did once. `watch`, `resource` and `gather` follow a
value and can ask again, so they are refused as today.

- **Order.** Posts wait in one queue for the program, in the order in which they
  were made. A free slot goes to the first of them before a new request can take
  it, so a post never waits for one that came later. An exclusive request that
  waits holds its key, so a second one is still answered `Busy`.
- **What is sent.** The plan runs in the turn of the post, as it does today, and
  its requests wait. The request then says what the user asked for, also when the
  state has changed since. A plan with several requests may have some of them
  sent and others waiting.
- **What the app sees.** Nothing new. The request has no answer yet, and that is
  what it means for one in flight. An app that shows work under way sets that
  state in the handler that posts, as Checksum does with its rows.
- **What can still be refused.** Only what waiting can't mend: a payload over its
  limit, a service that the app has no grant for, and a request that must be alone
  while another of its kind runs. The error of each service says which of these it
  has. `Refused` for a full table remains for the sites that follow a value.

## When the wait ends early

| What happens | What becomes of a waiting post |
|---|---|
| Its part of the page goes away | The same as for one in flight. A request that is kept, such as a save or an HTTP request, goes on waiting and is answered to the nearest part that remains. Any other is dropped |
| Reload | Dropped with the page, as those in flight are |
| Quit | Quit waits for a post that saves or stores a file, sent or not, and within the same deadlines. Turns go on meanwhile, because an answer has to free a slot for the next. Others are dropped |

The files that a waiting request names stay open, and they count towards the
4,096 that a page can hold.

## What roc-signals has to give

1. `FxCore.admit` gets a third outcome beside admitted and refused: waiting. The
   site says whether its requests may wait. The request gets a ticket, which no
   host sees, and the site knows it by the ticket for its whole life. Its id is
   given when it is sent, because the host refuses ids that are out of order.
2. The requests that wait are a dictionary by ticket, and each entry names the
   ones before and after it. So adding one, sending the first and dropping one
   from the middle cost the same at every length. The ids that a site reports, and
   what asks whether a request is in flight, must know a ticket too.
3. The queue is served once, at the end of each turn, until the table is full. A
   new request is admitted only while those in flight and those that wait are
   together below the limit, so none takes a slot that is owed. The number in flight
   then doesn't fall to zero while posts wait, and `await-work` needs no new rule.
4. The exclusive keys in use, by requests in flight and by those that wait, are an
   index by key. Today a key is found by a pass over the table, which only the
   table's limit keeps cheap.
5. Subscriptions are counted apart and take none of the slots of other requests. A
   subscription can go on for good, so posts could otherwise wait behind them for
   good. Each of the two kinds may have `max_inflight`, so no app loses
   subscriptions that it has today, and admission is still a count and a
   comparison. A subscription over the limit is answered `Refused` at once, also
   from a post, and the log says in a sentence that the app has too many open.
   `live` and `expect-pending-effects` go on counting both kinds. The table can then
   hold twice `max_inflight`, so work out again what `max_breadth` has to be.
6. The queue has a bound of 65,536 requests, far above what a person can cause. It
   stops a loop in an app, such as a handler that posts twice for each answer. The
   app then ends with `resource_limit` and a sentence that names the site and says
   that it posts without end. No post is dropped in silence. `design.md` states the
   bound, the bytes that a waiting request holds, and rule 5 in "Boundedness".
7. A gauge `waiting` and the counters `waited` and `dropped`. `issued` still counts
   what was sent, so its law stays. A request dropped before it was sent isn't
   `cancelled`, because no `CANCEL` was sent for it. Two laws hold after every
   turn: `next = issued + refused + 1`, and `waited = waiting + dropped + sent after
   waiting`. A property test checks both.
8. Two commands to the host. One says that a request began to wait: the name of
   the file that `QuitWait` shows, its ticket and its kind. The other says that it
   stopped, with its request id if it was sent. A request that waits and is sent in
   one turn needs neither. The browser and Windows accept both.
9. `Drain` works out how deep a chain of refusals goes from ids that rise in the
   order of its queue. Check that this holds with tickets, and correct its comment. An
   `expect` shows that a handler that posts again at each `Refused` ends at depth 64.

More tests: a full set of subscriptions leaves every slot to posts, and one that
ends or is cancelled frees none.

An HTTP request without a timeout can also hold a slot for a long time. When a post
has waited for ten seconds, the host logs a sentence that names the post and what is
in flight.

In the host, a waiting save is an item of `InFlight`, which `QuitWait` reads. It
begins in the turn of the post and keeps its id when the request is sent. So the
count isn't zero in between, and "Quit Anyway" still knows the item. The first
command also says whether the request saves: a worker request with `on_quit: Finish`
does, and `Keep` alone doesn't tell. When the page has ended and no more turns come,
the host lets go of what still waits.

The host records what waits, and the query `effects` shows it.

## How a spec shows it

`(expect-pending-effects N)` counts requests in flight and stays as it is. A new
expectation, `(expect-waiting-effects N)`, counts those that wait. With
`(hold-answers)` a spec makes 40 posts, expects 32 and 8, lets the answers go, and
expects all 40 results in order. The capture has a row when a request begins to
wait, so `effects` shows how long it waited.

## Work

1. Build the queue in roc-signals, with its `expect` tests and its model of
   requests, and take the release.
2. Count waiting saves and stores in `QuitWait`. Add a host test that quits with
   a save that waits, and one with more than 32 saves.
3. Record the wait, and extend the query `effects` and `service_requests.qnt`.
4. Add the expectation, and a spec in `tests/apps/workers` for the order, for a
   part of the page that goes away and for reload.
5. Take the queue out of Checksum: its `waiting` cell, `joined` and `ask_for`.
   In `many-drops`, `(expect-pending-effects 1)` becomes
   `(expect-pending-effects 32)` and `(expect-waiting-effects 4)`, and the comment at
   the top says so. The rest stays and must pass. Remove the advice to write a
   queue from `docs/files.adoc`.

## Performance

- **What can grow:** The posts that wait, the requests of one plan and the bytes
  that a waiting request holds.
- **Record:** A new scenario of `bench/app` with 64, 256 and 1,024 posts under a
  hold, and Checksum's `many-drops`.
- **Expected cost:** A fixed number of allocations to begin waiting and to be
  sent, at every length of the queue. A turn that frees one slot sends one request
  and doesn't touch the others. A program without waiting posts pays nothing.
- **Look for:** A queue copied when its first request leaves, a search for the
  requests of a scope that goes away, and a payload that is encoded twice.
- **Queries:** `effects`, `turns`, `allocations` and `growth`.

Checksum then sends a request for each drop, where its own queue joins the drops
that wait into one. For many drops of one file that is a turn for each. If the
captures show that this matters, say so in the pull request. Don't join posts in
the engine.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] A spec makes more posts than `max_inflight` under a hold, and each gets its
  answer, in order. It fails when the queue is taken out.
- [ ] No example and no test app has a queue of its own for requests, and
  `many-drops` passes.
- [ ] A part of the page that goes away, a reload and a quit do with waiting posts
  what the table says, each shown by a test.
- [ ] A quit with a save that waits writes the file.
- [ ] The bench shows the same count of allocations for each post at all three
  sizes.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull
  request names the largest costs that remain with their reasons, and the best
  improvement left out.
