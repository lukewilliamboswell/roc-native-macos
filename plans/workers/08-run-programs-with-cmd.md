---
title: Run other programs from a worker task with `Cmd`
area: workers
kind: feature
size: L
depends_on: ["Move a handle between the page and a job", "Give a job's handles kinds, caps and a close when the job ends", "Let a worker job wait without holding a pool slot", "Stream updates from a worker task to the page", "Add Grants and refuse services an app did not declare", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Cmd.roc, platform/CmdHost.roc, platform/Grants.roc, platform/GrantHost.roc, platform/main.roc, glue/SwiftGlue.roc, scripts/src/Build.roc, host/workers/Cmd.swift (new), host/zig/src/cmd.zig (new), host/zig/include/zl.h, host/bridging.h, host/workers/WorkPool.swift, host/workers/WorkerContext.swift, host/app/Grants.swift, host/core/GrantTable.swift, host/interfaces.json, host/roc_swift_abi.h, host/RocGlueCore.swift, host/RocGlueCmd.swift, models/cmd_process.qnt, host/tests/CmdProcessModelTests.swift, host/tests/CmdTests.swift, tests/star/cmd/, tests/star/host/CmdHost.roc, cli/Spec.roc, scripts/src/Spec.roc, tests/apps/cmd/, examples/checksum/, bench/app/, docs/background.adoc, docs/architecture-services.adoc, docs/specs.adoc, docs/services.adoc, docs/grants.adoc, docs/wire-numbers.adoc, docs/index.adoc]
---

Once this lands a worker task can run a program on the Mac, read its output
as it arrives, write to its input and learn how it ended. An app can wrap
`git`, `ping`, `sips` or a tool of its own. Today nothing in the platform
starts a process: `platform/main.roc:25` exposes no such module, and the
linker catalog has no `posix_spawn`, `pipe`, `waitpid` or `kill`
(`host/interfaces.json`).

## Proposed API

Windows' `Cmd` (`platform/Cmd.roc`), with three changes listed below.

```roc
Cmd := [].{
	RunError : [
		NotGranted,
		WrongContext,
		NotFound,
		NotExecutable,
		InvalidProgram,
		InvalidArgument({ index : U64 }),
		FileArgument({ index : U64 }),
		InvalidSetting,
		TooManyProcesses({ limit : U64 }),
		TooLarge({ limit : U64 }),
		Unavailable(Cause),
	]
	IoError : [Closed, WrongContext, Unavailable(Cause)]
	LineError : [BadUtf8, Closed, WrongContext, Unavailable(Cause)]

	## Why the system could not do it: an `errno`, or, in a spec, that no
	## fixture was named for the program.
	Cause : [Posix(I32), NoFixture]

	## How a program ended: it exited with a status, or a signal ended it.
	Exit : [Exited(U8), Signalled(U8)]

	Output : { exit : Exit, stdout : List(U8), stderr : List(U8) }

	## A program to run. Building one does nothing.
	Command :: { … }.{
		args : Command, List(Str) -> Command
		arg_asset : Command, Str -> Command
		arg_file : Command, Engine.File -> Command
		cwd : Command, Str -> Command
		env : Command, { name : Str, value : Str } -> Command
		stderr : Command, [Pipe, Discard, MergeStdout] -> Command

		## Run to the end with empty input. Each stream holds up to 16 MiB;
		## past that the program is ended and the answer is `TooLarge`.
		output! : Command => Try(Output, RunError)

		## Start the program and answer a `Process` to talk to it.
		spawn! : Command => Try(Process, RunError)
	}

	Process :: { … }.{
		stdout : Process -> Stream(Try(List(U8), IoError))
		stdout_lines : Process -> Stream(Try(Str, LineError))
		stderr : Process -> Stream(Try(List(U8), IoError))
		write! : Process, List(U8) => Try({}, IoError)
		close_input! : Process => Try({}, [WrongContext])
		wait! : Process => Try(Exit, IoError)
		kill! : Process => Try({}, [WrongContext])
		to_inspect : Process -> Str
	}

	## A path, or a name found in the folders of the `PATH` the app started
	## with.
	new : Str -> Command
}

PingError : [NotStarted(Cmd.RunError), Unreadable(Cmd.LineError)]

ping : Worker.StreamTask(Str, Str, PingError)
ping = Worker.stream({
	name: "example.org/net/ping",
	run!: |host| {
		process = Cmd.new("/sbin/ping").args(["-c", "5", "--", host]).stderr(MergeStdout).spawn!() ? |why| NotStarted(why)
		Ok(process.stdout_lines().map(|line| line.map_err(|why| Unreadable(why))))
	},
})
```

