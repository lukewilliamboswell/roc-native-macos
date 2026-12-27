---
title: Read system load and the process list with a Telemetry module
area: media
kind: feature
size: L
depends_on: [Add Grants and refuse services an app did not declare, "Take roc-signals engine 0.10.0 and own the platform's services", "Move about, gallery, player and visualizer to tests/apps as fixtures", Check host state machines with Quint models in the gate, Validate logs of real host runs against the Quint models, Check pure Roc with roc-star correctness and performance suites, "Count the work of each request in the capture"]
needs_roc_signals_release: no
touches: [platform/Telemetry.roc, platform/Grants.roc, platform/GrantHost.roc, platform/main.roc, host/effects/Telemetry.swift (new), host/driver/TelemetryScript.swift (new), host/app/Grants.swift, host/core/GrantTable.swift, host/effects/Effects.swift, host/driver/Spec.swift, host/app/Host.swift, host/interfaces.json, host/tests/TelemetrySamplerModelTests.swift (new), models/telemetry_sampler.qnt, tests/star/telemetry/, cli/Spec.roc, scripts/src/Spec.roc, docs/services.adoc, docs/desktop.adoc, docs/architecture-media.adoc, docs/architecture-build.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/security.adoc, docs/search-config.tsv, docs/releases/, tests/apps/system, host/observe/, observatory/queries/effects.sql, docs/captures.adoc]
---

An app can chart CPU, memory, disk and network load, and list what is running, as a small Activity Monitor would. Today the host reads none of it: `host/interfaces.json` lists 15 libraries with no IOKit, no Mach host calls and no libproc, and `host/effects/Effects.swift` has no system sampler. Windows has `Telemetry`, with one grant, a one-second watch and a list of up to 2,048 processes.

## Proposed API

```roc
Telemetry := [].{

	## `NotGranted`: the app left out `Grants.telemetry`. `Unavailable`:
	## macOS refused a reading.
	Error : [NotGranted, Unavailable]

	## Memory as Activity Monitor counts it. `used_bytes` is app memory,
	## wired memory and compressed memory together.
	Memory : {
		total_bytes : U64,
		used_bytes : U64,
		compressed_bytes : U64,
		swap_used_bytes : U64,
		swap_total_bytes : U64,
		pressure : [Normal, Warning, Critical],
	}

	## A GPU as Metal reports it. On Apple silicon memory is `Unified`:
	## the GPU shares the Mac's memory and has none of its own.
	Gpu : {
		name : Str,
		memory : [Unified, Dedicated],
		allocated_bytes : U64,
		recommended_working_set_bytes : U64,
	}

	## CPU percentages cover the time since the previous sample; each core
	## is a logical processor. Disk and network rates are bytes a second
	## over all physical disks and all interfaces but loopback.
	SystemSample : {
		cpu_total_percent : F32,
		cpu_per_core_percent : List(F32),
		memory : Memory,
		uptime_ms : U64,
		disk_read_bytes_per_sec : U64,
		disk_write_bytes_per_sec : U64,
		network_received_bytes_per_sec : U64,
		network_sent_bytes_per_sec : U64,
		gpus : List(Gpu),
	}

	## One reading. The first takes two, 100 ms apart, to have a rate.
	sample_system : () -> Engine.Ask(SystemSample, Error)

	## Clamped to 250..60_000 ms.
	WatchProps := { interval_ms : U32 ?? 1_000 }

	## A reading now and then every `interval_ms`, for `Engine.watch_latest`.
	## Only the newest waits while the app is busy.
	watch_system : WatchProps -> Engine.Ask(SystemSample, Error)

	## `cpu_percent` is a share of the whole Mac's capacity, 0 the first
	## time a process is seen. `footprint_bytes` is what Activity Monitor
	## shows as Memory.
	Usage : { cpu_percent : F32, resident_bytes : U64, footprint_bytes : U64, thread_count : U32 }

	## A running process. macOS lets a process read the usage of the
	## user's own processes only; another user's are `Protected`.
	Process : {
		process_id : U32,
		parent_process_id : U32,
		name : Str,
		usage : [Measured(Usage), Protected],
	}

	## Which processes to answer with, and in which order. `matching` is
	## part of a name, in any case. `start` and `count` are the rows that the
	## window shows, at most 256.
	ProcessQuery := {
		order : [ByCpu, ByMemory, ByName] ?? ByCpu,
		matching : Str ?? "",
		start : U32 ?? 0,
		count : U32 ?? 64,
	}

	## The rows asked for, and how many processes match.
	ProcessPage : { total : U32, rows : List(Process) }

	## One reading of the processes.
	list_processes : ProcessQuery -> Engine.Ask(ProcessPage, Error)

	## A reading now and then every `interval_ms`. A page that didn't
	## change is not sent.
	watch_processes : ProcessQuery, WatchProps -> Engine.Ask(ProcessPage, Error)
}
```

