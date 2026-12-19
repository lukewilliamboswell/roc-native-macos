---
title: Build the Zig worker runtime on zio into libhost.a
area: host-refactor
kind: tooling
size: L
depends_on: ["Compile host sources from subdirectories of host/", "Write the host's standing rules and layout into the architecture chapter", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/zig/build.zig (new), host/zig/build.zig.zon (new), host/zig/include/zl.h (new), host/zig/src/zl.zig (new), host/zig/src/runtime.zig (new), host/bridging.h (new), host/workers/ZigRuntime.swift (new), host/tests/ZigRuntimeTests.swift (new), host/interfaces.json, host/PROVENANCE.md, scripts/build.roc, scripts/src/Build.roc, scripts/host_tests.roc, Blueprint.roc, .github/actions/setup-zig/action.yml (new), .github/workflows/ci.yml, .github/workflows/release.yml, sbom/composition.json, THIRD_PARTY_LICENSES.md, AGENTS.md, docs/architecture-build.adoc, docs/architecture.adoc, docs/contributing.adoc, docs/conventions.adoc]
---

Once this lands, `libhost.a` carries a coroutine runtime written in Zig on zio, built by a pinned Zig as the Swift is built by a pinned Xcode, and Swift calls it through one header. Nothing uses it yet: worker instances still run on threads (`host/workers/Workers.swift:432-506`) until "Let a worker job wait without holding a pool slot" moves them. This is the first use of Zig in the host's build, so this issue owns the whole mechanism: the pin and its check, how CI installs Zig, where zio's commit and hash live, the fingerprint, the catalog entries and the statement in `host/PROVENANCE.md`. The scope is one pinned toolchain and one vendored dependency. Scheduling, waits, preemption, handles and the page's side are the workers area's.

