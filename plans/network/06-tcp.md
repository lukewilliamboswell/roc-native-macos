---
title: Open TCP and TLS connections from a worker job with `Tcp`
area: network
kind: feature
size: L
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Let a worker job wait without holding a pool slot", "Give a job's handles kinds, caps and a close when the job ends", "Add Grants and refuse services an app did not declare", "Check host state machines with Quint models in the gate"]
needs_roc_signals_release: no
touches: [platform/Tcp.roc, platform/TcpHost.roc, platform/Grants.roc, platform/GrantHost.roc, platform/main.roc, host/zig/include/zl.h, host/zig/src/tcp.zig, host/zig/src/wait.zig, host/zig/src/timers.zig, host/workers/WorkerThread.swift, host/workers/WaitBoard.swift, models/worker_pool.qnt, host/effects/Tcp.swift, host/core/TcpState.swift, host/core/TcpTrust.swift, host/core/GrantTable.swift, host/core/HandleTable.swift, glue/SwiftGlue.roc, scripts/src/Build.roc, scripts/src/HostModules.roc, host/interfaces.json, host/PROVENANCE.md, host/tests/, models/tcp_policy.qnt, models/tcp_connection.qnt, tests/star/tcp/, tests/apps/tcp, tests/tool/, cli/Spec.roc, scripts/src/Spec.roc, observatory/queries/, bench/app, docs/]
---

A worker job can connect to a server over TCP, with TLS or without, read and write with deadlines, and match on why any step failed. That is what a mail check, a Redis or LDAP client, or any protocol that HTTP does not cover needs. Today nothing in the platform opens a socket for an app. The work lands in four commits, plain TCP first (see "Commits").

## Proposed API

The module keeps the names and the shape of `roc-native-windows/platform/Tcp.roc`.

```roc
Tcp := [].{
	## A TCP port from 1 to 65,535.
	Port :: U16.{ from_u16, from_numeral, to_u16, is_lt, is_lte, is_gt, is_gte, to_inspect, is_eq, to_hash }

	## A host name or IP literal in one written form.
	Host :: Str.{ from_str, from_quote, to_str, to_inspect, is_eq, to_hash }

	ConnectProps := {
		host : Str,
		port : U16,
		## Covers the name lookup, every address tried and the TLS handshake.
		connect_timeout : [Ms(Engine.Milliseconds)] ?? Ms(5_000),
		## The longest one read or write waits.
		io_timeout : [Ms(Engine.Milliseconds), Unlimited] ?? Ms(30_000),
		## The authorities a TLS server may chain to: the Mac's, or the
		## Mac's and these PEM certificates, at most 64.
		roots : [System, SystemAnd(List(U8))] ?? System,
	}

	## What macOS reported for a failure that has no tag of its own.
	Cause : [Posix(I32), Dns(I32), Tls(I32), NoFixture]

	ConnectError : [
		NotGranted, InvalidEndpoint, NameNotFound, Refused, Unreachable,
		LocalNetworkDenied, TimedOut, TooManyConnections({ limit : U64 }),
		Unavailable(Cause), WrongContext,
	]

	TlsError : [UnknownIssuer, Expired, NameMismatch, InvalidRoots, HandshakeFailed(I32)]

	## `ConnectError` and `Tls(TlsError)`.
	ConnectTlsError : [Tls(TlsError), …]

	## `Closed`: the peer ended cleanly, or the connection was closed.
	## `Truncated`: a TLS peer ended without saying so, so what arrived may
	## be cut short.
	IoError : [Closed, Truncated, Reset, TimedOut, TooLarge({ limit : U64 }), Unavailable(Cause), WrongContext]

	## `IoError` and `BadUtf8`.
	LineError : [BadUtf8, …]

	connect! : ConnectProps => Try(Connection, ConnectError)
	connect_tls! : ConnectProps => Try(Connection, ConnectTlsError)

	## A connection of the host. It closes at `close!`, when its last copy is
	## dropped, and when the job that opened it ends.
	Connection :: { handle : EngineHost.HostHandle }.{
		## At most `max` bytes, up to 1 MiB. Empty only when `max` is 0.
		read! : Connection, U64 => Try(List(U8), IoError)

		## Send every byte. `Ok` says that macOS has them all, not that the
		## peer does.
		write! : Connection, List(U8) => Try({}, IoError)

		## Chunks of at most 64 KiB until the peer ends. A failure is the last item.
		chunks : Connection -> Stream(Try(List(U8), IoError))

		## Lines of at most 1 MiB, without `\n` or `\r\n`.
		lines : Connection -> Stream(Try(Str, LineError))

		## Close now. What `write!` accepted still reaches the peer.
		close! : Connection => Try({}, [WrongContext])

		to_inspect : Connection -> Str
	}
}
```