```roc
Engine.watch_latest(cells.watching.signal(), |on| if (on) [Telemetry.watch_system({})] else [], Engine.react(|_, sample| [cells.history.update(|h| h.push(sample))]))
```

The module and `sample_system`, `watch_system` and `list_processes` follow Windows (`platform/Telemetry.roc` in `roc-native-windows`). Windows answers with every process, up to 2,048. Here the host filters and sorts on its own queue and answers with the rows in sight, so the page neither decodes nor compares a list it doesn't show, and no process is left out. Memory reports swap, compression, and memory pressure instead of Windows' commit charge; GPUs report Metal metrics; inaccessible processes report `Protected` rather than zeros. `Grants.telemetry : Grant` joins `platform/Grants.roc` and `platform/GrantHost.roc`.

## Host work

*Service requests and grant check.* The four functions are `SERVICE_FX` requests (`300` sample, `301` watch, `302` process list, matching `roc-native-windows/host/src/effects/telemetry.rs:9-11`, and `303` process watch), encoded as binary `ServiceWire` bytes. All four carry `.grant(.telemetry, denied: .answer([253]))` (`NotGranted` byte `253`) in `ServiceTable`, checked on `@MainActor` before any OS call runs. `sample_system` and `list_processes` answer in one final frame; `watch_system` and `watch_processes` answer non-final frames.

*Non-blocking sampler queue.* One serial `DispatchQueue` (`qos: .utility`) with a `DispatchSourceTimer` runs all watches and one-shot samples, started on the first active watch and stopped on the last. Watch intervals clamp to `250...60_000 ms`, sharing the timer at the minimum active interval. For a cold `sample_system` with no prior baseline, the queue takes the initial reading and schedules the second 100 ms later with `asyncAfter` (never blocking the queue thread with `sleep`, so cancellation stays responsive). Encoded answers hop to `@MainActor` via `Host.answer` and enter Roc only if the request ID is still tracked in `Requests`.

*System readers and edge cases.*

