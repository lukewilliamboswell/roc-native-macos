---
title: Run an interactive program in a pseudo-terminal with `Pty`
area: workers
kind: feature
size: L
depends_on: ["Run other programs from a worker task with `Cmd`", "Simulate programs in a spec with process fixtures", "Move a handle between the page and a job", "Add Grants and refuse services an app did not declare", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Pty.roc, platform/PtyHost.roc, platform/Grants.roc, platform/GrantHost.roc, platform/main.roc, glue/SwiftGlue.roc, scripts/src/Build.roc, host/workers/Pty.swift (new), host/zig/src/pty.zig (new), host/zig/include/zl.h, host/bridging.h, host/workers/HostedCmd.swift, host/workers/WorkPool.swift, host/workers/WorkerContext.swift, host/app/Grants.swift, host/core/GrantTable.swift, host/interfaces.json, host/roc_swift_abi.h, host/RocGlue.swift, models/pty_session.qnt, host/tests/PtySessionModelTests.swift, host/tests/PtyTests.swift, tests/star/pty/, tests/star/host/PtyHost.roc, cli/Fixture.roc, cli/Spec.roc, scripts/src/Spec.roc, tests/apps/cmd/, docs/background.adoc, docs/services.adoc, docs/specs.adoc, docs/grants.adoc, docs/test.adoc, docs/architecture-services.adoc, docs/wire-numbers.adoc]
---

Once this lands a worker task can run a program that needs a terminal: a
shell with line editing, `ssh` asking for a password, `top`, anything that
checks `isatty` or reads the window size. `Cmd` gives a program pipes, and
many interactive programs behave differently on pipes or refuse to run.
Today the platform has neither (`platform/main.roc:25`), and the catalog
has no `openpty` or `ioctl` (`host/interfaces.json`).

## Proposed API

Windows' `Pty` (`platform/Pty.roc`), with the changes listed below.

```roc
Pty := [].{
	SpawnProps := {
		args : List(Str) ?? [],
		working_dir : [InheritWorkingDir, InDir(Str)] ?? InheritWorkingDir,
		env : List({ name : Str, value : Str }) ?? [],
		term : Str ?? "xterm-256color",
		columns : U16 ?? 80,
		rows : U16 ?? 24,
	}

	## Width and height in character cells, each from 1 to 65,535.
	Size : { columns : U16, rows : U16 }

	SpawnError : [
		NotGranted,
		WrongContext,
		NotFound,
		NotExecutable,
		InvalidArgument({ index : U64 }),
		InvalidSetting,
		InvalidSize,
		TooManySessions({ limit : U64 }),
		Unavailable(Cmd.Cause),
	]
	IoError : [Closed, InvalidSize, WrongContext, Unavailable(Cmd.Cause)]

	## Start `program` on a new terminal of the given size (`columns` and
	## `rows` must each be at least `1`).
	spawn! : Str, SpawnProps => Try(Session, SpawnError)

	Session :: { … }.{
		## What the program writes to its terminal, in chunks as it arrives.
		output : Session -> Stream(Try(List(U8), IoError))
		## Split off the half that writes, resizes and ends the session.
		writer! : Session => Try(Control, [AlreadySplit, Closed, WrongContext])
		wait! : Session => Try(Cmd.Exit, IoError)
		write! : Session, List(U8) => Try({}, IoError)
		resize! : Session, Size => Try({}, IoError)
		kill! : Session => Try({}, [WrongContext])
		to_inspect : Session -> Str
	}

	Control :: { … }.{
		write! : Control, List(U8) => Try({}, IoError)
		resize! : Control, Size => Try({}, IoError)
		kill! : Control => Try({}, [WrongContext])
	}
}

shell! : Pty.Size => Try(Pty.Session, Pty.SpawnError)
shell! = |{ columns, rows }| Pty.spawn!("/bin/zsh", { args: ["-l"], columns, rows })
```

What differs from Windows, and why:

- `spawn!` takes the program first and the props second. Windows has
  `program` inside the props; the subject comes first here, as in
  `platform/Ui.roc`.
- `term` sets `TERM` for the program. A Windows console has no such
  variable; a Unix program reads it to decide which escape codes to send.