```roc
grants = Grants.use([Grants.workers, Grants.tcp({ endpoints: [Exact("imap.example.com", 993)] })])

greeting = Worker.task({
	name: "example.org/mail/greeting",
	run!: |host| {
		connection = Tcp.connect_tls!({ host, port: 993 }) ? |problem| Connect(problem)
		bytes = connection.read!(4096) ? |problem| Read(problem)
		connection.close!() ? |problem| Close(problem)
		Ok(Str.from_utf8_lossy(bytes))
	},
})
```

`Grants.tcp : { endpoints : List([Exact(Str, U16), AnyHostOn(U16), AnyEndpoint]) } -> Grant`. A list has at most 64 entries, and an empty one admits nothing. The seal refuses port 0, a host that is empty, malformed or a wildcard string, and brings each host into the written form that `connect!` uses: lower case, no trailing dot, no IPv6 brackets.

What differs from Windows:

- `Cause` says which of three sources a signed code comes from. `NoFixture` replaces code 160.
- `roots` replaces `extra_roots`, because the style guide has no `None` tag and the new names say that the Mac's authorities stay.
- `InvalidEndpoint`, `InvalidRoots` and `LocalNetworkDenied` are tags of their own. The last is macOS's local network privacy, which Windows does not have.
- `start_tls!` and connections that move are network/08 and network/09.

## Transport

Network.framework carries plain TCP and TLS, through its C functions. TLS decides it:

- Secure Transport works over a socket of our own, but it is legacy and stops at TLS 1.2.
- Zig's TLS client takes a bundle of authorities or no check. It has no place where macOS could judge the certificate, so we would maintain a fork, and a security fix would need a release of every app.
- With Network.framework there for TLS, sockets for plain TCP would be a second transport with its own lookup, address choice, errors and model. zio's sockets have another fault: a socket stays with the event loop that first waited for it, and that loop runs only between tasks, so a job that computes would delay another job's bytes.

Its price is a callback on a queue for each receive. The captures of the first commit show what that costs. `Tcp.roc` and `TcpHost.roc` name nothing of the transport, so it can be changed beneath them.

`start_tls!` was the open question, and a small program outside this tree answered it on macOS 26.3 against a local server: a framer above TCP carries the plain phase, `nw_framer_prepend_application_protocol` adds TLS to the running connection, and the data after it is protected by TLS 1.3. Bytes that arrive with the server's go-ahead are seen before the switch and can be refused. The same program showed three things that this plan uses:

- The stack from `nw_parameters_create` and the functions for its protocols connects, so the macros over data symbols are not needed.
- A refused certificate leaves the connection in `waiting` with a TLS error. It does not reach `failed`.
- `import Network` brings no Swift overlay of its own. It does name weak links to other Swift libraries, which the build's audit has to judge.

macOS 15 is our floor, and the program has not run there. The first step of network/08 runs it on the gate's runner. None of the commits below depends on that: plain TCP and `lines` have no TLS, and `connect_tls!` has TLS in its stack from the start. If adding TLS to a running connection failed on macOS 15, only network/08 would change. `start_tls!` would then answer with a tag on the systems that can't do it, or need TLS of our own above the plain connection, and that choice would be made before it is built.

## Host work

