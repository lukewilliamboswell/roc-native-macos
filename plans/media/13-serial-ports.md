---
title: Open serial ports from a worker job
area: media
kind: feature
size: L
depends_on: [Let a worker job wait without holding a pool slot, "Stream updates from a worker task to the page", "Give a job's handles kinds, caps and a close when the job ends", Move a handle between the page and a job, "Split Workers.swift so a hosted effect family is one file", Add Grants and refuse services an app did not declare, "Take roc-signals engine 0.10.0 and own the platform's services", "Move about, gallery, player and visualizer to tests/apps as fixtures", Check host state machines with Quint models in the gate, Validate logs of real host runs against the Quint models, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/Serial.roc, platform/DeviceHost.roc (new), platform/DeviceWire.roc (new), platform/Grants.roc, platform/GrantHost.roc, platform/Entitlements.roc, platform/main.roc, cli/Entitlements.roc, glue/SwiftGlue.roc, host/RocGlueCore.swift, host/RocGlueDevices.swift, host/roc_swift_abi.h, host/effects/Serial.swift (new), host/zig/src/devices.zig (new), host/effects/Devices.swift (new), host/driver/DeviceScript.swift (new), host/app/Grants.swift, host/core/GrantTable.swift, host/workers/, host/driver/Spec.swift, host/interfaces.json, host/tests/SerialPortsModelTests.swift (new), models/serial_ports.qnt, tests/star/devices/, cli/Spec.roc, scripts/src/Spec.roc, docs/services.adoc, docs/connections.adoc, docs/architecture-media.adoc, docs/architecture-build.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/releasing.adoc, docs/security.adoc, docs/search-config.tsv, docs/releases/, tests/apps/system]
---

An app can talk to a microcontroller or a lab instrument over a serial port: list the ports, open one with its baud rate and framing, and exchange bytes from a worker job. Today a job has no device access (`host/interfaces.json` links no IOKit) and cannot wait on serial descriptors. Windows has `Serial`, scoped by `Grants.serial`.

## Proposed API

```roc
Serial := [].{

	## `Disconnected` closes the port; `TimedOut` leaves it open. `Busy`:
	## another program holds the port. `TooLarge`: over 1 MiB in one call.
	Error : [Closed, InvalidSettings, Disconnected, TimedOut, Busy, TooLarge, Unavailable, NotGranted, WrongContext]

	## `BadUtf8`: a line held invalid UTF-8 bytes. `TooLarge`: a line without
	## an ending passed 1 MiB.
	LineError : [BadUtf8, Closed, InvalidSettings, Disconnected, TimedOut, Busy, TooLarge, Unavailable, NotGranted, WrongContext]

	Usb : { vendor_id : U16, product_id : U16, serial_number : [NoSerialNumber, SerialNumber(Str)] }

	## A port the grant lets the app see. `path` is its callout device,
	## such as `/dev/cu.usbmodem1101`; `name` is the USB product name, or
	## the device's own name when it is not a USB adapter.
	PortDescription : {
		path : Str,
		name : Str,
		usb : [NotUsb, Usb(Usb)],
		manufacturer : [UnknownManufacturer, Manufacturer(Str)],
	}

	## 115200 baud, 8N1, 1,000 ms read timeout by default.
	## `read_timeout_ms` is 1 to 600,000 ms; `baud` must be >= 1.
	OpenProps := {
		path : Str,
		baud : U32 ?? 115_200,
		data_bits : [Five, Six, Seven, Eight] ?? Eight,
		parity : [NoParity, Odd, Even] ?? NoParity,
		stop_bits : [One, Two] ?? One,
		flow_control : [NoFlowControl, RtsCts, XonXoff] ?? NoFlowControl,
		read_timeout_ms : U32 ?? 1_000,
	}

	Lines := { dtr : [Unchanged, Asserted, Cleared] ?? Unchanged, rts : [Unchanged, Asserted, Cleared] ?? Unchanged }

	## An open port, held by one job or the page at a time: sending it
	## moves it. The last copy to go closes it.
	Port :: { ... }.{

		## Between 1 byte and `max` (1..1_048_576 bytes), waiting up to the read timeout.
		read! : Port, U32 => Try(List(U8), Error)

		## Read lazily in chunks of up to 64 KiB until the port closes.
		## Any other error (such as `TimedOut` or `Disconnected`) is the last item.
		chunks : Port -> Stream(Try(List(U8), Error))

		## Read lazily a line at a time, without `\n` or `\r\n`. A line is at
		## most 1 MiB (`TooLarge`), and invalid UTF-8 answers `BadUtf8`.
		lines : Port -> Stream(Try(Str, LineError))

		## Write every byte (up to 1 MiB), or fail. Empty write returns Ok({}).
		write! : Port, List(U8) => Try({}, Error)

		set_lines! : Port, Lines => Try({}, Error)

		## Wait until the driver has sent what was written.
		flush! : Port => Try({}, Error)

		close! : Port => Try({}, Error)

		is_eq : _
		to_inspect : Port -> Str

		## How a `Port` is written to and read from a job's request or answer
		## (`HandleWire`, handle kind 85).
		encoder_for : encoding -> (Port, state -> Try(state, err))
		parser_for : encoding -> (state -> Try({ value : Port, rest : state }, err))
	}

	## In a job: the ports the grant covers.
	list_ports! : () => Try(List(PortDescription), Error)

	## In a job: open a port for this app alone.
	open! : OpenProps => Try(Port, Error)

	## On the page: each port that arrives or leaves, by path.
	watch_ports : () -> Engine.Ask([Arrived(Str), Removed(Str)], [NotGranted, Unavailable])
}
```

