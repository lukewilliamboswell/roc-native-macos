---
title: Run other programs from a worker task with `Cmd`
area: workers
kind: feature
size: L
depends_on: ["Give a job's handles kinds, caps and a close when the job ends", "Let a worker job wait without holding a pool slot", "Stream updates from a worker task to the page", "Add Grants and refuse services an app did not declare", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Cmd.roc, platform/CmdHost.roc, platform/main.roc, host/Cmd.swift, host/zig/src/cmd.zig, host/Workers.swift, host/interfaces.json, host/roc_swift_abi.h, host/RocGlue.swift, models/cmd_process.qnt, host/tests/CmdProcessModelTests.swift, host/tests/CmdTests.swift, tests/star/cmd, tests/star/host/CmdHost.roc, cli/Spec.roc, scripts/src/Spec.roc, tests/apps/cmd, examples/checksum, bench/workers, docs/background.adoc, docs/architecture-services.adoc, docs/specs.adoc, docs/ui.adoc, docs/index.adoc]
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
		env : Command, Str, Str -> Command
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
programs and run them with `Cmd.helper`". `Process` cannot yet be sent to
the page; "Send a process or connection between the page and a job" adds
that.

The grant is `Grants.cmd`, from the `security` area. Without it every call
answers `NotGranted` and nothing starts. The grant has no list: an app that
has it can run any program as the user, and so can every dependency that
runs in a worker.

## Host work

A new `host/Cmd.swift` holds the start, the `Process` resource and its
buffers. The hosted functions that can wait (`output!`, `read`, `write!`
and `wait!`) are Zig functions in `host/zig/src/cmd.zig`, as "Let a worker
job wait without holding a pool slot" requires: each calls a Swift
function that takes what is there and returns, and parks at the process's
event when there is nothing. The main thread takes part only at quit.

Starting. The host uses `posix_spawn`, never a shell, and never
`posix_spawnp` or Foundation's `Process`. `Process` would be the more
usual Swift, and the catalog could take its symbols. It is set aside
because `Cmd`'s rules are about what the child inherits, and `Process`
neither documents nor lets the host choose the child's process group, its
signal mask and handlers, or the descriptors it is left with. Its exit
arrives in a handler block or a call that blocks, where a job needs an
event it can wait on with a deadline and a stop. With `posix_spawn` each
rule is a flag the host sets and a test can check:

- The program. A name with a `/` is a path. A bare name is looked up in the
  absolute folders of the `PATH` the app started with, in order; empty and
  relative entries are skipped, so the current folder is never searched.
  The first regular file the user may execute is the program, and the
  resolved path is what is launched. Without a `PATH` the folders are
  `/usr/bin:/bin:/usr/sbin:/sbin`.
- The arguments. `argv[0]` is the name as written and each argument is
  passed as its own string, byte for byte. No shell reads them. An argument
  holding NUL is `InvalidArgument`.
- The environment is the one the app started with, plus the `env` changes.
- Descriptors. `POSIX_SPAWN_CLOEXEC_DEFAULT` closes everything in the
  child except what the file actions name: the three standard streams, as
  pipes, `/dev/null` (`Discard`, and the input of `output!`) or a copy of
  stdout (`MergeStdout`).
- Signals. `POSIX_SPAWN_SETSIGDEF` and `POSIX_SPAWN_SETSIGMASK` give the
  child default handlers and an empty mask, whatever the host has set.
- Group. `POSIX_SPAWN_SETPGROUP` with group 0 makes the child the leader
  of its own process group, so the host can end it and what it started
  with `killpg`.
- `cwd` is `posix_spawn_file_actions_addchdir_np`.

`posix_spawn`'s error decides the answer: `ENOENT` is `NotFound`, `EACCES`
and `ENOEXEC` are `NotExecutable`, anything else is
`Unavailable(Posix(errno))`.

Pipes. The host's ends are non-blocking and close-on-exec. The input
pipe's write end has `F_SETNOSIGPIPE`, so a program that stops reading
makes `write!` answer `Closed` and sends the app no `SIGPIPE`.

Reading and waiting. A `Process` is a `HostResource` of kind 40. It has
one event of the runtime and four Dispatch sources on one serial queue
that `Cmd` owns: a read source on each output pipe, a write source on the
input pipe, and a process source for the child's exit. A source's handler
moves bytes between its pipe and the process's buffers and sets the event.
That is the shape Network.framework's completion handlers have: the work
happens on a dispatch queue, and the job parks at an event. `read`,
`write!` and `wait!` take from the buffers under a lock held for the copy
alone, and park at the event with their deadline when there is nothing to
take, so a job waiting on a program holds no executor. Each pins the
process's slot for the call.

The output buffers hold up to 1 MiB each. A read source is suspended while
its buffer is full and resumed when the job reads, so a program that
writes faster than its job reads waits in the kernel's pipe. A task that
reads only stdout from a program that writes more than 1 MiB to stderr
stalls, as on Windows; such a program wants `stderr(Discard)` or
`stderr(MergeStdout)`. A read answers at most 65,536 bytes.

The pipes are drained whether or not the job is in a `Cmd` call, as
Windows' reactor thread does, so a program does not stall while its job
computes.

