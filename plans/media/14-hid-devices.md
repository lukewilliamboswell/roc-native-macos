---
title: Exchange HID reports with a device from a worker job
area: media
kind: feature
size: L
depends_on: [Open serial ports from a worker job, "Take roc-signals engine 0.10.0 and own the platform's services", Let a worker job wait without holding a pool slot, "Give a job's handles kinds, caps and a close when the job ends", Move a handle between the page and a job, "Split Workers.swift so a hosted effect family is one file", Add Grants and refuse services an app did not declare, Check host state machines with Quint models in the gate, Validate logs of real host runs against the Quint models, Check pure Roc with roc-star correctness and performance suites, "Count the work of each request in the capture"]
needs_roc_signals_release: no
touches: [platform/Hid.roc, platform/DeviceHost.roc, platform/DeviceWire.roc, platform/Grants.roc, platform/GrantHost.roc, platform/Entitlements.roc, platform/main.roc, cli/Entitlements.roc, glue/SwiftGlue.roc, host/RocGlue.swift, host/roc_swift_abi.h, host/effects/Hid.swift (new), host/zig/src/devices.zig, host/effects/Devices.swift, host/driver/DeviceScript.swift, host/app/Grants.swift, host/core/GrantTable.swift, host/workers/, host/driver/Spec.swift, host/interfaces.json, host/tests/HidReportsModelTests.swift (new), models/hid_reports.qnt, tests/star/devices/, cli/Spec.roc, scripts/src/Spec.roc, docs/services.adoc, docs/connections.adoc, docs/architecture-media.adoc, docs/architecture-build.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/releasing.adoc, docs/security.adoc, docs/search-config.tsv, docs/releases/, tests/apps/system]
---

An app can drive a device that speaks HID reports, such as a macro pad or a status light. It lists the devices its grant names, opens one, and reads and writes reports from a worker job. Today the host has no HID support and links no IOKit (`host/interfaces.json`). Windows has `Hid`, scoped by `Grants.hid` filters.

## Proposed API

```roc
Hid := [].{

	## `Disconnected` closes the device; `TimedOut` leaves it open.
	## `NotPermitted`: macOS or policy refuses opening the device (such as
	## a keyboard or mouse). `Busy`: another program holds exclusive access.
	## `TooLarge`: empty report or longer than the device declares.
	Error : [Closed, Disconnected, TimedOut, NotPermitted, Busy, TooLarge, Unavailable, NotGranted, WrongContext]

	## A device the grant matches. `id` is its I/O Registry entry ID,
	## valid until unplugged; `serial_number` survives across launches.
	DeviceDescriptor : {
		id : U64,
		vendor_id : U16,
		product_id : U16,
		usage_page : U16,
		usage : U16,
		product_name : [UnknownProductName, ProductName(Str)],
		manufacturer : [UnknownManufacturer, Manufacturer(Str)],
		serial_number : [NoSerialNumber, SerialNumber(Str)],
	}

	## An open device, held by one job or the page at a time: sending it
	## moves it. The last copy to go closes it.
	##
	## Every report starts with its report ID, 0 when the device doesn't
	## number its reports.
	Device :: { ... }.{

		## Next input report, waiting up to 1,000 ms.
		read_report! : Device => Try(List(U8), Error)

		## Read input reports lazily until the device closes. Any other
		## error (such as `TimedOut` or `Disconnected`) is the last item.
		reports : Device -> Stream(Try(List(U8), Error))

		## Send one non-empty output report (first byte is report ID).
		write_report! : Device, List(U8) => Try({}, Error)

		## Read the feature report with this ID.
		read_feature_report! : Device, U8 => Try(List(U8), Error)

		## Write one non-empty feature report (first byte is report ID).
		write_feature_report! : Device, List(U8) => Try({}, Error)

		close! : Device => Try({}, Error)

		is_eq : _
		to_inspect : Device -> Str

		## How a `Device` is written to and read from a job's request or answer
		## (`HandleWire`, handle kind 82).
		encoder_for : encoding -> (Device, state -> Try(state, err))
		parser_for : encoding -> (state -> Try({ value : Device, rest : state }, err))
	}

	## In a job: the devices the grant matches.
	list_devices! : () => Try(List(DeviceDescriptor), Error)

	## In a job: open a device from the list.
	open! : { id : U64 } => Try(Device, Error)

	## On the page: each matching device that arrives, and the `id` of each
	## that leaves.
	watch_devices : () -> Engine.Ask([Arrived(DeviceDescriptor), Removed(U64)], [NotGranted, Unavailable])
}

## platform/Grants.roc
HidFilter : { vendor_id : U16, product_id : [AnyProduct, Product(U16)], usage_page : [AnyPage, Page(U16)] }

## Let jobs open HID devices a filter matches (1..16 filters, no duplicates).
hid : { filters : List(HidFilter) } -> Grant
```