What differs from Windows, and why:

- `Exit` replaces `exit_code : I32`. A Unix program ends with a status from
  0 to 255 or by a signal, and the two are different facts. `kill!` makes
  the next `wait!` answer `Signalled(9)`; on Windows it is exit code 1.
- `NotExecutable` replaces `BatchFile`. Windows refuses `.bat` and `.cmd`
  because `cmd.exe` re-parses their arguments. macOS has no such case: the
  kernel runs a `#!` script by starting its interpreter with the arguments
  as written. What macOS does have is a file without execute permission or
  in no runnable format, and that is `NotExecutable`.
- `env` names match exactly. Windows matches without regard to case.

`Cmd.asset`, a program shipped inside the app, is "Package and sign helper
programs and run them with `Cmd.helper`".

A `Process` moves between the page and a job, by the rules of "Move a handle
between the page and a job". It has `encoder_for` and `parser_for`, as on
Windows, so an app can keep a program and hold a conversation with it:

```roc
## One step of a conversation with a program the page keeps.
ask_line : Worker.Task({ repl : Cmd.Process, line : Str }, { repl : Cmd.Process, reply : Str }, Cmd.LineError)
ask_line = Worker.task({
	name: "example.org/repl/ask",
	run!: |{ repl, line }| {
		repl.write!(Str.to_utf8("${line}\n")) ? |_| Closed
		reply = first_line!(repl)?
		Ok({ repl, reply })
	},
})
```

The grant is `Grants.cmd` (`platform/Grants.roc`, `platform/GrantHost.roc`,
`host/app/Grants.swift`, `host/core/GrantTable.swift`). Without it every
call answers `NotGranted` and nothing starts. The grant has no list: an
app that has it can run any program as the user, and so can every
dependency that runs in a worker.

## Host work

A new `host/workers/Cmd.swift` holds the start, the `Process` resource
and its buffers, while `host/zig/src/cmd.zig` holds the waiting hosted
functions (`roc_cmd_output`, `roc_cmd_read`, `roc_cmd_write`,
`roc_cmd_wait`, excluded from `RocHostedFunctions` in `glue/SwiftGlue.roc`
and added to `Build.parking` in `scripts/src/Build.roc`). Each Zig
function names the process to `zl_host_wait_begins` and
`zl_host_wait_ended`, which keep it open across the call, calls a Swift helper in
`Cmd.swift` (declared in `host/zig/include/zl.h` and checked by
`Build.defined_for_zig`) that checks buffers and returns immediately, and
parks via `zl_event_wait` when nothing is ready. `@MainActor` takes part
only at quit.

Starting. The host uses `posix_spawn`, never a shell, and never
`posix_spawnp` or Foundation's `Process`. `Process` neither documents
nor lets the host choose the child's process group, its signal mask and
handlers, or the descriptors it is left with, and its exit arrives on a
block rather than a `zl_event` with deadline and stop support. With
`posix_spawn` each rule is a flag the host sets and a test can check:

- The program. An empty string or a NUL byte answers `InvalidProgram`.
  A name with a `/` is a path. A bare name is looked up in the absolute
  folders of the `PATH` the app started with (from `Settings.current` /
  startup environment), in order; empty and relative entries are skipped,
  so the current folder is never searched. The first regular file the user
  may execute (`access(..., X_OK)` + `stat` regular-file check) is
  launched. Without a `PATH`, the folders are `/usr/bin:/bin:/usr/sbin:/sbin`.
- The arguments. `argv[0]` is the name as written and each argument is
  passed as its own string, byte for byte. No shell reads them. An
  argument holding a NUL byte answers `InvalidArgument({ index })`.
  `arg_asset` resolves packaged assets or answers `InvalidSetting` /
  `NotFound`; `arg_file` rejects builders or non-whole files with
  `FileArgument({ index })`. Total `argv` + `env` sizes exceeding `ARG_MAX`
  (`E2BIG`) answer `Unavailable(Posix(E2BIG))` cleanly.
