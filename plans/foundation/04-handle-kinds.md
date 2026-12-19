---
title: Give the host's handle table a kind for each resource
area: foundation
kind: refactor
size: S
depends_on: ["Check host state machines with Quint models in the gate"]
needs_roc_signals_release: no
touches: [host/effects/Files.swift, host/workers/Workers.swift, host/abi/Runtime.swift, models/handle_table.qnt, host/tests/HandleTableModelTests.swift, docs/architecture-services.adoc]
---

After this change any host service can mint a handle of its own kind, and Roc's last release of that handle frees the resource behind it. An app author sees nothing new yet; the features that hand Roc an audio track, a socket or a database connection need it. Today the table mints files only: `HandleTable` fixes `kind` at 1 (`host/effects/Files.swift:66`), holds a `Held` whose cases are all about files and file builders (`host/workers/Workers.swift:368-375`), and gives each instance 64 slots in total (`host/effects/Files.swift:47`).

This is a refactor with no behaviour change. It can merge before or after the engine upgrade. Merging it first keeps the upgrade's diff to the wire.

## Host work

A token is already laid out as `roc-native-windows` lays its own out: slot index + 1 in bits 0 to 15, kind in bits 16 to 23, generation in bits 24 to 63 (`host/effects/Files.swift:62-66`, `roc-native-windows/docs/allocations.adoc:63-66`). Token `0` is never valid, and generation starts at `1`. Only the kind's value was fixed.

1. Add `HandleKind: UInt8` with `file = 1` (and a test-only kind `testOnly = 2` compiled under test targets or internal for `HandleTableModelTests`), matching the Windows numbers where shared (`file = 1`, later `audio = 80`, `sqlite = 84`), recorded in `docs/wire-numbers.adoc`. Each kind states its `name: String` and `cap: Int` (the most live handles of that kind one instance may hold; `file.cap = 64`). Per-kind caps are enforced independently so a leak of another kind cannot starve files; the table's total capacity stays 64 slots per instance until M5 raises it to 4,096.
2. Define `protocol HeldResource: AnyObject { func released() }`. `FileEntry` and file builders conform to `HeldResource` (instead of a closed `Held` enum).
3. `HandleTable.mint(_ value: HeldResource, as kind: HandleKind) -> UnsafeMutableRawPointer?` allocates a slot in O(1) using a free list, checks both `liveCount(of: kind) < kind.cap` and `freeSlots > 0`, encodes `(generation << 24) | (UInt64(kind.rawValue) << 16) | UInt64(slot + 1)`, and returns `nil` when either limit is full. Callers answer as today: an event's surplus files are refused, and a job past the bound is a `resource_limit` fault (`host/effects/Files.swift:43-46`).
4. `held(_ token: UInt64, as kind: HandleKind) -> HeldResource?` checks that `token != 0`, the slot index (`(token & 0xFFFF) - 1`) is in `0..<capacity`, `(token >> 16) & 0xFF == kind.rawValue`, the slot is live (not empty or retired-pending-drain), and its generation matches `token >> 24`. Any mismatch returns `nil`, which the caller treats as a contract fault just like a stale token. `update(_ token: UInt64, with value: HeldResource, as kind: HandleKind) -> Bool` checks kind and generation identically and refuses wrong-kind updates.
5. `drainReleased()` runs `released()` on each retired slot since the last drain and decrements that kind's live count after the batch and its effects finish (`host/effects/Files.swift:156-167`, `host/app/Host.swift:231`). `discard()` (when a worker instance is thrown away whole) invokes `released()` exactly once on every live or retired-pending-drain slot and resets all slots and counters.
6. Rename `fileHandles` and `FileHandles` (`host/effects/Files.swift:171-175`, `host/abi/Runtime.swift:62-64`, `host/workers/Workers.swift:175, 1040-1067`, 13 uses total) to `pageHandles` and `PageHandles` to say what they are: the page instance's handles.
7. `roc_dealloc` keeps its routing: an address inside the table retires its slot (calling `fatal` if the slot is already retired or unallocated), and any other address goes to the heap (`host/abi/Runtime.swift:56-66`, `host/workers/Workers.swift:168-175`).

Threads do not change. The page's table is touched on the main thread only, and a worker instance's table on that worker's thread only (`host/effects/Files.swift:57-60`). `released()` therefore runs on the thread that owns the table. Only bytes and `FileEntry` values cross between instances, as `AGENTS.md` requires; any later feature moving another handle kind across instances argues for it in its own issue.

The table stays one contiguous block of memory per instance (`posix_memalign`), because `roc_dealloc` recognises a handle by its address range in O(1).

No new system symbol is linked, so `host/interfaces.json` does not change.

## Modelling

Quint: this issue extends `models/handle_table.qnt`, which "Check host state machines with Quint models in the gate" writes for a table of files. `roc-native-windows/models/host_handles.qnt` is the precedent; this model is smaller because a table here has one owning thread and no reaper.

