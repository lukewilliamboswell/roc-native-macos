---
title: Run an interactive program in a pseudo-terminal with `Pty`
area: workers
kind: feature
size: L
depends_on: ["Run other programs from a worker task with `Cmd`", "Simulate programs in a spec with process fixtures", "Send a process or connection between the page and a job", "Stream updates from a worker task to the page", "Add Grants and refuse services an app did not declare", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Pty.roc, platform/PtyHost.roc, platform/main.roc, host/Pty.swift, host/zig/src/pty.zig, host/Cmd.swift, host/interfaces.json, host/roc_swift_abi.h, host/RocGlue.swift, models/pty_session.qnt, host/tests/PtySessionModelTests.swift, host/tests/PtyTests.swift, tests/star/pty, tests/star/host/PtyHost.roc, cli/Fixture.roc, cli/Spec.roc, scripts/src/Spec.roc, tests/apps/cmd, docs/background.adoc, docs/test.adoc, docs/architecture-services.adoc]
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
		InvalidProgram,
		InvalidArgument({ index : U64 }),
		InvalidSetting,
		InvalidSize,
		TooManySessions({ limit : U64 }),
		Unavailable(U32),
	]
	IoError : [Closed, InvalidSize, WrongContext, Unavailable(U32)]

	## Start `program` on a new terminal of the given size.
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

A `Session` and a `Control` are moving handles. The usual shape is the one
Windows documents: one task starts the session and answers both halves; a
streaming task is sent the `Session` and streams `output()`; the page
keeps the `Control` and sends it to a short task for each write or resize.

The grant is `Grants.pty`, from the `security` area. Like `Grants.cmd` it
lets every dependency run any program as the user, and text pasted into a
shell can run commands.

## Host work

A new `host/Pty.swift`, on top of `Cmd`'s start path. The functions that
can wait (`output`, `write!` and `wait!`) are Zig, in
`host/zig/src/pty.zig`, and park at the session's event as `Cmd`'s do.

Starting. `openpty` gives the two ends of a terminal and the name of the
program's end, with the window size set. The host then starts the program
with `posix_spawn` exactly as `Cmd` does (resolved path, arguments as
written, `POSIX_SPAWN_CLOEXEC_DEFAULT`, default signals), with two
differences:

- `POSIX_SPAWN_SETSID` in place of the process group flag, so the program
  leads a new session.
