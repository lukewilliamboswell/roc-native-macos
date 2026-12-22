---
title: Open TCP and TLS connections from a worker job with `Tcp`
area: network
kind: feature
size: L
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Let a worker job wait without holding a pool slot", "Stream updates from a worker task to the page", "Give a job's handles kinds, caps and a close when the job ends", "Add Grants and refuse services an app did not declare", "Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Tcp.roc, platform/TcpHost.roc, platform/Grants.roc, platform/GrantHost.roc, platform/main.roc, host/zig/include/zl.h, host/zig/src/tcp.zig, host/bridging.h, host/effects/Tcp.swift, host/core/TcpState.swift, host/core/TcpTrust.swift, glue/SwiftGlue.roc, host/workers/Workers.swift, host/app/Grants.swift, host/core/GrantTable.swift, host/roc_swift_abi.h, host/RocGlueCore.swift, host/RocGlueTcp.swift, host/interfaces.json, host/tests/, models/tcp_policy.qnt, models/tcp_connection.qnt, models/README.md, tests/star/tcp/, tests/apps/tcp, tests/tool/, cli/Spec.roc, scripts/src/Spec.roc, host/driver/Simulated.swift, bench/app, docs/connections.adoc, docs/grants.adoc, docs/services.adoc, docs/architecture-services.adoc, docs/architecture-build.adoc, docs/wire-numbers.adoc, docs/conventions.adoc, docs/checking.adoc, docs/security.adoc, docs/search-config.tsv]
---

A worker job can connect to a server over TCP, with TLS or without, read and write with deadlines, and match on why any step failed. That is what a mail check, a Redis or LDAP client, or any protocol HTTP does not cover needs. Previously nothing in the platform opened a socket: a job's hosted calls were file calls (`platform/Hosted.roc`), no host file imported `Network` (`host/effects/`, `host/app/`), and `host/interfaces.json` linked neither Network nor Security.

## Proposed API

The module keeps the name and shape of `roc-native-windows/platform/Tcp.roc`.

```roc
Tcp := [].{
	## A validated TCP port number (1 to 65,535). Port 0 is rejected at the door.
	Port :: U16.{
		from_u16 : U16 -> Try(Port, [InvalidPort])
		from_u16 = |n| if (n == 0) Err(InvalidPort) else Ok(Port.(n))

		from_numeral : Numeral -> Try(Port, [InvalidNumeral(Str)])
		from_numeral = |numeral| {
			n = U16.from_numeral(numeral)?
			if (n == 0) Err(InvalidNumeral("port 0 is reserved")) else Ok(Port.(n))
		}

		to_u16 : Port -> U16
		to_u16 = |Port.(n)| n

		is_lt : Port, Port -> Bool
		is_lte : Port, Port -> Bool
		is_gt : Port, Port -> Bool
		is_gte : Port, Port -> Bool
		to_inspect : Port -> Str
		is_eq : _
		to_hash : _
	}

	## A validated host name or IP literal, canonicalized at the door.
	Host :: Str.{
		from_str : Str -> Try(Host, [InvalidHost])
		from_quote : Str -> Try(Host, [BadQuotedBytes(Str)])
		to_str : Host -> Str
		to_inspect : Host -> Str
		is_eq : _
		to_hash : _
	}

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
		InvalidEndpoint,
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
		InvalidEndpoint,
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

		close! : Connection => Try({}, [WrongContext])

		to_inspect : Connection -> Str
	}
}
```

```roc
grants = Grants.use([Grants.tcp({ endpoints: [Exact("imap.example.com", 993)] })])

greeting : Worker.Task(Str, Str, [Connect(Tcp.ConnectTlsError), Read(Tcp.IoError), Close([WrongContext])])
greeting = Worker.task({
	name: "example.org/mail/greeting",
	run!: |host| {
		connection = Tcp.connect_tls!({ host, port: 993, connect_timeout: Ms(10_000) }) ? |problem| Connect(problem)
		bytes = connection.read!(4096) ? |problem| Read(problem)
		connection.close!() ? |problem| Close(problem)
		Ok(Str.from_utf8_lossy(bytes))
	},
})
```

`Grants.tcp : { endpoints : List([Exact(Str, U16), AnyHostOn(U16), AnyEndpoint]) } -> Grant` keeps Windows' shape (`roc-native-windows/platform/Grants.roc`), validated at seal time in `GrantHost.seal`:

