---
title: Open serial ports from a worker job
area: media
kind: feature
size: L
depends_on: [Let a worker job wait without holding a pool slot, "Give a job's handles kinds, caps and a close when the job ends", Send a process or connection between the page and a job, Add Grants and refuse services an app did not declare, "Take roc-signals engine 0.10.0 and own the platform's services", "Move about, gallery, player and visualizer to tests/apps as fixtures", Check host state machines with Quint models in the gate, Validate logs of real host runs against the Quint models, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/Serial.roc, platform/DeviceHost.roc, platform/DeviceWire.roc, platform/Grants.roc, platform/GrantHost.roc, platform/main.roc, glue/SwiftGlue.roc, host/RocGlue.swift, host/roc_swift_abi.h, host/Serial.swift, host/zig/src/devices.zig, host/Devices.swift, host/DeviceScript.swift, host/Grants.swift, host/Workers.swift, host/Spec.swift, host/interfaces.json, host/tests/, models/serial_ports.qnt, tests/star/devices/, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/connections.adoc, docs/architecture-media.adoc, docs/architecture-build.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/releasing.adoc, docs/security.adoc, tests/apps/system]
---

An app can talk to a microcontroller or a lab instrument over a serial port: list the ports, open one with its baud rate and framing, and exchange bytes from a worker job. Today a job can only compute and use the seven file effects (`platform/Hosted.roc:24-62`), the host links no IOKit (`host/interfaces.json`), and nothing opens a device file. Windows has `Serial`, scoped by `Grants.serial`.

## Proposed API

```roc
Serial := [].{

	## `Disconnected` closes the port; `TimedOut` leaves it open. `Busy`:
	## another program holds the port. `TooLarge`: over 1 MiB in one call.
	Error : [Closed, InvalidSettings, Disconnected, TimedOut, Busy, TooLarge, Unavailable, NotGranted, WrongContext]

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

	## 115200 baud, 8N1, by default. Any baud rate the driver accepts.
	## The read timeout is 1 to 600,000 ms.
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

		## Between one byte and `max` bytes, waiting up to the read timeout.
		read! : Port, U32 => Try(List(U8), Error)

		## Every byte, or an error.
		write! : Port, List(U8) => Try({}, Error)

		set_lines! : Port, Lines => Try({}, Error)

		## Wait until the driver has sent what was written.
		flush! : Port => Try({}, Error)

		close! : Port => Try({}, Error)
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

The module follows Windows' (`platform/Serial.roc` there). It differs where the operating systems do:

- A port is named by its callout path, `/dev/cu.…`, where Windows has `COM3`. The description carries USB identifiers as one `Usb` record, present or not, in place of three separate maybe-fields.
- `stop_bits` has no `OnePointFive`: `termios` has one bit for "two stop bits" and nothing else.
- `watch_ports` is Windows' `watch_devices`, renamed for what it watches.
- Windows' `chunks` stream is left for a follow-up on top of "Stream updates from a worker task to the page".

The grant is added here to `Grants`, which "Add Grants and refuse services an app did not declare" introduces with HTTP alone:

```roc
## platform/Grants.roc
SerialPorts : [
	AnyPort,
	Named(List(Str)),
	UsbDevices(List({ vendor_id : U16, product_id : [AnyProduct, Product(U16)] })),
]