```roc
probe : Worker.Task({ path : Str }, List(U8), Serial.Error)
probe = Worker.task({
	name: "example.org/devices/probe",
	run!: |{ path }| {
		port = Serial.open!({ path, baud: 9_600 })?
		port.write!("AT\r".to_utf8())?
		port.read!(64)
	},
})
```

The module follows Windows (`platform/Serial.roc` in `roc-native-windows`): `/dev/cu.…` callout paths replace `COM` names, `Usb` bundles VID/PID/serial into one tag, `stop_bits` omits `OnePointFive` (`termios` has only 1 or 2 stop bits), and `watch_ports` is `watch_devices` renamed. `chunks` and `lines` are additive pure-Roc `Stream.custom` views built on `read!` (ending cleanly on `Closed` and yielding any other error as the final item, with `lines` stripping `\n`/`\r\n`, decoding via `Str.from_utf8`, and capping unterminated lines at 1 MiB). `to_inspect` returns an opaque summary (such as `"Serial.Port"`) without exposing raw handle tokens, and `is_eq`, `encoder_for`, and `parser_for` wire `Port` through `platform/HandleWire.roc` (`HandleKind.serial = 85`, `Sending.moves`).

`Grants.serial` joins `platform/Grants.roc` and `platform/GrantHost.roc`:

```roc
SerialPorts : [
	AnyPort,
	Named(List(Str)),
	UsbDevices(List({ vendor_id : U16, product_id : [AnyProduct, Product(U16)] })),
]

## Let jobs list and open the serial ports named.
serial : { ports : SerialPorts } -> Grant
```

`Named` validates every path in `GrantHost` (`check`/`seal`): non-empty, canonical `/dev/cu.*` callout path (rejecting empty lists, duplicates, relative paths, `..`, NUL bytes, and `/dev/tty.*`).

## Host work

*Discovery & grant checks.* IOKit enumerates `IOSerialBSDClient` services using callout device paths (`kIOCalloutDeviceKey`), walking parent registry entries for `idVendor`, `idProduct`, product/vendor strings, and serial number. `GrantTable` filters ports at `list_ports!`, `watch_ports`, and `open!`, returning `NotGranted` (`253`) when `Grants.serial` is absent or does not match the port.

*Opening & validation.* Reject `baud == 0` or `read_timeout_ms` outside `1...600_000` with `InvalidSettings` (validated both in Roc and host). Open callout device with `O_RDWR | O_NOCTTY | O_NONBLOCK`, acquire exclusive access via `ioctl(fd, TIOCEXCL)` (`EBUSY` -> `Busy`), and configure `tcgetattr`, `cfmakeraw`, framing/flow-control bits, `tcsetattr`, and `cfsetspeed` (falling back to `IOSSIOSPEED` for non-standard rates; `InvalidSettings` on `EINVAL`/`ENOTSUP`). Opening raises DTR (documented in `docs/services.adoc`).