- At most 64 endpoint entries per `Grants.tcp` call (more fails `Grants.check` with `TooManyEndpoints`), and an empty list `[]` is valid and admits nothing.
- Every `port` in `Exact` and `AnyHostOn` must be in `1..65535`; port `0` is rejected at seal time (`InvalidEndpoint`).
- `Exact` host strings cannot be empty, contain whitespace/NUL/`@`/`/`/`:`, or use string wildcards like `"*"` or `"*.example.com"` (wildcards must use `AnyHostOn` or `AnyEndpoint`, otherwise seal rejects with `InvalidEndpoint`).
- Hosts are canonicalized identically to `connect!` (lower-cased ASCII, single trailing dot dropped, IPv6 brackets stripped).

Five things differ from Windows:

- `Unavailable` and `HandshakeFailed` carry what macOS reports. Windows carries one Win32 code in a `U32`. Here a failure comes from one of three sources with signed codes, so the payload says which. `NoFixture` replaces Windows' code 160 for a connect in a spec.
- `roots : [System, SystemAnd(List(U8))]` replaces `extra_roots : [None, Pem(List(U8))]`. The style guide does not allow a `None` tag, and the new names say that the Mac's authorities stay trusted.
- `InvalidRoots` is its own tag. Windows answers PEM it cannot read as `HandshakeFailed` with `E_INVALIDARG`.
- `InvalidEndpoint` is returned when `connect!` or `connect_tls!` receives port `0`, an empty/non-canonicalizable host, or whitespace/control bytes, and `close!` returns `Try({}, [WrongContext])`.
- `start_tls!`, and a `Connection` in a job's request or answer, are their own issues: "Upgrade a plain connection to TLS with `start_tls!`" and "Keep a TCP connection open between jobs".

## Host work

The transport is Network.framework, through its C functions. Two alternatives were set aside. BSD sockets would have the runtime watch a descriptor, which no wait in this host does, and the only public TLS engine that runs over a socket an app owns is Secure Transport, which Apple marks legacy and which stops at TLS 1.2. The Swift `NWConnection` class is the same engine behind mangled Swift symbols with no public documentation page per symbol; the C functions each have a page on developer.apple.com, which is the evidence `host/PROVENANCE.md` requires (with zero Apple SDK `.tbd` or header material in linker inputs).

Catalog. `Network` (`/System/Library/Frameworks/Network.framework/Network`) and `Security` (`/System/Library/Frameworks/Security.framework/Security`) are new libraries in `host/interfaces.json`. The evidence for each function is its page on developer.apple.com:

- Network, 21 functions: `nw_parameters_create`, `nw_parameters_copy_default_protocol_stack`, `nw_parameters_set_prefer_no_proxy`, `nw_protocol_stack_set_transport_protocol`, `nw_protocol_stack_prepend_application_protocol`, `nw_tcp_create_options`, `nw_tls_create_options`, `nw_tls_copy_sec_protocol_options`, `nw_endpoint_create_host`, `nw_connection_create`, `nw_connection_set_queue`, `nw_connection_set_state_changed_handler`, `nw_connection_start`, `nw_connection_send`, `nw_connection_receive`, `nw_connection_cancel`, `nw_connection_force_cancel`, `nw_content_context_create`, `nw_content_context_set_is_final`, `nw_error_get_error_domain`, `nw_error_get_error_code`.
- Security, 10 functions: `sec_protocol_options_set_verify_block`, `sec_protocol_options_set_min_tls_protocol_version`, `sec_protocol_options_set_tls_server_name`, `sec_trust_copy_ref`, `SecPolicyCreateSSL`, `SecTrustSetPolicies`, `SecCertificateCreateWithData`, `SecTrustSetAnchorCertificates`, `SecTrustSetAnchorCertificatesOnly`, `SecTrustEvaluateWithError`.
- `libSystem` gains the `dispatch_data_*` functions the build's audit names, each with `apple-oss-distributions/libdispatch` evidence.

Parameters are built from `nw_parameters_create` and the protocol stack functions, and send contexts from `nw_content_context_create`. The usual shortcuts are macros over data symbols, and building the values with functions keeps data symbols out of the catalog.

Six hosted functions follow `roc-native-windows/platform/TcpHost.roc`: `connect!`, `boxed!`, `read!`, `read_line!`, `write!` and `close!`. Each takes and answers byte lists, with a status byte first. Four of them wait, so `TcpHost` joins the glue's list of hosted modules the runtime defines, which "Let a worker job wait without holding a pool slot" adds: its six symbols (`roc_tcp_*`) are declared in `host/roc_swift_abi.h`, left out of the generated `RocHostedFunctions`, and written in Zig in `host/zig/src/tcp.zig`.