| Metric | Source & edge-case handling |
| --- | --- |
| CPU | `host_processor_info` (`PROCESSOR_CPU_LOAD_INFO`) differenced across samples, always freeing the out-of-line Mach VM array with `defer { vm_deallocate(mach_task_self_, ...) }` so no VM page leaks. Percentages clamp to `0.0...100.0` (`!v.isFinite -> 0.0`). |
| Memory & uptime | `host_statistics64` (`HOST_VM_INFO64`), `sysctlbyname` (`hw.memsize`, `vm.swapusage`, `kern.boottime`), and a `DispatchSource` memory-pressure monitor. Clamp `used_bytes <= total_bytes`. |
| Disk & network | `IOBlockStorageDriver` `Statistics` dictionary in IOKit (`kIOBlockStorageDriverStatisticsBytesReadKey`, `kIOBlockStorageDriverStatisticsBytesWrittenKey`), and `getifaddrs` (`defer { freeifaddrs(head) }`) summing link-level `if_data` excluding loopback (`IFF_LOOPBACK`), differencing 32-bit `ifi_ibytes`/`ifi_obytes` modulo `2^32`. Guard `dt <= 0` or counter resets (`> 0` clamp, never `NaN` or `U64` underflow). |
| GPU | `MTLCopyAllDevices()` (empty `[]` if headless/no Metal GPU), reading `name`, `hasUnifiedMemory`, `currentAllocatedSize`, `recommendedMaxWorkingSetSize`. |
| Processes (`list_processes`) | Runs on the sampler queue. Calls `proc_listallpids` then for each PID: `proc_pidinfo` with `PROC_PIDTBSDINFO` (IDs, start time, name via lossy UTF-8), `PROC_PIDTASKINFO`, and `proc_pid_rusage` (`mach_timebase_info` conversion for Apple silicon). Skips exited PIDs (`ESRCH`) cleanly instead of failing the call, and maps `EPERM`/`EACCES` on task/rusage queries to `usage: Protected`. Keys the per-PID previous-CPU-time cache by `(pid, start_time)` and prunes exited PIDs after every scan so PID reuse cannot skew `cpu_percent` and memory stays bounded. Then it filters by `matching`, keeps the rows `start ..< start + count` of the chosen order (by PID where two are equal), and encodes those only. A watch compares the encoded page with the last one it sent and drops an equal one. |

*The catalog (`host/interfaces.json`).*
- `IOKit` (`/System/Library/Frameworks/IOKit.framework/Versions/A/IOKit`): `IOServiceMatching`, `IOServiceGetMatchingServices`, `IOIteratorNext`, `IORegistryEntryCreateCFProperty`, `IOObjectRelease` (Apple docs).
- `libSystem`: `host_processor_info`, `host_statistics64`, `vm_deallocate`, `sysctlbyname`, `getifaddrs`, `freeifaddrs`, `mach_timebase_info` (Apple docs / man pages); `proc_listallpids`, `proc_pidinfo`, `proc_pid_rusage` (`apple-oss-distributions/xnu` `libsyscall/wrappers/libproc/libproc.h` per `host/PROVENANCE.md`).
- `Metal`: `MTLCopyAllDevices` (Apple docs).

*Failure.* Refused OS calls return `Unavailable` for that request without stopping the sampler; unknown service kinds call `fatal`.

## Modelling

*Quint.* `models/telemetry_sampler.qnt` (`module telemetry_sampler_rules`, `const` bounds, `step = any { nondet ... }` without `lastAction`, `allInvariants`) models the sampler queue against `@MainActor`. State: live watches (interval + pending sample), timer (stopped, armed interval), baseline counters (none, taken), readings hopping to `@MainActor`, and one-shots in flight. Actions: `startWatch`, `cancelWatch`, `sampleOnce`, `armTimer`, `stopTimer`, `timerFired`, `readCounters`, `readingPosted`, `deliver`, and `windowClosed`. Invariants:

- once start/cancel messages drain, timer is armed iff a watch is live, at `min(intervals) >= 250 ms`;
- no rate computes from a single reading: first sample waits for a second reading;
- readings enter Roc only for tracked request IDs (`cancelWatch` and `windowClosed` drop pending hops);
- each watch holds at most one waiting sample (latest);
- every one-shot answers once.

Witnesses: `watchCancelledInTransitTest`, `twoWatchesDifferentIntervalsTest`, and `lastWatchCancelledAfterTimerFiredTest`. `host/tests/TelemetrySamplerModelTests.swift` replays traces against the real sampler with synthetic counters, restates all three witnesses, and runs a seeded walk.