*Non-blocking I/O, Zig `zl_event_wait`, and bounded buffers.*
- Hosted functions in `platform/DeviceHost.roc` (`roc_device_*` in `docs/wire-numbers.adoc`) route through Zig (`host/zig/src/devices.zig`), returning `WrongContext` (`254`) off a task job and pinning the `HandleTable` slot (`HandleKind.serial = 85`, `moves` sharing, cap `32` per job and `256` per app) across every operation.
- `read!(max)` validates `1...1_048_576` in Roc (`TooLarge`/`InvalidSettings` before hosted call) and caps reads at `1 MiB`; `write!(bytes)` returns `TooLarge` above `1 MiB` and `Ok({})` immediately on `[]`.
- Each open port uses one ARC-managed `ZlEvent` (reusing the shared `host/workers/ZlEvent.swift` defined in `workers/06` instead of re-defining it) and Dispatch read/write sources on a serial port-table `DispatchQueue`. Both the port resource and every `DispatchSource` / unplug callback retain `ZlEvent`, so `close()` can never free `zl_event` while an in-flight callback calls `zl_event_set`. Mutable port state is guarded by `Synchronization.Mutex<State>` instead of raw inline `os_unfair_lock`. Sources fire, call `zl_event_set(event)`, and suspend themselves; `read!`/`write!` resume the needed source before calling `zl_event_wait(event, remainingMs)`. If a macOS USB-serial driver ever fails `EVFILT_READ` kqueue notifications in testing, a single `poll()` monitor thread wakes the same `ZlEvent` without changing the Zig/Roc interface.
- `flush!` reads the bytes left with `TIOCOUTQ`, sleeps with `zl_sleep` for the time they take at the port's speed (at least 1 ms, at most 100 ms), and looks again until `0` (avoiding un-cancellable `tcdrain`), and `set_lines!` uses `TIOCMGET`/`TIOCMSET` synchronously.
- An unplug wakes parked calls either via read/write errors (`ENXIO`/`EIO`/EOF `0`) or via the IOKit termination notification calling `zl_event_set(event)` on matching open ports, returning `Disconnected` and closing the port.

*Closing.* `close()` cancels both `DispatchSource`s, explicitly `resume()`ing any suspended source before `cancel()` (required by libdispatch to avoid assertions), flushes unsent output via `tcflush(fd, TCOFLUSH)` so closing never blocks on stalled flow control, calls `close(fd)` once inside the dispatch cancellation barrier after both cancellation handlers run, and drops the port's reference to `ZlEvent` (which frees the underlying `zl_event` only once all callbacks and waiters have released it).

*`watch_ports`.* `IOServiceAddMatchingNotification` on a private dispatch queue forwards arrivals/removals to `@MainActor` (`SERVICE_FX` `320`, `.grant(.serial(...), denied: .answer([253]))`, `TooManyWatches` > 16, queue capped at 64 events). `IONotificationPortDestroy` cleans up on teardown.