- The environment is the one the app started with, plus the `env` changes.
  An empty `name`, a `name` containing `=`, or a `name`/`value`
  containing NUL answers `InvalidSetting`.
- `cwd` containing NUL or empty answers `InvalidSetting` (non-existent or
  non-directory `cwd` from `posix_spawn_file_actions_addchdir_np`
  answers `Unavailable(Posix(errno))` / `NotFound`).
- Descriptors. `POSIX_SPAWN_CLOEXEC_DEFAULT` closes everything in the
  child except what the file actions name: the three standard streams, as
  pipes, `/dev/null` (`Discard`, and the input of `output!`) or a copy of
  stdout (`MergeStdout`).
- Open files. The host raises its own limit to 10,240 at launch, and
  `posix_spawn` has no attribute for a limit, so the child inherits that. A
  program that lists every possible descriptor is slower for it, and one that
  uses `select(2)` still gets low numbers, because it starts with three.
- Signals. `POSIX_SPAWN_SETSIGDEF` and `POSIX_SPAWN_SETSIGMASK` give the
  child default handlers and an empty mask, whatever `SIGUSR1`/`SIGUSR2`
  the host has installed.
- Group. `POSIX_SPAWN_SETPGROUP` with group `0` makes the child the leader
  of its own process group, so the host can end it and what it started
  with `killpg`.

`posix_spawn`'s error decides the answer: `ENOENT` is `NotFound`, `EACCES`
and `ENOEXEC` are `NotExecutable`, `EAGAIN` / `ENOMEM` / `EMFILE` /
`ENFILE` map to `TooManyProcesses` or `Unavailable(Posix(errno))` as noted
below.

Pipes. The host's ends are non-blocking and close-on-exec. The input
pipe's write end has `F_SETNOSIGPIPE`, so a program that stops reading
makes `write!` answer `Closed` and sends the app no `SIGPIPE`. Writing
an empty `List(U8)` returns `Ok({})` if the input pipe is still open, or
`Err(Closed)` if already closed; partial non-blocking writes park via
`zl_event_wait` until all bytes are written, the pipe closes (`Closed`),
or the job is stopped.

Reading and waiting. A `Process` is a `HostResource` of kind `83`
(`HandleKind.cmdPty` in `docs/wire-numbers.adoc`, shared with `Pty` while
`Cmd` enforces its own `256` per-app / `16` per-job process cap). It owns
one shared ARC-managed `ZlEvent` (`host/workers/ZlEvent.swift`, from
`workers/06`) and four Dispatch sources on one serial queue `Cmd` owns:
a read source on each output pipe, a write source on the input pipe, and
a process source (`DISPATCH_SOURCE_TYPE_PROC`, `DISPATCH_PROC_EXIT`) for
the child's exit. Both the process resource and every in-flight Dispatch
source callback retain that `ZlEvent`, so `close()` never frees the
underlying `zl_event` while a callback races `zl_event_set(event.raw)`.
A source's handler moves bytes between its pipe and the process's buffers
under `Synchronization.Mutex<State>` and calls `zl_event_set(event.raw)`.
`read`, `write!` and `wait!` take from the buffers under that
`Synchronization.Mutex<State>` held for the copy alone (never across
`zl_event_wait`), and park at `zl_event_wait(event.raw, ...)` with their
deadline when nothing is ready, holding no executor.

Deadlock prevention and byte caps. The `spawn!` output buffers hold up to
`1 MiB` each (`1_048_576` bytes). A read source suspends independently while
its buffer is full and resumes when the job reads, so one full stream
never blocks the other stream from draining unless the child blocks
writing to the full pipe (`stderr(Discard)` or `stderr(MergeStdout)`
avoids stderr-induced stalls). A `read` answers at most `65_536` bytes.
For `output!`, both stdout and stderr drain concurrently into buffers
capped at `16 MiB` (`16_777_216` bytes) each; if either exceeds `16 MiB`,
the host sends `killpg(pid, SIGKILL)`, reaps/queues reap, and answers
`TooLarge({ limit: 16_777_216 })`.