Capture validation (`ROC_HOST_OBSERVE=lossless`):
1. `@MainActor` records `startWatch`, `cancelWatch`, `sampleOnce`, `deliver`, and `windowClosed`. The sampler queue records `armTimer`, `stopTimer`, `timerFired`, `readCounters`, and `readingPosted`.
2. Both crossings split: start/cancel (`@MainActor`) -> `armTimer`/`stopTimer` (queue), and `readingPosted` (queue) -> `deliver` (`@MainActor`).
3. `const` bounds cover max watches and `MIN_INTERVAL_MS = 250`, with `restore` and `matches`.
4. Captures come from `tests/apps/system` telemetry specs (main-thread virtual clock) and a threaded `host/tests/` test running the sampler queue at 250 ms with synthetic counters while `@MainActor` starts and cancels watches.

*roc-star.* `tests/star/telemetry/correctness.roc`: arbitrary bytes decode as `SystemSample`/`ProcessPage` or `Err` without crashing; encoded samples round-trip with matching core counts and `used_bytes <= total_bytes`; `WatchProps.interval_ms` below `250` clamps to `250` and above `60_000` clamps to `60_000`; a `count` above `256` clamps, and a page with more rows than asked for is refused cleanly. `tests/star/telemetry/perf.roc` decodes `1..256` cores and pages of `16..256` processes with `max_growth: Linear`.

## Tests

Specs use synthetic counters on the spec clock (matching `roc-native-windows/docs/spec-runner.adoc:366-372`): CPU starts at 25% and rises 1% per 250 ms of virtual time; `(advance-time 0)` delivers the first sample and later `(advance-time MS)` delivers at most one per watch; `list_processes` answers from a fixed set of processes that includes one `Protected`, three by default, and `(processes N)` in a spec's setup makes it larger. `tests/apps/system` adds specs for first sample, interval clamping, pause/resume, `Protected` row, and missing `Grants.telemetry` (`NotGranted`). A host unit test in `host/tests/` exercises real OS readers checking `0 <= cpu <= 100`, `used_bytes <= total_bytes`, and the test process appearing in a page of `list_processes` that asks for its name, order and pages agreeing with a plain sort, without leaking Mach VM pages across 100 repeated reads.

## Documentation

- `docs/services.adoc` gains "Telemetry" (reference): `Grants.telemetry`, every field and unit, 250 ms floor / 60 s ceiling / 1 s default, 100 ms initial sample, `ProcessQuery`, `Protected`, and `NotGranted` (`253`).
- `docs/desktop.adoc` gains "Chart the system's load" (how-to) quoting `tests/apps/system`.
- `docs/architecture-media.adoc` gains "Telemetry" (explanation): reader sources table, sampler queue, unprivileged access boundaries, and Mermaid sequence diagram. `docs/architecture-build.adoc`: `IOKit`, `vm_deallocate`, and `xnu` `libproc` provenance.
- `docs/security.adoc`: what `Grants.telemetry` exposes about the host and processes.
- `docs/specs.adoc`, "Effects": synthetic telemetry counters and `advance-time`.
- `docs/wire-numbers.adoc`: `SERVICE_FX` `300..303`. `docs/search-config.tsv`: `Telemetry.sample_system`, `Telemetry.watch_system`, `Telemetry.list_processes`, `Telemetry.watch_processes`.
- Release notes: "`Telemetry` reads CPU, memory, disk, network and GPU load and lists processes, behind `Grants.telemetry`."

## Examples

Ships with `tests/apps/system` (no tenth example added).

## Decisions

- **Report process `cpu_percent` as share of whole Mac capacity (`0..100%`)**: Match Windows' definition rather than Activity Monitor's single-core normalized percentage so cross-platform apps behave identically; document the core-count conversion in `docs/services.adoc`.
- **Keep `cpu_per_core_percent` uniform across P/E cores**: Leave performance/efficiency core tags out until an app needs them.
- **Clamp `WatchProps.interval_ms` to `250...60_000` ms**: Prevent timer overload below 250 ms and `DispatchTimeInterval` overflow at the top end.