Exit. When the process source fires the host calls `waitpid` and decodes
the status into `Exited` or `Signalled`. The host never signals a process id after
`waitpid` has returned it, since the system may give the number to another
process.

Closing. Dropping the `Process`, the end of its job, and a stop of its job
all call `close()`: `killpg(pid, SIGKILL)` if the child was not reaped,
cancel the four sources, whose cancellation handlers close the
descriptors, and `waitpid` with `WNOHANG`. `dispatch_source_create(3)`
requires the descriptor of a source to be closed in its cancellation
handler. None of that blocks the thread. A child that has not
yet gone joins a list the host tries again at each later start and close,
and at quit, so no zombie is left. At quit the host ends every group it
started. If the app itself is killed or crashes, its children are not
ended by the system (macOS has no job object); their pipes close, which
ends most programs. The manual says so.

Limits. 256 processes for the app and 16 for one job; past either,
`TooManyProcesses({ limit })`. Open files do not set the app's cap, since
the host raises its limit at start ("Give a job's handles kinds, caps and
a close when the job ends"). The user's process limit does: this Mac
allows one user 2,666 processes (`sysctl kern.maxprocperuid`), shared with
everything else they run, so the cap is a quarter of Windows' 1,024.
`EMFILE` and `EAGAIN` also answer `TooManyProcesses`.

In a spec no program runs. A granted call answers
`Unavailable(NoFixture)` until "Simulate programs in a spec with process
fixtures" lands; `(live-effects cmd)` runs them for real. Windows answers
`Unavailable(160)` here. A tag is used because a number in `Unavailable`
reads as an `errno`, and because the network area's `Tcp.Cause` already
has `NoFixture`; one spelling serves both. On the wire the answer is
still Windows' code 160, which `Cmd.roc` decodes to the tag.

Catalog, all libSystem and all new: `_posix_spawn`;
`_posix_spawn_file_actions_init`, `_destroy`, `_adddup2`, `_addopen`,
`_addchdir_np`; `_posix_spawnattr_init`, `_destroy`, `_setflags`,
`_setpgroup`, `_setsigdefault`, `_setsigmask`; `_waitpid`, `_killpg`,
`_access`. `_pipe` and `_fcntl` are among the symbols the runtime's issue
adds. Evidence: the `posix_spawn` manual pages
and `spawn.h` in Apple's open-source xnu, and POSIX. The symbols the
build's audit names for `DispatchSource`'s read, write and process sources
join libdispatch's and libswiftDispatch's entries, with
swift-corelibs-libdispatch as evidence. No library is new.
The app needs no entitlement: it is not sandboxed (`cli/Sign.roc:15`).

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

What the host records, through `Observe.transition`: `spawn`, `read`,
`write`, `closeInput`, `wait`, `kill` and `close` on the executor running
the job; `drain` and `sawExit` on `Cmd`'s dispatch queue; `retryReap`
where it runs; `quit` on the main thread. The child's own steps are never
recorded. `restore` rebuilds them from what the host found: a `drain` of
`n` bytes implies the child wrote at least `n`. The crossing that is
split is the wake: `drain` and `sawExit` set the event on the dispatch
queue, and the job's `resume` in `models/worker_pool.qnt` is its delivery.
A handler never waits for the job. Constants: the buffer bound and the
two caps. Captures come from `host/tests/CmdTests.swift`, which runs real
programs, and from the `(live-effects cmd)` specs of `tests/apps/cmd`.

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
  `IoError`, and `Exit` decodes to the status or signal that was encoded.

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

A `procs` scenario joins `bench/workers/`: jobs that each run
`/usr/bin/true` and wait for it. In the gate, by count: every exit seen
once and no child left. Reported: programs run a second.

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
- `docs/ui.adoc`, "Workers", "What a job may do" (reference): `Cmd`, its
  errors and its limits.
- `docs/architecture-services.adoc`, "Workers" (explanation): a new section "Other
  programs": the spawn attributes, the group, the sources and the event,
  the reaping rule, the caps, and why the host does not use `Process` or a
  shell, with a Mermaid sequence diagram of one `read`.
  Handle kind 40 and `Cmd`'s answer codes join the wire numbers chapter.
- `docs/specs.adoc`, "Expectations" (reference): `(expect-processes N)`, the children
  the host started that have not been reaped; and "Setup":
  `(live-effects cmd)`.
- Release notes: "`Cmd` runs other programs from a worker task, with
  `Grants.cmd`."

## Examples

Checksum (`examples/checksum`) gains Check Signature for a downloaded app
or disk image: who signed it and whether macOS would open it, from
`/usr/bin/codesign --verify` and `/usr/sbin/spctl --assess`, each given
the chosen file with `Cmd.arg_file`. The programs' lines appear as they
arrive, with a Stop for a large bundle. That uses `spawn!` in a streaming
task, `output!`, and the grant line in `main.roc`, in an app a person
would already keep, and both programs ship with macOS. A comment at the
call says why the file is passed with `arg_file` and why no shell is
involved. The live cases above stay in `tests/apps/cmd`.

## Open questions

- Should a bare name also search folders a login shell would add, such as
  `/opt/homebrew/bin`? Finding them means running the user's shell, which
  the host must not do on its own. Recommendation: no; document full paths.
- End children when the app crashes? A small watcher process could do it.
  Recommendation: not now; document it.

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