- A file action opens the terminal by name as descriptor 0, and two more
  copy it to 1 and 2. xnu makes the first terminal a session leader opens
  without `O_NOCTTY` its controlling terminal (`bsd/vfs/vfs_syscalls.c`:
  "The first terminal open (without a O_NOCTTY) by a session leader
  results in it being set as the controlling terminal"). The program
  therefore gets job control and `/dev/tty` with no host code run between
  fork and exec.

The host closes its copy of the program's end and keeps the other,
non-blocking.

Reading and writing. A `Session` is a `HostResource` of kind 85. `output`
reads up to 65,536 bytes and `write!` writes all of its bytes. When either
would block, the job parks at the session's event, which a Dispatch read
or write source on the descriptor sets; a source is suspended once it has
fired and resumed by the next call that would block. A terminal has one stream
each way, so there is no stderr rule and no host buffer beyond one read. A
read that fails with `EIO` after the program's end closed is the end of
the stream. `wait!` parks until the process source fires and reaps as
`Cmd` does.

Resizing. `resize!` is `ioctl(TIOCSWINSZ)` on the host's end; the kernel
sends the program `SIGWINCH`. A size with a zero is `InvalidSize`.

The control. `writer!` splits the session once: the `Control` is a second
resource of kind 85 that holds a weak reference to the session, so a
pending write cannot keep a shell alive after its reader is gone (Windows'
rule, `docs/architecture.adoc`, "Interactive consoles"). Writes and
resizes on a control whose session has closed answer `Closed`. Two jobs
may hold the two halves at once, on two executors. The descriptor is
shared, and the session's small state (closed, reaped, size) is under an
`os_unfair_lock` held for a read or a write of that state and never across
a wait.

Closing. Dropping the `Session`, or the end or stop of the job that holds
it, cancels the sources, whose handler closes the host's end, which makes the kernel send `SIGHUP` to the
terminal's foreground group; the host then sends `SIGKILL` to the session
leader's group and reaps as `Cmd` does. A background job the shell started
in another process group can outlive the session, as it can in any
terminal.

Limits. 16 sessions for the app and 8 for one job. Each holds one
descriptor and one process.

In a spec no terminal opens. A `pty` fixture, the process fixture format
with one more line, `resize COLUMNS ROWS`, which the session must receive,
plays the program's side. Without one, `spawn!` answers
`Unavailable(NoFixture)`.

Catalog, libSystem, new: `_openpty` and `_ioctl`. Evidence: `openpty(3)`
in Apple's open-source Libc, and the xnu sources above. `Cmd` brought the
rest.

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

What the host records: `spawn`, `split`, `read`, `write`, `resize`, `kill`,
`closeSession` and `dropControl` on the executor running the job that
calls them, `sawExit` on the session's dispatch queue, and the two halves
of a move as "Send a process or connection between the page and a job"
records them. The program's own steps are not recorded; `restore` takes
the exit from `sawExit`. Captures come from `host/tests/PtyTests.swift`,
which opens real terminals.

Host test. `host/tests/PtySessionModelTests.swift` drives the real session and
control types over a pair of pipes standing in for the terminal: it
replays traces the model generates, restates the witness runs as cases,
and runs a seeded random walk.
`host/tests/PtyTests.swift` opens real terminals with programs every Mac
has: `/bin/sh -c ': > /dev/tty'` succeeds only with a controlling
terminal, `/bin/stty size` prints the size after a resize, and `/bin/cat`
echoes input through the line discipline. The two-job cases run under
Thread Sanitizer, once the runtime's coroutines are registered with it
("Run the host's unit tests under Thread Sanitizer and Address
Sanitizer").

roc-star. `tests/star/pty/correctness.roc`: for any program, arguments,
`env`, `term` and size, the bytes `spawn!` sends are read back by the
test's mirror of the host parser to the same values; a size with a zero is
refused before the host is called; every answer code maps to one tag.
`tests/star/pty/perf.roc`: encoding `n` arguments, `max_growth: Linear`.
`tests/star/host/PtyHost.roc` is the stand-in hosted module.

## Tests

Specs in `tests/apps/cmd` on `pty` fixtures: output then exit; a write
echoed back; a resize the fixture expects; the control used from a second
job while the first streams; the session dropped while a write is in
flight; without `Grants.pty`, `NotGranted`. One spec uses a fixture of a
small line editor, as Windows' does, and none runs a shell.

## Documentation

- `docs/background.adoc` (how-to): a new section "Run interactive programs" after "Run
  other programs": when to use `Pty` over `Cmd`, the grant and the warning
  about pasted text, the three-task shape, `term` and the size defaults,
  the caps of 16 and 8, and what ends when a session closes.
- `docs/test.adoc`, "Simulate programs" (reference): the `pty` fixture.
- `docs/architecture-services.adoc`, "Other programs" (explanation): a subsection
  "Terminals":
  the spawn flags, how the controlling terminal is acquired, the weak
  control, the close order. Kind 85 and the `Pty` answer codes join the
  wire numbers chapter.
- Release notes: "`Pty` runs interactive programs on a pseudo-terminal,
  with `Grants.pty`."

## Examples

None of the nine apps. A terminal is the app that would show this, and it
needs three things no area provides yet: a text mark in `Ui.surface`,
which today draws shapes only (`platform/Ui.roc:848`); key events for a
focused view, where today there is only the window-wide `Ui.shortcut`
(`platform/Ui.roc:733`); and a screen model for escape codes, which
Windows has in its `examples/terminal-workspace`. The examples plan has
no terminal, and the bar for a tenth app is high. `Pty` is covered by the
`pty` specs of `tests/apps/cmd` and by `host/tests/PtyTests.swift`, and
the manual's how-to carries the three-task shape as its worked code.

## Open questions

- Does a Dispatch read source fire for a terminal's descriptor on
  macOS 15? It rests on the kernel's read filter, which had gaps for
  terminal devices in older releases, and it was not verified.
  Recommendation: `PtyTests` checks it first. If it fails, each session
  gets one small thread that copies the terminal to a pipe, and the job
  waits on the pipe.
- Are `posix_spawn`'s file actions applied after `POSIX_SPAWN_SETSID`
  takes effect? The controlling-terminal step relies on it and it was not
  verified in the xnu source. Recommendation: the `/dev/tty` test above
  decides. The fallback is `forkpty` with a child path written in C that
  calls only `execve`, which adds a hand-written C file to the host.
- Wait after `SIGHUP` before `SIGKILL` on close? Recommendation: no,
  because a close must not block. An app that wants a graceful end writes
  `exit` or Control-D first and waits.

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