The spike built this layer and ran it in the real host (`host/zig/` in its worktree; the roadmap repository's `spike-report.md`, "Stage C" and "Every change `scripts/build.roc` needed"). What follows keeps what it proved and settles what it left: it declared the Zig functions in Swift with `@_silgen_name`, its fingerprint missed the Zig sources so a stale archive was reused, it took whatever `zig` was on PATH, zio was a directory path, and the archive imported 93 libSystem symbols the catalog does not have.

## Host work

### The layout

```
host/zig/
  build.zig          one static library, `zl`
  build.zig.zon      the Zig version it needs, and zio by URL and hash
  include/zl.h       the C interface: the one place Swift and Zig name each other
  src/zl.zig         the root: options, the panic handler, the header check
  src/runtime.zig    start, spawn, the running instance
host/bridging.h      includes roc_swift_abi.h, then zig/include/zl.h
```

`host/zig/` is first-party source and joins "The directories". The Swift walk of "Compile host sources from subdirectories of host/" leaves it out, as it leaves out `host/tests/`. The workers' issues add files under `host/zig/src/` (`wait.zig`, `stop.zig`, `preempt.zig`).

### The pin and its check

The Zig that builds the runtime is pinned in `.github/actions/setup-zig/action.yml`, a composite action shaped like `.github/actions/setup-xcode/action.yml`: its input defaults are the pin. They are the version, `0.17.1`, and the SHA-256 of the two macOS archives ziglang.org publishes for it. The action downloads the archive for the runner's architecture, checks its digest, puts `zig` on PATH and requires `zig version` to print the pinned version. `ci.yml` and `release.yml` use it wherever they use `setup-xcode`.

`scripts/build.roc` reads the same defaults with the parser that reads Xcode's (`Build.toolchain_pin`, `scripts/src/Build.roc:144`), runs `zig version`, and stops before compiling anything when the answer differs, in one sentence that names the version found, the version pinned and the file that pins it. `ROC_HOST_TOOLCHAIN=any` allows another Zig as it allows another Xcode, with the same warning and the same note in the audit (`scripts/build.roc:161-168`); no second variable is added. `Blueprint.roc`'s `Expect` list for the build task gains `zig` (`Blueprint.roc:80`). A contributor installs Zig 0.17.1 once, as they install the pinned Xcode.

`host/zig/build.zig.zon` carries `.minimum_zig_version`, which is a floor and so only a second line of defence; the check in `scripts/build.roc` is the pin.

### zio's commit and hash

`build.zig.zon` names zio as a dependency of the maintainer's fork by URL, commit and content hash:

```zig
.dependencies = .{
    .zio = .{
        .url = "git+https://github.com/lukewilliamboswell/zio#c1c5371a019260a585064ac2c143aaeb080caef4",
        .hash = "<the hash `zig fetch` prints for that commit>",
    },
},
```

Zig refuses content whose hash differs, so the commit and the bytes are both pinned in one reviewed line. The fork is `lukewilliamboswell/zio` on `main` at commit `c1c5371a019260a585064ac2c143aaeb080caef4` (PR #1 merged from `zig-0.17.1`, carrying Zig 0.17.1 support, `yieldBehind`/`yieldThroughLoop`, cancel on never-submitted completion, and Quint model checks; upstream `c0a6b587` from the spike is an ancestor). The spike's measurements are repeated against this pinned commit. The build passes `--global-cache-dir build/zig-cache`, so zio is fetched once into the checkout's own `build/` and nothing is taken from the machine's cache, and CI caches that directory beside the linker inputs' (`build/link-inputs-cache`). A clean build needs the network once, as it does today for the linker inputs.

Moving zio is a pull request that changes those two values and, when the archive's imports change, the catalog.

### The Zig step in the build

`compile!` (`scripts/build.roc:206-217`) gains one step before `libtool`, planned by a pure function `Build.zig_args`:

```
zig build -Doptimize=ReleaseSafe -Dtarget=<aarch64|x86_64>-macos.15.0
    --prefix <objects dir>/zig --cache-dir <objects dir>/zig-cache
    --global-cache-dir <checkout>/build/zig-cache
```

run in `host/zig`. The deployment target is the host's, macOS 15. With `--cache-dir` under the objects directory `host/zig/` gains no cache directory, and `build -- host --reproduce`, which compiles in two directories (`scripts/build.roc:219-240`), compiles the Zig twice as well. Either Mac builds both targets: the spike built `x86_64` on Apple silicon.

`libtool` then takes `zig/lib/libzl.a` beside the Swift objects. `libtool -static` accepts an archive as an input and copies its members, so `Build.libtool_args` (`scripts/src/Build.roc:212-213`) takes the archive's path as one more sorted input. The archive has one member, `zl_zcu.o`, which no Swift source can be named. Because `roc-lang/roc` links `libhost.a` lazily with `-dead_strip`, two structural splits guarantee that `zl_zcu.o` (`libzio`) is actually dead-stripped from `Grants.none` binaries such as `examples/counter/counter` (verified by `nm -U`): `host/abi/Runtime.swift` decouples from `WorkerContext` and `zl_current()` through a nullable BSS hook table populated by `roc_grant_register_workers` (`security/01`), and `glue/SwiftGlue.roc` splits generated glue into core and worker files (`RocGlueCore.swift` and `RocGlueWorkers.swift`). Without those two splits, `Runtime.swift` or a monolithic `RocGlue.swift` would reference `host/workers/` directly and pull `zl_zcu.o` into every executable.

`build.zig` sets three things, each for a reason the spike found:

- `bundle_compiler_rt = false`. Zig would otherwise put its own compiler-rt in the archive, and that library defines `_cos`, `_sin`, `_exp2`, `_log10`, `_memcpy` and `___stack_chk_fail`. Once merged into `libhost.a` those definitions would replace libSystem's for the whole host and the app. Without it the archive imports `___divti3` and `_exp` from libSystem, which the catalog gains.
- `strip = true`. The archive then holds no path: `strings` finds neither the checkout's path nor the home directory in it.
- `link_libc = true`, so Zig calls libSystem through its own declarations and links nothing statically (and `zig build-lib` reads no Apple SDK `.tbd` or framework files when building a static library).

### Safe mode, and a panic is the host's fatal error

The spike built `ReleaseFast`, where an index out of range or an overflow in the runtime is undefined behaviour. This issue commits to `ReleaseSafe` with the root's panic handler calling a function the host defines:

```c
// Defined by the host: report a failure in one sentence and exit.
_Noreturn void zl_host_fatal(const char *message, uint64_t length);
```

`host/workers/ZigRuntime.swift` defines it with `@_cdecl` and calls `fatal`, so a defect in the runtime ends the process as an unknown command does, with one sentence. Built this way and linked into a small C program, an out-of-range index printed `roc-native-macos: the worker runtime stopped: index out of bounds: index 7, len 3` and exited with the status the program chose. The safe archive is 247 KiB against 187 KiB for arm64, and it imports two more symbols, `___stack_chk_fail` and `___stack_chk_guard`, which the catalog already has. `ReleaseSafe` stays unless `bench/workers` later proves a switch-cost regression that justifies `ReleaseFast` with explicit bounds checks.

### Header, runtime contract, and stack/FD bounds

`host/zig/include/zl.h` is written by hand. When this issue lands it declares:

```c
typedef struct zl_task zl_task;
typedef void (*zl_entry)(void *context);

// Any thread. Starts the executors; returns 1 on success, 0 on invalid arguments
// (executors == 0, already started, or thread/kqueue startup failure).
uint8_t zl_start(uint32_t executors, uint64_t stack_bytes);

// Any thread after zl_start. Runs `entry(context)` on a coroutine of its own;
// calls `zl_host_fatal` if called before `zl_start` or if stack reservation fails.
zl_task *zl_spawn(zl_entry entry, void *context);
void zl_drop(zl_task *task);

// The context of the coroutine running on the calling thread, or NULL on
// a thread that is running none: the main thread, a dispatch queue.
void *zl_current(void);

// On a coroutine. Lets another run; may return on another thread.
void zl_yield(void);

uint64_t zl_stat(uint32_t which);
_Noreturn void zl_host_fatal(const char *message, uint64_t length);
```

`zl_start` validates `executors >= 1` (clamped or rejected cleanly; never zero) and refuses double-initialization by returning `0`. `stack_bytes == 0` uses zio's default; when M6 "Let a worker job wait without holding a pool slot" uses it, `stack_bytes` is `64 * 1024 * 1024` committed whole up front (not fault-grown, which stops at ~84% on zio `v0.20.1` and fails signal delivery near the stack edge; stack overflow aborts via zio's guard/panic). `zl_drop` frees a completed task handle and must only be called once per finished task.

`RLIMIT_NOFILE`: a launched macOS GUI app starts with a soft open-file limit of 256 (`launchctl limit maxfiles`). `zio`'s kqueue loop and per-executor wake pipes consume only a handful of descriptors (~2 FDs per executor, well below 256), so this issue does not call `setrlimit` and adds no `getrlimit`/`setrlimit` catalog entries; raising `RLIMIT_NOFILE` belongs to the descriptor/socket issues (`files/01`, `workers/08`, `network/06`).

`zl_current` is how "the scheduler names the running instance" is kept. zio already records the task each executor is running (`getCurrentTaskOrNull`, `src/runtime.zig:1555` at the pinned commit), so the lookup reads that record and nothing in Swift sets or clears a key around a park, which the spike did by hand in three places and called fragile. The waits and the cancel are declared by "Let a worker job wait without holding a pool slot", in the same header.

Swift sees the header through `host/bridging.h`, which includes the generated `roc_swift_abi.h` and then `zig/include/zl.h`, and which becomes the `-import-objc-header` in place of the generated file (`scripts/src/Build.roc:117-118`). The generated file `host/roc_swift_abi.h` is still written and checked where it is, and the `host/core/` typecheck ("Collect the AppKit-free logic in host/core and compile it alone") continues to use `host/roc_swift_abi.h` alone so core code cannot call `zl_*`. No Swift file spells a Zig function's signature (`@_silgen_name` is forbidden), which is rule 6 of the standing rules.

Zig sees the same header through the build's translate-C step (`b.addTranslateC`; `@cImport` is not a builtin in Zig 0.17.1), and a `comptime` block in `src/zl.zig` compares each exported function with its declaration: the number of parameters, and each parameter's and the result's size and kind. I built this. Changing `zl_sleep`'s parameter from `uint64_t` to `uint32_t` in the header alone stopped the Zig build with `zl.h and zl.zig disagree on a parameter of zl_sleep`. So a function the runtime exports cannot differ from the header: Swift's calls are typed by it and Zig's definitions are checked against it.

A function the host defines for Zig to call, such as `zl_host_fatal`, needs one more line. Swift does not compare a `@_cdecl` definition with a declaration of the same name in the bridging header: a definition with a `UInt32` where the header says `uint64_t` compiled. It does stop when the same file also calls the function through the header, with `function type mismatch, declared as … but used as …`. So each such definition sits beside one call of itself through the header's name, in a function that is never run, and `Build.park_check`'s neighbour `Build.defined_for_zig` fails the build when a `@_cdecl("zl_host_…")` has no such call in its file.

A hosted function written in Zig takes Roc values. It gets `RocList`, `RocBox` and the entry points' signatures from the generated header by the same step: `zig translate-c host/roc_swift_abi.h` succeeds on today's file. To keep that import clean, `host/roc_swift_abi.h` stays free of `<stdatomic.h>` and `_Atomic` parameter types, using `__atomic_*` compiler builtins inside `static inline` helpers whenever atomic operations are needed in the header.

### The fingerprint

`Build.host_inputs` (`scripts/src/Build.roc:217-218`) gains `host/bridging.h` and every file under `host/zig/`, found by the walk the Swift sources use. `Build.host_fingerprint_text` gains a `zig` line holding what `zig version` printed, and its version line moves to `v3`. zio's commit and hash are in `build.zig.zon`, which is one of the hashed files, and the optimise mode and target strings are in `scripts/src/Build.roc`, which already is. With that, the case the spike met cannot recur: it changed `build.zig` and the cached `libhost.a` was reused.

### The catalog

The audit reads the archive's undefined symbols (`scripts/build.roc:342-354`), so what the Zig member imports must be in `host/interfaces.json` from the day it is merged, used or not.

As the spike built it the member imports 122 symbols, 93 of them new to the catalog. I rebuilt it from a copy and got the same 93 and the same bytes (SHA-256 `0edfa322…`). The spike traced 80 of the 93 to Zig's `std.Io`. Two builds answer whether they must be carried:

| Build | New symbols, arm64 | Archive |
|---|---|---|
| As the spike built it | 93 | 432,504 bytes |
| The root declares `std_options_debug_io = std.Io.failing` and `std_options_debug_threaded_io = null` | 62 | 187,176 bytes |
| The same, with zio's event loop compiled without its file, socket and process operations | about 21, not built | |

The second row is a build option and needs no fork. By default the standard library's debug output is `std.Io.Threaded`, whose table of functions names every file, socket and process call; pointing it at `std.Io.failing` removes 31 imports, among them `posix_spawn` and its ten helpers, `getaddrinfo`, `sendfile` and `___ulock_wait2`. The runtime behaves the same in the test I ran: 2,000 coroutines slept and finished, one was woken by an event set from another thread, one was cancelled in a 60 s sleep, and coroutines resumed on a thread other than the one they parked on. Debug printing from Zig then goes nowhere, which is right for a library whose only report is `zl_host_fatal`.

Of the 62 that remain, 21 are the scheduler's: threads (`pthread_create`, `pthread_join`, `pthread_detach`, `pthread_kill`, `pthread_self`, four `pthread_attr_` functions), `kqueue` and `kevent`, `clock_gettime`, `sched_yield`, `pipe`, `fcntl`, `poll`, `sigaction`, `sigaltstack`, `raise`, `__divti3` and `exp`. The other 41 are file, socket and process calls that zio's event loop reaches through a run-time switch over the kind of operation (`src/ev/loop.zig:1250`, `src/ev/backends/kqueue.zig:693` at the pinned commit), so the compiler cannot drop them. A compile-time option in the fork that leaves those kinds out would. That is the third row, and I did not build it.

This issue takes the second row and adds 64 new `libSystem` catalog entries in `host/interfaces.json`: 62 new symbols referenced on `arm64-macos` (60 shared across both architectures plus `_fstat` and `_fstatat`) and 61 new symbols referenced on `x86_64-macos` (where `_fstat$INODE64` and `_fstatat$INODE64` carry `"only": ["x86_64-macos"]` in place of `_fstat` and `_fstatat`, and `_bzero` maps to `___bzero`, which is already in the catalog). Removing the remaining 41 `std.Io`/kqueue entries with a fork compile-time option is out of scope here, since every one of the 64 entries has public evidence of a kind the catalog already cites:

- POSIX functions: the standard and the manual page, as for the 86 libSystem symbols there now.
- `___getdirentries64`: the directory-reading call of apple-oss-distributions/xnu (`bsd/kern/syscalls.master`), as `__ulock_wait` is cited from xnu today.
- `___divti3`: compiler-rt's 128-bit division (llvm-project `compiler-rt/lib/builtins/divti3.c`), as `__ashlti3` is cited today.
- `_exp`: the C standard's, in libSystem's maths library.
- For each, the caller: ziglang/zig `lib/std` or the fork of zio at the pinned commit, the rule `host/PROVENANCE.md` already applies to the run shims.

The linker inputs are published once after the feature work, and the workers' issues that add waits on descriptors or run programs add their own symbols to the same entry.

### What `host/PROVENANCE.md` gains

A section "The Zig worker runtime" that says: the runtime is this repository's Zig source and zio's, compiled by the pinned Zig into an object that is merged into `libhost.a`, and it is inventoried by the same audit as the compiled Swift. Code compiled with the pinned Zig against the headers Zig carries is not SDK material: only the compiled archive is a linker input, as the compiled Swift host is, and no header is redistributed. The catalog's rule does not change: a symbol the archive imports joins with public evidence, and neither Zig's bundled headers nor its `std.c` declarations are evidence for which library exports a symbol.

`THIRD_PARTY_LICENSES.md` and `sbom/composition.json` gain zio (MIT, the fork's URL and commit) and Zig's standard library (MIT), whose code is compiled into the archive.

### Reproducible bytes

The spike showed `build -- host --reproduce` passing for both targets with the Zig member in the archive. I added three checks on the Zig archive alone: built in two directories of different depth with two empty global caches, it had the same SHA-256; built twice in one directory with the local cache removed and another global cache, the safe build had the same SHA-256; and no build held a path. Not tried: another machine, another macOS release, a CI runner, and an Intel Mac as the build machine. The gate's `--reproduce` stage is where those are found.

### Intel

The runtime cross-compiles for `x86_64-macos.15.0`. Its imports match the arm64 list except that `_fstat$INODE64` and `_fstatat$INODE64` (`only: ["x86_64-macos"]`) replace `_fstat` and `_fstatat`, and `___bzero` (already in the catalog) replaces `_bzero` (61 new symbols on `x64mac` vs 62 on `arm64mac`, 64 new entries in `host/interfaces.json`). Nothing has run on Intel: the context switch there is zio's x86-64 assembly, and its first run is the Intel CI job of the gate.

### What stays in Swift

The typed heap, the allocator symbols Roc calls (`roc_alloc`, `roc_dealloc`, `roc_realloc`) and each instance's `HandleTable` stay in Swift and stay the instance's own, as the spike left them. `Runtime.swift` reaches worker state only through its nullable BSS hook table (populated by `roc_grant_register_workers`), so it holds no direct link reference to `WorkerContext` or `zl_current()`. The one thing that moves is the answer to "which instance is running here": `WorkerContext.current` (`host/workers/Workers.swift:121`) reads `zl_current()` where it reads a thread's key today, in the workers' issue that moves instances onto coroutines. The page's instance is not on an executor, so `zl_current` answers NULL on the main thread and the page's heap and table are found as they are today.

### The build's checks for Swift around Roc

Rule 13 of the standing rules says what Swift may do around a coroutine that can leave its thread. Two parts of it are checked by reading objects, and the check lands here, in a pure function `Build.park_check` that `compile!` runs on the Swift objects before `libtool`:

- No Swift object imports a function that parks. The list is `Build.parking`, which starts as `_zl_yield` and gains each wait the workers' issues add. A hosted function that waits therefore cannot be written in Swift without failing the build.
- The objects of the instance files import none of `__objc_autoreleasePoolPush`, `_os_unfair_lock_lock`, `_pthread_getspecific`, `_pthread_self` and `_OBJC_CLASS_$_NSThread`. The list of instance files is `Build.beneath_roc`. It is empty when this issue lands. "Split Workers.swift so a hosted effect family is one file" puts the instance loop and its guarded call in a file of their own, and "Let a worker job wait without holding a pool slot" names that file here when it moves the loop onto a coroutine. The loop must be in a file of its own for this to work: `host/workers/Workers.swift` also holds `TempFile`, which takes an unfair lock for good reason (`host/workers/Workers.swift:262-301`).

A failure is one sentence naming the object, the symbol and the rule. The check reads `nm -u` output, which the audit already takes (`scripts/build.roc:353`). It sees a construct inlined into the object from another file, `Mutex.withLock` among them, and misses one in a function the file only calls. So an instance file that needs a lock for a moment between two calls into Roc calls a function in another file that takes and releases it, and review keeps the rest, as the rule's table says.

### What the sanitizer stage needs

"Run the host's unit tests under Thread Sanitizer and Address Sanitizer" builds this archive too. zio registers each coroutine with Thread Sanitizer, and the spike compiled that build (64 `__tsan_` imports) and did not run it. zio has no Address Sanitizer annotations for a stack switch, so that stage either leaves the runtime's cases out or the fork gains them. `Build.zig_args` takes the sanitizer as a parameter so that stage decides.

## Modelling

Quint: none here. This issue adds a build step and six functions; the states of a coroutine (queued, running, parked, woken, ended) are `models/worker_pool.qnt`'s, in "Let a worker job wait without holding a pool slot", validated from captures.

roc-star: `tests/star/scripts/correctness.roc` gains properties over the new pure functions in `scripts/src/Build.roc`. `park_check` fails exactly when a listed symbol is imported by an object the list applies to. `zig_check` answers `Pinned` only for the pinned version and allows another only under `ROC_HOST_TOOLCHAIN=any`. The fingerprint text differs whenever the Zig version line or any one input's digest differs. `libtool_args` gives the same answer for every order of its inputs. No performance suite: the inputs are a handful of paths.

## Tests

- `expect`s in `scripts/src/Build.roc` for `zig_pin`, `zig_check`, `zig_args` for each target, `host_inputs` with files under `host/zig/`, and the fingerprint's `zig` line.
- `host/tests/ZigRuntimeTests.swift`, in the host's test program: start four executors; spawn 2,000 coroutines that each yield 100 times and check after every yield that `zl_current()` is their own context; require that some resumed on another thread, from `zl_stat`; check `zl_current()` is NULL on the test's own thread. The test fails if "which instance is running here" is ever taken from the thread.
- `zig build test` in `host/zig`, run by the host-test stage for the machine's own architecture: the header check, and a child process whose panic must print one sentence through a test definition of `zl_host_fatal`.
- `build -- host --reproduce` for both targets, unchanged in form, now with the Zig member.
- `expect`s for `Build.park_check` over `nm` output: a Swift object importing `_zl_yield` fails, an instance object importing `_os_unfair_lock_lock` fails, and another object importing it passes.
- A check that fails first on purpose and is kept as an `expect`: a fingerprint computed before and after a one-byte change to `host/zig/build.zig` differs.
- An `nm -U` check on the linked `examples/counter/counter` binary confirms zero `zl_*` symbols are pulled into apps that do not link `Workers` (preserved once M3's `Grants` wires `Workers` behind `roc_grant_register_workers` and M6 switches `Workers` onto `zl_*`).

## Documentation

- `docs/architecture-build.adoc`, new section "The Zig worker runtime" (explanation): why part of the host is Zig, what is in `host/zig/`, why compiler-rt is left out, why the mode is safe, how lazy `libhost.a` linking plus `Runtime.swift`'s nullable BSS hook table (populated by `roc_grant_register_workers`) and the `RocGlueCore.swift` / `RocGlueWorkers.swift` split keep `zl_zcu.o` (`libzio`) dead-stripped from `Grants.none` binaries, and how `zl.h` and an `<stdatomic.h>`-free `roc_swift_abi.h` hold both sides. A Mermaid diagram of the build: Swift sources to objects, Zig sources and zio to `libzl.a`, both into `libtool`, then the audit against the catalog.
- `docs/architecture-build.adoc`, "Linker inputs: no Apple SDK files" (explanation): the statement `host/PROVENANCE.md` gains, in one paragraph, linking to the file.
- `docs/contributing.adoc`, new section "The pinned Zig" after "The pinned Xcode" (how-to): install it, what the build prints on another version, how to move the pin, how to move zio's commit and take the hash.
- `docs/conventions.adoc`, "Where things go" and "The check gate" (reference): `host/zig/` and `host/bridging.h`; `zig` among the programs the gate needs.
- `docs/architecture.adoc`, "Host structure", "The directories" (explanation): the row for `host/zig/`.
- `AGENTS.md`: the invariant "The host is built with exactly the pinned Xcode" becomes "with exactly the pinned Xcode and the pinned Zig", naming both actions; the first invariant gains the sentence that the compiled Zig is inventoried like the compiled Swift.
- Release notes: "Building the platform from source needs Zig 0.17.1."

## Examples

No home among the nine apps and no fixture: no app's code changes, and an app built against this host behaves as before.

## Decisions

- **Keep `zl_zcu.o` lazy in `libhost.a` and decoupled from core runtime and glue**: Decouple `Runtime.swift` from `WorkerContext`/`zl_current()` via a nullable BSS hook table populated by `roc_grant_register_workers`, and split `SwiftGlue` output into `RocGlueCore.swift` and `RocGlueWorkers.swift`. Keeping all `zl_*` and worker references behind those boundaries ensures `Grants.none` apps such as `examples/counter/counter` dead-strip `zl_zcu.o` (`libzio`) completely (verified by `nm -U`), keeping non-worker binaries free of the 247 KiB runtime.
- **Keep `host/roc_swift_abi.h` free of `<stdatomic.h>` and `_Atomic` parameter types**: Use `__atomic_*` compiler builtins inside `static inline` helpers instead of `<stdatomic.h>` or `_Atomic` parameter qualifiers in `host/roc_swift_abi.h` so `zig translate-c` imports the generated header cleanly.
- **Ship `ReleaseSafe` with `zl_host_fatal`**: Prefer safety checks routed through `fatal` over `ReleaseFast` until `bench/workers` proves a switch-cost regression that justifies explicit bounds checks in `ReleaseFast`.

## Acceptance Criteria

- [ ] `.github/actions/setup-zig/action.yml` pins Zig `0.17.1` with SHA-256 digests for both macOS architectures and is wired into `ci.yml` and `release.yml`.
- [ ] `Blueprint.roc` lists `zig` in `Expect`; `scripts/build.roc` checks `zig version` against the pin (respecting `ROC_HOST_TOOLCHAIN=any`) before compiling, runs `zig build -Doptimize=ReleaseSafe -Dtarget=<arch>-macos.15.0` with `--global-cache-dir build/zig-cache`, and merges `libzl.a` via `libtool -static -D`.
- [ ] `host/zig/build.zig` sets `bundle_compiler_rt = false`, `strip = true`, and `link_libc = true`; `host/zig/build.zig.zon` pins `lukewilliamboswell/zio` (`main` at `c1c5371a019260a585064ac2c143aaeb080caef4`, PR #1 merged with Zig 0.17.1 support, `yieldBehind`/`yieldThroughLoop`, cancel on never-submitted completion, and Quint model checks) and its `zig fetch` content hash; `host/zig/src/zl.zig` declares `std_options_debug_io = std.Io.failing` and `std_options_debug_threaded_io = null`.
- [ ] `host/zig/include/zl.h` and `host/bridging.h` declare the C seam; `host/roc_swift_abi.h` stays free of `<stdatomic.h>` and `_Atomic` parameter types (using `__atomic_*` compiler builtins inside `static inline` helpers) and imports cleanly via `zig translate-c`; `comptime` checks in `src/zl.zig` and `Build.defined_for_zig` enforce type agreement on both sides; `host/core/` typecheck continues using `host/roc_swift_abi.h` alone.
- [ ] `Build.host_inputs` covers `host/bridging.h` and `host/zig/**`, `Build.host_fingerprint_text` includes the `zig` version at `v3`, and `Build.park_check` enforces `Build.parking` (`_zl_yield`) across all Swift objects and `Build.beneath_roc` rules.
- [ ] `host/interfaces.json` adds the 64 reviewed `libSystem` entries (+62 `arm64-macos`, +61 `x86_64-macos` with `only` on `_fstat$INODE64` and `_fstatat$INODE64`), `host/PROVENANCE.md`, `THIRD_PARTY_LICENSES.md`, and `sbom/composition.json` are updated.
- [ ] `zig build test`, `host/tests/ZigRuntimeTests.swift` (2,000 coroutines, 100 yields each, cross-thread resume via `zl_stat`, `zl_current() == nil` on main thread, invalid `zl_start(0, ...)` refusal), `Build.park_check` / `Build.zig_args` `expect`s, `tests/star/scripts/correctness.roc` properties, and the `nm -U` check confirming zero `zl_*` symbols in `examples/counter/counter` (guaranteed by `Runtime.swift`'s nullable BSS hook table populated by `roc_grant_register_workers` and the `RocGlueCore.swift`/`RocGlueWorkers.swift` split) pass.
- [ ] `blueprint run build -- host --reproduce` produces byte-identical `libhost.a` for both `arm64mac` and `x64mac`, and `blueprint run check` and `blueprint run docs` pass.

## References

- The roadmap repository's `spike-report.md`: "Stage B", "Stage C", "Every change `scripts/build.roc` needed", and the catalog list.
- `.github/actions/setup-xcode/action.yml` and `scripts/build.roc:145-168`, the pin and check this one copies.
- `host/PROVENANCE.md`, "Roc's run-mode shims", the precedent for citing Zig's standard library as a caller.
- zio fork (`main` at `c1c5371a019260a585064ac2c143aaeb080caef4`, PR #1): https://github.com/lukewilliamboswell/zio (forked from upstream https://github.com/lalinsky/zio)
- Zig's build system, `std.Build.addTranslateC` and package hashes: https://ziglang.org/learn/build-system/
- roc-native-windows/host/crates/host-scheduler, where the sibling's scheduler is a crate of its own beside the host; it is precedent for the layering, and none of its code carries over.
