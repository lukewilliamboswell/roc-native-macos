---
title: Open TCP and TLS connections from a worker job with `Tcp`
area: network
kind: feature
size: L
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Let a worker job wait without holding a pool slot", "Give a job's handles kinds, caps and a close when the job ends", "Add Grants and refuse services an app did not declare", "Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Tcp.roc, platform/TcpHost.roc, platform/Grants.roc, platform/GrantHost.roc, platform/main.roc, host/zig/src/tcp.zig, host/Tcp.swift, host/TcpState.swift, host/TcpTrust.swift, glue/SwiftGlue.roc, host/Workers.swift, host/Grants.swift, host/roc_swift_abi.h, host/RocGlue.swift, host/interfaces.json, host/tests/, models/tcp_policy.qnt, models/tcp_connection.qnt, tests/star/tcp/, tests/apps/tcp, docs/connections.adoc, docs/grants.adoc, docs/architecture-services.adoc, docs/architecture-build.adoc, docs/wire-numbers.adoc, docs/conventions.adoc, docs/ui.adoc, docs/security.adoc, docs/contributing.adoc]
---

A worker job can connect to a server over TCP, with TLS or without, read and write with deadlines, and match on why any step failed. That is what a mail check, a Redis or LDAP client, or any protocol HTTP does not cover needs. Today nothing in the platform opens a socket. A job has seven hosted functions, all on files (`platform/Hosted.roc:25-62`); the host imports AppKit, Foundation and seven other frameworks and none of them is Network (`host/*.swift`); and the linker catalog has neither Network nor Security (`host/interfaces.json`).

## Proposed API

The module keeps the name and shape of Windows' `platform/Tcp.roc`.

```roc
Tcp := [].{
	ConnectProps := {
		host : Str,
		port : U16,
		## Covers the name lookup, every address tried and the TLS
		## handshake.
		connect_timeout : [Ms(Engine.Milliseconds)] ?? Ms(5_000),
		## The longest one read or write waits.
		io_timeout : [Ms(Engine.Milliseconds), Unlimited] ?? Ms(30_000),
		## Which certificate authorities a TLS server may chain to: the
		## Mac's, or the Mac's and these PEM certificates, at most 64.
		roots : [System, SystemAnd(List(U8))] ?? System,
	}

	## What macOS reported for a failure that has no tag of its own: an
	## `errno`, a DNS service error or a Security status.
	Cause : [Posix(I32), Dns(I32), Tls(I32), NoFixture]

	ConnectError : [
		NotGranted,
		NameNotFound,
		Refused,
		Unreachable,
		TimedOut,
		TooManyConnections({ limit : U64 }),
		Unavailable(Cause),
		WrongContext,
	]

	TlsError : [UnknownIssuer, Expired, NameMismatch, InvalidRoots, HandshakeFailed(I32)]

	ConnectTlsError : [
		Tls(TlsError),
		NotGranted,
		NameNotFound,
		Refused,
		Unreachable,
		TimedOut,
		TooManyConnections({ limit : U64 }),
		Unavailable(Cause),
		WrongContext,
	]

	## `Closed`: the peer ended cleanly, or the connection was closed.
	## `Truncated`: a TLS peer ended without `close_notify`, so what
	## arrived may be cut short. `TooLarge`: one read passes its bound.
	IoError : [Closed, Truncated, Reset, TimedOut, TooLarge({ limit : U64 }), Unavailable(Cause), WrongContext]

	LineError : [BadUtf8, Closed, Truncated, Reset, TimedOut, TooLarge({ limit : U64 }), Unavailable(Cause), WrongContext]

	## Connect with TLS 1.2 or later, checking the certificate against
	## `host`. There is no way to turn the check off.
	connect_tls! : ConnectProps => Try(Connection, ConnectTlsError)

	## Connect without TLS.
	connect! : ConnectProps => Try(Connection, ConnectError)

	## A host-owned connection. It closes at `close!`, when its last copy
	## is dropped, and when the job that opened it ends.
	Connection :: { handle : EngineHost.HostHandle }.{
		## At most `max` bytes, and never none: what has arrived, or the
		## next bytes to arrive. `max` is at most 1 MiB.
		read! : Connection, U64 => Try(List(U8), IoError)

		## Send every byte.
		write! : Connection, List(U8) => Try({}, IoError)

		## Read lazily in chunks of at most 64 KiB until the peer ends
		## cleanly. A failure is the last item.
		chunks : Connection -> Stream(Try(List(U8), IoError))

		## Read lazily a line at a time, without `\n` or `\r\n`. A line
		## is at most 1 MiB.
		lines : Connection -> Stream(Try(Str, LineError))

		close! : Connection => {}
	}
}
```

