---
title: Exchange HID reports with a device from a worker job
area: media
kind: feature
size: L
depends_on: [Open serial ports from a worker job, "Take roc-signals engine 0.10.0 and own the platform's services", Let a worker job wait without holding a pool slot, "Give a job's handles kinds, caps and a close when the job ends", Send a process or connection between the page and a job, Add Grants and refuse services an app did not declare, Check host state machines with Quint models in the gate, Validate logs of real host runs against the Quint models, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/Hid.roc, platform/DeviceHost.roc, platform/DeviceWire.roc, platform/Grants.roc, platform/GrantHost.roc, platform/main.roc, glue/SwiftGlue.roc, host/RocGlue.swift, host/roc_swift_abi.h, host/Hid.swift, host/zig/src/devices.zig, host/Devices.swift, host/DeviceScript.swift, host/Grants.swift, host/interfaces.json, host/tests/, models/hid_reports.qnt, tests/star/devices/, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/connections.adoc, docs/architecture-media.adoc, docs/architecture-build.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/releasing.adoc, docs/security.adoc, tests/apps/system]
---

An app can drive a device that speaks HID reports, such as a macro pad or a status light. It lists the devices its grant names, opens one, and reads and writes reports from a worker job. Today the host has no device access of any kind and links no IOKit (`host/interfaces.json`). Windows has `Hid`, scoped by `Grants.hid` filters.

## Proposed API