**Catalog.** Each function's evidence is its public page on developer.apple.com. Nothing comes from SDK files. The reviewer of the catalog sees this list before it changes.

- Commit 1, Network: `nw_parameters_create`, `nw_parameters_copy_default_protocol_stack`, `nw_parameters_set_prefer_no_proxy`, `nw_protocol_stack_set_transport_protocol`, `nw_tcp_create_options`, `nw_tcp_options_set_no_delay`, `nw_endpoint_create_host`, `nw_connection_create`, `nw_connection_set_queue`, `nw_connection_set_state_changed_handler`, `nw_connection_start`, `nw_connection_send`, `nw_connection_receive`, `nw_connection_cancel`, `nw_connection_force_cancel`, `nw_connection_copy_current_path`, `nw_path_get_unsatisfied_reason`, `nw_content_context_create`, `nw_error_get_error_domain`, `nw_error_get_error_code`. From libSystem: `dispatch_data_create`, `dispatch_data_apply`, `dispatch_data_get_size`. The path functions tell `LocalNetworkDenied` from other failures. Every send needs a content context, and the ready-made ones are data symbols, so the host creates one.
- Commit 3, Network: `nw_protocol_stack_prepend_application_protocol`, `nw_tls_create_options`, `nw_tls_copy_sec_protocol_options`. Security: `sec_protocol_options_set_verify_block`, `sec_protocol_options_set_min_tls_protocol_version`, `sec_protocol_options_set_tls_server_name`, `sec_trust_copy_ref`, `SecPolicyCreateSSL`, `SecTrustSetPolicies`, `SecCertificateCreateWithData`, `SecTrustSetAnchorCertificates`, `SecTrustSetAnchorCertificatesOnly`, `SecTrustSetNetworkFetchAllowed`, `SecTrustEvaluateWithError`.

**Waiting.** The hosted functions are `roc_tcp_*`, in Zig in `host/zig/src/tcp.zig`. The glue and `Build.park_check` learn the prefix beside `roc_wait_` and `roc_stream_`. Each is a loop over `zl_event_wait`, as for a job that reads a file: a Swift function uses what has come, asks for more and returns the event to wait for, or none when there is an answer. No Swift frame is on the stack during the wait. A call has one deadline, fixed when it starts. An event that a late completion set costs one more look.

A read waits first, and allocates its list when the bytes are there. A job that waits therefore holds no memory for the read, and gives up its place in the pool at once. The wait has a park kind of its own, `ZL_PARK_PEER`, beside the one for a piece of a file. It always gives up its place, counts on the wait board as a wait for something outside the app, so the job is not at rest and `(advance-time …)` can't move past it, and it has a deadline. That deadline runs on the Mac's own time, also when a spec holds the clock, because the peer does too.

**The connection.** `host/core/TcpState.swift` is a value with no Network.framework in it: the phase, what was received and not read, the receive and the send that are under way, and how each side ended. It is behind a mutex that is never held during a wait. Reading and writing keep separate state, a separate event and a separate pin, so that a reader and a writer can later share one connection (see "Reading while sending").

Each connection has a serial queue of its own. A callback holds the connection's record and its events, so a close can't free what a callback still sets. The record goes when the `cancelled` state has arrived and the last callback has run. The handle's slot and its place in the limits are free as soon as the close has been asked for, so a job that closes and connects at once never finds the limit taken by its own connection.

**Connecting.** The order is context, endpoint, grant, then a slot, then the lookup. A refused call takes no slot and asks no resolver. `localhost` matches only itself in a grant. Network.framework tries every address of a name before it reports a refusal: a trial connected to `localhost` with a listener on `127.0.0.1` alone, and a host test keeps that. Proxies are not used, so the endpoint that was granted is the one reached.

`waiting` is not always a failure. When the app first connects to an address on the local network, macOS asks the person and can hold the connection in `waiting` meanwhile, and it goes on by itself once they allow it ([TN3179](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)). So a connect fails at once for a refusal, an unknown name or a TLS error, and otherwise waits until its deadline. If the path then says that the local network was denied, the answer is `LocalNetworkDenied`, and else that of the last error, or `TimedOut`. The person can take longer than the 5 seconds of `connect_timeout`, so the manual gives a longer one for addresses on the local network.