Threads:

- The hosted functions `roc_tcp_*` are Zig. They run inside the job's guarded call, on the executor running the job. A job may resume on another executor after a wait, so none of them keeps anything it read from the thread.
- Swift's part is a set of `@_cdecl("zl_host_tcp_*")` functions in `host/effects/Tcp.swift` whose C prototypes are declared in `host/zig/include/zl.h` (included by `host/bridging.h`): `zl_host_tcp_start`, `zl_host_tcp_poll_connect`, `zl_host_tcp_poll_read`, `zl_host_tcp_poll_line`, `zl_host_tcp_write_chunk`, `zl_host_tcp_force_cancel`, and `zl_host_tcp_close`. Each `@_cdecl` definition sits beside an unreachable call through its `zl.h` name so Swift checks ABI signature agreement via `Build.defined_for_zig` (no `@_silgen_name`). Each starts a Network.framework operation or collects a result from `TcpState` (`host/core/TcpState.swift`) and returns at once. None waits, so no Swift frame of this module is on a parked stack (verified by `Build.park_check`).
- Every Network.framework callback (state changes, receive and send completions) runs on one serial queue, `roc-native-macos.tcp`. A callback copies what arrived into the connection's record under its `Synchronization.Mutex<State>` and retains the connection's shared ARC-managed `ZlEvent` (`host/workers/ZlEvent.swift`, from `workers/06`) before calling `zl_event_set(event.raw)`.
- The trust check runs on that queue too. Apple says not to evaluate trust on the main run loop, and nothing here is on it.
- The main thread stops a job by setting its flag and calling `zl_cancel` on its coroutine, as it does for every waiting job.

Bytes are copied between `dispatch_data_t` and a Roc list inside the job's call, so nothing Roc owns reaches the queue.

Waiting. Each connection owns one shared ARC-managed `ZlEvent` (`host/workers/ZlEvent.swift`, defined in `workers/06`), constructed when its connection resource is created. Both the connection resource and every in-flight Network.framework callback closure retain that `ZlEvent` instance, so `HostResource.close()` never frees the underlying `zl_event` while a callback on `roc-native-macos.tcp` is racing `zl_event_set(event.raw)`, relying on `workers/03`'s thread-safe, non-parking `zl_event_free` when ARC's final release runs on any thread (including the Network.framework queue or `@MainActor`). `connect!`, `read!`, `read_line!` and `write!` wait, and only with `zl_event_wait(event.raw, deadline_ms)` from "Let a worker job wait without holding a pool slot". Each is a loop: ask Swift to start the operation or look at the record, answer if the result is there, and otherwise park at the event and look again. A parked job holds no thread.