- The default size is 80 by 24, the Unix convention. Windows' is 120 by
  30.
- `wait!` answers `Cmd.Exit`, and `NotExecutable` replaces `BatchFile`, as
  in `Cmd`.
- `TooManySessions` replaces `TooManyHandles`, since here only sessions
  count toward the cap.

A `Session` and a `Control` are moving handles. A `Process` of `Cmd` stays in its job, so
a program that has to outlive the job that started it is a `Session`. The usual shape is the one
Windows documents: one task starts the session and answers both halves; a
streaming task is sent the `Session` and streams `output()`; the page
keeps the `Control` and sends it to a short task for each write or resize.

The grant is `Grants.pty` (`platform/Grants.roc`, `platform/GrantHost.roc`,
`host/app/Grants.swift`, `host/core/GrantTable.swift`). Like `Grants.cmd`
it lists the programs that may start, by whole path, and another one answers
`NotGranted`. A terminal lists the user's shell, which lets every dependency run any
program as the user, and text pasted into it can run commands.

## Host work

A new `host/workers/Pty.swift` builds on `Cmd`'s start path (`ChildProcess` in
`host/workers/ChildProcess.swift`, `ProcessWatch` in `host/workers/ProcessWatch.swift`).
The functions that can wait (`output`, `write!` and `wait!`) are Zig in
`host/zig/src/pty.zig` (excluded from `RocHostedFunctions` in
`glue/SwiftGlue.roc` and added to `Build.parking` in `scripts/src/Build.roc`),
pinning the handle slot across the call, calling Swift helpers declared
in `host/zig/include/zl.h` (`Build.defined_for_zig`), and parking at the
session's `zl_event` as `Cmd`'s do.

Starting. Input validation runs before allocating a PTY: a `program`
that the grant doesn't list (`NotGranted`), `columns == 0 || rows == 0`
(`InvalidSize`), NUL in `args` (`InvalidArgument({ index })`), or NUL /
invalid `env` / `term` / `working_dir` (`InvalidSetting`). Then `openpty`
gives the master/slave ends and slave name, with `winsize` set to
`(rows, columns)`. The host launches the program with `posix_spawn`
using `Cmd`'s resolved path, exact arguments, `POSIX_SPAWN_CLOEXEC_DEFAULT`,
and clean signals, with two differences:

- `POSIX_SPAWN_SETSID` instead of `POSIX_SPAWN_SETPGROUP`, so the
  program leads a new session.
- File actions open the slave PTY by name as descriptor `0` and dup it to
  `1` and `2`. xnu makes the first terminal opened without `O_NOCTTY` by
  a session leader its controlling terminal (`bsd/vfs/vfs_syscalls.c`),
  giving the program job control and `/dev/tty` without host code
  between fork and exec. (If macOS 15 `posix_spawn` applies file actions
  before `POSIX_SPAWN_SETSID`, `PtyTests` catches it immediately and we
  keep a minimal C `forkpty`/`execve` child helper in `host/abi/`.)

The host closes its copy of the slave descriptor and sets the master
descriptor non-blocking and close-on-exec.

Reading and writing. A `Session` is a `HostResource` of kind `83`
(`HandleKind.cmdPty` in `docs/wire-numbers.adoc`, shared with `Cmd` while
`Pty` enforces its own `16` per-app / `8` per-job session cap). It owns
one shared ARC-managed `ZlEvent` (`host/workers/ZlEvent.swift`), retained by both the session resource and every in-flight
Dispatch source callback so `close()` never frees the underlying
`zl_event` while a callback races `zl_event_set(event.raw)`. `output`
reads up to `65_536` bytes and `write!` loops/parks until all bytes are
written (writing `[]` returns `Ok({})` if open or `Err(Closed)` if
closed). When either would block (`EAGAIN`), the job parks at
`zl_event_wait(event.raw, ...)`, which a Dispatch read or write source on
the master descriptor sets; a source is suspended once it fires and
resumed on the next `EAGAIN`. (If `PtyTests` finds Dispatch read sources
drop events on PTY masters on macOS 15, a small pipe-pump bridge behind
`Pty.swift` feeds a pipe whose read source triggers
`zl_event_set(event.raw)`.) A terminal has one stream each way, with no
stderr buffer beyond one read. A read failing with `EIO` (or returning
`0`) after slave hangup ends the `output` stream cleanly (not `IoError`).
`wait!` parks until the process source fires and reaps via `waitpid`
cleanly.