| Domain and code | Tag |
|---|---|
| POSIX `ECONNREFUSED` | `Refused` |
| POSIX `ENETUNREACH`, `EHOSTUNREACH`, `ENETDOWN`, at the deadline | `Unreachable` |
| POSIX `ETIMEDOUT` | `TimedOut` |
| POSIX `ECONNRESET`, `EPIPE` on a read or write | `Reset` |
| DNS, no such name or record | `NameNotFound` |
| TLS, when the trust check refused | the trust check's own tag |
| TLS, anything else | `Tls(HandshakeFailed(code))` |
| anything else | `Unavailable(…)` |

**Reading.** A receive starts only when a read finds nothing kept, never ahead of one. It takes at least 1 byte and at most 64 KiB, and one at a time is under way. So a connection that nobody reads holds nothing in the app, or what one receive left after a short read. macOS's own buffers fill, and TCP holds the peer back.

- `read!` and `chunks` keep the received `dispatch_data` as it is, with an offset. The job copies from it into its Roc list with `dispatch_data_apply`, which takes data in several parts without joining it first. Each byte is copied once.
- `lines` needs more, because a line can be 1 MiB. While a line read waits, receives go on until the line is whole or passes 1 MiB, which answers `TooLarge`. What was received goes into one buffer that doubles, so a peer that sends a byte at a time costs no object for each. That is a second copy, for lines only. The search goes on from where it stopped, and one hosted call answers as many whole lines as there are, up to 64 KiB.
- A read that times out leaves its receive under way, and its bytes are for the next read.
- `read!(0)` answers no bytes, and more than 1 MiB is `TooLarge`.
- A peer that ends leaves writing open. Reads give what is left and then `Closed`.

**Writing.** `write!` sends pieces of 64 KiB, one at a time, and copies each into a `dispatch_data`. A write that times out or is stopped closes the connection, because nobody knows how much left. A peer that doesn't read makes a write end at its deadline. The connection sets no-delay, because `write!` already sends whole values, and without it two small writes and a read can wait for the peer's delayed acknowledgement.

**Closing.** As on Windows, a close is orderly: after `close!`, a dropped last box or a job that ends, macOS still delivers what `write!` accepted, and then the end. The app holds none of it. Only a job that is stopped and a write that failed cut the connection off with a reset (`nw_connection_force_cancel`). A trial wrote 1 MiB to a slow peer and called `nw_connection_cancel` at once. The peer got every byte and a clean end, so no final message is needed.

**Before an upgrade.** A connection that may be upgraded (network/08) has its framer for the plain phase, and that takes nothing from macOS until a read asks. So no receive is under way when `start_tls!` looks for unread bytes, and the look and the switch are one step on the connection's queue. The state has this as a third way to receive, beside a kept object and a line buffer. Commit 1 has only the first.

**Trust.** `connect_tls!` asks for TLS 1.2 or later. The check uses `SecTrust` with the SSL policy for the name that the app asked for. `SystemAnd` adds its certificates, and the Mac's stay trusted. There is no way to turn the check off. It does not run on the connection's queue: at most four checks run at once and the others wait, with the connection's deadline running, so many handshakes don't each take a thread. Its answer after a cancel is dropped.

The check does not fetch from the network (`SecTrustSetNetworkFetchAllowed`), because the server's certificate would choose the host, and that host is in no grant. A server that leaves out an intermediate certificate is then `UnknownIssuer`. The manual says so, and that `roots` can supply the missing one.

**Handles.** The kind is 24. In commit 1 it is `.stays` and a page can hold none. Commit 4 makes it `.moves`. A connection never enters a preparation or a kept input.

**Limits.**