Exit. When the process source fires, the host calls `waitpid` and decodes
the status into `Exited(U8)` or `Signalled(U8)`. The host never calls
`killpg` on a PID after `waitpid` has reaped it, avoiding PID-reuse
races.

Closing. Dropping the `Process`, `kill!`, the end of its job, and a stop
or timeout of its job all call `close()`: `killpg(pid, SIGKILL)` if the
child was not reaped, cancel all four Dispatch sources (whose cancellation
handlers close the descriptors per `dispatch_source_create(3)`), and
`waitpid(..., WNOHANG)`. None of that blocks the thread. `close()` never
calls `zl_event_free` directly; the shared `ZlEvent`'s `deinit` frees the
event once the process resource and every cancelled Dispatch source
callback have released their references. Any child that has
not yet gone joins an unreaped list retried at each later start and close,
so no zombie remains. The app does not wait for its jobs when it quits, so
no `close()` runs for them then. A list of the running children, kept as
`TempFile` keeps its files, lets `Host.stop` end each group with `killpg`. If the app itself
crashes or receives `SIGKILL`, its children are not ended by macOS; their
pipes close, which ends most programs.

Limits. `256` processes for the app and `16` for one job; past either,
`TooManyProcesses({ limit })`. `EMFILE` and `EAGAIN` also answer
`TooManyProcesses`.

In a spec no program runs. A granted call answers
`Unavailable(NoFixture)` until "Simulate programs in a spec with process
fixtures" lands; `(live-effects cmd)` runs them for real (`cli/Spec.roc`
copied to `scripts/src/Spec.roc`). On the wire the answer uses code `160`
(`Cmd.roc` decodes to `Unavailable(NoFixture)`).

Catalog, all `libSystem` and all new (deduplicated against existing Zig
entries): `_posix_spawn`; `_posix_spawn_file_actions_{init,destroy,adddup2,addopen,addchdir_np}`;
`_posix_spawnattr_{init,destroy,setflags,setpgroup,setsigdefault,setsigmask}`;
`_waitpid`, `_killpg`, `_access`. Evidence: `posix_spawn(2)`, `spawn.h`
in `apple-oss-distributions/xnu`, and POSIX (`IEEE 1003.1`).
`DispatchSource` symbols join `libdispatch` / `libswiftDispatch` with
`swift-corelibs-libdispatch` evidence. No library is new and no
entitlement is needed.

## Modelling

Quint, validated from captures. `models/cmd_process.qnt` models one
process and the job that holds it. Windows has no model of `host-cmd`;
this one is new. Its state: the
child (`Running`, `Exited`, `Reaped`), each pipe (open, at end, closed),
the two buffers' fill against a bound of 2, the handle (`Live`, `Closed`),
the unreaped list, the job (`Computing`, `WaitingOnProcess`, `Stopped`,
`Done`), and the exit the task was told.

Actions. The child is a program outside the host, so its steps are the
environment's: `envChildWrites`, `envChildClosesStream` and
`envChildExits`. The host's are `spawn`, `drain(stream, n)` (a read
source's handler, taking the count it found), `sawExit(status)` (the
process source's handler, taking the status `waitpid` gave), `read`,
`write`, `closeInput`, `wait`, `kill`, `close` (drop, job end or stop),
`retryReap` and `quit`.

Invariants:

- `invNoSignalAfterReap`: no `killpg` once `waitpid` returned the child;
- `invReapedOnce`, and `invNoZombieAtQuiescence`: with the handle closed
  and the retry list run, the child is reaped;
- `invBuffersBounded`: neither buffer exceeds its bound;
- `invNothingLost`: bytes read plus bytes buffered plus bytes in the pipe
  equal bytes the child wrote, until the handle closes;
- `invExitToldOnce`: `wait!` answers the same `Exit` every time;
- `invClosedHoldsNoDescriptor`;
- `invStopEndsChild`: after the job stops, the child was signalled or had
  already exited;
- `invOutputLimitEndsChild`: `output!` past its limit signals the child
  before it answers `TooLarge`.