```roc
grants = Grants.use([Grants.tcp({ endpoints: [Exact("imap.example.com", 993)] })])

greeting : Worker.Task(Str, Str, [Connect(Tcp.ConnectTlsError), Read(Tcp.IoError)])
greeting = Worker.task({
	name: "example.org/mail/greeting",
	run!: |host| {
		connection = Tcp.connect_tls!({ host, port: 993, connect_timeout: Ms(10_000) }) ? |problem| Connect(problem)
		bytes = connection.read!(4096) ? |problem| Read(problem)
		connection.close!()
		Ok(Str.from_utf8_lossy(bytes))
	},
})
```

`Grants.tcp : { endpoints : List([Exact(Str, U16), AnyHostOn(U16), AnyEndpoint]) } -> Grant` is Windows' grant unchanged.

Four things differ from Windows:

- `Unavailable` and `HandshakeFailed` carry what macOS reports. Windows carries one Win32 code in a `U32`. Here a failure comes from one of three sources with signed codes, so the payload says which. `NoFixture` replaces Windows' code 160 for a connect in a spec.
- `roots : [System, SystemAnd(List(U8))]` replaces `extra_roots : [None, Pem(List(U8))]`. The style guide does not allow a `None` tag, and the new names say that the Mac's authorities stay trusted.
- `InvalidRoots` is its own tag. Windows answers PEM it cannot read as `HandshakeFailed` with `E_INVALIDARG`.
- `start_tls!`, and a `Connection` in a job's request or answer, are their own issues: "Upgrade a plain connection to TLS with `start_tls!`" and "Keep a TCP connection open between jobs".

## Host work

The transport is Network.framework, through its C functions. Two alternatives were set aside. BSD sockets would have the runtime watch a descriptor, which no wait in this host does, and the only public TLS engine that runs over a socket an app owns is Secure Transport, which Apple marks legacy and which stops at TLS 1.2. The Swift `NWConnection` class is the same engine behind mangled Swift symbols with no page each; the C functions each have a page on developer.apple.com, which is the evidence the catalog needs.

Catalog. Network and Security are new libraries in `host/interfaces.json`. The evidence for each function is its page on developer.apple.com:

- Network, 21 functions: `nw_parameters_create`, `nw_parameters_copy_default_protocol_stack`, `nw_parameters_set_prefer_no_proxy`, `nw_protocol_stack_set_transport_protocol`, `nw_protocol_stack_prepend_application_protocol`, `nw_tcp_create_options`, `nw_tls_create_options`, `nw_tls_copy_sec_protocol_options`, `nw_endpoint_create_host`, `nw_connection_create`, `nw_connection_set_queue`, `nw_connection_set_state_changed_handler`, `nw_connection_start`, `nw_connection_send`, `nw_connection_receive`, `nw_connection_cancel`, `nw_connection_force_cancel`, `nw_content_context_create`, `nw_content_context_set_is_final`, `nw_error_get_error_domain`, `nw_error_get_error_code`.
- Security, 10 functions: `sec_protocol_options_set_verify_block`, `sec_protocol_options_set_min_tls_protocol_version`, `sec_protocol_options_set_tls_server_name`, `sec_trust_copy_ref`, `SecPolicyCreateSSL`, `SecTrustSetPolicies`, `SecCertificateCreateWithData`, `SecTrustSetAnchorCertificates`, `SecTrustSetAnchorCertificatesOnly`, `SecTrustEvaluateWithError`.
- libSystem gains the `dispatch_data_*` functions the build's audit names.

Parameters are built from `nw_parameters_create` and the protocol stack functions, and send contexts from `nw_content_context_create`. The usual shortcuts are macros over data symbols, and building the values with functions keeps data symbols out of the catalog.

Six hosted functions follow Windows' `platform/TcpHost.roc`: `connect!`, `boxed!`, `read!`, `read_line!`, `write!` and `close!`. Each takes and answers byte lists, with a status byte first. Four of them wait, so `TcpHost` joins the glue's list of hosted modules the runtime defines, which "Let a worker job wait without holding a pool slot" adds: its six symbols are declared in `host/roc_swift_abi.h`, left out of the generated `RocHostedFunctions`, and written in Zig in `host/zig/src/tcp.zig`.