- The event is sticky, so a `zl_event_set` before the park is not lost. A completion nobody waited for, such as the receive a timed-out read left behind, only makes the next wait return at once and look again.
- A wait returns one cause: `0` (event set: re-check `TcpState` under lock), `2` (deadline passed: force-cancel and answer `TimedOut`), or `1` (job stopped: call Swift to `nw_connection_force_cancel`, unpin the slot, and unwind via `_longjmp` to the job's guard without returning to Roc).
- A call has one deadline, fixed when it starts. Looking again does not extend it.
- Connection state is synchronized with `Synchronization.Mutex<State>` (rather than a raw inline `os_unfair_lock`, avoiding Swift value-type copy and exclusivity undefined behaviour), locked inside the Swift functions and callbacks and never held across `zl_event_wait`. The parked stack holds only Roc frames and `host/zig/src/tcp.zig`.
- A call gives the connection's token (`HandleKind` `24`) to `zl_host_wait_begins` before it starts an operation, and to `zl_host_wait_ended` after its last wait. A stale token is a contract fault, so `Closed` comes from the state of the connection. In between the connection stays open. Roc has usually dropped the box before the call, so the connection closes when the read ends. `Tcp.roc` unboxes the token in the arguments of the call ("What a job opens belongs to the host" in `docs/architecture-services.adoc`).

Connecting:

1. Context is checked first (`WrongContext`, byte `254`, on the page or inside `prepare!`), then endpoint validity (`Tcp.Host.from_str` and `Tcp.Port.from_u16` at the door in `Tcp.roc`, answering `InvalidEndpoint` for port `0` or malformed host), then the grant (`NotGranted`, byte `253`) inside the job's call before any name lookup, handle slot, socket, or spec fixture. `Tcp.roc` canonicalizes the host name with the function `GrantHost.roc` uses when sealing grants. `localhost` matches only `localhost` (not `127.0.0.1` or `::1` unless those are also granted).
2. `localhost` connects directly to `::1` and then `127.0.0.1` with no DNS lookup. Any other name goes to `nw_endpoint_create_host`.
3. Swift starts the connection and returns, and the job parks at the connection's event with `connect_timeout` as its deadline (`Ms(Engine.Milliseconds)` clamped to `U32.max`). `ready` opens it. `failed` ends it with the mapped error. `waiting` (waiting for a network path change) fails immediately with its error: a job with a deadline does not sit out a path change.
4. When `zl_event_wait` returns `2` (deadline), the function calls `nw_connection_force_cancel`, unpins/closes the slot, and answers `TimedOut`.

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

Trust. `connect_tls!` sets a minimum of TLS 1.2 and a verify block. The block takes the `SecTrust`, sets `SecPolicyCreateSSL(true, host)` so the name checked is the one the app connected to, and for `SystemAnd(pemBytes)` validates that `pemBytes` decodes to 1..64 certificates (at most 1 MiB PEM total) and calls `SecTrustSetAnchorCertificates` followed by `SecTrustSetAnchorCertificatesOnly(trust, false)` so the system's anchors remain trusted. Empty or malformed PEM, or more than 64 certificates, answers `InvalidRoots` before any connection starts. It evaluates with `SecTrustEvaluateWithError` and maps expired/not-yet-valid to `Expired`, name mismatch to `NameMismatch`, untrusted/no chain to `UnknownIssuer`, and anything else to `HandshakeFailed(code)`. The PEM decoder and code mapping live in `host/core/TcpTrust.swift` with no Network.framework dependency so unit tests run directly. Trust evaluation may fetch a missing intermediate certificate from outside the grant; the manual documents this.

Reading and writing:

- The inbox is a list of the chunks as they arrived, with an offset into the first and the position up to which it was searched for a line end. So taking a line moves no byte of the rest, and a receive searches only what is new. One hosted call answers as many whole lines as the inbox has, up to 64 KiB, and `lines` gives them one at a time.
- One `nw_connection_receive` is outstanding at a time, for at least 1 byte and at most what the inbox has room for (`1 MiB - inbox.count`). When the inbox is full, no receive is issued so TCP flow control pushes back on the peer.
- `read!(max)`: `max == 0` returns `Ok([])` immediately (after checking `WrongContext` and `Closed`); `max > 1_048_576` returns `Err(TooLarge({ limit: 1_048_576 }))`. Otherwise it answers from the inbox when non-empty, or parks at the event with `io_timeout`. A read that times out leaves its receive outstanding (Network.framework cannot cancel a single receive), and late bytes buffer in the inbox for the next read without loss or duplication.
- `lines`: a line is found in the inbox by the host (`\n` or `\r\n` stripped), decoded strictly via `Str.from_utf8` (`BadUtf8` on invalid UTF-8); a line without an ending past 1 MiB returns `TooLarge({ limit: 1_048_576 })`.
- `write!(bytes)`: empty `bytes == []` returns `Ok({})` (after checking `WrongContext` and `Closed`); larger writes send 64 KiB chunks and park for each completion within one overall `io_timeout`. A write that times out or is stopped force-cancels and closes the connection, because partial write extent is unknown.
- The peer's clean end (`isComplete`) leaves the connection half-closed: reads drain the inbox and then answer `Closed`, while writes continue until the system refuses one.

Closing. A connection is a resource of kind 24 (`docs/wire-numbers.adoc`), `Sending.moves`. `close!`, a drop, the job's return and a stop all call `nw_connection_cancel`, or `nw_connection_force_cancel` for a stop, and none of them waits. `HostResource.close()` never calls `zl_event_free` directly; the `ZlEvent` `deinit` frees the event (via thread-safe, non-parking `zl_event_free`) only once the connection resource and every in-flight Network.framework callback closure have released their references. The record stays until the `cancelled` state arrives on the queue, and a completion that lands after the close finds a closed record and discards its bytes.

Bounds:

| Bound | Value | Past it |
|---|---|---|
| Open connections, in the app | 64 | `TooManyConnections` |
| Open connections, in one job | 16 | `TooManyConnections` |
| One read, one line, the inbox | 1 MiB (1,048,576 bytes) | `TooLarge` |
| One send | 64 KiB | next chunk |
| Extra roots | 1..64 certificates (max 1 MiB PEM) | `InvalidRoots` |
| `connect_timeout` default | 5 s (`Ms(5_000)`) | `TimedOut` |
| `io_timeout` default | 30 s (`Ms(30_000)`) | `TimedOut` |

Windows allows 16,384 connections and 256 for one job (`roc-native-windows`). The numbers here stay lower while the raised `RLIMIT_NOFILE` floor is validated across GUI deployments.

Connections are made directly (`nw_parameters_set_prefer_no_proxy`), so the endpoint the grant checked is the endpoint reached.

In a spec, a granted connect answers `Unavailable(NoFixture)` and opens nothing, unless the spec has `(live-effects tcp)`, which makes its connections real as `(live-effects http)` does its requests. "Replay TCP connections from fixtures in specs" gives a spec connections to play.

A first connection to an address on the local network raises macOS's consent alert, whose sentence comes from `usage.local_network` in "Write App Transport Security exceptions and usage strings from macos.json".

## Modelling

Quint, two models.

`models/tcp_policy.qnt` follows `roc-native-windows/models/tcp_policy.qnt`, with this host's shell. Its state is the sealed grant and three connect attempts, each with ghost fields for what it touched. Its actions are `connect` (context check, endpoint check, policy check), `resolve` and `open` (a socket, or the spec's answer). It checks that each grant form (`Exact`, `AnyHostOn`, `AnyEndpoint`) admits what it names and nothing more whatever the list's order, that written variants of one host meet in one canonical form, that port `0` and `"*"` strings are refused at seal/connect, that `localhost` admits neither loopback address and is never looked up, and that a denied, invalid-endpoint, or wrong-context connect takes no slot, asks no resolver, opens no socket and reaches no fixture.