Witness runs: `exitBeforeWaitTest`, `killThenWaitSaysSignalledTest`,
`dropWhileRunningReapsLaterTest`, `stderrFullStallsBothTest` (the
documented stall is reachable and is not a host deadlock: a stop still ends
it), `grandchildHoldsPipeOpenTest`, `stopWhileWritingTest`.

What the host records, through `Observe.transition("cmd_process", ...)`:
`spawn`, `read`, `write`, `closeInput`, `wait`, `kill` and `close` on
the executor running the job; `drain` and `sawExit` on `Cmd`'s serial
dispatch queue; `retryReap` where it runs; `quit` on `@MainActor`. The
child's own steps are never recorded; `observed` / `restore` rebuilds
them from what the host found (`drain` of `n` bytes implies the child
wrote at least `n`). The wake is split: `drain` and `sawExit` post
`zl_event_set` on the dispatch queue, and `resume` in
`models/worker_pool.qnt` delivers it. `Observe.snapshot` writes the
buffer bound (`2`) and the two caps (`16`, `256`) first for `restore`
and `matches`, and `scripts/src/Trace.roc` (`ROC_HOST_OBSERVE=lossless`)
validates captures from `host/tests/CmdTests.swift` and the
`(live-effects cmd)` specs of `tests/apps/cmd/`.

Host test. `host/tests/CmdProcessModelTests.swift` drives the real `Process`
resource against a scripted child (a pair of pipes and a fake exit): it
replays traces the model generates, restates the witness runs as cases,
and runs a seeded random walk. `host/tests/CmdTests.swift` runs
real stock programs, which every Mac has: `/bin/echo`, `/bin/cat`,
`/usr/bin/true`, `/bin/sleep`, and `/bin/sh -c` with a fixed script for
exit statuses and signals.

roc-star. `tests/star/cmd/correctness.roc`:

- lines: for any bytes and any way of cutting them into chunks, the line
  splitter yields the same lines; no line holds `\n`; a trailing `\r` is
  removed; a last line without an ending is still a line; `BadUtf8` comes
  exactly when a line is not UTF-8;
- encoding: for any program, arguments, `cwd`, `env` and `stderr` rule, the
  bytes `Command` sends are read back by the test's mirror of the host
  parser to the same values, with arguments in order and unchanged
  (empty, with spaces, quotes, newlines, a leading `-`);
- answers: every code the host can send maps to one tag of `RunError` or
  `IoError`, `Exit` decodes to the status or signal that was encoded, and
  `Process.to_inspect` returns an opaque summary without exposing raw handle
  tokens.

`tests/star/cmd/perf.roc`: splitting `n` bytes of 80-byte lines delivered
in 65,536-byte chunks, `n` from 64 KiB to 16 MiB, `max_growth: Linear`
(a splitter that re-copies its pending bytes is quadratic); encoding a
command of `n` arguments, `max_growth: Linear`.
`tests/star/host/CmdHost.roc` is the stand-in hosted module.

## Tests

Specs in a fixture app, `tests/apps/cmd` (Windows has `tests/cmd-app`):

- without `Grants.cmd`, `output!` shows `NotGranted`;
- from the page and from a preparation, `WrongContext`;
- granted and simulated, `Unavailable(NoFixture)`;
- under `(live-effects cmd)`: `/bin/echo hello` shows `hello` and
  `Exited(0)`; `/usr/bin/false` shows `Exited(1)`; a missing name shows
  `NotFound`; a file without execute permission from `tests/fixtures/`
  shows `NotExecutable`; an argument `"; rm -rf /"` given to `/bin/echo`
  comes back as that text; `/bin/cat` echoes what `write!` sends and ends
  at `close_input!`; `/bin/sleep 60` cancelled shows `:stopped 1`, and a
  step `(expect-processes 0)` shows the child is gone; the seventeenth
  process in one job shows `TooManyProcesses({ limit: 16 })`.

`host/tests/CmdTests.swift` also holds the cases that settle what the
spike did not run:

- a job parked on a process wakes when its exit source fires, 200 times
  over with `/usr/bin/true`, and none is missed when the child exits
  before the wait begins;
- 256 jobs each wait on a `/bin/sleep 1` and the thread count stays under
  32;
- a child that writes 8 MiB to a job that never reads is suspended at
  1 MiB and ends when the job is stopped.