Threads:

- The hosted functions `roc_tcp_*` are Zig. They run inside the job's guarded call, on the executor running the job. A job may resume on another executor after a wait, so none of them keeps anything it read from the thread.
- Swift's part is a set of functions in `host/Tcp.swift` that the Zig functions call. Each starts a Network.framework operation, or collects a result from the connection's record, and returns at once. None waits, so no Swift frame of this module is on a parked stack.
- Every Network.framework callback (state changes, receive and send completions) runs on one serial queue, `roc-native-macos.tcp`. A callback copies what arrived into the connection's record under its lock and sets the connection's event with `zl_event_set`.
- The trust check runs on that queue too. Apple says not to evaluate trust on the main run loop, and nothing here is on it.
- The main thread stops a job by setting its flag and cancelling its coroutine, as it does for every waiting job.

Bytes are copied between `dispatch_data_t` and a Roc list by a collect function, inside the job's call, so nothing Roc owns reaches the queue.

Waiting. Each connection has one event, made with `zl_event_new` when its record is made and freed with the record. `connect!`, `read!`, `read_line!` and `write!` wait, and only with `zl_event_wait(event, deadline)` from "Let a worker job wait without holding a pool slot". Each is a loop: ask Swift to start the operation or look at the record, answer if the result is there, and otherwise park at the event and look again. A parked job holds no thread.

- The event is sticky, so a completion that lands before the park is not lost. A completion nobody waited for, such as the receive a timed-out read left behind, only makes the next wait return at once and look again.
- A wait ends for one cause. On the event the function looks again. On the deadline it answers the timeout. On a stop it asks Swift to force-cancel the connection, unpins the slot and unwinds to the job's guard without returning to Roc.
- A call has one deadline, fixed when it starts. Looking again does not extend it.
- The record's lock is taken inside the Swift functions and the callbacks and is never held across a park. The record lives in the connection, so the parked frames are Roc's and Zig's and hold nothing Swift owns.
- A call pins the connection's slot from before it starts an operation until its wait ends, under "Give a job's handles kinds, caps and a close when the job ends". Roc has usually dropped the box by then, so a drop during a read only marks the slot, and the connection closes when the read ends.

Connecting:

1. The context is checked, then the grant, inside the job's call, before a name lookup, a handle slot, a socket or a spec's fixture. `Tcp.roc` puts the host name in canonical form (lower case, one trailing dot dropped, the IPv6 bracket form removed) with the function `GrantHost.roc` uses when the grant is sealed, and the host compares the canonical bytes and the port with the sealed table. `localhost` matches only `localhost`.
2. `localhost` is connected to `::1` and then `127.0.0.1` with no lookup. Any other name goes to `nw_endpoint_create_host`.
3. Swift starts the connection and returns, and the job parks at the connection's event with `connect_timeout` as its deadline. `ready` opens it. `failed` ends it with the error mapped below. `waiting`, which Apple describes as waiting for a network path change, is treated as a failure with its error: a job with a deadline does not sit out a path change.
4. When the wait ends on the deadline, the function force-cancels the connection and answers `TimedOut`.

Errors, from `nw_error_get_error_domain` and `nw_error_get_error_code`:

| Domain and code | Tag |
|---|---|
| POSIX `ECONNREFUSED` | `Refused` |
| POSIX `ENETUNREACH`, `EHOSTUNREACH`, `ENETDOWN` | `Unreachable` |
| POSIX `ETIMEDOUT` | `TimedOut` |
| POSIX `ECONNRESET`, `EPIPE` on a read or write | `Reset` |
| DNS, no such name or record | `NameNotFound` |
| TLS, when the trust check refused | the trust check's own tag |
| TLS, anything else | `Tls(HandshakeFailed(code))` |
| anything else | `Unavailable(Posix(code))`, `Unavailable(Dns(code))` or `Unavailable(Tls(code))` |

Trust. `connect_tls!` sets a minimum of TLS 1.2 and a verify block. The block takes the `SecTrust`, sets the policy `SecPolicyCreateSSL(true, host)` so the name checked is the one the app connected to, and for `SystemAnd` adds the PEM certificates with `SecTrustSetAnchorCertificates` followed by `SecTrustSetAnchorCertificatesOnly(trust, false)`, which Apple documents as keeping the system's anchors trusted. It evaluates with `SecTrustEvaluateWithError` and records the result code: expired or not yet valid is `Expired`, a host name mismatch is `NameMismatch`, not trusted or no chain is `UnknownIssuer`, and anything else is `HandshakeFailed(code)`. PEM that does not decode, or more than 64 certificates, is `InvalidRoots`, answered before any connection. The PEM decoder and the code mapping live in `host/TcpTrust.swift` with no Network.framework in them, so tests reach them directly. An evaluation may fetch a missing intermediate certificate from a host outside the grant; the system does that, and the manual says so.