Resizing. `resize!` checks `columns >= 1 && rows >= 1` (`InvalidSize` on
zero) and calls `ioctl(TIOCSWINSZ)` on the master descriptor; the kernel
delivers `SIGWINCH` to the foreground group.

The control. `writer!` splits the session once (`AlreadySplit` if called
again): `Control` is a lightweight `HostResource` of kind `83` that
counts against `HandleTable` slots (not the `16`/`8` session cap) and
holds a weak reference to the `Session`, so a pending write cannot keep
a shell alive after its reader closes. Writes, resizes, and kills on a
control whose session has closed answer `Closed` (or `Ok({})` for `kill!`).
Two jobs may hold `Session` and `Control` concurrently on two executors.
The descriptor and session state (`closed`, `reaped`, `size`) sit under
a `Synchronization.Mutex<State>` in `Pty.swift` held only for state/IO
checks and never across `zl_event_wait`.

Closing. Dropping the `Session`, `kill!`, or the end/stop of the job
holding `Session` cancels the Dispatch sources (whose cancellation
handlers close the master FD, causing the kernel to send `SIGHUP` to the
foreground group), sends `killpg(pid, SIGKILL)` immediately without
blocking if the child has not been reaped (never waiting between `SIGHUP`
and `SIGKILL` because `close()` must not block), and reaps via
`waitpid(..., WNOHANG)` / deferred reap list as `Cmd` does. `close()`
never calls `zl_event_free` directly; the shared `ZlEvent`'s `deinit`
frees it once the session resource and all cancelled Dispatch source
callbacks have released their references.

Limits. `16` live `Session`s for the app and `8` for one job
(`TooManySessions({ limit })`).

In a spec no terminal opens (`host/driver/Simulated.swift`). A `pty`
fixture (`cli/Fixture.roc`: process fixture format plus `resize COLUMNS
ROWS`) drives the simulated session; without one, `spawn!` answers
`Unavailable(NoFixture)` (wire code `167`, as for `Cmd`).

Catalog, `libSystem`, new: `_openpty` (or `_posix_openpt` / `_grantpt` /
`_unlockpt` / `_ptsname` if used; evidence: `openpty(3)` in
`apple-oss-distributions/Libc/util/openpty.3`) and `_ioctl` (`xnu`
`bsd/kern/sys_generic.c` / `tty(4)`). `Cmd` brought `_posix_spawn*`,
`_waitpid`, `_killpg`, and `DispatchSource`.

## Modelling

Quint, validated from captures. `models/pty_session.qnt` models one
session, its control, and two
jobs that may each hold a half. Windows has no Quint model of its console
sessions; this one is new. Its state: the session (`Open`, `Closed`), the
child (`Running`, `Exited`, `Reaped`), whether it was split, which job or
message holds each half, writes in flight, and the size last applied.