**The bench.** A scenario `procs` in `bench/app` runs 4, 16 and 64 programs,
each `/usr/bin/true` in a job that waits for it, then one program that writes
64 KiB, 1 MiB and 16 MiB to a job that counts its bytes. Every exit is seen
once and no child is left. The races between an exit and a wait need chosen
interleavings and sanitizers, so they stay in the host tests above.

## Documentation

- `docs/background.adoc` (how-to): a new section "Run other programs":
  what the grant means, building a command, `output!`, `spawn!`, the
  1 MiB buffers and the stall, `Exit`, the errors, and three worked uses
  (a tool on the Mac, a script shipped as an asset and run with its
  interpreter, a program run on a file the user chose).
- The same section states the rules an author must know: arguments are
  passed as written and no shell reads them, so put `--` before untrusted
  ones; never give untrusted text to `sh -c`; the `PATH` is the one the app
  started with, and an app opened from Finder gets
  `/usr/bin:/bin:/usr/sbin:/sbin` and none of the folders a shell profile
  adds (Homebrew's among them), so give a full path when it matters; a
  child outlives a crashed app.
- `docs/services.adoc`, "Workers" > "What a job may do" (reference): `Cmd`,
  its types (including `Process.to_inspect`), errors, caps (`16` / `256`),
  and `1 MiB` / `16 MiB` bounds.
- `docs/grants.adoc` (how-to): `Grants.cmd`.
- `docs/architecture-services.adoc`, "Workers" (explanation): a new section
  "Other programs": spawn attributes, process group, Dispatch sources and
  `zl_event`, reaping order, caps, and why `Foundation.Process` and shells
  are not used, with a Mermaid sequence diagram of one `read`.
- `docs/wire-numbers.adoc` (reference): `HandleKind` `83` (`cmd_pty`),
  `roc_cmd_` prefix, and `Cmd`'s answer codes (`160`, `254`).
- `docs/specs.adoc`, "Expectations" (reference): `(expect-processes N)`,
  and "Setup": `(live-effects cmd)`.
- `docs/background.adoc`, "Run other programs" (how-to): "Keep a program
  between requests", with `ask_line`.
- Release notes: "`Cmd` runs other programs from a worker task, with
  `Grants.cmd`."

## Examples

Checksum (`examples/checksum/`) gains Check Signature for a downloaded app
or disk image: who signed it and whether macOS would open it, from
`/usr/bin/codesign --verify` and `/usr/sbin/spctl --assess`, each given
the chosen file with `Cmd.arg_file`. The programs' lines appear as they
arrive, with a Stop for a large bundle. That uses `spawn!` in a streaming
task, `output!`, and `Grants.cmd` in `src/main.roc`, and both programs
ship with macOS. A comment at the call says why the file is passed with
`arg_file` and why no shell is involved. The live cases above stay in
`tests/apps/cmd/`.

## Decisions

- **Do not search shell-profile directories such as `/opt/homebrew/bin`**:
  Search only the `PATH` the app started with (defaulting to
  `/usr/bin:/bin:/usr/sbin:/sbin`), skipping empty and relative entries.
  Launching a login shell to discover extra directories is unsafe and
  non-deterministic; document passing full paths when needed.
- **Document child lifetime on app crash without a helper watcher**: A
  crash or `SIGKILL` of the app closes pipe descriptors (ending most
  children) but cannot run `killpg`; document this explicitly in
  `docs/background.adoc` rather than spawning a supervisory watcher
  process per app.
- **Adopt shared `ZlEvent` and `Synchronization.Mutex<State>`**: Retain
  `host/workers/ZlEvent.swift` (from `workers/06`) in both the `Process`
  resource and every in-flight Dispatch source callback so `close()` never
  frees a `zl_event` racing `zl_event_set`, and synchronize process state
  and pipe buffers with `Synchronization.Mutex<State>`.

## Performance

- **What can grow:** Bytes and lines a program writes, processes running (up to 256) and jobs waiting on them. Threads and the page's work must not grow with a program's silence or with output nobody reads.
- **Record:** The specs of `tests/apps/cmd`, a capture of Checksum's Check Signature, the roc-star suite `tests/star/cmd/perf.roc` (line splitting, linear), and the scenario `procs` in `bench/app`.
- **Expected cost:** A job waiting on a child uses no CPU. One wake for each readiness of a pipe, and one read takes up to 65,536 bytes. Output is copied from pipe to buffer to Roc list and no more. The page takes turns only for what the task streams or answers.
- **Look for:** Taking from the front of a 16 MiB buffer by moving the rest. A wake for every small write of a chatty child. An update for each byte or each write where a line is what the page shows. The stream already gives the page all waiting lines in one turn.
- **Queries:** `growth`, `workers`, `effects`, `turns`, `allocations`, `resources` (`threads_os`, `wakeups`, open handles) and `transitions` (`drain`, `read`, `wait`).

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Cmd.roc`, `platform/CmdHost.roc`, `platform/Grants.roc` (`Grants.cmd`), and `platform/GrantHost.roc` expose the `Cmd` API (with record-typed `env : Command, { name : Str, value : Str } -> Command`, `Process.to_inspect`, `Process.encoder_for` and `parser_for`, `Exit`, `Cause`, `RunError`, `IoError`, `LineError`), regenerating `host/roc_swift_abi.h`, `host/RocGlueCore.swift`, and `host/RocGlueCmd.swift` via `blueprint run build -- glue`.
- [ ] `host/workers/Cmd.swift` and `host/zig/src/cmd.zig` implement `posix_spawn` (clean signals, `POSIX_SPAWN_CLOEXEC_DEFAULT`, `POSIX_SPAWN_SETPGROUP`, `PATH` lookup skipping relative/empty entries, NUL/`ARG_MAX` validation, `16 MiB` `output!` / `1 MiB` `spawn!` pipe caps, `F_SETNOSIGPIPE`, `waitpid` + deferred reap, `killpg` cleanup on stop/drop/quit, `256` app / `16` job limits), retain shared `host/workers/ZlEvent.swift` across both the process resource and in-flight Dispatch source callbacks (zero `close()`/`zl_event_set` races), synchronize state and buffers with `Synchronization.Mutex<State>`, use `HandleKind` `83` (`cmd_pty`), and pass `Build.park_check`.
- [ ] `host/interfaces.json` adds `_posix_spawn*`, `_waitpid`, `_killpg`, `_access`, and `DispatchSource` entries with `xnu`/`libdispatch`/POSIX provenance; `docs/wire-numbers.adoc` records `83`, `roc_cmd_`, and `160`/`254`.
- [ ] `models/cmd_process.qnt` (all 8 invariants, 6 witnesses, `restore`/`matches`) passes `quint test` and `quint run --mbt`, `host/tests/CmdProcessModelTests.swift` and `CmdTests.swift` (200 exit-before-wait races, 256 sleepers on `< 32` threads, 8 MiB full-stderr stop) pass in plain/ASan/TSan builds, and `Trace.roc` validates `ROC_HOST_OBSERVE=lossless` captures.
- [ ] `tests/star/cmd/{correctness,perf}.roc` (`max_growth: Linear`), `tests/apps/cmd/` specs, the `procs` scenario of `bench/app`, `examples/checksum/` Check Signature, `docs/`, `blueprint run check`, and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- roc-native-windows `platform/Cmd.roc`, `platform/CmdHost.roc`,
  `host/crates/host-cmd`, `host/src/effects/cmd.rs`; `docs/apps.adoc`, "Run
  other programs"; `docs/architecture.adoc`, "Other programs";
  `tests/cmd-app`.
- `posix_spawn(2)`:
  https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man2/posix_spawn.2.html
- Spawn flags (`POSIX_SPAWN_CLOEXEC_DEFAULT`, `POSIX_SPAWN_SETPGROUP`):
  https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/spawn.h
  and
  https://github.com/apple-oss-distributions/xnu/blob/main/bsd/man/man3/posix_spawnattr_setflags.3
- File actions:
  https://github.com/apple-oss-distributions/xnu/blob/main/bsd/man/man3/posix_spawn_file_actions_addclose.3
- `dispatch_source_create(3)`, this system's manual page, for process
  sources and the cancellation handler.
- `fcntl(2)` (`F_SETNOSIGPIPE`):
  https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man2/fcntl.2.html