`models/tcp_connection.qnt` is new and models `host/core/TcpState.swift`, a value type that holds one connection's state with no Network.framework in it. State: a phase (`Connecting`, `Open`, `PeerEnded`, `Closing`, `Closed`), the inbox, whether a receive is outstanding, the bytes the peer has sent (a ghost sequence), the bytes handed to Roc, whether the connection's event is set, whether the job is parked at it and with what deadline, the job's stop flag, and how many times cancel was called. Actions, named as the type's transitions: `start`, `stateReady`, `stateWaiting`, `stateFailed`, `read`, `receiveCompleted` (bytes, end or error), `write`, `sendCompleted`, `closeBang`, `dropBox`, `jobReturns` and `stateCancelled`. The wait is in the vocabulary of `models/worker_pool.qnt`: `park` (the job waits at the connection's event), `wake` (a completion sets the event), `resume` with its cause (the event, the deadline or a stop), `stopRequest` (the main thread) and `stopped` (the job unwinds). Its `step` calls each action directly inside `any { … }` with matching `nondet` parameter names, and the queue's actions, the job's and the main thread's interleave freely. It checks:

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

Validated from captures, both models. Under `ROC_HOST_OBSERVE=lossless`, for `tcp_connection`, the executor running the job records `start`, `read`, `write`, `closeBang`, `dropBox` and `jobReturns`. The connection queue records `stateReady`, `stateWaiting`, `stateFailed`, `receiveCompleted`, `sendCompleted` and `stateCancelled`, each while it holds the record's lock, with byte counts and an error's domain and code as integers and never a byte of the stream. The wait's records are the runtime's, the ones `models/worker_pool.qnt` is checked against: `park` and `resume` on the executor running the job, `wake` on the thread that sets the event, `stopRequest` on the main thread and `stopped` on the executor where the job unwinds. This model reads them by the job's number and adds none of its own. A completion is the crossing that is split: `receiveCompleted` or `sendCompleted`, with the `wake` it causes, is the posted half, and `resume` is the delivered half. A job can park on one executor and resume on another, so a record names the job and never the thread. Neither an executor nor the queue is made to wait for the recorder; their records are taken as the pool's are, and Network.framework's own threads are never asked to record. The model takes the inbox bound, the chunk size and the two caps as constants and defines `restore` and `matches` (with `Observe.snapshot`). For `tcp_policy`, the executor running the job records `connect` with the outcome of its checks, `resolve` and `open`; nothing crosses a thread, and the sealed grant is a constant. Captures for both come from the live specs of the fixture `tests/apps/tcp`.

roc-star. `tests/star/tcp/correctness.roc` is new and checks the Roc that decides the grant and endpoints. Its generators make host names in every written variant (case, a trailing dot, brackets, IPv4, IPv6, wildcard strings, whitespace/control bytes), ports (`0..65535`) and grant lists. It holds six properties: canonicalising is idempotent; two spellings of one host have one canonical form and `Host.from_quote` agrees with `Host.from_str`; `Port.from_u16` rejects `0` and accepts `1..65535` while `Port` ordering (`is_lt`, `is_lte`, `is_gt`, `is_gte`) matches `U16` ordering; `Exact`, `AnyHostOn` and `AnyEndpoint` admit exactly what a reference written as a plain loop admits (and reject wildcard strings and port `0` at seal); shuffling a grant list changes no answer; every answer code decodes to one tag (including `BadUtf8` on invalid UTF-8 lines), and `to_inspect` on `Host`, `Port`, and `Connection` formats readable summaries without exposing raw handle tokens. `tests/star/tcp/perf.roc` is a `Star.suite` of `Bench.workload`s: sealing a grant of n endpoints, checking one endpoint against n, and decoding a read of n bytes, each `max_growth: Linear`. The feature has no example, so no app suite is added; the fixture's few helpers have `expect`s.

## Tests

The gate opens no socket to another machine. It has a small server on `127.0.0.1` (`tests/tool/`), started for the specs that need it, which greets, echoes, sends as many lines as it is asked for, waits, ends, cuts short or resets. It speaks TLS with a committed certificate whose root the fixture passes as `SystemAnd`, so no keychain is involved.

- Specs of the fixture `tests/apps/tcp`: a connect to an endpoint outside the grant shows `NotGranted`; port `0` or empty host shows `InvalidEndpoint`; a granted connect shows `Unavailable(NoFixture)`; a connect from the page or a preparation shows `WrongContext`.
- Specs with `(live-effects tcp)`, in the gate: a greeting over TCP and over TLS, an echo, 1,000 lines, a peer that ends, and a read stopped by Cancel. Their captures are what the models and the queries read.
- `expect`s with `##` doc comments beside `Tcp.roc` and `GrantHost.roc` cover `Port.from_u16`, `Port.from_numeral`, `Port` ordering (`is_lt`, `is_lte`, `is_gt`, `is_gte`), `Host.from_str`, `Host.from_quote`, `to_inspect` (`Port`, `Host`, `Connection`), `Grants.tcp` seal rejections (port `0`, `"*"` wildcard, `>64` endpoints), and wire error/line decoders.
- `host/tests/TcpTests.swift` runs the real transport against a listener the test opens on `127.0.0.1` in its own process: an echo, empty `write!([])`, `read!(0)`, `read!(1_048_577)` (`TooLarge`), invalid UTF-8 line (`BadUtf8`), a peer that ends, a reset, a refused port, a read past its deadline, and 65 connections for the cap.
- `host/tests/TcpTrustTests.swift` evaluates committed certificate chains with no connection: one valid under a committed root, one expired, one for another name, one from an unknown issuer, empty PEM, >64 PEM certs, and PEM that does not decode (`InvalidRoots`).
- `host/tests/TcpTests.swift` parks 64 jobs, each in a read on its own connection to a listener on `127.0.0.1`, and checks that the process has fewer than 32 threads, that a compute job answers meanwhile, and that every read answers when the listener writes. It also drops a connection's last box during a parked read and checks that the connection closes once when the read ends, cancels a parked read to verify `_longjmp` unwind and `nw_connection_force_cancel`, and closes connections while Network.framework callbacks are in flight to verify `ZlEvent` ARC lifetime against `zl_event_set`/`zl_event_free` races under ASan and TSan.
- `tests/apps/tcp/tests/live/` holds specs that reach real servers. They are outside the gate and run by hand.

## Documentation

- `docs/services.adoc` gains "TCP and TLS" under/after "Workers" (reference): `Port` (`from_u16`, `from_numeral`, ordering, `to_inspect`), `Host` (`from_str`, `from_quote`, `to_inspect`), `Connection` (`to_inspect`), `connect_tls!` and `connect!`; the two timeouts and their defaults; every tag with one line; `roots`; `chunks` and `lines` (and `BadUtf8`); the 1 MiB and 64 KiB bounds; when a connection closes.
- `docs/connections.adoc` gains "Talk to a server over TCP" (how-to): connect with TLS, read a greeting, show lines as they arrive with a stream whose updates carry only what the window shows ("Stream updates from a worker task to the page"), word each failure for a person. No example carries this feature, so the page includes its code from `tests/apps/tcp/src/` with `[specs=…]` and links to the reference.
- `docs/grants.adoc`, "Select grants", gains "Grant TCP endpoints" (how-to): the three forms, narrowest first, port `1..65535` rules, no string wildcards, and that the check is on the name as written.
- `docs/architecture-services.adoc` gains "TCP and TLS" under "Workers" (explanation): the transport choice, which part is Zig (`host/zig/src/tcp.zig`) and which is Swift (`host/effects/Tcp.swift`), the ARC-managed `ZlEvent` wrapper (and thread-safe non-parking `zl_event_free`), `zl_event_wait`, the serial queue, `TcpState` guarded by `Synchronization.Mutex<State>`, the receive rule, the trust check (`TcpTrust`) and the error table. Two Mermaid diagrams: a connection's states, and one read as a sequence across the job's coroutine, Swift's start function and the connection queue, with the park and the resume marked. `docs/architecture-build.adoc`, "Linker inputs" lists Network and Security among the libraries a binary loads.
- `docs/security.adoc` (explanation): what the TLS check covers, that it cannot be turned off, and that the system may fetch intermediates from hosts outside the grant.
- `docs/specs.adoc`, "Setup" (reference): `(live-effects tcp)`.
- `docs/wire-numbers.adoc` (reference): handle kind 24 and the answer codes.
- `docs/conventions.adoc`, "The models" (reference), `models/README.md`, and `docs/checking.adoc` (how-to): the two models, their captures and the suites join the lists.
- `docs/search-config.tsv`: add `term` rows for `Tcp`, `connect!`, `connect_tls!`, `Grants.tcp`, `Tcp.Port`, and `Tcp.Host`.
- Release notes: "A worker job can open TCP and TLS connections with `Tcp`. Needs `Grants.tcp`."

## Examples

This ships with a fixture and no example. None of the nine apps opens a socket of its own, so an author meets TCP in the manual's how-to, and the gate exercises it in the fixture `tests/apps/tcp`: a contrived screen with a host, a port, a TLS switch, Connect, and a log that shows what the server sent or the tag of the failure. The fixture grants `AnyEndpoint`, which the how-to says is right for a tool whose user names the server and wrong for most apps.

The how-to includes the fixture's task code, so that code is written to be read: comments say what each call is about to do, why `connect_tls!` comes first, and what to change to speak another protocol.

## Decisions

- Adopt the shared ARC-managed `ZlEvent` (`host/workers/ZlEvent.swift`, defined in `workers/06`) retained by both the connection resource and every in-flight Network.framework callback closure so `HostResource.close()` never frees the underlying `zl_event` racing `zl_event_set`.
- Synchronize connection state with `Synchronization.Mutex<State>` instead of a raw inline `os_unfair_lock`, avoiding Swift value-type copy and exclusivity undefined behaviour.
- Keep `ConnectProps` typed with `host : Str` and `port : U16` for `roc-native-windows` parity, while giving `Tcp.Host` (`from_quote`, `to_inspect`), `Tcp.Port` (`from_numeral`, `is_lt`/`is_lte`/`is_gt`/`is_gte`, `to_inspect`), and `Tcp.Connection` (`to_inspect`) additive static-dispatch methods for compile-time validated literals and debugging.
- Build on Network.framework and Security C functions (`nw_connection_*`, `sec_protocol_options_*`, `SecTrust*`) instead of BSD sockets + Secure Transport (legacy, capped at TLS 1.2) or Swift `NWConnection` (mangled Swift ABI symbols with no per-symbol documentation pages for `host/interfaces.json`).
- Bypass system proxies via `nw_parameters_set_prefer_no_proxy`, because `Grants.tcp` authorizes the target endpoint directly and routing through a system proxy would contact an ungranted proxy server.
- Land with caps of 64 connections per app and 16 per job alongside the raised `RLIMIT_NOFILE` floor from `workers/05`; raising the caps further can follow once descriptor headroom is validated under full workload suites.

## Performance

- **What can grow:** bytes read and written, lines in a stream, chunks the peer splits them into, connections (to 64) and jobs parked on them. One line or read must not cost more because the inbox holds more, and a parked connection costs no thread or wakeup.
- **Record:** the live specs of `tests/apps/tcp`. Add a scenario in `bench/app`, against the same server, that reads 64 KiB, 1 MiB and 16 MiB as lines, and parks 1, 8 and 64 connections.
- **Expected cost:** one park and one resume at most for each receive the job waits on, none for data already in the inbox. Each byte is copied once into the inbox and once into Roc. One allocation for each chunk or line returned, and one hosted call for each 64 KiB of short lines. Writes of 64 KiB, and no turns while a job waits.
- **Look for:** the inbox scanned from its start for a newline after every receive, or shifted after every line, both quadratic; a receive of one byte at a time; and a timer or poll in place of the event.
- **Queries:** `workers`, `allocations`, `resources` (threads and CPU while parked) and `transitions`, whose lossless records count receives, parks and byte sizes.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Tcp.roc`, `platform/TcpHost.roc`, `platform/Grants.roc`, and `platform/GrantHost.roc` expose opaque `Connection` (including `to_inspect`), `Port` (`1..65535`, `from_numeral`, `is_lt`/`is_lte`/`is_gt`/`is_gte`, `to_inspect`), `Host` (`from_str`, `from_quote`, `to_inspect`), `ConnectProps` (preserving Windows-compatible `host : Str`, `port : U16`), `connect!`, `connect_tls!`, `read!`, `write!`, `chunks`, `lines`, `close!` (`Try({}, [WrongContext])`), and `Grants.tcp` (rejecting port `0`, string wildcards, and `>64` endpoints at seal).
- [ ] `host/interfaces.json` adds Network (21 symbols), Security (10 symbols), and `libSystem` `dispatch_data_*` symbols with developer.apple.com / libdispatch evidence and zero Apple SDK material; `blueprint run build -- host --reproduce` passes for `arm64mac` and `x64mac`.
- [ ] `host/zig/include/zl.h` (via `host/bridging.h`), `host/zig/src/tcp.zig`, `host/effects/Tcp.swift`, `host/core/TcpState.swift`, `host/core/TcpTrust.swift`, and regenerated `host/RocGlueCore.swift` / `host/RocGlueTcp.swift` pass `Build.defined_for_zig` and `Build.park_check`, use the shared ARC-managed `ZlEvent` (`host/workers/ZlEvent.swift`, retained by both the connection resource and every in-flight Network.framework callback closure), synchronize state with `Synchronization.Mutex<State>` instead of raw inline `os_unfair_lock`, and enforce `WrongContext` (`254`), `NotGranted` (`253`), `HandleKind` `24` pin-during-wait and `_longjmp` unwind on stop, 1 MiB read/line/inbox bounds, 64 KiB write chunks, strict `Str.from_utf8` lines, and TLS >= 1.2 trust evaluation (`System` / `SystemAnd`).
- [ ] `models/tcp_policy.qnt` and `models/tcp_connection.qnt` pass `quint test` and `quint run --mbt`; `host/tests/Tcp{ConnectionModel,PolicyModel,Bounds,Trust,}Tests.swift` pass under plain/ASan/TSan (including 64 parked readers on <32 threads, drop-during-wait, close-racing-callback `ZlEvent` lifetime, and stop unwind); capture validation passes on the live specs of `tests/apps/tcp`, which the gate runs against its own server.
- [ ] `tests/star/tcp/{correctness,perf}.roc` (`max_growth: Linear`), `tests/apps/tcp` specs, and `docs/` (`services`, `connections`, `grants`, `architecture-services`, `architecture-build`, `security`, `wire-numbers`, `conventions`, `checking`, `models/README.md`, `docs/search-config.tsv`) pass `blueprint run check` and `blueprint run docs`.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent (`roc-native-windows`): `platform/Tcp.roc`, `platform/TcpHost.roc`, `host/src/effects/tcp/`, `host/crates/host-net/` and its `tests/`, `host/crates/host-policy/src/tcp.rs`, `models/tcp_policy.qnt`, `docs/architecture.adoc` ("Effects that wait", "TCP and TLS"), `docs/apps.adoc` ("Grant TCP endpoints", "Open TCP connections"), `examples/tcp`.
- https://developer.apple.com/documentation/network/nw_connection_receive(_:_:_:_:)
- https://developer.apple.com/documentation/network/nw_connection_state_t
- https://developer.apple.com/documentation/network/nw_connection_force_cancel(_:)
- https://developer.apple.com/documentation/network/nw_error_domain_t
- https://developer.apple.com/documentation/security/sec_protocol_options_set_verify_block(_:_:_:)
- https://developer.apple.com/documentation/security/sectrustsetanchorcertificatesonly(_:_:)
- https://developer.apple.com/documentation/security/sectrustevaluatewitherror(_:_:)
- https://developer.apple.com/documentation/security/secure-transport (legacy; TLS 1.2 at most)
