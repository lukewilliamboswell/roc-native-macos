---
title: Show new code when it is saved, and release the state of the old code
area: tooling
kind: fix
size: M
depends_on: []
needs_roc_signals_release: no
touches: [platform/main.roc, platform/Engine.roc, host/abi/Engine.swift, host/app/App.swift, host/RocGlueCore.swift, host/roc_swift_abi.h, host/tests/, tests/apps/reload/ (new), UPSTREAM_COMPILER_BUGS.md, docs/develop.adoc, docs/get-started.adoc, docs/architecture.adoc, docs/tool.adoc]
---

Once this lands, an author saves a file while `macos.roc dev` runs and sees the change, without pressing Command-R. An author can also change the type of a cell at any time.

## The cause

Roc replaces the program's code while the app runs, at the next call from the host. Three things go wrong after that.

1. **The old views stay.** The page holds functions that the old code made, and they still run the old code. Only a new mount runs the new code. The host is not told that there is new code, so the author has to press Command-R. If Roc has not finished, that mounts the old code again, and the author has to press it a second time.
2. **The new code gets the old state.** `roc_engine_event` unboxes the state and passes it to `ProgramCore.driver(main).event`. After a change that is the new code, which may expect another type.
3. **The old state leaks.** For the same reason `roc_engine_drop` could read the old state wrongly, so `Host.retire` abandons it.

Points 2 and 3 have one cause: an entry point pairs a state with whichever code is newest.

## Keep the state with the code that made it

Make the handle a function that has captured the state, in place of a box of the state:

```roc
## One step of the program. It holds the state, and the code that built it.
Handle : Box(Call -> Step)

Call : [
	Event({ buf : List(U8), wbuf : List(U8), node : U32, handler : U32, payload : List(U8) }),
	Handles({ buf : List(U8), wbuf : List(U8), node : U32, handler : U32, record : List(U8), blobs : List(Box(U64)) }),
]
```

`init_for_host` returns the first one, and each step returns the next. When Roc hot reloads, a boxed function keeps the code that made it alive, runs that code, and is released by it (`HotReloadCaptureHeader` in the compiler's `erased_callable`). So the old page keeps working on the old code until it is replaced, whatever its types. Releasing the handle releases the state correctly, and `Host.retire` and `Engine.abandon` are not needed: a reload uses `stop`, as quitting does.

Check first, with a small program, that a boxed function which captured a list of strings is released after a reload that changed the list's type. The compiler's own tests cover a call after a reload. If the release is wrong, that is an upstream defect, and this part waits for its fix.

A turn makes one small allocation for the box today, and this keeps it at one. `bench/app` must show the same allocations for each turn.

## Remount when Roc has new code

The host needs to know when a new generation is ready. Roc keeps that number in memory that it shares with the program, and exports no way to read it. **Ask roc-lang/roc for one**: a function the host can call to read the number of the published generation, and a callback, from any thread, when it changes. The issue is a request, so it needs no reproducer. Its title is "Tell a platform's host when hot reload has published new code".

With that, the host does this in a development run only:

- The callback posts to the main thread through `MainActorHop.post`. The host then waits for a running turn to end and calls `reload()`.
- Several saves in a row make one remount.
- If the mount of the new code crashes, the message is shown as for any crash.
- Command-R stays, to start the page again when the code has not changed.

Do not read the compiler's messages from its output, and do not poll. The first breaks when a message changes, and the second wakes an idle app. Until the issue is resolved, Command-R stays the way to show new code, and the first part can land alone.

`dev --bundle` starts a new process, so it is not affected.

## Tests

- `tests/apps/reload`: a check starts it with `roc`, changes a file, and drives it. It adds a cell, changes a cell's type and then presses a button before the remount. The old page answers with the old code. After the remount the new page shows the new text.
- The capture's block counts after ten reloads are the same as after one.
- Host: a change that arrives during a turn waits for it, and two changes make one remount.

## Documentation

- `docs/develop.adoc`, "Hot reloading": saving is enough. Remove the limit on types, the advice about pressing Command-R twice, and the note on memory. Remove the item in "Recover from common mistakes".
- `docs/get-started.adoc` and the texts of `dev` in `cli/`: the same.
- `docs/architecture.adoc`: what the handle holds.

## Performance

- **What can grow:** The number of reloads in one run, and the state of the app. A released build must cost nothing more.
- **Record:** `bench/app` at three sizes for an ordinary turn, before and after the handle changes. `tests/apps/reload` with 1, 10 and 100 reloads.
- **Expected cost:** The same allocations and bytes for each turn as today, at every size. A reload costs one release and one mount. The live blocks after 100 reloads are those after one.
- **Look for:** A second allocation for each step. The state copied because the function still holds it while the step runs, which would make a turn follow the size of the state. A remount for a generation that is already shown.
- **Queries:** `turns`, `allocations` with its live blocks, and `compare` for the sizes.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Done when

- [ ] Changing a cell's type while the app runs never crashes the old page.
- [ ] A reload releases the old state.
- [ ] After a save, the page shows the new code with no key pressed.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