| Limit | Value | Past it |
|---|---|---|
| Connections of one job | 256, as on Windows and as many as a job has handles | `TooManyConnections` |
| Connections of the app | chosen in commit 1 from what a waiting and a full connection cost in memory and descriptors | `TooManyConnections` |
| One read, one line | 1 MiB | `TooLarge` |
| Held for a connection that nobody reads | what is left of one receive, under 64 KiB | no receive starts |
| Certificates in `roots` | 64, and 1 MiB of PEM | `InvalidRoots` |

`TooManyConnections` gives the number of connections that the job could hold beside its other handles, or the app's limit when that was reached.

**Specs.** A granted connect in a spec answers `Unavailable(NoFixture)` and opens nothing. `(live-effects tcp)` and `(live-effects)` make connections real. `(advance-time …)` doesn't bring a live connection's timeout, which comes by the Mac's own time. Network/07's fixtures put it on the spec's clock.

**Launch.** An app that uses no TCP pays nothing for Network.framework, because AppKit already loads it in every app. The commit compares the launch of an app with no grants before and after.

## Reading while sending

A chat, mail or push client has to send at once while it waits for the server. One job waits for one thing at a time, so in the first version it would have to read with a short timeout, and `io_timeout` is fixed at connect. "Read and write one TCP connection from two jobs" (network/10) removes that: `halves!` turns a `Connection` into a `Reader` and a `Writer`, which move to two jobs. Nothing in this plan's API changes for it, because the two sides already have their own state, event and pin, and `halves!` is a new method whose results are new types. It follows network/09, which brings the moving. Until it lands, the manual shows a server that answers each request.

## Commits

1. **Plain TCP.** `Grants.tcp`, `connect!`, `read!`, `write!`, `chunks`, `close!`, the first catalog list, both models, the fixture app, the server for the gate, `(live-effects tcp)`, the counters, the bench and the manual.
2. **Lines.** `lines`, its buffer in the state and the model, and its bench.
3. **TLS.** `connect_tls!` and `roots`, the second catalog list, `TcpTrust.swift` with tests of certificate chains that need no connection, the bench of handshakes and the security chapter.
4. **Connections that move.** network/09, which deletes that plan.

network/07, network/08 and network/10 follow. Each commit deletes from this file what it built, and the third deletes the file.

## Modelling

Quint. `models/tcp_policy.qnt` follows the one of Windows: each form of grant admits what it names whatever the list's order, written variants of a host meet in one form, and a refused connect takes no slot, no lookup and no socket.

`models/tcp_connection.qnt` models `TcpState`, with the job's waits as `models/worker_pool.qnt` has them. The peer sends, ends and resets at any step. It checks:

- what Roc reads is what the peer sent, in order, with nothing lost or repeated, also across a read that timed out;
- at most one receive and one send are under way;
- no receive starts without a read that wants it, and what is held never passes one receive, or the line's limit while a line read waits;
- a completion is never lost: a job that waits after it goes on at once;
- the connection is cancelled once, whichever close came first, and nothing after that reaches Roc;
- a read and a write that wait at once never take each other's event;
- when the job has ended, each of its connections is closing or closed.

`host/tests/TcpConnectionModelTests.swift` and `TcpPolicyModelTests.swift` replay traces and take a seeded walk. The lossless capture records the same steps with byte counts and never a byte of the stream, and the live specs' captures are checked against the model.

roc-star: `tests/star/tcp/correctness.roc` checks the written form of hosts, the ports, that a grant list admits what a plain loop admits, and that every answer code has one tag. `perf.roc` holds the seal, the check and the decoding of a read to `max_growth: Linear`.

## Tests

The gate opens no socket to another machine. A small server on `127.0.0.1` (`tests/tool/`) greets, echoes, sends pieces and waits for an acknowledgement of each, stops reading, ends, cuts short and resets. It reports the bytes it could send over a second connection. It is written in Zig, with the pinned compiler, and shares no code with the host. For TLS it has committed certificates whose root the fixture passes in `roots`, so no keychain is involved.