## Performance

- **What can grow:** Processes, cores, watches and samples a second. No watch must mean no timer, and reading the system must stay off the main thread.
- **Record:** The specs of `tests/apps/system`, the roc-star suite `tests/star/telemetry/perf.roc` (linear), and a scenario in `bench/app` with 64, 512 and 2,048 processes.
- **Expected cost:** One turn a sample for each watch, at no less than 250 ms apart. What the page receives, decodes and draws is linear in the cores and in the rows in sight, and `constant` in the processes. Reading them is linear, on the sampler queue. One shared timer. The view updates only the rows that changed.
- **Look for:** Sampling on while the window that shows it is closed. A process read twice for two watches of one interval. A row rebuilt though it moved only.
- **Queries:** `turns`, `syncs`, `effects`, `allocations` and `resources`. `request_work` gains `process-read` and `counter-read`, one for each process and each system call group read. A dispatch queue has no thread of its own to name, so each reading takes its thread's CPU clock before and after, and `effects` gains `service_cpu_ns` with the sum.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Telemetry.roc`, `platform/Grants.roc`, and `platform/GrantHost.roc` define `Telemetry` (`sample_system`, `watch_system`, `list_processes`, `watch_processes`, `Error` with `NotGranted`), `Grants.telemetry`, and binary `ServiceWire` codecs (`SERVICE_FX` `300..303` in `docs/wire-numbers.adoc`, `.grant(.telemetry, denied: .answer([253]))` in `ServiceTable`).
- [ ] `host/effects/Telemetry.swift` runs all OS reads on a dedicated serial `DispatchQueue` (never `@MainActor`), frees `host_processor_info` via `vm_deallocate` and `getifaddrs` via `freeifaddrs`, handles `ESRCH` exited PIDs and `EPERM` `Protected` processes cleanly, prunes the `(pid, start_time)` cache, and adds all symbols with provenance to `host/interfaces.json`.
- [ ] `models/telemetry_sampler.qnt` passes `quint parse`, `quint typecheck`, `quint test` (all 3 witnesses), and `quint run --invariant=allInvariants --mbt`; `host/tests/TelemetrySamplerModelTests.swift` and `blueprint run check -- models` pass.
- [ ] `tests/star/telemetry/{correctness,perf}.roc`, host unit reader tests (verifying valid bounds and zero Mach VM leaks), and `tests/apps/system` telemetry specs pass.
- [ ] The scenario of `bench/app` passes at its three sizes: a page of processes costs the main thread the same at 64 and 2,048 processes.
- [ ] `docs/services.adoc`, `docs/desktop.adoc`, `docs/architecture-media.adoc`, `docs/architecture-build.adoc`, `docs/security.adoc`, `docs/specs.adoc`, `docs/wire-numbers.adoc`, and `docs/search-config.tsv` are updated and pass `blueprint run check` and `blueprint run docs`.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `platform/Telemetry.roc`, `host/src/effects/telemetry.rs`, `host/src/effects/telemetry/native.rs`, `docs/architecture.adoc` ("Playback and system measurements"), `docs/spec-runner.adoc:366-372`, `docs/releases/0.5.0.adoc` in `roc-native-windows`.
- https://developer.apple.com/documentation/kernel/1502863-host_statistics64
- https://developer.apple.com/documentation/kernel/1502854-host_processor_info
- https://developer.apple.com/documentation/dispatch/dispatchsource/makememorypressuresource(eventmask:queue:)
- https://developer.apple.com/documentation/metal/mtlcopyalldevices()
- https://developer.apple.com/documentation/iokit/kioblockstoragedriverstatisticsbytesreadkey
- https://github.com/apple-oss-distributions/xnu/blob/main/libsyscall/wrappers/libproc/libproc.h
- `man 3 getifaddrs`, `man 3 sysctl`.