```roc
light : Worker.Task({ id : U64, on : [Lit, Dark] }, {}, Hid.Error)
light = Worker.task({
	name: "example.org/devices/light",
	run!: |{ id, on }| {
		device = Hid.open!({ id })?
		device.write_report!([0, if (on == Lit) 1 else 0])
	},
})
```

This matches Windows (`platform/Hid.roc` in `roc-native-windows`) with macOS adjustments: `id : U64` (`IORegistryEntryGetRegistryEntryID`) replaces device paths, `Arrived` carries `DeviceDescriptor`, `serial_number` is included, `NotPermitted` covers blocked keyboards/mice, and `TooLarge` covers empty (`[]`) or oversized reports (`IOHIDDeviceSetReport` accepts variable sizes up to the device's declared maximum). `reports` is an additive pure-Roc `Stream.custom` view over `read_report!` (stopping cleanly on `Closed` and yielding any other `Error` as its final item), `to_inspect` returns an opaque summary (such as `"Hid.Device"`) without exposing raw handle tokens, and `is_eq`, `encoder_for`, and `parser_for` wire `Device` through `platform/HandleWire.roc` (`HandleKind.hid = 82`, `Sending.moves`). `Grants.hid` validates `1...16` unique filters in `GrantHost` (`ListedTwice` / `TooManyFilters` / empty filter refusal).

## Host work

*The manager and thread.* One `IOHIDManager` created on first list, open, or watch with `IOHIDManagerSetDeviceMatchingMultiple` matching the `Grants.hid` filters, scheduled on one dedicated host thread's `CFRunLoop` (`IOHIDManagerScheduleWithRunLoop`, `IOHIDDeviceScheduleWithRunLoop`) so callbacks never land on `@MainActor` or executors. On `Host.teardown`, wake and stop the run loop cleanly (`CFRunLoopPerformBlock` / `CFRunLoopStop`) after unscheduling devices and manager.

*Reading and bounded ring.* Each open device (`HandleKind.hid = 82`, `moves` sharing, cap `32` per job and `256` per app) uses an ARC-managed `ZlEvent` (shared from `media/13`) and a preallocated 64-entry input report ring guarded by `Synchronization.Mutex<State>` instead of raw inline `os_unfair_lock` (held only for microseconds to push/pop one bounded byte slice, never held across `zl_event_wait`). `IOHIDDeviceRegisterInputReportCallback` caps each copied report at `min(maxInputReportSize, 65_536)` (ignoring zero-length reports), prepends report ID `0` if unnumbered, pushes into the ring (dropping oldest when full), and calls `zl_event_set(event)`. `read_report!` in `host/zig/src/devices.zig` pins the slot, checks the ring via `host/effects/Hid.swift` (which returns at once), and if empty parks on `zl_event_wait(event, remainingMs)` up to `1,000 ms`, returning `WrongContext` (`254`) off a task job or unwinding on stop (`_longjmp`). `IOHIDDeviceGetReport` is used only for feature reports.

*Writing, feature reports, and safe teardown.* Because `IOHIDDeviceSetReport` and `IOHIDDeviceGetReport` block synchronously in IOKit, each open device owns a serial `DispatchQueue`. Validate non-empty payloads (`>= 1` byte) and `<= min(declaredMax, 65_536)` (`TooLarge` otherwise, stripping leading `0` for unnumbered devices). The Zig call pins the slot, posts the transfer tagged with a per-call generation ID onto the device's serial queue, and parks on `zl_event_wait(event, 1000)`. On completion, the queue stores the result if the generation still matches and calls `zl_event_set(event)`. On `1,000 ms` timeout, Zig clears the pending slot and returns `TimedOut` (leaving the device open); a late completion sees the cleared generation, discards its result, and releases its retained reference before `IOHIDDeviceClose` can run. To prevent use-after-free races on `IOHIDDeviceRegisterInputReportCallback`'s `reportBuf` and context pointer, `HidDevice.close()` dispatches onto the HID `CFRunLoop` thread via `CFRunLoopPerformBlock` + `CFRunLoopWakeUp` to unregister the callback (`nil`), unschedule the device from the run loop (`IOHIDDeviceUnscheduleFromRunLoop`), wait for any serial-queue `SetReport`/`GetReport` work to complete, call `IOHIDDeviceClose`, and **only then** free `reportBuf` and balance the retained `Unmanaged` context reference.

*Arrival, removal, and keyboards/mice.* Manager callbacks hop to `@MainActor` for `watch_devices` (`SERVICE_FX` `321`, `.grant(.hid(...), denied: .answer([253]))`, `TooManyWatches` > 16, queue cap 64). Removal marks any open device disconnected and calls `zl_event_set(event)` so parked calls return `Disconnected`. Inspect every usage pair in `kIOHIDDeviceUsagePairsKey` (not just the primary usage page/usage) so both standalone and composite USB HID devices exposing any Generic Desktop (`0x01`) pointer/mouse (`0x01`, `0x02`) or keyboard/keypad (`0x06`, `0x07`) usage pair are excluded from listings/watches and refused with `NotPermitted` on `open!` before `IOHIDDeviceOpen` (and `IOHIDRequestAccess` is never called), preventing keylogging regardless of Input Monitoring status. For permitted composite HID devices where macOS still gates `IOHIDDeviceOpen` behind TCC Input Monitoring (`kTCCServiceListenEvent`), `kIOReturnNotPermitted` maps to `NotPermitted` and the manual directs authors and users to System Settings -> Privacy & Security -> Input Monitoring.

*Catalog (`host/interfaces.json`) and App Sandbox entitlements.* `IOKit` adds `IOHIDManagerCreate`, `IOHIDManagerSetDeviceMatchingMultiple`, `IOHIDManagerScheduleWithRunLoop`, `IOHIDManagerUnscheduleFromRunLoop`, `IOHIDManagerOpen`, `IOHIDManagerClose`, `IOHIDManagerCopyDevices`, `IOHIDManagerRegisterDeviceMatchingCallback`, `IOHIDManagerRegisterDeviceRemovalCallback`, `IOHIDDeviceOpen`, `IOHIDDeviceClose`, `IOHIDDeviceScheduleWithRunLoop`, `IOHIDDeviceUnscheduleFromRunLoop`, `IOHIDDeviceGetProperty`, `IOHIDDeviceRegisterInputReportCallback`, `IOHIDDeviceSetReport`, `IOHIDDeviceGetReport`, and `IORegistryEntryGetRegistryEntryID`. `CoreFoundation` joins if needed for `CFRunLoopGetCurrent`, `CFRunLoopRun`, `CFRunLoopStop`, `CFRunLoopPerformBlock`, `CFRunLoopWakeUp`, and `kCFRunLoopDefaultMode`. Every symbol cites developer.apple.com documentation. Under App Sandbox, `cli/Entitlements.roc` and `platform/Entitlements.roc` map `Grants.hid` (`"hid"` in `macos.json`'s `sandbox` list) to `com.apple.security.device.usb` (no `Info.plist` key is required).

## Modelling

*Quint.* `models/hid_reports.qnt` (`module hid_reports_rules`, `const` bounds including `RING_CAP = 64`, `step = any { nondet ... }` without `lastAction`, `allInvariants`) models one device across its device thread, serial transfer queue, and job executors. State: device (`absent`, `present`, `removed`), handle (`closed`, `open`, `closing`), ring contents + drop count, `zl_event`, reader (`idle`, `parked`, `resumed`), transfer (`none`, `queued`, `done`), and job (`running`, `stopping`, `ended`). Actions: `deviceArrived`, `deviceRemoved`, `open`, `inputReport`, `park`, `resume`, `readReport`, `readTimedOut`, `setReport`, `reportSent`, `close`, `stopJob`, and `jobEnded`. Invariants:

- reports leave the ring in FIFO order, read at most once;
- ring length never exceeds `64`, dropping oldest when full;
- parked reader wakes on `inputReport`, `deviceRemoved`, `reportSent`, or stop, with sticky `zl_event` never lost;
- a pinned device with an in-flight transfer never runs `IOHIDDeviceClose` until the transfer finishes;
- a timed-out transfer's late result reaches nobody;
- `IOHIDDeviceClose` runs once per open, after the input callback is unregistered (`nil`) and unscheduled on the HID `CFRunLoop` and any serial-queue transfer completes, and `reportBuf` + `Unmanaged` context release only afterward so no input callback writes to a closed device's ring or freed buffer.

Witnesses: `removalWhileReaderParkedTest`, `reportBetweenLookAndParkTest`, `stopRacingInputReportTest`, `transferFinishesAfterTimeoutTest`, and `sixtyFifthReportDropsOldestTest`. `host/tests/HidReportsModelTests.swift` replays traces against the real ring and handle, restates all five witnesses, and runs a seeded walk.

Capture validation (`ROC_HOST_OBSERVE=lossless`):
1. Device thread records `deviceArrived`, `deviceRemoved`, `inputReport`. Serial transfer queue records `reportSent`. Executors record `open`, `park`, `resume`, `readReport`, `readTimedOut`, `setReport`, `close`. `@MainActor` records `stopJob`, `jobEnded`.
2. Split crossings: `inputReport` (device thread) -> `readReport` (executor), and event wake -> `resume`, recorded inside the ring lock so ring order matches the trace.
3. `restore` and `matches` are defined against `RING_CAP = 64`.
4. Captures come from `tests/apps/system` HID specs and a threaded `host/tests/` test feeding reports while a job reads and stops.

*roc-star.* `tests/star/devices/correctness.roc`: arbitrary bytes decode as descriptor list or `Err` cleanly; descriptors round-trip; error bytes map cleanly (`253 -> NotGranted`, `254 -> WrongContext`, unknown -> `Unavailable`); empty or `> 16` or duplicate `HidFilter` lists fail `Grants.check`; empty writes (`[]`) fail before hosted calls; `Device.reports` ends cleanly on `Closed` and yields any other `Error` once as its final item; `Device` round-trips through `HandleWire` (`encoder_for`/`parser_for`, `is_eq`), rejects mismatched kinds (`WrongKind`), and `to_inspect` omits raw handle tokens. `tests/star/devices/perf.roc` decodes `16..1_024` descriptors with `max_growth: Linear`.

## Tests

- Spec fixtures in `tests/apps/system`: `hid NAME VENDOR PRODUCT PAGE USAGE` transcripts (`read`, `write`, `get`, `set`, `timeout`, `disconnect`) and `(device-change hid "NAME" removed)` behind `Grants.hid`. Specs cover report read, parked read (`(expect-workers :waiting 1)`), feature report round-trip, timeout leaving open, unplug mid-read, ungranted device (`NotGranted`), and keyboard usage (`NotPermitted`).
- Release check by hand on a physical USB HID device in `docs/releasing.adoc`.

## Documentation

- `docs/services.adoc` gains "HID devices" (reference): `Grants.hid` filters (`1..16`), `com.apple.security.device.usb` under App Sandbox, `Device` methods (`read_report!`, `reports`, `write_report!`, `read_feature_report!`, `write_feature_report!`, `close!`, `to_inspect`, `is_eq`, and `HandleWire` move codecs), report ID byte rule, `1,000 ms` read, 64-report ring, `32`/`256` handle caps, errors (`NotGranted` `253`, `WrongContext` `254`, `NotPermitted`), `kIOHIDDeviceUsagePairsKey` keyboard/mouse exclusion across composite devices, and macOS TCC Input Monitoring (`kTCCServiceListenEvent`) / System Settings guidance for composite HID devices.
- `docs/connections.adoc` gains "Exchange reports with a HID device" (how-to) quoting `tests/apps/system`, covering `com.apple.security.device.usb` under App Sandbox and TCC Input Monitoring (`kTCCServiceListenEvent`) System Settings guidance for composite HID devices.
- `docs/architecture-media.adoc`, "Devices" (explanation): `CFRunLoop` thread, `Synchronization.Mutex<State>`-guarded bounded ring, serial output/feature queue, `CFRunLoopPerformBlock` + `CFRunLoopWakeUp` teardown order (`nil` callback -> unschedule -> drain serial queue -> `IOHIDDeviceClose` -> free `reportBuf` and balance `Unmanaged`), pin, and Mermaid sequence diagram. `docs/architecture-build.adoc`: `IOKit` HID + `CoreFoundation` symbols.
- `docs/security.adoc`: `Grants.hid` filter enforcement, `com.apple.security.device.usb` under App Sandbox, and `kIOHIDDeviceUsagePairsKey` composite keyboard/mouse protection.
- `docs/specs.adoc`: `hid` fixture format and `device-change`.
- `docs/wire-numbers.adoc`: `SERVICE_FX` `321` and `HandleKind` `82`. `docs/search-config.tsv`: `Hid.list_devices!`, `Hid.open!`, `Hid.watch_devices`. `docs/releasing.adoc`: manual hardware check.
- Release notes: "`Hid` exchanges input, output and feature reports with the devices `Grants.hid` names, from a worker job."

## Examples

Ships with the HID pane in `tests/apps/system` (pure hex parser/formatter has `expect`s covering round-trips and bad-column errors).

## Decisions

- **Exclude keyboards, keypads, and mice across all `kIOHIDDeviceUsagePairsKey` entries**: Inspect every usage pair in `kIOHIDDeviceUsagePairsKey` (not just the primary usage page/usage) to filter out and refuse Generic Desktop (`0x01`) usages `0x01`, `0x02`, `0x06`, `0x07` with `NotPermitted` before `IOHIDDeviceOpen`, closing the composite-device bypass regardless of Input Monitoring status, and document TCC Input Monitoring (`kTCCServiceListenEvent`) System Settings guidance for permitted composite HID devices.
- **Map `Grants.hid` to `com.apple.security.device.usb` under App Sandbox**: Add the `hid` row to `cli/Entitlements.roc` and `platform/Entitlements.roc` so sandboxed apps receive the USB hardware entitlement.
- **Tear down input callbacks on the HID `CFRunLoop` thread and guard state with `Synchronization.Mutex<State>`**: Dispatch `HidDevice.close()` via `CFRunLoopPerformBlock` + `CFRunLoopWakeUp` to unregister (`nil`) and unschedule, wait for serial-queue `SetReport`/`GetReport` completion, call `IOHIDDeviceClose`, and only then free `reportBuf` and balance `Unmanaged`, eliminating input-callback UAF races; use `Synchronization.Mutex<State>` instead of raw inline `os_unfair_lock`.
- **Use IOKit `IOHIDManager` instead of `CoreHID`**: Swift-only `CoreHID` lacks open-source symbol declarations admissible under `host/PROVENANCE.md`, whereas IOKit exposes documented C symbols.
- **Open devices shared without `kIOHIDOptionsTypeSeizeDevice`**: Avoid seizing HID devices away from other processes.

## Performance

- **What can grow:** Reports a second, report size, open devices and waiting readers. A device nobody reads must not grow memory or wake a job.
- **Record:** The HID specs of `tests/apps/system`, the roc-star suite `tests/star/devices/perf.roc`, and a scenario in `bench/app` that reads 100, 1,000 and 10,000 reports from a fixture.
- **Expected cost:** At most one wake for each report and one list for each read. The ring is allocated once and holds 64. No page turns unless the task streams or answers. The run loop thread sleeps while nothing arrives.
- **Look for:** An allocation in the input callback for each report. A turn for each report when the page only needs the newest, such as the position of a knob. A worker job reports a count to the page and has no such form for another value, so this plan decides it. The way for it exists: a report can carry a payload, and the engine's `EngineHost.with_updates` gives a site such a frame. Make it a function of its own beside `Worker.report_progress!`, and no setting of a stream. A reading job that wakes each second on timeout for a silent device, longer than the app needs.
- **Queries:** `workers`, `effects`, `turns`, `allocations` and `transitions` (`inputReport`, `park`, `resume`). `request_work` of the job that reads gains `hid-report` and `hid-report-drop`, the reports read and those that a full ring replaced since the last read.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Hid.roc`, `platform/DeviceHost.roc`, `platform/DeviceWire.roc`, `platform/Grants.roc`, `platform/GrantHost.roc`, `cli/Entitlements.roc`, and `platform/Entitlements.roc` define `Hid` (including `Device.reports`, `Device.to_inspect`, derived `is_eq : _`, and `HandleWire` `encoder_for`/`parser_for` for kind `82`), `Grants.hid` (`1..16` unique `HidFilter`s), App Sandbox mapping (`hid` -> `com.apple.security.device.usb`), pure bounds validation, `SERVICE_FX` `321`, and `HandleKind` `82` in `docs/wire-numbers.adoc`.
- [ ] `host/zig/src/devices.zig` and `host/effects/Hid.swift` run `IOHIDManager` on a dedicated `CFRunLoop` thread (with clean teardown), guard the 64-report ring with `Synchronization.Mutex<State>` (no raw inline `os_unfair_lock`, never held across `zl_event_wait`), execute blocking `SetReport`/`GetReport` on per-device serial queues with `1,000 ms` generation-guarded timeout, tear down via `CFRunLoopPerformBlock` + `CFRunLoopWakeUp` (unregister `nil`, unschedule, drain serial queue, `IOHIDDeviceClose`, then free `reportBuf` and balance `Unmanaged`), inspect `kIOHIDDeviceUsagePairsKey` to block keyboards/mice across composite devices with `NotPermitted`, enforce `Grants.hid` (`253`) and `WrongContext` (`254`), and catalog all `IOKit`/`CoreFoundation` symbols in `host/interfaces.json`.
- [ ] `models/hid_reports.qnt` passes `quint parse`, `quint typecheck`, `quint test` (all 5 witnesses), and `quint run --invariant=allInvariants --mbt`; `host/tests/HidReportsModelTests.swift` and `blueprint run check -- models` pass.
- [ ] `tests/star/devices/{correctness,perf}.roc` and `tests/apps/system` HID specs pass.
- [ ] A spec sends 65 reports to a device nobody reads, and its next reader's job has `hid-report-drop = 1` in the capture.
- [ ] `docs/services.adoc`, `docs/connections.adoc`, `docs/architecture-media.adoc`, `docs/architecture-build.adoc`, `docs/security.adoc`, `docs/specs.adoc`, `docs/wire-numbers.adoc`, `docs/releasing.adoc`, and `docs/search-config.tsv` are updated and pass `blueprint run check` and `blueprint run docs`.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `platform/Hid.roc`, `platform/DeviceWire.roc`, `platform/Grants.roc` (`hid`, `HidFilter`), `host/src/effects/devices/`, `host/src/effects/devices/native.rs:411`, `docs/security.adoc`, `docs/spec-runner.adoc`, `examples/device-configurator` in `roc-native-windows`.
- https://developer.apple.com/documentation/iokit/iohidmanager_h
- https://developer.apple.com/documentation/iokit/1588670-iohiddeviceopen
- https://developer.apple.com/documentation/iokit/1588659-iohiddevicegetreport
- https://developer.apple.com/documentation/iokit/1588666-iohiddeviceregisterinputreportca
- https://developer.apple.com/videos/play/wwdc2019/701/ (Input Monitoring)