- Specs of `tests/apps/tcp` without live effects: `NotGranted`, `InvalidEndpoint`, `NoFixture`, and `WrongContext` on the page and in a preparation. With `(live-effects tcp)`: an echo, a peer that ends, a read stopped by Cancel, then 1,000 lines and a line of 1 MiB that comes in small parts, then a greeting over TLS.
- Host tests with a listener in the same process: 1 MiB written to a slow peer and closed at once, which arrives whole, by `close!`, by a dropped box and by the end of the job, and a reset instead when the job is stopped; two small writes for each answer, without a delay; `localhost` with a listener on one address; a reset, a refused port, a read and a write past their deadlines, the limits, a last box dropped during a read, a stop during each wait, and closes that race callbacks, under both sanitizers.
- `host/tests/TcpTrustTests.swift`: a good chain, an expired one, one for another name, one with an unknown issuer, one without its intermediate, no PEM, too many certificates, and an answer after a cancel.

## Performance

What can grow: bytes read and written, how the peer splits them, lines, connections, and handshakes at once. New counters go into the existing capture: bytes received and sent, receives, sends, bytes copied by the host, and the most bytes and objects held.

Benches in `bench/app`, each at three sizes, with the server above:

- **Reading** 64 KiB, 1 MiB and 16 MiB in pieces that are each acknowledged, so the counts are exact. One Roc list for each chunk, each byte copied once, at most one wait for each piece, and no turn of the page while the job waits. The host's own allocations for a receive are counted.
- **Writing** the same sizes. Each byte copied once, one piece under way.
- **Waiting** on 1, 16 and 256 connections. The threads don't grow, nothing wakes while nothing arrives, no place in the pool is held, and a job that computes still answers. The same again with peers that send without end, after one short read each, so every buffer is full. The memory and descriptors of both decide the app's limit.
- **A slow reader.** The page falls behind, the stream's queue fills, and the job stops reading. macOS may buffer 4 MiB on each side, so the server sends without end, and the bench waits until it can send no more. The host holds at most one receive, whatever the server has sent.
- **Lines** (commit 2) of 16 bytes and of 1 MiB, whole and in small parts. The bytes searched and copied grow with the bytes received.
- **Handshakes** (commit 3), 1, 16 and 64 at once. No more than four threads check certificates.

Look for a receive of few bytes while many wait, a search that starts again from the line's start, and a wait or a wake for each line.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Documentation

`docs/services.adoc` (the reference), `docs/connections.adoc` ("Talk to a server over TCP", with code from the fixture), `docs/grants.adoc` (the three forms, narrowest first), `docs/architecture-services.adoc` (the transport, the queues, one read as a sequence), `docs/architecture-build.adoc` (the libraries), `docs/security.adoc` (what TLS checks, and that nothing is fetched), `docs/specs.adoc` (`(live-effects tcp)`), `docs/wire-numbers.adoc`, `docs/captures.adoc` (the counters), `models/README.md` and the release note. No example opens a socket, so an author meets TCP in the manual.

## Acceptance Criteria

- [ ] The API above works for plain TCP, lines and TLS, each landed by its own commit with the gate green.
- [ ] The catalog has the listed functions with their public pages as evidence, was reviewed before it changed, and has nothing from SDK files.
- [ ] Both models hold, their traces replay against the host's code, and the live specs' captures pass.
- [ ] The captures of the benches show what "Performance" asks, and the commit names the largest costs that remain.
- [ ] The app's limit of connections is chosen from a measured cost, and the manual gives it.
- [ ] The manual has the chapters above.

## References

- Windows: `platform/Tcp.roc`, `platform/TcpHost.roc`, `host/src/effects/tcp/`, `host/crates/host-net/`, `models/tcp_policy.qnt`, `docs/architecture.adoc` ("Effects that wait", "TCP and TLS").
- https://developer.apple.com/documentation/network/nw_connection_receive(_:_:_:_:)
- https://developer.apple.com/documentation/network/nw_framer_prepend_application_protocol(_:_:)
- https://developer.apple.com/documentation/security/sectrustsetnetworkfetchallowed(_:_:)
- https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy
