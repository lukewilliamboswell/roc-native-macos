---
title: Give an app a stable identifier of the Mac
area: workers
kind: feature
size: S
depends_on: ["Check host state machines with Quint models in the gate"]
needs_roc_signals_release: no
touches: [platform/System.roc, host/effects/SystemService.swift (new), host/effects/Effects.swift, host/driver/Spec.swift, host/interfaces.json, models/machine_identity.qnt (new), host/tests/MachineIdentityModelTests.swift (new), tests/star/system/, cli/Spec.roc, scripts/src/Spec.roc, tests/apps/system/, docs/services.adoc, docs/specs.adoc, docs/architecture.adoc, docs/wire-numbers.adoc]
---

An app can bind a licence to the Mac that it runs on. Today it has no identifier for that: what it writes itself, such as a random number in its storage, goes to another Mac with the user's files.

## Proposed API

```roc
System := [].{
	## 64 lowercase hex digits: the SHA-256 of this Mac's hardware UUID, salted
	## with the app's bundle identifier when it is packaged. The host reads it once,
	## off the main thread, and keeps the answer.
	machine_id : () -> Engine.Ask(Str, [Unavailable, Refused])
}
```

## Host work

`host/effects/SystemService.swift` (`@MainActor` `ServiceHandler`, `Authority.free`) serves one `SERVICE_FX` kind, `355`, in the range that `docs/wire-numbers.adoc` reserves.

- The first ask starts one read on a serial queue of the host's. Asks made meanwhile wait for the same read, and `MainActorHop.post` brings its answer to all of them.
- The host keeps the answer until the app quits, so a later ask is answered in its own turn. A failure isn't kept, and the next ask reads again. A cancelled ask gets no answer, and the read goes on for the others.
- The read is `gethostuuid` with a timeout of 1 s. The host hashes it with `Bundle.main.bundleIdentifier` (UTF-8), so two apps on one Mac cannot correlate users, with `CC_SHA256`, which is already linked. A failed call or a UUID of zeros answers `Unavailable`.
- `_gethostuuid` joins `libSystem` in the catalog (`gethostuuid(2)` in Apple's open-source `Libc`). IOKit's `IOPlatformUUID` would add a framework for the same value.

In a spec the answer is `Unavailable`, unless setup says `(machine-id "...")`. Only the read is replaced, so the ask still crosses from the queue to the main actor.

## Modelling

Quint: `models/machine_identity.qnt` covers `MachineIdentity`, the value type that holds the state, because the read crosses a thread.

- State: the read (`Idle`, `Reading` or `Posted` with its result), the kept answer, the asks that wait, and the answers sent.
- Actions: `ask(id)`, `cancel(id)`, `readPosted(result)`, `readDelivered` and `teardown`.
- Invariants: at most one read runs. No read starts once an answer is kept. Each ask is answered once at most, and never after its cancel or the teardown. Asks wait only while a read is on its way.
- Witnesses: `secondAskJoinsTest`, `cancelWhilePostedTest`, `failureThenAskReadsAgainTest` and `readEndsAfterTeardownTest`.

roc-star: `tests/star/system/correctness.roc` gains one target. The reader returns the text that the test's mirror of the host layout encoded, and a truncated answer is a contract crash.

## Tests

Specs in a fixture app, `tests/apps/system`: `(machine-id "abc")` is shown, and `Unavailable` without it. Three asks in one turn, one of them cancelled, give two answers and one read.

## Documentation

- `docs/services.adoc` (reference): `System.machine_id`, how it is derived, and the advice not to log or send it unless the app needs that.
- `docs/specs.adoc`, "Setup" (reference): `(machine-id "...")`.
- `docs/architecture.adoc` and `docs/wire-numbers.adoc`: the service and its number.
- Release note.

## Performance

- **What can grow:** the asks in one turn. One read serves them all.
- **Expected cost:** one read a launch, on a queue. Every later ask is answered from memory.
- **Look for:** a wait for the identifier on the main thread, or a second read.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `System.machine_id` answers the same value at each launch of an app, and `Unavailable` when macOS gives none.
- [ ] The model, its replay under ThreadSanitizer, the specs and `blueprint run check` pass.
- [ ] A capture shows one read for many asks.