Reading and writing:

- One `nw_connection_receive` is outstanding at a time, for at least 1 byte and at most what the inbox has room for. The inbox holds at most 1 MiB.
- `read!` answers from the inbox when it has bytes. Otherwise it parks at the event with `io_timeout` as its deadline. A read that times out leaves its receive outstanding, since Network.framework cannot cancel one receive, and the bytes it later delivers go to the inbox for the next read. No byte is lost or delivered twice.
- A line is found in the inbox by the host, as on Windows. A line with no ending inside 1 MiB is `TooLarge`.
- `write!` sends 64 KiB at a time and parks for each completion, all within one `io_timeout`. A write that times out or is stopped closes the connection, because how much was sent is unknown.
- The peer's clean end leaves the connection half-closed: reads drain the inbox and then answer `Closed`, and writes go on until the system refuses one.

Closing. A connection is a resource of kind 24, the number Windows uses. `close!`, a drop, the job's return and a stop all end in one `nw_connection_cancel`, or `nw_connection_force_cancel` for a stop, and none of them waits. The record stays until the `cancelled` state arrives on the queue, and a completion that lands after the close finds a closed record and discards its bytes.

Bounds:

| Bound | Value | Past it |
|---|---|---|
| Open connections, in the app | 64 | `TooManyConnections` |
| Open connections, in one job | 16 | `TooManyConnections` |
| One read, one line, the inbox | 1 MiB | `TooLarge` |
| One send | 64 KiB | the next chunk |
| Extra roots | 64 certificates | `InvalidRoots` |
| `connect_timeout` default | 5 s | `TimedOut` |
| `io_timeout` default | 30 s | `TimedOut` |

Windows allows 16,384 connections and 256 for one job. The numbers here are lower because a GUI process starts with 256 file descriptors.

Connections are made directly (`nw_parameters_set_prefer_no_proxy`), so the endpoint the grant checked is the endpoint reached.

In a spec, a granted connect answers `Unavailable(NoFixture)` and opens nothing. "Replay TCP connections from fixtures in specs" gives a spec connections to play.

A first connection to an address on the local network raises macOS's consent alert, whose sentence comes from `usage.local_network` in "Write App Transport Security exceptions and usage strings from macos.json".

## Modelling

Quint, two models.

`models/tcp_policy.qnt` follows `roc-native-windows/models/tcp_policy.qnt`, with this host's shell. Its state is the sealed grant and three connect attempts, each with ghost fields for what it touched. Its actions are `connect` (the context check, then the policy check), `resolve` and `open` (a socket, or the spec's answer). It checks that each grant form admits what it names and nothing more whatever the list's order, that written variants of one host meet in one canonical form, that `localhost` admits neither loopback address and is never looked up, and that a denied or wrong-context connect takes no slot, asks no resolver, opens no socket and reaches no fixture.