- State added: each slot's kind, a limit for each kind, and a ghost count of `released()` calls per resource. The model has two kinds so that a wrong-kind lookup can happen.
- Actions changed, named for the Swift: `mint(kind)` and `held(token, kind)`. `route(slot)`, `update(token, kind)` and `drainReleased` keep their shape. One action is added, `discard`, for a worker instance that is thrown away whole (`host/workers/Workers.swift:608-620`).
- Invariants added: a token asked for as another kind never resolves. `released()` runs once per resource, whether the slot was drained or the instance discarded. No kind exceeds its limit. The five the model starts with still hold.
- Witness runs added: `wrongKindTest`, a token minted as one kind and asked for as the other; `kindLimitTest`, one kind at its limit while the other still mints; `discardTest`, an instance discarded with live and retired slots. `fullTableTest` and `staleAfterReuseTest` stay.

`step` calls each action directly inside `any { … }`, with `nondet` names equal to the actions' parameter names. `host/tests/HandleTableModelTests.swift` replays the traces the model generates against the real `HandleTable`, restates the three new witnesses as cases of the same names, and runs its seeded walk with both kinds. It compares what `held` answers and how many times `released()` ran.

Validated from captures. A worker instance's table lives on that worker's thread, so the machine has participants off the main thread, and "Validate logs of real host runs against the Quint models" already validates this model from real runs. If this issue lands first, that one records the kinds from the start. What this issue changes there:

- Transitions recorded: `mint`, `route`, `held`, `update`, `drainReleased` and `discard`, each through `Observe.transition` with integer arguments, and now with the kind as one of them. The page's table records on the main thread and a worker's table on that worker's thread. Each table is its own instance and its own trace.
- Crossings: none inside one table, since one thread owns it. A job's files reach the page as `FileEntry` values, and the page mints its own handles for them, which is a `mint` in the page's trace. No thread that must never wait touches a table.
- Bounds and state: the capacity stays a constant, and the limit of each kind joins it at the head of the snapshot. `restore` and `matches` gain each slot's kind. `Observe.snapshot` writes them in the order `restore` defines.
- Captures (once "Validate logs of real host runs against the Quint models" lands in milestone 3): the specs of `examples/file-inspector`, `examples/starter`, and `examples/workers` (and their M4 successors Checksum, `tests/apps/files`, and `tests/apps/workers`), whose jobs mint in worker instances. Those runs hold files only, so the wrong-kind case comes from a threaded case in `host/tests/` that uses the test-only second kind.

roc-star: no suite. This issue changes no Roc.

## Tests

Every existing spec that moves files is the regression test: those of `examples/file-inspector`, `examples/starter`, `examples/workers`, the fixtures `tests/apps/audio` and `tests/apps/surface`, and the worker builds in the `matrix` stage. None needs a device.

The host test above adds the one case specs cannot reach with a single kind in the table: a token minted as one kind does not resolve as another. It uses a test-only second kind, as the Windows host has (`roc-native-windows/docs/allocations.adoc`, "Handle kind numbers", kind 2).

## Documentation

`docs/architecture-services.adoc`, "Files" and "Instances, heaps and threads", are explanation, and they describe the table as a table of files. They change to say what a kind is, that each kind has a limit, and when `released()` runs. The kind numbers are reference and live in the chapter "Record the platform's wire numbers in one chapter of the manual" adds; these sections link to it. No author-facing chapter changes, and the release notes need no line: nothing an author can observe moves.

## Examples

No home among the nine apps, and no new fixture. The refactor is invisible in an app. The first app to hold a handle that is not a file arrives with the first feature that mints one, and that issue names its home.

## Acceptance Criteria

- [ ] `HandleKind` (`file = 1`, with per-kind caps and names), `HeldResource` (`released()`), `HandleTable.mint(_:as:)`, `held(_:as:)`, `update(_:with:as:)`, `drainReleased()`, and `discard()` are implemented in O(1) per operation and `fileHandles`/`FileHandles` are renamed to `pageHandles`/`PageHandles`.
- [ ] Wrong-kind tokens, `0` tokens, out-of-range indices, stale generations, retired slots, and double-free `route(ptr)` calls behave per the contract (returning `nil`/`false` on lookups, `fatal` on invalid table-address frees).
- [ ] `models/handle_table.qnt` models per-kind caps, wrong-kind lookups, `discard`, and `released()` counts; `quint test` and `quint run` pass all invariants (`invStaleTokenNeverResolves`, `invWrongKindNeverResolves`, `invReleasedOnce`, `invKindLimitRespected`) and witnesses (`wrongKindTest`, `kindLimitTest`, `discardTest`).
- [ ] `host/tests/HandleTableTests.swift` and `host/tests/HandleTableModelTests.swift` replay generated traces, run all witnesses and the two-kind seeded walk, and pass in plain, ASan, and TSan builds.
- [ ] `blueprint run check` (including `examples` over `examples/file-inspector`, `examples/workers`, `examples/starter`, `tests/apps/audio`, `tests/apps/surface`, plus `matrix`, `host-tests`, `models`) and `blueprint run docs` pass without spec or dump regressions.

## References

- `roc-native-windows/models/host_handles.qnt` and `roc-native-windows/models/README.md` ("Write a model"), as precedent
- "Validate logs of real host runs against the Quint models", which gives `models/handle_table.qnt` its `restore` and `matches`
- `roc-native-windows/docs/allocations.adoc:63-84` (handle kind numbers)
- `roc-native-windows/platform/HandleWire.roc` (what a kind means on the Roc side)
- roc-signals `engine/Services.roc` at 0.10.0, `HostHandle`: the engine carries the token and never reads the kind
