---
title: Take many promised files without a freeze
area: files
kind: fix
size: S
depends_on: []
needs_roc_signals_release: no
touches: [host/effects/IncomingDrop.swift, host/driver/PromiseScript.swift, host/tests/IncomingDropTests.swift, bench/app, docs/architecture-services.adoc]
---

A person drags a few hundred photos out of Photos onto a `Ui.drop_zone`, and the app stands still for seconds. A few attachments are not noticeable.

## Cause

`IncomingDrop` asks for every promise inside `performDragOperation`, with one call of `receivePromisedFiles` for each. A sample of 400 promises from another process shows two costs in that call, both in AppKit:

- About 80% is the wait until the sender has answered with the name of the file, one trip to the other process for each.
- The rest is `_updateTypeCacheIfNeeded`, which reads the types of all items of the pasteboard again on every call. So the time grows faster than the number of promises. With one pasteboard for each promise it doesn't.

On a busy Mac 100 promises took 0.2 to 1.2 seconds, and 400 took 4 to 8. A folder of its own for each promise makes it slower.

## Waits for a trial

The remedy is to ask for the first files inside the call, and for the others in later turns of the main thread. Apple doesn't say whether macOS still takes a request after `performDragOperation` has returned, and only a drag by hand can show it. Until then everything is asked inside the call, because a lost file is worse than a wait.

The trial is a small program with a window that asks for 16 in the call and for the others later, and counts what comes. If all come, build the remedy. If not, look for one that keeps every request in the call, and drop this plan if there is none.

## Host work

- Ask for as many promises in the call as fit in a turn, and for the others in parts, one part a turn. Other input goes between the parts.
- Stop, a zone that goes and a quit end the asking. What was not asked for counts in `refused`.
- The same trial shows whether a request works when the folder was not ready in the call. If not, make the folder on the main thread for that case.

## Performance

- **What can grow:** the promises of a drop.
- **Record:** `bench/app/tests/specs/promised-files.scm`.
- **Expected cost:** no turn asks for more promises than one part has, at any size of the drop. The spec bounds that with a count.

## Tests

- A host test asks for more promises than one part has, with another input between two parts.
- A host test stops the drop between two parts.
- By hand: the photos of the trial, dropped on Checksum.
