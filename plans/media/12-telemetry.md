---
title: Read system load and the process list with a Telemetry module
area: media
kind: feature
size: L
depends_on: [Add Grants and refuse services an app did not declare, "Take roc-signals engine 0.10.0 and own the platform's services", "Move about, gallery, player and visualizer to tests/apps as fixtures", Check host state machines with Quint models in the gate, Validate logs of real host runs against the Quint models, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/Telemetry.roc, platform/Grants.roc, platform/GrantHost.roc, platform/main.roc, host/Telemetry.swift, host/TelemetryScript.swift, host/Grants.swift, host/Effects.swift, host/Spec.swift, host/interfaces.json, host/tests/, models/telemetry_sampler.qnt, tests/star/telemetry/, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/desktop.adoc, docs/architecture-media.adoc, docs/architecture-build.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/security.adoc, tests/apps/system]
---

An app can chart CPU, memory, disk and network load, and list what is running, as a small Activity Monitor would. Today the host reads none of it: it links no IOKit, no Mach host calls and no libproc (`host/interfaces.json` lists 15 libraries, none of them IOKit), and `host/Effects.swift:8-49` has no effect that samples the system. Windows has `Telemetry`, with one grant, a one-second watch and a list of up to 2,048 processes.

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

	## At least 250 ms.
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

	## Up to 2,048 processes, in the order macOS lists them.
	list_processes : () -> Engine.Ask(List(Process), Error)
}
```

```roc
Engine.watch_latest(cells.watching.signal(), |on| if (on) [Telemetry.watch_system({})] else [], Engine.react(|_, sample| [cells.history.update(|h| h.push(sample))]))
```

The module, its three functions and the limits are Windows' (`platform/Telemetry.roc` there). The types differ where macOS does:

- Memory is its own record. macOS has no commit charge, so `commit_used_bytes` and `commit_limit_bytes` become swap, and the record gains compression and the system's memory pressure, which is how a Mac says it is short of memory.
- A GPU reports what Metal documents. Windows reports adapter-wide dedicated memory from DXGI; macOS has no public counter for that, and on Apple silicon no dedicated memory to count.
- A process the app may not measure is `Protected`. Windows reports zeros there, which look like real readings. `handle_count` and `private_bytes` have no macOS equivalent and are gone; `footprint_bytes` is added.
- `Refused` is gone: the host combines watches and has no admission limit to refuse at.

The grant is `Grants.telemetry : Grant`, Windows' name, added here to the `Grants` module that "Add Grants and refuse services an app did not declare" introduces.

## Host work

*The requests.* The three functions are service requests of the platform's own, with the kind numbers Windows uses (300 a sample, 301 a watch, 302 the process list; `host/src/effects/telemetry.rs:9-11` there), so a trace reads alike on both. A sample and the process list are answered in one final frame. A watch is answered in non-final frames until its site goes. Each value crosses as bytes that `platform/Telemetry.roc` reads. A request from an app without the grant is answered `NotGranted` before anything is read.

*The sampler.* One serial `DispatchQueue` with a timer source, started by the first watch and stopped with the last. Watches share it at the smallest interval asked for, never under 250 ms. Each reading is encoded on that queue and handed to the main thread, where it enters Roc only if its request is still tracked (`docs/architecture.adoc`, "Effects and threads"). Nothing of Roc's runs off the main thread.

*Where each number comes from.*

- CPU: `host_processor_info` with `PROCESSOR_CPU_LOAD_INFO`, the tick counts of each logical processor, differenced between samples.
- Memory: `host_statistics64` with `HOST_VM_INFO64` for the page counts, `sysctlbyname` for `hw.memsize` and `vm.swapusage`, and a `DispatchSource` memory-pressure source for `pressure`.
- Uptime: `sysctlbyname("kern.boottime")` against the clock.
- Disk: the `Statistics` dictionary of each `IOBlockStorageDriver` in the I/O Registry (`kIOBlockStorageDriverStatisticsBytesReadKey` and its write twin).
- Network: `getifaddrs`, summing each link-level entry's `if_data` byte counts except loopback. The counters are 32-bit, so a difference is taken modulo 2^32.
- GPU: `MTLCopyAllDevices`, then each device's `name`, `hasUnifiedMemory`, `currentAllocatedSize` and `recommendedMaxWorkingSetSize`.
- Processes: `proc_listallpids`, then for each `proc_pidinfo` with `PROC_PIDTBSDINFO` (ids and name, readable for every process), `PROC_PIDTASKINFO` (times, resident size, threads) and `proc_pid_rusage` (footprint), which fail for another user's process. Task times are in Mach time units, so they go through `mach_timebase_info` before they become a percentage; on Apple silicon the units are not nanoseconds.

*What an unprivileged app can read.* All of the above, as a hardened-runtime app outside the sandbox, with no entitlement, no `Info.plist` key and no consent prompt. It can't read the usage of root's or another user's processes, the per-process GPU use Activity Monitor shows, or a system-wide GPU utilisation figure by any documented interface. The I/O Registry does hold `PerformanceStatistics` for a GPU, but its keys are undocumented and change between drivers, so this issue doesn't read them.

*The catalog.* IOKit is a new library (`/System/Library/Frameworks/IOKit.framework/Versions/A/IOKit`): `IOServiceMatching`, `IOServiceGetMatchingServices`, `IOIteratorNext`, `IORegistryEntryCreateCFProperty` and `IOObjectRelease`. libSystem, already there, gains the Mach, `sysctl`, `getifaddrs` and libproc functions named above; Metal gains `MTLCopyAllDevices`. The libproc functions are not on developer.apple.com; their evidence is the open declaration in apple-oss-distributions/xnu (`libsyscall/wrappers/libproc/libproc.h`), which `host/PROVENANCE.md` already admits for xnu's `ulock`. CoreFoundation joins only if the audit names a CF function the host calls directly.

*Failure.* A reading macOS refuses is `Unavailable` for that request; the sampler carries on. An unknown request is a fatal error, as an unknown effect is.

## Modelling

*Quint.* `models/telemetry_sampler.qnt` models the sampler queue against the main thread. Its state is the set of live watches with each one's interval and pending sample, the timer (stopped, armed at an interval), the previous counters (none, taken), the readings hopping to the main thread, and the one-shot requests in flight. The actions carry the host's names: `startWatch`, `cancelWatch`, `sampleOnce`, `armTimer`, `stopTimer`, `timerFired`, `readCounters`, `readingPosted`, `deliver` and `windowClosed`. The invariants:

- once the queue has taken every start and cancel posted to it, the timer is armed exactly when a watch is live, at the smallest live interval and never under 250 ms;
- a rate is never computed from one reading: the first sample of a watch or a one-shot waits for a second reading;
- a reading enters Roc only for a request that is still tracked, so nothing is delivered after `cancelWatch` or `windowClosed`;
- each watch has at most one sample waiting, the newest;
- every one-shot is answered once.

Witness runs to keep: a watch cancelled while its reading hops to the main thread, two watches at 250 ms and 1,000 ms where the slower one receives a quarter of the samples, and the last watch cancelled between `timerFired` and `readCounters`. `host/tests/TelemetrySamplerModelTests.swift` replays the traces the model generates against the real sampler with the synthetic counters, restates each witness as a case of the same name, and runs a seeded walk.

The sampler has a queue of its own, so the model is also validated from real runs:

1. The main thread records `startWatch`, `cancelWatch`, `sampleOnce`, `deliver` and `windowClosed`. The sampler's queue records `armTimer`, `stopTimer`, `timerFired`, `readCounters` and `readingPosted`. The arguments are a watch's number, an interval in milliseconds and a reading's number.
2. Two crossings are split. A start or a cancel is posted on the main thread and delivered on the queue, as `armTimer` or `stopTimer`. A reading is `readingPosted` on the queue and `deliver` on the main thread, where it enters Roc or is dropped. The queue may wait under `lossless`, and a reading is then late and never lost.
3. The rules take the number of watches and the 250 ms floor as constants, and the model defines `restore` and `matches`.
4. Under a spec the readings are taken on the main thread as the virtual clock moves, so the telemetry specs of the system fixture app, `tests/apps/system`, record no crossing. The crossings come from a threaded case in `host/tests/` that runs the real queue at its floor with the synthetic counters while the main thread starts and cancels watches.

*roc-star.* `tests/star/telemetry/correctness.roc`, over the staged platform: any bytes decode as a sample or an error and never crash; a sample the suite encodes itself decodes to the same record, with as many per-core entries as it wrote; `used_bytes` never exceeds `total_bytes` after decoding a well-formed sample; a `WatchProps` interval under 250 is raised to 250; a process list longer than 2,048 is refused. `tests/star/telemetry/perf.roc` decodes samples with 1 to 256 cores and process lists of 64 to 2,048 rows, both with `max_growth: Linear`.

## Tests

A spec never reads the real Mac. With the grant, the sampler serves synthetic counters on the spec's virtual clock, the way Windows' runner does (`docs/spec-runner.adoc:366-372` there): CPU starts at 25% and rises one point every 250 ms of virtual time, `(advance-time 0)` delivers the first sample, and each later `(advance-time MS)` delivers at most one sample a watch. The process list is three fixed rows, one of them `Protected`.

The specs cover the first sample, the interval, a watch that is paused and resumed, a protected row, and an app without the grant, which expects `NotGranted`. They are specs of a telemetry screen in the fixture app `tests/apps/system`: the current figures, a chart of the last minute and the process table. "Answer clocks, regional settings and a machine identifier with `System`" creates that app, and this issue creates it if it lands first. The real readers are checked by a host unit test that asserts only ranges: a CPU percentage from 0 to 100, memory used below total, and this process present in the list.

## Documentation

- `docs/ui.adoc` gains "Telemetry" after "Workers" (reference): the grant, each field and its unit, the 250 ms floor and one-second default, the first sample's 100 ms, the 2,048-process cap, and what `Protected` means.
- `docs/desktop.adoc` gains "Chart the system's load" (how-to): declare the grant, start a watch and keep the last minute of samples. Its code is the telemetry screen of `tests/apps/system`, which the gate runs, and it links to the reference.
- `docs/architecture-media.adoc` gains a "Telemetry" section after "Audio" (explanation) with the table of sources above, the sampler's queue and what an unprivileged app can't read. A Mermaid sequence diagram follows one reading from the timer to the turn it enters Roc in. `docs/architecture-build.adoc`, "Linker inputs: no Apple SDK files": IOKit joins the list of libraries, with the libproc functions' evidence.
- `docs/security.adoc` (explanation), the chapter "Add a security chapter that states what grants protect and what they do not" adds: what `Grants.telemetry` lets an app learn about the Mac and its other processes.
- `docs/specs.adoc`, "Effects" (reference): the synthetic counters and how `advance-time` delivers them.
- `docs/wire-numbers.adoc`, "Service kinds" (reference): 300 to 302.
- Release notes: "`Telemetry` reads CPU, memory, disk, network and GPU load and lists processes, behind `Grants.telemetry`."

## Examples

This issue ships with a fixture and no example. None of the nine apps has a reason to read the Mac's load or its process list, and a system monitor would be a tenth. The feature's screen is in `tests/apps/system`, the fixture for what the machine reports.

An author still has code to read. The fixture's screen is small and commented, and the how-to in the manual quotes it: how a watch is a subscription that ends with its site, why the first sample takes 100 ms, and how to show a `Protected` row.

## Open questions

- Is `cpu_percent` a share of the whole Mac or of one core? Activity Monitor shows a share of one core, so a busy process reads 400%. Recommendation: the whole Mac, as Windows has it, so an app written for both draws the same bar; the manual says how to convert.
- Performance and efficiency cores read alike in `cpu_per_core_percent`. Recommendation: leave the split out until an example needs it.

## References

- Windows precedent: `platform/Telemetry.roc`, `host/src/effects/telemetry.rs`, `host/src/effects/telemetry/native.rs`, `docs/architecture.adoc` ("Playback and system measurements"), `docs/spec-runner.adoc` ("Worker scheduling and UI turns"), `docs/releases/0.5.0.adoc` ("Monitor resource use") in roc-native-windows.
- https://developer.apple.com/documentation/kernel/1502863-host_statistics64
- https://developer.apple.com/documentation/kernel/1502854-host_processor_info
- https://developer.apple.com/documentation/dispatch/dispatchsource/makememorypressuresource(eventmask:queue:)
- https://developer.apple.com/documentation/metal/mtlcopyalldevices()
- https://developer.apple.com/documentation/metal/mtldevice/currentallocatedsize
- https://developer.apple.com/documentation/metal/mtldevice/recommendedmaxworkingsetsize
- https://developer.apple.com/documentation/iokit/kioblockstoragedriverstatisticsbytesreadkey
- https://github.com/apple-oss-distributions/xnu/blob/main/libsyscall/wrappers/libproc/libproc.h
- `man 3 getifaddrs`, `man 3 sysctl`.
