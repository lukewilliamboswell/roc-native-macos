---
title: Give the host's handle table a kind for each resource
area: foundation
kind: refactor
size: S
depends_on: ["Check host state machines with Quint models in the gate"]
needs_roc_signals_release: no
touches: [host/Files.swift, host/Workers.swift, host/Runtime.swift, models/handle_table.qnt, host/tests/HandleTableModelTests.swift, docs/architecture-services.adoc]
---

After this change any host service can mint a handle of its own kind, and Roc's last release of that handle frees the resource behind it. An app author sees nothing new yet; the features that hand Roc an audio track, a socket or a database connection need it. Today the table mints files only: `HandleTable` fixes `kind` at 1 (`host/Files.swift:66`), holds a `Held` whose cases are all about files and file builders (`host/Workers.swift:368-375`), and gives each instance 64 slots in total (`host/Files.swift:47`).

This is a refactor with no behaviour change. It can merge before or after the engine upgrade. Merging it first keeps the upgrade's diff to the wire.

## Host work

A token is already laid out as roc-native-windows lays its own out: slot index in bits 0 to 15, kind in bits 16 to 23, generation above (`host/Files.swift:62-66`, `roc-native-windows/docs/allocations.adoc:63-66`). Only the kind's value is fixed.

1. Add a `HandleKind` with one case today, `file = 1`, the number the Windows platform and roc-signals use for a file or a builder. Each kind states its name and the most handles of that kind one instance may hold.
2. `HandleTable.mint` takes the kind. It refuses when that kind is at its limit or the table is full, and the caller answers as it does today: an event's surplus files are refused, and a job past the bound is a `resource_limit` fault (`host/Files.swift:43-46`).
3. `held(token)` becomes `held(token, as: kind)`. A token of another kind does not resolve. The caller treats that as a contract fault, the same as a stale token.
4. A held value that is not a file conforms to one small protocol with a `released()` method. `drainReleased` calls it after the batch and its effects are done, where the file entry is dropped today (`host/Files.swift:156-167`, `host/Host.swift:231`).
5. Rename `fileHandles` and `FileHandles` (`host/Files.swift:171-175`, 13 uses) to say what they now are: the page instance's handles.
6. `roc_dealloc` keeps its routing: an address inside the table retires its slot, and any other address goes to the heap (`host/Runtime.swift:56-66`, `host/Workers.swift:168-175`).

Threads do not change. The page's table is touched on the main thread only, and a worker instance's table on that worker's thread only (`host/Files.swift:57-60`). `released()` therefore runs on the thread that owns the table. Only bytes and `FileEntry` values cross between instances, as `AGENTS.md` requires; a later feature that wants to move another kind of handle into a job has to argue for that in its own issue.

The table stays one block of memory per instance, because `roc_dealloc` recognises a handle by its address range. I recommend keeping 64 slots per instance until a feature needs more, and raising the total then.

No new system symbol is linked, so `host/interfaces.json` does not change.

## Modelling

Quint: this issue extends `models/handle_table.qnt`, which "Check host state machines with Quint models in the gate" writes for a table of files. `roc-native-windows/models/host_handles.qnt` is the precedent; this model is smaller because a table here has one owning thread and no reaper.

- State added: each slot's kind, a limit for each kind, and a ghost count of `released()` calls per resource. The model has two kinds so that a wrong-kind lookup can happen.
- Actions changed, named for the Swift: `mint(kind)` and `held(token, kind)`. `route(slot)`, `update(token)` and `drainReleased` keep their shape. One action is added, `discard`, for a worker instance that is thrown away whole (`host/Workers.swift:608-620`).
- Invariants added: a token asked for as another kind never resolves. `released()` runs once per resource, whether the slot was drained or the instance discarded. No kind exceeds its limit. The five the model starts with still hold.
- Witness runs added: `wrongKindTest`, a token minted as one kind and asked for as the other; `kindLimitTest`, one kind at its limit while the other still mints; `discardTest`, an instance discarded with live and retired slots. `fullTableTest` and `staleAfterReuseTest` stay.

`step` calls each action directly inside `any { … }`, with `nondet` names equal to the actions' parameter names. `host/tests/HandleTableModelTests.swift` replays the traces the model generates against the real `HandleTable`, restates the three new witnesses as cases of the same names, and runs its seeded walk with both kinds. It compares what `held` answers and how many times `released()` ran.

Validated from captures. A worker instance's table lives on that worker's thread, so the machine has participants off the main thread, and "Validate logs of real host runs against the Quint models" already validates this model from real runs. If this issue lands first, that one records the kinds from the start. What this issue changes there:

- Transitions recorded: `mint`, `route`, `held`, `update`, `drainReleased` and `discard`, each through `Observe.transition` with integer arguments, and now with the kind as one of them. The page's table records on the main thread and a worker's table on that worker's thread. Each table is its own instance and its own trace.
- Crossings: none inside one table, since one thread owns it. A job's files reach the page as `FileEntry` values, and the page mints its own handles for them, which is a `mint` in the page's trace. No thread that must never wait touches a table.
- Bounds and state: the capacity stays a constant, and the limit of each kind joins it at the head of the snapshot. `restore` and `matches` gain each slot's kind. `Observe.snapshot` writes them in the order `restore` defines.
- Captures: the specs of Checksum (`examples/checksum`) and Music (`examples/starter`), and of the fixtures `tests/apps/files` and `tests/apps/workers`, whose jobs mint in worker instances. Those runs hold files only, so the wrong-kind case comes from a threaded case in `host/tests/` that uses the test-only second kind.

roc-star: no suite. This issue changes no Roc.

## Tests

Every existing spec that moves files is the regression test: those of Checksum and Music, of the fixtures `tests/apps/files`, `tests/apps/workers`, `tests/apps/audio` and `tests/apps/surface`, and the worker builds in the `matrix` stage. None needs a device.

The host test above adds the one case specs cannot reach with a single kind in the table: a token minted as one kind does not resolve as another. It uses a test-only second kind, as the Windows host has (`roc-native-windows/docs/allocations.adoc`, "Handle kind numbers", kind 2).

## Documentation

`docs/architecture-services.adoc`, "Files" and "Instances, heaps and threads", are explanation, and they describe the table as a table of files. They change to say what a kind is, that each kind has a limit, and when `released()` runs. The kind numbers are reference and live in the chapter "Record the platform's wire numbers in one chapter of the manual" adds; these sections link to it. No author-facing chapter changes, and the release notes need no line: nothing an author can observe moves.

## Examples

No home among the nine apps, and no new fixture. The refactor is invisible in an app. The first app to hold a handle that is not a file arrives with the first feature that mints one, and that issue names its home.

## Open questions

- One limit for the table or one per kind? I recommend one per kind, declared where the kind is defined, with the table's size the sum. A leak of one kind then cannot starve files.
- Should kind numbers match the Windows platform's? I recommend yes where the resource is the same (file 1, audio 80, SQLite 84), so that a Roc module ported from Windows keeps its constant. "Record the platform's wire numbers in one chapter of the manual" is where the table lives.

## References

- `roc-native-windows/models/host_handles.qnt` and `roc-native-windows/models/README.md` ("Write a model"), as precedent
- "Validate logs of real host runs against the Quint models", which gives `models/handle_table.qnt` its `restore` and `matches`
- `roc-native-windows/docs/allocations.adoc:63-84` (handle kind numbers)
- `roc-native-windows/platform/HandleWire.roc` (what a kind means on the Roc side)
- roc-signals `engine/Services.roc` at 0.10.0, `HostHandle`: the engine carries the token and never reads the kind