`models/tcp_connection.qnt` is new and models `host/TcpState.swift`, a value type that holds one connection's state with no Network.framework in it. State: a phase (`Connecting`, `Open`, `PeerEnded`, `Closing`, `Closed`), the inbox, whether a receive is outstanding, the bytes the peer has sent (a ghost sequence), the bytes handed to Roc, whether the connection's event is set, whether the job is parked at it and with what deadline, the job's stop flag, and how many times cancel was called. Actions, named as the type's transitions: `start`, `stateReady`, `stateWaiting`, `stateFailed`, `read`, `receiveCompleted` (bytes, end or error), `write`, `sendCompleted`, `closeBang`, `dropBox`, `jobReturns` and `stateCancelled`. The wait is in the vocabulary of `models/worker_pool.qnt`, and the model has no wake of its own: `park` (the job waits at the connection's event), `wake` (a completion sets the event), `resume` with its cause (the event, the deadline or a stop), `stopRequest` (the main thread) and `stopped` (the job unwinds). Its `step` calls each action directly inside `any { … }`, and the queue's actions, the job's and the main thread's interleave freely. It checks:

- `invBytesInOrderOnce`: what Roc has read is a prefix of what the peer sent, with nothing lost or repeated, across reads that timed out;
- `invOneReceive`: at most one receive is outstanding;
- `invInboxBounded`: the inbox never passes its bound;
- `invWakeNotLost`: after a completion the connection's event stays set until a wait takes it, so a job that parks after the completion resumes at once;
- `invCancelOnce`: cancel is called once for each connection that started, whichever close came first, and never before `start`;
- `invNothingAfterClosed`: a completion after `Closed` changes nothing Roc can see;
- `invDeadlineAnswers`: a job whose wait ends on the deadline is answered `TimedOut`, and no job stays parked past its deadline;
- `invLockNotHeldAtPark`: no job parks while it holds a record's lock;
- `invNoLeakAtRest`: when the job has ended, every connection it opened is `Closing` or `Closed`.

Witness runs to keep: `readTimesOutThenBytesArriveTest`, `stopDuringConnectTest`, `deadlineRacesReadyTest`, `closeRacesReceiveTest`, `peerEndsThenReadDrainsTest`, `writeTimeoutClosesTest`, `completionBeforeWaitTest`. `host/tests/TcpConnectionModelTests.swift` replays traces the model generates against `TcpState`, restates the seven witness runs as cases of the same names and runs a seeded walk. `host/tests/TcpPolicyModelTests.swift` does the same for the connect order. `host/tests/TcpBoundsTests.swift` covers the read bound, the write chunks and the deadline arithmetic, as `roc-native-windows/host/crates/host-net/tests/conn.rs`, `io.rs` and `budget.rs` do.

Validated from captures, both models. A connection has participants on the executors, the connection queue and the main thread, so real runs are checked too, through "Validate logs of real host runs against the Quint models". For `tcp_connection`, the executor running the job records `start`, `read`, `write`, `closeBang`, `dropBox` and `jobReturns`. The connection queue records `stateReady`, `stateWaiting`, `stateFailed`, `receiveCompleted`, `sendCompleted` and `stateCancelled`, each while it holds the record's lock, with byte counts and an error's domain and code as integers and never a byte of the stream. The wait's records are the runtime's, the ones `models/worker_pool.qnt` is checked against: `park` and `resume` on the executor running the job, `wake` on the thread that sets the event, `stopRequest` on the main thread and `stopped` on the executor where the job unwinds. This model reads them by the job's number and adds none of its own. A completion is the crossing that is split: `receiveCompleted` or `sendCompleted`, with the `wake` it causes, is the posted half, and `resume` is the delivered half. A job can park on one executor and resume on another, so a record names the job and never the thread. Neither an executor nor the queue is made to wait for the recorder; their records are taken as the pool's are, and Network.framework's own threads are never asked to record. The model takes the inbox bound, the chunk size and the two caps as constants and defines `restore` and `matches`. For `tcp_policy`, the executor running the job records `connect` with the outcome of its two checks, `resolve` and `open`; nothing crosses a thread, and the sealed grant is a constant. Captures for both come from the host tests that run the real transport against a listener on `127.0.0.1`, and from the fixture `tests/apps/tcp`.

roc-star. `tests/star/tcp/correctness.roc` is new and checks the Roc that decides the grant. Its generators make host names in every written variant (case, a trailing dot, brackets, IPv4, IPv6, text that is no host), ports and grant lists. It holds five properties: canonicalising is idempotent; two spellings of one host have one canonical form; `Exact`, `AnyHostOn` and `AnyEndpoint` admit exactly what a reference written as a plain loop admits; shuffling a grant list changes no answer; every answer code decodes to one tag. `tests/star/tcp/perf.roc` is a `Star.suite` of `Bench.workload`s: sealing a grant of n endpoints, checking one endpoint against n, and decoding a read of n bytes, each `max_growth: Linear`. The feature has no example, so no app suite is added; the fixture's few helpers have `expect`s.

## Tests

The gate opens no socket to another machine.

- Specs of the fixture `tests/apps/tcp`: a connect to an endpoint outside the grant shows `NotGranted`; a granted connect shows `Unavailable(NoFixture)`; a connect from a preparation shows `WrongContext`.
- `host/tests/` runs the real transport against a listener the test opens on `127.0.0.1` in its own process: an echo, a peer that ends, a reset, a refused port, a read past its deadline, and 65 connections for the cap.
- `host/tests/TcpTrustTests.swift` evaluates committed certificate chains with no connection: one that is valid under a committed root, one expired, one for another name, one from an unknown issuer, and PEM that does not decode.
- `host/tests/` parks 64 jobs, each in a read on its own connection to a listener on `127.0.0.1`, and checks that the process has fewer than 32 threads, that a compute job answers meanwhile, and that every read answers when the listener writes. It also drops a connection's last box during a parked read and checks that the connection closes once, when the read ends.
- `tests/apps/tcp/tests/live/` holds specs that reach real servers. They are outside the gate and run by hand.

## Documentation

- `docs/ui.adoc` gains "TCP and TLS" after "Workers" (reference): `connect_tls!` and `connect!`; the two timeouts and their defaults; every tag with one line; `roots`; `chunks` and `lines`; the 1 MiB and 64 KiB bounds; when a connection closes.
- `docs/connections.adoc` gains "Talk to a server over TCP" (how-to): connect with TLS, read a greeting, word each failure for a person. No example carries this feature, so the page includes its code from `tests/apps/tcp/src/`, which the gate builds and runs, and links to the reference.
- `docs/grants.adoc`, "Select grants", gains "Grant TCP endpoints" (how-to): the three forms, narrowest first, and that the check is on the name as written.
- `docs/architecture-services.adoc` gains "TCP and TLS" under "Workers" (explanation): the transport choice, which part is Zig and which is Swift, the connection's event, the queue, the record and its lock, the receive rule, the trust check and the error table. Two Mermaid diagrams: a connection's states, and one read as a sequence across the job's coroutine, Swift's start function and the connection queue, with the park and the resume marked. `docs/architecture-build.adoc`, "Linker inputs" lists Network and Security among the libraries a binary loads.
- `docs/security.adoc` (explanation): what the TLS check covers, that it cannot be turned off, and that the system may fetch intermediates from hosts outside the grant.
- `docs/wire-numbers.adoc` (reference): handle kind 24 and the answer codes.
- `docs/conventions.adoc`, "The models" (reference), and `docs/contributing.adoc` (how-to): the two models, their captures and the suites join the lists.
- Release notes: "A worker job can open TCP and TLS connections with `Tcp`. Needs `Grants.tcp`."

## Examples

This ships with a fixture and no example. None of the nine apps opens a socket of its own, so an author meets TCP in the manual's how-to, and the gate exercises it in the fixture `tests/apps/tcp`: a contrived screen with a host, a port, a TLS switch, Connect, and a log that shows what the server sent or the tag of the failure. The fixture grants `AnyEndpoint`, which the how-to says is right for a tool whose user names the server and wrong for most apps.

The how-to includes the fixture's task code, so that code is written to be read: comments say what each call is about to do, why `connect_tls!` comes first, and what to change to speak another protocol.

## Open questions

- Network.framework's C functions, or another transport? Recommendation: the C functions, for the reasons under "Host work". The cost is two new frameworks and 31 functions in the catalog.
- Should connections honour the system's proxy settings? Recommendation: no. A grant names the endpoint reached, and a proxy would make it another.
- Are 64 connections, and 16 for one job, enough? Recommendation: land them. "Hold files by descriptor and raise the handle cap to 4096" raises the descriptor limit, and the caps can follow it.

## References

- Windows precedent: `platform/Tcp.roc`, `platform/TcpHost.roc`, `host/src/effects/tcp/`, `host/crates/host-net/` and its `tests/`, `host/crates/host-policy/src/tcp.rs`, `roc-native-windows/models/tcp_policy.qnt`, `docs/architecture.adoc` ("Effects that wait", "TCP and TLS"), `docs/apps.adoc` ("Grant TCP endpoints", "Open TCP connections"), `examples/tcp` in roc-native-windows.
- https://developer.apple.com/documentation/network/nw_connection_receive(_:_:_:_:)
- https://developer.apple.com/documentation/network/nw_connection_state_t
- https://developer.apple.com/documentation/network/nw_connection_force_cancel(_:)
- https://developer.apple.com/documentation/network/nw_error_domain_t
- https://developer.apple.com/documentation/security/sec_protocol_options_set_verify_block(_:_:_:)
- https://developer.apple.com/documentation/security/sectrustsetanchorcertificatesonly(_:_:)
- https://developer.apple.com/documentation/security/sectrustevaluatewitherror(_:_:)
- https://developer.apple.com/documentation/security/secure-transport (legacy; TLS 1.2 at most)
