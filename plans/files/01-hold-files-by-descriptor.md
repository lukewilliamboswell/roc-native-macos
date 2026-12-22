---
title: Hold files by descriptor and raise the handle cap to 4096
area: files
kind: refactor
size: M
depends_on: ["Give the host's handle table a kind for each resource", "Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/core/HandleTable.swift, host/core/Settings.swift, host/effects/Files.swift, host/effects/FileService.swift, host/workers/Workers.swift, host/audio/Audio.swift, host/app/App.swift, host/driver/Spec.swift, host/interfaces.json, host/PROVENANCE.md, cli/Spec.roc, scripts/src/Spec.roc, docs/services.adoc, docs/architecture-services.adoc, docs/specs.adoc, docs/conventions.adoc, models/handle_table.qnt, host/tests/HandleTableModelTests.swift, examples/checksum, tests/apps/files]
---

A file the app holds keeps reading after the user renames it, moves it, or puts it in the Trash, and a file edited in place answers `Unreadable` instead of mixing bytes from two versions. An app can also hold 4,096 files on the page, up from 64. Today the host stores each file as an absolute path (`FileEntry` in `host/effects/Files.swift`) and reopens that path for every read (`fopen` in `Files.chunks`). A moved file becomes `Unreadable`, and a file replaced at the same path is read as the new file under the old size (cut short if it grew, and `Unreadable` only if it shrank). Meanwhile `handleCapacity` is capped at 64.

The folder, bookmark, and save-back issues all build on the descriptor-backed entry defined here.

## Host work

### Descriptor ownership and symlink safety

`FileEntry` replaces path-based reopening with an immutable `HeldDescriptor` class (`final class HeldDescriptor: @unchecked Sendable`):

- Holds `fd: Int32`, an optional refcounted `ScopedAccess?` retaining the exact resolved security-scoped `URL` (for sandboxed files), and the identity and stamp recorded at open: `device: dev_t`, `inode: ino_t`, `size: UInt64`, `mtimeSec: Int`, `mtimeNsec: Int`.
- `deinit` closes `fd` (`close(fd)`) and drops its `ScopedAccess` reference once the last `FileEntry` holding a reference to `HeldDescriptor` is released (`HandleTable.drainReleased()`, `HandleTable.discard()`, `FileService` read completion or cancellation, `reload()`, worker release, or `AudioService`). Because `cancelRead`, `reload()`, or worker copies can leave the last reference on `Files.queue` or a worker thread, `HeldDescriptor.deinit` is strictly `@MainActor`-free and thread-safe (`close(fd)` and `ScopedAccess` release are safe from any thread, with `ScopedAccess.deinit` routing off-main stops onto `@MainActor` via `MainActorHop.post`).
- `fileEntry(_:)` resolves the path via `realpath`, then opens it with `open(resolved, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)` so a symlink swapped between `realpath` and `open` fails with `ELOOP` and opening a FIFO never blocks. It calls `fstat(fd, &info)` on the descriptor, closes `fd` and returns `nil` if `st_mode & S_IFMT != S_IFREG` (not a regular file), and otherwise captures `(st_dev, st_ino, st_size, st_mtimespec)` into `HeldDescriptor`.

### Offset reads, bounds checks, and `F_GETPATH`

`Files.chunks` (on `Files.queue` or worker threads) reads via `pread(fd, buf, want, off_t(start + offset))` at explicit offsets so concurrent jobs share one `HeldDescriptor` with no shared seek cursor. Before reading:

- Validate `start <= entry.size` and `len <= entry.size - start` (checked overflow-free); out-of-range slices fail cleanly (`Unreadable`) and never wrap `off_t`.
- Enforce `len <= Settings.current.maxFileBytes` (reading `ROC_MAX_FILE_BYTES` via `host/core/Settings.swift`, never `ProcessInfo` directly) for page reads and digests, returning `TooLarge`.
- Compare `fstat(fd, &now)` against `(device, inode, size, mtimeSec, mtimeNsec)` before the first `pread` and after the last `pread`. Any mismatch or `fstat`/`pread` error returns `Unreadable`.

Outcomes by disk event:

- Renamed, moved within the volume, or moved to the Trash: reads succeed because the open descriptor follows the inode.
- Atomically replaced at the same path (how Mac editors save): reads return the snapshot originally picked.
- Edited in place: `Unreadable`.
- On an ejected or disconnected volume: `Unreadable`.

`object_url` (`kind 14`), `Audio`'s `Load` (`host/audio/Audio.swift`), and `save` resolve the current path on demand with `fcntl(fd, F_GETPATH, &buf)`, returning `Unavailable` if the file no longer has a valid path.

During an in-flight read, `@MainActor` retains a `FileEntry` alongside the job until `finishRead` runs so normal reads keep descriptor close ordering deterministic in captures and tests. When `cancelRead`, `reload()`, or a worker copy drops `@MainActor`'s copy first, the final `HeldDescriptor` reference may be released on `Files.queue` or a worker thread; `HeldDescriptor.deinit` therefore never assumes `@MainActor` isolation and closes `fd` (and releases `ScopedAccess`) safely on any thread.

### Handle capacity and `RLIMIT_NOFILE`

`HandleTable` (`host/core/HandleTable.swift`) accepts `capacity` at initialization (`4096` for `Host.pageHandles`, `64` for worker instances) and replaces linear slot scanning in `mint` with an O(1) free-list stack of available indices. `HandleKind.file.cap` becomes `4096` on the page and stays `64` inside a worker instance.

Because macOS GUI apps launch with a soft `RLIMIT_NOFILE` of 256, `App.swift` raises the soft limit at launch via `getrlimit(RLIMIT_NOFILE, &lim)` and `setrlimit(RLIMIT_NOFILE, ...)` to `min(OPEN_MAX, lim.rlim_max)` (targeting `OPEN_MAX = 10240`, leaving ~6,000 descriptors of headroom above the 4,096 handle cap for Swift/AppKit/SQLite/observatory FDs). If `open()` still fails with `EMFILE`/`ENFILE`, `deliverFiles` stops minting further handles and counts the unopened files in `Received.refused` rather than crashing.

`host/interfaces.json` and `host/PROVENANCE.md` add `open`, `fstat`, `fcntl`, `getrlimit`, and `setrlimit` in `libSystem` (POSIX man pages as evidence), plus `fstat$INODE64` (`"only": ["x86_64-macos"]`, matching `stat$INODE64`). `pread` and `close` are already in the catalog.

Held descriptors carry two documented costs: a volume cannot be ejected while an entry stays live, and reading an unmaterialized iCloud Drive file blocks `Files.queue` (off `@MainActor`) until macOS downloads it (Apple TN3150); a cancelled read drops its result once the blocked call returns.

For sandboxed apps, `ScopedAccess` is `final class ScopedAccess: @unchecked Sendable` holding `let url: URL` (the exact resolved security-scoped `URL`), backed by a `Synchronization.Mutex`-guarded weak canonical-URL deduplication table (`[String: WeakScopedAccess]`, checking object identity before removing its entry on `deinit`). `HeldDescriptor` retains its `ScopedAccess` for the full lifetime of every `FileEntry` that references it, keeping path-based follow-ups (`F_GETPATH` for `object_url`, `Audio`, `save`, and Quick Look) and bookmark refreshes authorized until the app drops the file. In `ScopedAccess.deinit`, if `Thread.isMainThread` it calls `url.stopAccessingSecurityScopedResource()` synchronously; otherwise it dispatches via `MainActorHop.post` (`Task { @MainActor [url] in url.stopAccessingSecurityScopedResource() }`). This preserves both `@MainActor`-free `HeldDescriptor.deinit` (when `cancelRead`, `reload()`, or workers drop the final reference off-main) and `security/06`'s `invGiveUpOnMainThread`.

## Modelling

Quint. Extends `models/handle_table.qnt` (`FileHandleModel`) with descriptor lifetimes and read snapshots:

- State added: a model filesystem (each file's identity, content version, path, and volume mount flag), each entry's `(id, stamp)` taken at mint, `jobs` in flight (each holding an entry copy and byte range), and each descriptor's explicit owner set `owners(fd)`.
- Actions added: `deliverFiles` (batch mint + cap/open refusals), `startRead`, `readPosted(job, found)`, `finishRead`, `cancelRead`, `sendToWorker`, `workerAnswer`, and external actions `envRename`, `envReplace`, `envEditInPlace`, `envEject`. Descriptors close automatically inside whichever step removes the last owner from `owners(fd)`.
- Invariants added:
  - `invReadIsSnapshotOrUnreadable`: a finished read matches the version stamped at mint or returns `Unreadable`;
  - `invDescriptorOwned`: a descriptor is open iff its owner set across tables and active jobs is non-empty;
  - `invRefusedCounted`: minted + refused equals offered files;
  - `invFreeListConsistent`: free-list indices are disjoint from live/retired slots and permit O(1) minting up to `CAPACITY` (`4096` page, `64` worker).
- Witness runs: `capRefusalAndReclaimTest`, `movedFileStillReadsTest`, `replacedFileReadsSnapshotTest`, `releaseDuringReadTest` (handle dropped mid-read, descriptor closes after `finishRead`), `workerCrossingTest`, plus matched pairs (`editedInPlaceUnreadableTest` / `editFoundAtReadTest`, `ejectedBeforeOpenTest` / `missingFoundAtDeliveryTest`).
- `host/tests/HandleTableModelTests.swift` drives `HandleTable`, `Files.fileEntry`, and `Files.chunks` against a temporary directory (staging renames/replacements/edits before calls, simulating eject at the read test seam, and asserting descriptor open/close state via `fcntl(fd, F_GETFD)` around the final owner release).

Capture validation: `deliverFiles`, `startRead`, `cancelRead`, `finishRead`, `sendToWorker`, and `workerAnswer` record via `Observe.transition` on `@MainActor` (or worker thread for worker-table steps); `readPosted(job, found)` records `Read | StampDiffers | Gone | BadDescriptor` on `Files.queue` or the worker thread before hopping (`BadDescriptor` is never caused by `env*`, so a capture containing `BadDescriptor` fails validation). `deliverFiles` records `Opened | Missing | NotRegular` per offered path. `restore` and `matches` include active jobs and derive `owners(fd)`. Captures come from `examples/checksum`, `tests/apps/files`, and `tests/apps/workers`.

roc-star. No Roc code changes, so no suite is added.

## Tests

`files` and `drop` spec steps gain `:scratch` (copying fixtures to a per-run temp directory), plus `(rename-scratch "hello.txt" "moved.txt")` and `(rewrite-scratch "hello.txt" "new text")` in `cli/Spec.roc`, `scripts/src/Spec.roc`, and `host/driver/Spec.swift`.

- In `tests/apps/files`: pick a `:scratch` file, run `rename-scratch`, verify its digest succeeds; run `rewrite-scratch` and expect `Unreadable`; pick 65 files and expect all 65 with `0` refused.
- In Checksum (`examples/checksum`): verify a file after `rename-scratch`, and expect `"Changed while reading"` after `rewrite-scratch`.

## Documentation

- `docs/services.adoc` ("Files", reference): document the 4,096 page cap (64 per worker), move/rename persistence, snapshot behavior on replace, and `Unreadable` on in-place edits.
- `docs/architecture-services.adoc` ("Files", explanation): document `HeldDescriptor`, `pread` + `fstat` checks, `RLIMIT_NOFILE` setup, free-list `HandleTable`, and the two descriptor costs (volume eject lock, iCloud materialization), with a Mermaid sequence diagram of a read crossing between `@MainActor` and `Files.queue`.
- `docs/specs.adoc` (reference): document `:scratch`, `rename-scratch`, and `rewrite-scratch`.
- `docs/examples.adoc` / `docs/files.adoc`: remove the obsolete note about Music budgeting around 64 handles.
- `docs/conventions.adoc` ("The models", reference): update `models/handle_table.qnt` invariants.
- Release notes: "An app can hold 4,096 files, up from 64. A held file now follows a rename or move, and a file edited after it was picked reads as `Unreadable`."

## Examples

Checksum (`examples/checksum`) verifies releases of hundreds of files in one drop, keeps hashing if a file is moved mid-check, and displays `"Changed while reading"` when a file is edited or partially downloaded. Comments at the digest reaction explain `Unreadable` and offering a retry. The 65-file, rename, and rewrite tests without UI changes live in `tests/apps/files`.

## Decisions

- **Hold open descriptors instead of device/inode reopens**: Use `open(O_NOFOLLOW)` + `pread` + `fstat` checks instead of storing `(path, dev, ino)` and reopening per read. Reopening breaks whenever a file is moved or renamed in Finder, which is routine on macOS; holding the descriptor matches Windows' read-handle semantics.
- **Retain refcounted `ScopedAccess` for the full `FileEntry` lifetime**: Store `final class ScopedAccess: @unchecked Sendable` (holding `let url: URL`, backed by a `Synchronization.Mutex`-guarded `[String: WeakScopedAccess]` deduplication table with identity-checked removal on `deinit`) on `HeldDescriptor` rather than releasing security-scoped access right after `open()`, so `F_GETPATH`-based operations (`object_url`, `Audio`, `save`, Quick Look) stay authorized as long as the handle lives.
- **Keep `HeldDescriptor.deinit` thread-safe and `@MainActor`-free while honoring `invGiveUpOnMainThread`**: Do not assume the last `HeldDescriptor` reference is always released on `@MainActor`, since `cancelRead`, `reload()`, and worker copies can drop the final reference on background threads. `HeldDescriptor.deinit` closes `fd` safely on any thread, and `ScopedAccess.deinit` calls `url.stopAccessingSecurityScopedResource()` synchronously when `Thread.isMainThread` or dispatches it via `MainActorHop.post` (`Task { @MainActor [url] in url.stopAccessingSecurityScopedResource() }`) when off-main.
- **Raise the page file-handle cap to 4,096**: Raise `HandleKind.file.cap` on the page from 64 to 4,096 (matching Windows) while keeping worker instances at 64. Folder listings return up to 256 handles per page, which overflows a 64-slot page table.

## Performance

- **What can grow:** files held (to 4,096), files in one drop, bytes per file and reads in flight. The cost to mint, release or read one handle must not depend on how many are held.
- **Record:** `tests/apps/files` for picking 65 files, renaming and reading, and Checksum for ordinary hashing. Add a scenario in `bench/app` that drops 64, 512 and 4,096 files, then reads and releases one of them.
- **Expected cost:** one delivery turn per drop, with allocations and command bytes linear in the files offered and a fixed number for each file. Reading or releasing one costs the same at all three sizes. No file is opened again for a later read, and an idle app does nothing for held files. Bound the one-file step with `expect-work` and `expect-allocations-at-most`.
- **Look for:** `open` and `fstat` of a whole drop on the main thread, a scan of the handle table to mint or release, and a read copied into a second buffer on its way to Roc.
- **Queries:** `turns`, `allocations`, `effects`, `slow_ticks` for the delivery tick, and `resources`. The capture does not count open descriptors, so the host test that checks them with `fcntl` covers that.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `FileEntry` holds `HeldDescriptor` (`open` with `O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC`, `fstat` `S_ISREG`, thread-safe `@MainActor`-free `deinit`, and `final class ScopedAccess: @unchecked Sendable` holding `let url: URL` with a `Synchronization.Mutex`-guarded `[String: WeakScopedAccess]` identity-checked dedup table whose `deinit` calls `url.stopAccessingSecurityScopedResource()` synchronously if `Thread.isMainThread` and via `MainActorHop.post` otherwise), `Files.chunks` uses overflow-checked `pread` + pre/post `fstat` stamp checks and `Settings.current.maxFileBytes`, and `F_GETPATH` resolves current paths for `object_url`, `Audio`, and `save`.
- [ ] `HandleTable` (`host/core/HandleTable.swift`) uses an O(1) free list, enforces `4096` page cap (`64` per worker), and `App.swift` raises `RLIMIT_NOFILE` to `min(OPEN_MAX, rlim_max)` at launch without crashing on `EMFILE`.
- [ ] `host/interfaces.json` and `host/PROVENANCE.md` add `open`, `fstat`, `fcntl`, `getrlimit`, `setrlimit`, and `fstat$INODE64` (`x86_64-macos` only) with POSIX/Apple provenance.
- [ ] `models/handle_table.qnt` (`invReadIsSnapshotOrUnreadable`, `invDescriptorOwned`, `invRefusedCounted`, `invFreeListConsistent`), `host/tests/HandleTableModelTests.swift` (plain/ASan/TSan), and capture validation on Checksum, `tests/apps/files`, and `tests/apps/workers` pass.
- [ ] `:scratch`, `rename-scratch`, and `rewrite-scratch` specs pass in `tests/apps/files` (including 65 files with 0 refused) and `examples/checksum`; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `host/src/effects/files.rs:38` (`MAX_HANDLES = 4096`), `docs/ui.adoc`, "File pickers and drops", `docs/architecture.adoc`, "Carry authority in bounded handles".
- roc-signals `design.md`, "Files": a changed file answers `Unreadable`; a `File` is a snapshot.
- `man 2 open`, `man 2 pread`, `man 2 fcntl` (`F_GETPATH`), `man 2 setrlimit`.
- https://developer.apple.com/documentation/technotes/tn3150-getting-ready-for-data-less-files