```roc
Hid := [].{

	## `Disconnected` closes the device; `TimedOut` leaves it open.
	## `NotPermitted`: macOS won't let this app open the device (a
	## keyboard or a mouse, see below). `Busy`: another program has seized
	## it. `TooLarge`: a report longer than the device declares.
	Error : [Closed, Disconnected, TimedOut, NotPermitted, Busy, TooLarge, Unavailable, NotGranted, WrongContext]

	## A device the grant matches. `id` is its I/O Registry entry ID,
	## which lasts until the device is unplugged; `serial_number` is what
	## to remember it by across launches.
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

		## The next input report, waiting up to one second.
		read_report! : Device => Try(List(U8), Error)

		## One output report.
		write_report! : Device, List(U8) => Try({}, Error)

		## The feature report with this ID.
		read_feature_report! : Device, U8 => Try(List(U8), Error)

		## One feature report.
		write_feature_report! : Device, List(U8) => Try({}, Error)

		close! : Device => Try({}, Error)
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

## Let jobs open the HID devices a filter matches. List at most 16.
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

This is Windows' module (`platform/Hid.roc` there) with these changes:

- A device is named by `id`, a number, where Windows has a device path. macOS has no stable path for a HID device, and the registry entry ID is what `IOHIDManager` matches arrivals and removals by.
- `Arrived` carries the whole descriptor, so the page can show a device without starting a job to list them.
- The descriptor gains `serial_number`, the one identifier that survives a replug.
- `WrongReportSize` is gone: `IOHIDDeviceSetReport` takes any length up to the device's declared maximum, so only `TooLarge` remains. `NotPermitted` is new.

The grant is Windows' unchanged (`platform/Grants.roc`, `hid` and `HidFilter` there). It maps onto `IOHIDManager`'s matching dictionaries field for field. This issue adds it to `Grants`, which "Add Grants and refuse services an app did not declare" introduces with HTTP alone.

## Host work

*The manager.* One `IOHIDManager`, made when the app first lists or watches, with `IOHIDManagerSetDeviceMatchingMultiple` built from the grant's filters, so the manager itself only ever sees granted devices. It and every open device are scheduled on the run loop of one host thread made for the purpose (`IOHIDManagerScheduleWithRunLoop`, `IOHIDDeviceScheduleWithRunLoop`), so no callback lands on the main thread or an executor.

*Reading.* Each open device has one event of the worker runtime. `IOHIDDeviceRegisterInputReportCallback` delivers each input report on the device thread, which copies it into that device's ring of 64 reports and sets the event; when the ring is full the oldest is dropped. `read_report!` is a Zig function in `host/zig/src/devices.zig`, as every hosted function that parks is ("Let a worker job wait without holding a pool slot"). It pins the device's slot in the job's handle table and asks a Swift function in `host/Hid.swift` for a queued report, which returns at once. With none queued it parks with `zl_event_wait(event, 1000)`, and after a wake it looks again and waits for what is left of its second. A parked job holds no executor and may resume on another executor thread. The event is sticky, so a report that arrives between the look and the park ends the wait. A stop makes the wait return 1, and the read unwinds to the job's guard and never returns to Roc. Apple documents `IOHIDDeviceGetReport` as unreliable for input reports, so it is used for feature reports only.

*Writing and features.* `IOHIDDeviceSetReport` and `IOHIDDeviceGetReport` are synchronous and take as long as the device does. Run on an executor they would hold it, and neither a stop nor the end of a slice reaches a thread blocked in IOKit. So each open device has a serial queue for them. The hosted function pins the device's slot, posts the call to that queue and parks at the device's event for up to 1,000 ms, the time Windows gives every HID transfer (`host/src/effects/devices/native.rs:411` there). The queue stores the result and sets the event. A wait that runs out answers `TimedOut` and leaves the device open, and the result that arrives late is discarded. The pin keeps the device open until the queued call has returned, whatever has happened to its job by then. The host adds or strips the leading 0 for a device without numbered reports, so Roc always sees the ID first, as on Windows.

*Arrival and removal.* The manager's matching and removal callbacks hop to the main thread and feed `watch_devices`, a service request (kind 321, Windows' number for it) answered in non-final frames, up to 64 waiting. A removal marks the open device and sets its event: a parked call wakes and answers `Disconnected`, and later ones answer the same.

*Keyboards and mice.* Since macOS 10.15, opening a keyboard, keypad, mouse or trackpad to read its reports needs the user's Input Monitoring consent, and without it `IOHIDDeviceOpen` fails. The host never asks for that consent (`IOHIDRequestAccess`), so such a device answers `NotPermitted`. A grant alone therefore can't turn a Roc app into a keystroke logger.

*Handles.* An open device is a host resource of its own kind, one that moves when sent, with the caps below. It is closed when Roc drops it or the job holding it ends, and it travels in a job's answer and the next job's input as a serial port does.

*Limits.* A report is at most the device's declared size (`kIOHIDMaxInputReportSizeKey` and its output and feature twins). Thirty-two open devices a job and 256 an app, as Windows.

*The catalog.* IOKit, which the serial issue adds, gains the `IOHIDManager` and `IOHIDDevice` functions named above, with `IOHIDManagerCreate`, `IOHIDManagerOpen`, `IOHIDManagerCopyDevices`, `IOHIDManagerRegisterDeviceMatchingCallback`, `IOHIDManagerRegisterDeviceRemovalCallback`, `IOHIDDeviceOpen`, `IOHIDDeviceClose`, `IOHIDDeviceGetProperty` and `IORegistryEntryGetRegistryEntryID`. CoreFoundation is a new library if it isn't there by then, for the run loop mode constant and any CF call the audit names.

*The bundle.* Nothing: no entitlement and no `Info.plist` key outside the sandbox.

## Modelling

*Quint.* `models/hid_reports.qnt` models one device across its three threads. Its state is the device (absent, present, removed), the handle (closed, open, closing), the ring's contents and dropped count, the device's event (clear, set), the reader (idle, parked, resumed), the transfer on the device's queue (none, queued, done) and the job (running, stopping, ended). The actions carry the host's names: `deviceArrived`, `deviceRemoved`, `open`, `inputReport` (the device thread), `park`, `resume`, `readReport`, `readTimedOut`, `setReport`, `reportSent`, `close`, `stopJob` and `jobEnded`. A wait has the steps `models/worker_pool.qnt` gives one. `park` is the reader with nothing to take. The wakes are `inputReport`, `deviceRemoved` and `reportSent`, each of which sets the event. `resume` is the job running again, with the cause the wait returned. The invariants:

- a report is read at most once, and reports leave the ring in the order they arrived;
- the ring never holds more than 64, and a full ring drops the oldest;
- a reader that is parked when the device is removed or the job is stopped resumes, and an event set before the `park` is not lost: the wait that follows ends at once;
- a device with a call in flight is pinned: a drop or a stop during the call closes nothing until the call, and any transfer it queued, has ended;
- a transfer's result reaches the call that queued it or nobody;
- `IOHIDDeviceClose` is called exactly once for each open, whichever of `close`, the job's end or a removal comes first;
- no report callback touches a ring after its device is closed.

Witness runs to keep: a removal while a reader is parked, a report that arrives between the reader's look and its `park`, a stop racing an arriving report, a transfer that finishes after its call timed out, and 65 reports with no reader. `host/tests/HidReportsModelTests.swift` replays the traces the model generates against the real ring and handle with a fixture device, restates each witness as a case of the same name, and runs a seeded walk.

A device has a thread and a queue of its own beside its job, so the model is also validated from real runs, each device as one instance:

1. The device thread records `deviceArrived`, `deviceRemoved` and `inputReport`. The device's queue records `reportSent`. The executor running the job records `open`, `park`, `resume`, `readReport`, `readTimedOut`, `setReport` and `close`, inside the job's guarded call. A `park` and its `resume` may come from two executors, and the sequence number orders them. The main thread records `stopJob` and `jobEnded`. The arguments are the count of reports in the ring, the count dropped and a report's length.
2. Two crossings are split. The ring's is `inputReport`, its posted half on the device thread, and `readReport`, its delivered half on the executor. A wake's is the action that sets the event, where it is set, and `resume`, where the job runs again, as in the worker pool's model. Each is recorded inside the ring's lock, so the capture has them in the order the ring saw them. The device thread is one the host makes and may wait under `lossless`; a report is then late.
3. The rules take the ring's 64 reports as a constant, and the model defines `restore` and `matches`.
4. Captures come from the HID specs of the system fixture app, `tests/apps/system`, where the job runs on the real executors and a transcript stands in for the device and sets its event where the callback would, and from a threaded case in `host/tests/` that feeds reports from a second thread while a job reads and is stopped. A real device's thread is covered by the release check by hand.

*roc-star.* `tests/star/devices/correctness.roc`, which the serial issue adds, gains targets for `Hid`: any bytes decode as a descriptor list or an error and never crash; a list the suite encodes itself decodes to the same descriptors; every error byte maps to one tag and an unknown byte to `Unavailable`; a filter list over 16 or with a repeated filter fails `Grants.check`. `tests/star/devices/perf.roc` gains a workload that decodes 16 to 1,024 descriptors with `max_growth: Linear`.

## Tests

A spec uses the device fixtures the serial issue adds, with a first line `hid NAME VENDOR PRODUCT PAGE USAGE` in hexadecimal and `read`, `write`, `get`, `set`, `timeout` and `disconnect` lines, as Windows' fixtures have them (`docs/spec-runner.adoc`, "Simulate connections and processes" there). `(device-change hid "NAME" removed)` unplugs one. The fixture sits behind the grant check, so a spec can't grant what the app didn't, and no IOKit call is made.

The specs cover a report read, a read that parks while `(expect-workers :waiting 1)` holds and a second job computes, a feature report round trip, a read that times out and leaves the device open, an unplug mid-read, a device outside the grant's filters, and a fixture marked as a keyboard answering `NotPermitted`. They are specs of the system fixture app, `tests/apps/system`, which gains a HID pane beside the serial screen.

A release check by hand, on one real device, joins `docs/releasing.adoc`, since no CI machine has a HID device to open.

## Documentation

- `docs/ui.adoc` gains "HID devices" after "Serial ports" (reference): the grant and its filters, the report-ID rule, the one-second read, the 64-report ring and what is dropped, the limits, each error, and that keyboards and mice can't be opened.
- `docs/connections.adoc` gains "Exchange reports with a HID device" (how-to): declare the filters, open the device in a task, read input reports and write a feature report. Its code is the HID pane of `tests/apps/system`, which the gate runs, and it links to the reference.
- `docs/architecture-media.adoc`, "Devices" (explanation): the device thread, the ring, the event and what sets it, the queue for outgoing reports, and the handle's life and its pin, with a Mermaid sequence diagram of one report from the device thread through the ring to the job. `docs/architecture-build.adoc`, "Linker inputs: no Apple SDK files": the IOKit HID functions, and CoreFoundation if it is new.
- `docs/security.adoc` (explanation), the chapter "Add a security chapter that states what grants protect and what they do not" adds: what `Grants.hid` allows, and why a grant can't open a keyboard or a mouse.
- `docs/specs.adoc` (reference): the `hid` fixture lines under "Setup" and the `device-change` step under "Steps".
- `docs/wire-numbers.adoc` (reference): service kind 321 and the device's handle kind.
- `docs/releasing.adoc` (how-to): the check on a real device.
- Release notes: "`Hid` exchanges input, output and feature reports with the devices `Grants.hid` names, from a worker job."

## Examples

This issue ships with a fixture and no example, for the reason the serial issue gives: none of the nine apps talks to a device, and a reader without the hardware could not run one that did. The feature's screen is a HID pane of `tests/apps/system`, beside the serial screen, which shows a granted device's input reports as rows of hex, sends an output report, and reads or writes a feature report by ID.

An author still has code to read. The pane is small and commented, and the how-to in the manual quotes it: why a report's first byte is its ID, how a read that times out leaves the device open, and what the grant's filters must list. The pane's hex parser and formatter are pure, and the `expect`s beside them check that text to bytes and back gives the same bytes and that malformed text is refused with the column of the first bad character.

## Open questions

- Should the host refuse keyboards and mice by their usage, before macOS does? Recommendation: yes. Leave out of every list, and refuse to open, any device whose primary usage is a keyboard, keypad or mouse, so the answer is the same whether or not the user once granted Input Monitoring to the app. This is the security area's call.
- CoreHID (macOS 15) is Apple's newer Swift interface. Recommendation: don't use it, even once "Add the Swift concurrency runtime to the linker catalog" lands. Its `async` calls are no obstacle to a job that parks: a task could append to the ring and set the device's event as the IOKit callback does. The catalog is the obstacle. CoreHID is a Swift-only framework with no open-source declaration, so its mangled symbols have no evidence the catalog's rule admits (`host/PROVENANCE.md`), where the IOKit functions are C names in Apple's public documentation.
- Seizing a device (`kIOHIDOptionsTypeSeizeDevice`) to keep other programs off it. Recommendation: leave it out; a device is opened shared.

## References

- Windows precedent: `platform/Hid.roc`, `platform/DeviceWire.roc`, `platform/Grants.roc` (`hid`, `HidFilter`), `host/src/effects/devices/`, `docs/security.adoc` ("Serial ports and HID collections"), `docs/spec-runner.adoc` ("Simulate connections and processes"), `examples/device-configurator` in roc-native-windows.
- https://developer.apple.com/documentation/iokit/iohidmanager_h
- https://developer.apple.com/documentation/iokit/1588670-iohiddeviceopen
- https://developer.apple.com/documentation/iokit/1588659-iohiddevicegetreport
- https://developer.apple.com/documentation/iokit/1588666-iohiddeviceregisterinputreportca
- https://developer.apple.com/videos/play/wwdc2019/701/ (Input Monitoring)
- https://developer.apple.com/documentation/corehid