Actions: `spawn`, `split` (`writer!`), `sendHalf` and `receiveHalf` (a
move), `read`, `write` (from either half), `resize`, `kill`,
`envChildExits` (the program's own step), `sawExit(status)` (the process
source's handler, taking what `waitpid` gave), `closeSession` (a drop, or
the end or stop of the reader's job), `dropControl`, `reap`.

Invariants:

- `invControlNeverKeepsSessionAlive`: once the `Session` is closed, the
  child is signalled whatever the `Control` is doing;
- `invNoUseAfterClose`: no read, write or `ioctl` uses the descriptor
  after it was closed, including a write in flight in the other job;
- `invSplitOnce`;
- `invNoSignalAfterReap` and `invReapedOnce`, as for `Cmd`;
- `invResizeAppliedInOrder`: the size the program sees is the last one
  asked for.

Witness runs: `writeRacesCloseTest`,
`controlOutlivesSessionAnswersClosedTest`,
`resizeFromControlWhileReaderWaitsTest`, `killFromControlEndsReaderTest`,
`childExitsThenReadSeesEndTest`.

What the host records, through `Observe.transition("pty_session", ...)`:
`spawn`, `split`, `read`, `write`, `resize`, `kill`, `closeSession` and
`dropControl` on the executor running the job that calls them, `sawExit`
on the session's dispatch queue, and the two halves of a move as
"Move a handle between the page and a job" records them.
The program's own steps are not recorded; `restore` takes the exit from
`sawExit`. `Observe.snapshot` + `scripts/src/Trace.roc`
(`ROC_HOST_OBSERVE=lossless`) validate captures from `host/tests/PtyTests.swift`
and `tests/apps/cmd/` (`pty` specs).

Host test. `host/tests/PtySessionModelTests.swift` drives the real session
and control types over a pair of pipes standing in for the terminal: it
replays generated ITF traces, restates the witness runs as cases, and
runs a seeded walk in plain, ASan, and TSan builds. `host/tests/PtyTests.swift`
opens real terminals with stock programs: `/bin/sh -c ': > /dev/tty'`
succeeds only with a controlling terminal, `/bin/stty size` prints the
size after `TIOCSWINSZ` resize, and `/bin/cat` echoes input through the
line discipline (and exits cleanly with `EIO` EOF on hangup). The
two-job concurrent tests run under Thread Sanitizer.

roc-star. `tests/star/pty/correctness.roc`: for any program, arguments,
`env`, `term` and size, the bytes `spawn!` sends are read back by the
test's mirror of the host parser to the same values; a size with a zero is
refused before the host is called; every answer code maps to one tag; and
`Session.to_inspect` returns an opaque summary without exposing raw handle
tokens.
`tests/star/pty/perf.roc`: encoding `n` arguments, `max_growth: Linear`.
`tests/star/host/PtyHost.roc` is the stand-in hosted module.

## Tests

Specs in `tests/apps/cmd` on `pty` fixtures: output then exit; a write
echoed back; a resize the fixture expects; the control used from a second
job while the first streams; the session dropped while a write is in
flight; without `Grants.pty`, `NotGranted`. One spec uses a fixture of a
small line editor, as Windows' does, and none runs a shell.

## Documentation

- `docs/background.adoc` (how-to): "Run interactive programs" after "Run
  other programs": when to use `Pty` over `Cmd`, `Grants.pty` and pasted
  text, the three-task shape, `term` and `80x24` defaults, caps of `16`
  and `8`, and what ends when a session closes.
- `docs/services.adoc`, "Workers" > "Pty" (reference): `SpawnProps`,
  `Size`, `Session` (including `to_inspect`), `Control`, errors
  (`Unavailable(Cmd.Cause)`), and caps.
- `docs/grants.adoc` (how-to): `Grants.pty`.
- `docs/test.adoc`, "Simulate programs" (how-to) and `docs/specs.adoc`
  (reference): the `pty` fixture (`resize COLUMNS ROWS`).
- `docs/architecture-services.adoc`, "Other programs" > "Terminals"
  (explanation): `POSIX_SPAWN_SETSID`, controlling terminal, weak
  `Control`, and non-blocking `close()` order.
- `docs/wire-numbers.adoc` (reference): `HandleKind` `83` (`cmd_pty`),
  `roc_pty_` prefix, and `Pty` answer codes.
- Release notes: "`Pty` runs interactive programs on a pseudo-terminal,
  with `Grants.pty`."

## Examples

None of the nine apps. `Pty` is covered by the `pty` specs of
`tests/apps/cmd/` and by `host/tests/PtyTests.swift`, and
`docs/background.adoc` carries the three-task shape as its worked code.

## Decisions

- **Verify macOS 15 `DispatchSource` read readiness and `POSIX_SPAWN_SETSID` in `PtyTests` first**:
  Use `DispatchSource` + `posix_spawn` (`POSIX_SPAWN_SETSID`) as the
  primary path, falling back to a pipe-pump wrapper only if macOS 15
  PTY `kqueue` readiness has gaps, or a tiny C `forkpty`/`execve` shim in
  `host/abi/` only if `POSIX_SPAWN_SETSID` orders file actions before
  `setsid()`.
- **Send `SIGKILL` immediately after closing master FD (never sleep after `SIGHUP`)**:
  `HostResource.close()` must never block; an app wanting graceful shell
  shutdown writes `exit` or Control-D and awaits `wait!`.
- **Adopt shared `ZlEvent` and `Synchronization.Mutex<State>`**: Retain
  `host/workers/ZlEvent.swift` across both the
  `Session` resource and in-flight Dispatch source callbacks so `close()`
  never frees a `zl_event` racing `zl_event_set`, and guard session state
  with `Synchronization.Mutex<State>` instead of a raw `os_unfair_lock`.

## Performance

- **What can grow:** Bytes of terminal output a second, keystrokes a second and sessions (up to 16). An idle session must cost nothing, and a flood must be held back before it reaches the page.
- **Record:** The `pty` specs of `tests/apps/cmd`, the roc-star suite `tests/star/pty/perf.roc`, and a scenario in `bench/app` with 64 KiB, 1 MiB and 16 MiB of output and 100 keystrokes into a session.
- **Expected cost:** One wake for each readiness, reads of up to 65,536 bytes, and at most one turn for each update the page takes. A keystroke is one turn and one short write job. A parked reader uses no CPU. The stream's bounds hold the child when the page is behind.
- **Look for:** An update and a layout for every few bytes. The page appending each chunk to all the text so far; parsing escape codes belongs in the job. A Dispatch source that keeps firing while nobody reads.
- **Queries:** `turns`, `syncs`, `effects`, `workers`, `allocations` and `input_latency` for real typing.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Pty.roc`, `platform/PtyHost.roc`, `platform/Grants.roc` (`Grants.pty`), and `platform/GrantHost.roc` expose `Pty.spawn!`, `Session` (including `to_inspect`), `Control`, `Size` (zero rejected as `InvalidSize`), `SpawnError`, and `IoError` (`Unavailable(Cmd.Cause)`), regenerating glue via `blueprint run build -- glue`.
- [ ] `host/workers/Pty.swift` and `host/zig/src/pty.zig` implement PTY creation (`openpty` + `POSIX_SPAWN_SETSID` + controlling terminal), `TIOCSWINSZ` resize, `EIO` EOF handling, weak `Control` (`AlreadySplit`/`Closed`), non-blocking `SIGHUP`+`SIGKILL`+reap close, shared `host/workers/ZlEvent.swift` lifetime across session and in-flight Dispatch callbacks, `Synchronization.Mutex<State>` state synchronization (no raw `os_unfair_lock`), `16` app / `8` job session caps, and `HandleKind` `83` (`cmd_pty`), passing `Build.park_check`.
- [ ] `host/interfaces.json` adds `_openpty` and `_ioctl` with `Libc`/`xnu` provenance; `docs/wire-numbers.adoc` records `roc_pty_` and `Pty` codes alongside `HandleKind` `83`.
- [ ] `models/pty_session.qnt` (all 6 invariants, 5 witnesses, `restore`/`matches`) passes `quint test` and `quint run --mbt`; `PtySessionModelTests.swift` and `PtyTests.swift` (`/dev/tty`, `stty size`, `cat` echo + `EIO`, concurrent two-job TSan) pass in plain/ASan/TSan builds; `Trace.roc` validates `ROC_HOST_OBSERVE=lossless` captures.
- [ ] `tests/star/pty/{correctness,perf}.roc` (`max_growth: Linear`), `cli/Fixture.roc` + `tests/apps/cmd/` `pty` specs, `docs/`, `blueprint run check`, and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- roc-native-windows `platform/Pty.roc`, `platform/PtyHost.roc`,
  `host/src/effects/cmd/pty.rs`; `docs/architecture.adoc`, "Interactive
  consoles"; `examples/terminal-workspace`.
- `openpty(3)`:
  https://github.com/apple-oss-distributions/Libc/blob/main/util/openpty.3
- Controlling terminal on first open:
  https://github.com/apple-oss-distributions/xnu/blob/main/bsd/vfs/vfs_syscalls.c
- `POSIX_SPAWN_SETSID`:
  https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/spawn.h
- `tty(4)` (`TIOCSWINSZ`):
  https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man4/tty.4.html