## Let jobs list and open the serial ports named.
serial : { ports : SerialPorts } -> Grant
```

`Named` takes callout paths, as Windows' takes `COM` names (`platform/Grants.roc`, `serial` there). The USB form is new, because macOS names a USB port after its serial number or its socket (`cu.usbmodem1101` moves when the cable does), so a path is a poor thing to ship in an app.

## Host work

*Discovery.* The I/O Registry's `IOSerialBSDClient` services, each with its callout device path (`kIOCalloutDeviceKey`). A search up the registry from each finds `idVendor`, `idProduct`, the product and vendor names and the serial number when a USB device is behind it. The grant filters the list in the host, at listing, at each change and again at open. The host uses the callout device and never the dial-in one (`/dev/tty.…`), which waits for a carrier signal that most devices never raise.

*Opening.* `open` with `O_RDWR | O_NOCTTY | O_NONBLOCK`, then `ioctl(TIOCEXCL)` so no other program opens it (a port someone else holds is `Busy`), `tcgetattr`, `cfmakeraw`, the framing and flow-control bits, and `tcsetattr`. A standard baud rate goes through `cfsetspeed`; any other through the `IOSSIOSPEED` ioctl. A rate or framing the driver refuses is `InvalidSettings`. Opening a port raises DTR, which resets many boards; the manual says so.

*I/O.* The descriptor stays non-blocking. Each open port has one event of the worker runtime, and a Dispatch read source and a Dispatch write source on its descriptor, on a serial queue the port table owns. A source's handler sets the event and suspends the source, and a call that would block resumes the source for its direction before it parks, so a port with unread bytes and no reader wakes nothing.

The calls that wait are Zig, as every hosted function that parks is ("Let a worker job wait without holding a pool slot"). `DeviceHost` joins the list in `glue/SwiftGlue.roc` of hosted modules the Zig runtime defines, and `host/zig/src/devices.zig` defines its symbols. A call pins the port's slot in the job's handle table, then asks a Swift function in `host/Serial.swift` to try the `read` or the `write`, which returns at once. When that would block, the call parks with `zl_event_wait(event, deadline)`, the deadline being what is left of its timeout, and tries again when the wait returns. A parked job holds no executor and may resume on another executor thread. A stop makes the wait return 1, and the call unwinds to the job's guard and never returns to Roc.

`read!` waits up to the read timeout and answers what has arrived, up to `max` and 1 MiB. `write!` goes on until every byte is taken. `flush!` looks at the output queue (`TIOCOUTQ`) and parks with `zl_sleep(2)` between looks until it is empty, since `tcdrain` blocks its thread and nothing can stop it. `set_lines!` is `TIOCMGET` and `TIOCMSET` and waits for nothing, so in Zig it is one call to a Swift function, as `open!` is.

An unplug reaches a parked call two ways. The read source fires, and the `read` that follows fails. The watch below also sets the event of every open port on the device that left. Whichever comes first, the call answers `Disconnected` and the port is closed.

*Closing.* A close cancels the port's two sources, and the descriptor is closed once both cancellation handlers have run, which `dispatch_source_create(3)` requires of a source on a descriptor. That is on the port table's queue, so no job and no executor waits for a close. The last close of a terminal device sends any output still queued (`man 4 termios`, "Closing a Terminal Device File"), and a device that has stopped reading would hold the queue there, so the handler discards unsent output with `tcflush` first. A job that wants its bytes sent calls `flush!` before it lets the port go.

*Changes.* `IOServiceAddMatchingNotification` for arriving and terminated serial services, on a notification port bound to a private dispatch queue; each change hops to the main thread and is delivered to `watch_ports` as a non-final frame of its service request (kind 320, Windows' number for it), up to 64 waiting.

*Handles.* An open port is a host resource of its own kind, one that moves when sent, closed when Roc drops it or the job holding it ends. It travels in a job's answer and in the next job's input. Without that a port lives only as long as one job, and a monitor that shows bytes as they arrive can't keep it open between reads. Windows moves it the same way (`docs/architecture.adoc`, "A handle sent between page and job moves" there).

*Limits.* 1 MiB a call, 32 open ports a job and 256 an app, as Windows.

*The catalog.* IOKit is a new library (`/System/Library/Frameworks/IOKit.framework/Versions/A/IOKit`), which telemetry and HID also need: whichever lands first adds it. This issue needs `IOServiceMatching`, `IOServiceGetMatchingServices`, `IOServiceAddMatchingNotification`, `IONotificationPortCreate`, `IONotificationPortSetDispatchQueue`, `IOIteratorNext`, `IORegistryEntryCreateCFProperty`, `IORegistryEntrySearchCFProperty` and `IOObjectRelease`. libSystem gains `ioctl`, `tcgetattr`, `tcsetattr`, `tcflush`, `cfmakeraw` and `cfsetspeed`; `open`, `read`, `write` and `close` may already be there. The symbols the build's audit names for `DispatchSource`'s read and write sources join libdispatch's and libswiftDispatch's entries, with swift-corelibs-libdispatch as evidence, unless "Run other programs from a worker task with `Cmd`" has added them.

*The bundle.* Nothing. An app outside the sandbox needs no entitlement and no `Info.plist` key to open a serial device, and macOS shows no consent prompt.

## Modelling

*Quint.* `models/serial_ports.qnt` models two ports, two jobs and the page. Its state is each port's device (present, unplugged), its descriptor (closed, open), its owner (nobody, the page, a job), the call in flight on it (none, reading, writing, flushing) and each job (running, parked, stopping, ended), with the port's event (clear, set), its count of calls in flight and the watch's queue of changes. The actions carry the host's names: `open`, `read`, `park`, `wake`, `resume`, `readReady`, `readTimedOut`, `write`, `close`, `sendToJob`, `answerToPage`, `dropHandle`, `stopJob`, `jobEnded`, `unplug`, `replug` and `deliverChange`. A wait has the steps `models/worker_pool.qnt` gives one: `park` when a call would block, `wake` where the port's event is set, and `resume` when the job runs again, with the cause the wait returned. `readReady` and `readTimedOut` are the two answers a read gives after its last `resume`. The invariants:

- `close` is called on a descriptor exactly once, whichever of `close!`, the last drop, the job's end or an unplug comes first;
- a port has one owner at a time, and a call names a port only from its owner;
- no call starts on a closed descriptor, and a descriptor number is never used after its close;
- a parked job resumes on a stop, on its deadline, on a `wake` from a source or on an unplug, and a `wake` before the `park` is not lost;
- a port with a call in flight is pinned: a `dropHandle` during the call closes nothing until the call ends, and then closes the port once;
- a port the grant doesn't cover is never listed, opened or reported as a change;
- the watch delivers changes in the order they happened, and none after it is cancelled.

Witness runs to keep: an unplug while a read is parked, a handle dropped while its read is parked, a `wake` that arrives before its `park`, a stop while a write is half done, a handle answered to the page while its job is stopped, and an unplug and replug that reuse the path. `host/tests/SerialPortsModelTests.swift` replays the traces the model generates against the real port table over a pseudo-terminal pair, which needs no device, restates each witness as a case of the same name, and runs a seeded walk.

A port is used from jobs on the executors and watched from two queues, so the model is also validated from real runs:

1. The executor running the job records `open`, `read`, `park`, `resume`, `readReady`, `readTimedOut`, `write`, `close` and `dropHandle`, inside the job's guarded call, and `sendToJob` when the job takes an order that carries a port. A `park` and its `resume` may come from two executors, and the sequence number orders them. The port table's queue records `wake` when a source fires. The main thread records `answerToPage`, `stopJob`, `jobEnded` and `deliverChange`. The watch's queue records `unplug` and `replug` when IOKit's notification arrives, and the `wake` an unplug sends. The arguments are a port's number in the order the host first saw it, a job's number and a count of bytes.
2. Two crossings are split. A wake is `wake` where the event is set and `resume` where the job runs again, as in the worker pool's model. A device change is `unplug` or `replug` on the watch's queue, and `deliverChange` on the main thread. A call can meet the missing device before the notification does, so the rules let a read or a write answer `Disconnected` on any open port, and `unplug` is the moment the host is told. The handle's move between a job and the page is split in `models/handle_table.qnt`, and this model records only who holds the port once the move is done. Each of these threads may wait under `lossless`.
3. The rules take the numbers of ports and jobs and the 64 changes that may wait as constants, and the model defines `restore` and `matches`.
4. Captures come from the serial specs of the system fixture app, `tests/apps/system`, where the jobs run on the real executors and a transcript stands in for the port and sets its event where a source would, and from the pseudo-terminal case in `host/tests/`, which runs two jobs on real descriptors. No CI Mac has a port to unplug, so a threaded case posts device changes from a second queue.

*roc-star.* `tests/star/devices/correctness.roc` adds targets for `Serial`, over the staged platform. Every `OpenProps` encodes to bytes the suite's own decoder reads back to the same settings. A read timeout outside 1 to 600,000 ms and a `max` over 1 MiB are refused before any hosted call. Any bytes decode as a port list or an error and never crash. A grant with a relative path, a repeated port or an empty list fails `Grants.check`. `tests/star/devices/perf.roc` decodes lists of 16 to 1,024 ports with `max_growth: Linear`.

## Tests

A spec never opens a real device. `(device-fixture "tests/fixtures/echo.device")` in the setup loads one simulated port from a transcript, in Windows' format (`docs/spec-runner.adoc`, "Simulate connections and processes" there): a first line `serial /dev/cu.fixture`, then `write`, `read`, `lines`, `flush`, `timeout` and `disconnect` lines in order. `(device-change serial "/dev/cu.fixture" removed)` unplugs it. The fixture sits behind the grant check, so a spec can't grant what the app didn't.

The specs cover an echo, a read that parks while `(expect-workers :waiting 1)` holds and a second job computes, a read that times out and leaves the port open, an unplug mid-read, a port outside the grant, a second open answering `Busy`, and `watch_ports` hearing an arrival. They are specs of a serial screen in the fixture app `tests/apps/system`: a list of the granted ports, the settings of one, the lines it receives and a field to send one. "Answer clocks, regional settings and a machine identifier with `System`" creates that app, and this issue creates it if it lands first.

Host tests over a pseudo-terminal pair cover the wait itself. A read parked on one end resumes when the other end writes. A port closed while its sources are suspended still closes its descriptor, once. A handle dropped while its read is parked is closed when the read ends. A stopped job's parked read never returns to Roc.

A release check by hand with a USB serial adapter and a loopback wire joins `docs/releasing.adoc`. It is the only run in which a real serial driver's descriptor feeds a Dispatch source.

## Documentation

- `docs/ui.adoc` gains "Serial ports" after "Workers" (reference): the grant and its three forms, the defaults (115200 baud, 8N1, a one-second read), the limits, each error and whether it leaves the port open, that a close discards bytes not yet sent and `flush!` waits for them, and that opening a port raises DTR and may reset a board.
- `docs/connections.adoc` gains "Talk to a serial device" (how-to): declare the grant, open the port in a task, read lines and keep the port between jobs. Its code is the serial screen of `tests/apps/system`, which the gate runs, and it links to the reference.
- `docs/architecture-media.adoc` gains a "Devices" section (explanation): discovery, the callout-device rule, how a call parks at the port's event and what sets it, the handle's life and its pin, and the fixture seam, with a Mermaid state diagram of a port from its open to its one close. `docs/architecture-build.adoc`, "Linker inputs: no Apple SDK files": IOKit joins the list of libraries.
- `docs/security.adoc` (explanation), the chapter "Add a security chapter that states what grants protect and what they do not" adds: what `Grants.serial` allows and that the host checks it at listing, at each change and at open.
- `docs/specs.adoc` (reference): the fixture format under "Setup" and the `device-change` step under "Steps".
- `docs/wire-numbers.adoc` (reference): service kind 320, the prefix of the device hosted functions and the port's handle kind.
- `docs/releasing.adoc` (how-to): the loopback check.
- Release notes: "`Serial` lists, opens and exchanges bytes with the serial ports `Grants.serial` names, from a worker job."

## Examples

This issue ships with a fixture and no example. None of the nine apps talks to a device, and an example a reader can only run with an adapter plugged in teaches little to the reader who has none. The feature's screen is in `tests/apps/system`, the fixture for what the machine reports.

An author still has code to read. The fixture's screen is small and commented, and the how-to in the manual quotes it: why the port is opened in a task, how a line is cut from bytes that arrive in pieces, and how the handle is sent back so that the port stays open between jobs. Cutting lines is pure, and the `expect`s beside it cover a line split across two chunks, an empty chunk and a line with no ending yet; the gate's `test` stage runs them with the fixture's others.

## Open questions

- Does a Dispatch read source fire for a serial device's descriptor on macOS 15? The source rests on the kernel's read filter, which had gaps for terminal devices in older releases, and "Run an interactive program in a pseudo-terminal with `Pty`" asks the same of a pseudo-terminal. It was not verified. Recommendation: the pseudo-terminal case in `host/tests/` checks it first, and the check by hand settles it for a real driver. If a source does not fire, one host thread watches every open port with `select` and sets the events, and nothing else in this issue changes.
- Should `Named` accept a pattern, such as `/dev/cu.usbserial-*`? Recommendation: no. `UsbDevices` covers the case with something the device itself states, and a pattern is one more thing to get wrong in a grant.
- Bluetooth serial ports (`/dev/cu.Bluetooth-Incoming-Port` and paired devices) appear in the registry as serial services. Recommendation: list them as `NotUsb` and let `Named` or `AnyPort` grant them; don't special-case them.

## References

- Windows precedent: `platform/Serial.roc`, `platform/DeviceWire.roc`, `platform/Grants.roc` (`serial`), `host/src/effects/devices/`, `docs/security.adoc` ("Serial ports and HID collections"), `docs/architecture.adoc` ("Databases and peripherals"), `examples/device-configurator` in roc-native-windows.
- https://developer.apple.com/library/archive/documentation/DeviceDrivers/Conceptual/WorkingWSerial/WWSerial_SerialDevs/SerialDevices.html
- https://developer.apple.com/documentation/iokit/1514494-ioservicematching
- https://developer.apple.com/documentation/iokit/1514362-ioserviceaddmatchingnotification
- https://developer.apple.com/documentation/iokit/1514537-ioregistryentrysearchcfproperty
- https://developer.apple.com/documentation/iokit/kiocalloutdevicekey
- `man 4 termios`, `man 3 tcsetattr`, `man 3 cfsetspeed`, and `man 3 dispatch_source_create` for read and write sources and the rule that a descriptor is closed in the cancellation handler.