*Catalog (`host/interfaces.json`) and App Sandbox entitlements.* `IOKit`: `IOServiceMatching`, `IOServiceGetMatchingServices`, `IOServiceAddMatchingNotification`, `IONotificationPortCreate`, `IONotificationPortDestroy`, `IONotificationPortSetDispatchQueue`, `IOIteratorNext`, `IORegistryEntryCreateCFProperty`, `IORegistryEntrySearchCFProperty`, `IOObjectRelease`. `libSystem`: `ioctl`, `tcgetattr`, `tcsetattr`, `tcflush`, `cfmakeraw`, `cfsetspeed`, `open`, `read`, `write`, `close` (man pages / POSIX). `libdispatch`/`libswiftDispatch`: read/write `DispatchSource` symbols if not already cataloged by `Cmd` (`apple-oss-distributions/libdispatch`, `swift-corelibs-libdispatch`). Under App Sandbox, `cli/Entitlements.roc` and `platform/Entitlements.roc` map `Grants.serial` (`"serial"` in `macos.json`'s `sandbox` list) to `com.apple.security.device.serial` (no `Info.plist` key is required for wired USB/serial ports). Bluetooth serial ports (`/dev/cu.*` backed by Bluetooth RFCOMM) additionally require `com.apple.security.device.bluetooth` under App Sandbox.

## Modelling

*Quint.* `models/serial_ports.qnt` (`module serial_ports_rules`, `const` bounds `PORTS`, `JOBS`, `MAX_CHANGES = 64`, `step = any { nondet ... }` without `lastAction`, `allInvariants`) models two ports, two jobs, and the page. State: device presence, descriptor (`closed`, `open`), owner (`none`, `page`, `job`), active call (`none`, `reading`, `writing`, `flushing`), job phase, port `zl_event`, in-flight pin count, and watch queue. Actions: `open`, `read`, `park`, `wake`, `resume`, `readReady`, `readTimedOut`, `write`, `close`, `sendToJob`, `answerToPage`, `dropHandle`, `stopJob`, `jobEnded`, `unplug`, `replug`, and `deliverChange`. Invariants:

- `close(fd)` runs once per open, whichever of `close!`, drop, job exit, or unplug arrives first, never while pinned by an in-flight call;
- single exclusive owner at all times (`moves` semantics);
- no I/O starts on a closed descriptor;
- parked jobs resume on stop, timeout, source `wake`, or `unplug`, with sticky `wake` never lost;
- ungranted ports are never listed, opened, or watched;
- watch events preserve order and stop on cancel.

Witnesses: `unplugWhileReadParkedTest`, `dropHandleWhileReadParkedTest`, `wakeBeforeParkTest`, `stopMidWriteTest`, `answerHandleWhileJobStoppedTest`, and `unplugReplugSamePathTest`. `host/tests/SerialPortsModelTests.swift` replays traces against the real port table over a PTY pair, restates all six witnesses, and runs a seeded walk.

Capture validation (`ROC_HOST_OBSERVE=lossless`):
1. Executors record `open`, `read`, `park`, `resume`, `readReady`, `readTimedOut`, `write`, `close`, `dropHandle`, and `sendToJob`. Port-table queue records `wake`. `@MainActor` records `answerToPage`, `stopJob`, `jobEnded`, `deliverChange`. Watch queue records `unplug`, `replug`, and unplug `wake`.
2. Split crossings: `wake` -> `resume`, and `unplug`/`replug` -> `deliverChange` (allowing I/O to observe `Disconnected` ahead of the notification); handle moves record via `models/handle_table.qnt`.
3. `restore` and `matches` are defined against the `const` bounds.
4. Captures come from `tests/apps/system` serial specs, the PTY `host/tests/` job test, and a threaded device-change test.

*roc-star.* `tests/star/devices/correctness.roc`: `OpenProps` round-trips; `read_timeout_ms` outside `1..600_000`, `baud == 0`, and `read! max` outside `1..1_048_576` reject before hosted calls; arbitrary bytes decode safely; `Grants.serial` rejects empty `Named`, relative paths, `..`, `/dev/tty.*`, and duplicates; `Port.chunks` ends cleanly on `Closed` and yields any other `Error` once as its final item; `Port.lines` is invariant to chunk boundaries, strips `\r\n` and `\n`, emits a trailing partial line on `Closed`, rejects invalid UTF-8 with `BadUtf8`, and caps unterminated lines at 1 MiB (`TooLarge`); `Port` round-trips through `HandleWire` (`encoder_for`/`parser_for`, `is_eq`), rejects mismatched kinds (`WrongKind`), and `to_inspect` omits raw handle tokens. `tests/star/devices/perf.roc` decodes `16..1_024` ports and splits `64 KiB..16 MiB` of 80-byte lines across chunks, each with `max_growth: Linear`.

## Tests

- Spec fixtures: `(device-fixture "tests/fixtures/echo.device")` (`serial /dev/cu.fixture` transcript) and `(device-change serial "/dev/cu.fixture" removed)` behind `Grants.serial` (`cli/Spec.roc`, `scripts/src/Spec.roc`, `host/driver/DeviceScript.swift`, `host/driver/Spec.swift`).
- `tests/apps/system` specs cover echo, parked read with `(expect-workers :waiting 1)`, timeout leaving port open, unplug mid-read, ungranted port (`NotGranted`), busy port (`Busy`), and `watch_ports` arrival.
- `host/tests/` PTY tests verify `DispatchSource` wakeup on real descriptors, safe suspended-source cancellation, pin across drop while parked, and stopped job unwind.
- `docs/releasing.adoc` includes a manual USB-serial loopback check.

## Documentation

- `docs/services.adoc` gains "Serial ports" (reference): `Grants.serial` (`AnyPort`, `Named`, `UsbDevices`), `com.apple.security.device.serial` under App Sandbox (plus `com.apple.security.device.bluetooth` for Bluetooth `/dev/cu.*` serial ports), defaults (`115200 8N1`, `1000 ms`), bounds (`1 MiB`, `32`/`256` ports, `1..600_000 ms`), `Port` methods (`read!`, `chunks`, `lines`, `write!`, `set_lines!`, `flush!`, `close!`, `to_inspect`, `is_eq`, and `HandleWire` move codecs), `LineError` and `Error` tags (`NotGranted` `253`, `WrongContext` `254`, `Disconnected`, `TimedOut`, `Busy`, `TooLarge`, `InvalidSettings`, `BadUtf8`), `tcflush` on close vs `flush!`, and DTR on open.
- `docs/connections.adoc` gains "Talk to a serial device" (how-to) quoting `tests/apps/system` and noting App Sandbox entitlements (`com.apple.security.device.serial`, plus `com.apple.security.device.bluetooth` for Bluetooth `/dev/cu.*` ports).
- `docs/architecture-media.adoc` gains "Devices" (explanation): IOKit discovery, callout paths, Dispatch sources + shared `ZlEvent` (`host/workers/ZlEvent.swift`) + `Synchronization.Mutex<State>` + `zl_event_wait`, pin/close barrier, and Mermaid state diagram. `docs/architecture-build.adoc`: `IOKit` + `termios` provenance.
- `docs/security.adoc`: `Grants.serial` enforcement at list, watch, and open, plus `com.apple.security.device.serial` (and `com.apple.security.device.bluetooth` for Bluetooth `/dev/cu.*` ports) under App Sandbox.
- `docs/specs.adoc`: `serial` fixture format and `device-change`.
- `docs/wire-numbers.adoc`: `SERVICE_FX` `320`, `roc_device_` prefix, `HandleKind` `85`. `docs/search-config.tsv`: `Serial.list_ports!`, `Serial.open!`, `Serial.watch_ports`. `docs/releasing.adoc`: loopback check.
- Release notes: "`Serial` lists, opens and exchanges bytes with the serial ports `Grants.serial` names, from a worker job."

## Examples

Ships with `tests/apps/system` (pure line-splitter has `expect`s covering split chunks, empty chunks, and partial lines).

## Decisions

- **Validate `DispatchSource` on PTYs and real USB-serial hardware, keeping a `poll` monitor fallback**: Test `EVFILT_READ` on PTYs in `host/tests/` and real adapters in the release check; if any macOS serial driver omits kqueue notifications, run one background `poll` monitor setting `zl_event_set` with no API change.
- **No wildcard patterns in `Grants.serial` `Named`**: Use `UsbDevices` for dynamic USB callout paths and keep `Named` exact `/dev/cu.*` paths.
- **Expose Bluetooth serial ports as `NotUsb`**: Allow `AnyPort` and `Named` to match Bluetooth `/dev/cu.*` services without special-casing them, documenting that Bluetooth `/dev/cu.*` ports additionally require `com.apple.security.device.bluetooth` under App Sandbox.
- **Map `Grants.serial` to `com.apple.security.device.serial` under App Sandbox**: Add the `serial` row to `cli/Entitlements.roc` and `platform/Entitlements.roc` so sandboxed apps receive the required serial-port entitlement.
- **Reuse shared `host/workers/ZlEvent.swift` and `Synchronization.Mutex<State>`**: Reuse the shared ARC-managed `ZlEvent` defined in `workers/06` and retain it in both the port resource and in-flight `DispatchSource`/unplug callbacks so `close()` never frees `zl_event` racing `zl_event_set`, and guard mutable state with `Synchronization.Mutex<State>` rather than raw inline `os_unfair_lock`.
- **Assign `HandleKind` `85` (`serial`)**: Reserve `85` in `docs/wire-numbers.adoc` beside `80..84`.

## Performance

- **What can grow:** Bytes a second, chunk and line length (up to 1 MiB), open ports and waiting reads. A quiet port must cost no CPU.
- **Record:** The serial specs of `tests/apps/system`, the roc-star suite `tests/star/devices/perf.roc` (line splitting, linear), and a scenario in `bench/app` that reads 64 KiB, 1 MiB and 16 MiB from a device fixture.
- **Expected cost:** A parked read wakes once for data, its timeout, unplug or stop. One read takes all that has arrived up to `max`. No page turns unless the task streams or answers. `flush!` sleeps for the time that the bytes left take at the port's speed, so it looks once or twice.
- **Look for:** A wake and an update for every few bytes at a low baud rate. The line splitter copying its pending bytes at each chunk. A Dispatch source or the fallback poll running with nobody reading.
- **Queries:** `workers`, `effects`, `turns`, `allocations` and `transitions` (`park`, `wake`, `read`).

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Serial.roc`, `platform/DeviceHost.roc`, `platform/DeviceWire.roc`, `platform/Grants.roc`, `platform/GrantHost.roc`, `cli/Entitlements.roc`, and `platform/Entitlements.roc` define `Serial` (including `LineError`, `Port.chunks`, `Port.lines`, `Port.to_inspect`, derived `is_eq : _`, and `HandleWire` `encoder_for`/`parser_for` for kind `85`), `Grants.serial`, App Sandbox mapping (`serial` -> `com.apple.security.device.serial`), pure bounds/path validation, `SERVICE_FX` `320`, `roc_device_` hosted symbols, and `HandleKind` `85` in `docs/wire-numbers.adoc`.
- [ ] `host/zig/src/devices.zig` and `host/effects/Serial.swift` enforce `Grants.serial` (`253`), `WrongContext` (`254`), `1 MiB` I/O caps, `32`/`256` handle caps, lifetime safety via the shared `host/workers/ZlEvent.swift` across `DispatchSource`/unplug callbacks, `Synchronization.Mutex<State>` (no raw inline `os_unfair_lock`), `DispatchSource` suspend/resume/cancel-barrier `fd` close with `tcflush`, unplug wakeups, regenerated `host/RocGlueCore.swift` / `host/RocGlueDevices.swift`, and `host/interfaces.json` catalog provenance.
- [ ] `models/serial_ports.qnt` passes `quint parse`, `quint typecheck`, `quint test` (all 6 witnesses), and `quint run --invariant=allInvariants --mbt`; `host/tests/SerialPortsModelTests.swift` (with PTY wakeup/cancel/pin tests) and `blueprint run check -- models` pass.
- [ ] `tests/star/devices/{correctness,perf}.roc` and `tests/apps/system` serial specs pass.
- [ ] `docs/services.adoc`, `docs/connections.adoc`, `docs/architecture-media.adoc`, `docs/architecture-build.adoc`, `docs/security.adoc`, `docs/specs.adoc`, `docs/wire-numbers.adoc`, `docs/releasing.adoc`, and `docs/search-config.tsv` are updated and pass `blueprint run check` and `blueprint run docs`.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `platform/Serial.roc`, `platform/DeviceWire.roc`, `platform/Grants.roc` (`serial`), `host/src/effects/devices/`, `docs/security.adoc`, `docs/architecture.adoc`, `examples/device-configurator` in `roc-native-windows`.
- https://developer.apple.com/library/archive/documentation/DeviceDrivers/Conceptual/WorkingWSerial/WWSerial_SerialDevs/SerialDevices.html
- https://developer.apple.com/documentation/iokit/1514494-ioservicematching
- https://developer.apple.com/documentation/iokit/1514362-ioserviceaddmatchingnotification
- https://developer.apple.com/documentation/iokit/1514537-ioregistryentrysearchcfproperty
- https://developer.apple.com/documentation/iokit/kiocalloutdevicekey
- `man 4 termios`, `man 3 tcsetattr`, `man 3 cfsetspeed`, `man 3 dispatch_source_create`.
