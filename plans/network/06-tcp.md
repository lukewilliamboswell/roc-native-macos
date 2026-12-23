---
title: Read lines and use TLS with `Tcp`
area: network
kind: feature
size: L
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Let a worker job wait without holding a pool slot", "Give a job's handles kinds, caps and a close when the job ends", "Add Grants and refuse services an app did not declare", "Check host state machines with Quint models in the gate"]
needs_roc_signals_release: no
touches: [platform/Tcp.roc, platform/TcpHost.roc, host/zig/src/tcp.zig, host/workers/TcpConnection.swift, host/workers/HostedTcp.swift, host/core/TcpState.swift, host/core/TcpTrust.swift, host/interfaces.json, host/PROVENANCE.md, host/observe/, host/tests/, models/tcp_connection.qnt, models/captures/, tests/star/tcp/, tests/apps/tcp, tests/tool/tcp_server.zig, bench/app, docs/]
---

A worker job can connect to a server over plain TCP, read and write with deadlines, and match on why a step failed ([TCP](../../docs/services.adoc#tcp)). Two things are missing for a mail check or an LDAP client: lines, and TLS. They land in the commits below.

## Proposed API

What `platform/Tcp.roc` gains, with the names of `roc-native-windows/platform/Tcp.roc`:

```roc
Tcp := [].{
	ConnectProps := {
		…
		## The authorities a TLS server may chain to: the Mac's, or the
		## Mac's and these PEM certificates, at most 64.
		roots : [System, SystemAnd(List(U8))] ?? System,
	}

	## `Tls` is new.
	Cause : [Posix(I32), Dns(I32), Tls(I32), NoFixture]

	TlsError : [UnknownIssuer, Expired, NameMismatch, InvalidRoots, HandshakeFailed(I32)]

	## `ConnectError` and `Tls(TlsError)`.
	ConnectTlsError : [Tls(TlsError), …]

	## `Truncated` is new: a TLS peer ended without saying so, so what
	## arrived may be cut short.
	IoError : [Truncated, …]

	## `IoError` and `BadUtf8`.
	LineError : [BadUtf8, …]

	connect_tls! : ConnectProps => Try(Connection, ConnectTlsError)

	Connection :: … .{
		## Lines of at most 1 MiB, without `\n` or `\r\n`.
		lines : Connection -> Stream(Try(Str, LineError))
	}
}
```

`connect_timeout` also covers the TLS handshake.

What differs from Windows:

- `roots` replaces `extra_roots`, because the style guide has no `None` tag and the new names say that the Mac's authorities stay.
- `InvalidRoots` is a tag of its own.
- `start_tls!` and connections that move are network/08 and network/09.

## Transport

Network.framework carries TLS as it carries plain TCP ([TCP connections](../../docs/architecture-services.adoc#tcp)). Secure Transport is legacy and stops at TLS 1.2. Zig's TLS client takes a bundle of authorities or no check, and has no place where macOS could judge the certificate.

`start_tls!` was the open question, and a small program outside this tree answered it on macOS 26.3 against a local server: a framer above TCP carries the plain phase, `nw_framer_prepend_application_protocol` adds TLS to the running connection, and the data after it is protected by TLS 1.3. Bytes that arrive with the server's go-ahead are seen before the switch and can be refused. The same program showed that a refused certificate leaves the connection in `waiting` with a TLS error. It does not reach `failed`.

macOS 15 is our floor, and the program has not run there. The first step of network/08 runs it on the gate's runner. None of the commits below depends on that: `lines` has no TLS, and `connect_tls!` has TLS in its stack from the start. If adding TLS to a running connection failed on macOS 15, only network/08 would change. `start_tls!` would then answer with a tag on the systems that can't do it, or need TLS of our own above the plain connection, and that choice would be made before it is built.

## Host work

**Catalog.** Each function's evidence is its public page on developer.apple.com. Nothing comes from SDK files. The reviewer of the catalog sees this list before it changes.

- Commit 3, Network: `nw_protocol_stack_prepend_application_protocol`, `nw_tls_create_options`, `nw_tls_copy_sec_protocol_options`. Security: `sec_protocol_options_set_verify_block`, `sec_protocol_options_set_min_tls_protocol_version`, `sec_protocol_options_set_tls_server_name`, `sec_trust_copy_ref`, `SecPolicyCreateSSL`, `SecTrustSetPolicies`, `SecCertificateCreateWithData`, `SecTrustSetAnchorCertificates`, `SecTrustSetAnchorCertificatesOnly`, `SecTrustSetNetworkFetchAllowed`, `SecTrustEvaluateWithError`.

A TLS error ends a connect at once, as a refusal does.

| Domain and code | Tag |
|---|---|
| TLS, when the trust check refused | the trust check's own tag |
| TLS, anything else | `Tls(HandshakeFailed(code))` |

**Lines.** A line can be 1 MiB, so a line read goes on receiving until the line is whole or passes 1 MiB, which answers `TooLarge`. What was received goes into one buffer that doubles, so a peer that sends a byte at a time costs no object for each. That is a second copy, for lines only. The search goes on from where it stopped, and one hosted call answers as many whole lines as there are, up to 64 KiB.

**Before an upgrade.** A connection that may be upgraded (network/08) has its framer for the plain phase, and that takes nothing from macOS until a read asks. So no receive is under way when `start_tls!` looks for unread bytes, and the look and the switch are one step on the connection's queue. The state has this as a third way to receive, beside a kept object and a line buffer. Only the first exists so far.

**Trust.** `connect_tls!` asks for TLS 1.2 or later. The check uses `SecTrust` with the SSL policy for the name that the app asked for. `SystemAnd` adds its certificates, and the Mac's stay trusted. There is no way to turn the check off. It does not run on the connection's queue: at most four checks run at once and the others wait, with the connection's deadline running, so many handshakes don't each take a thread. Its answer after a cancel is dropped.

The check does not fetch from the network (`SecTrustSetNetworkFetchAllowed`), because the server's certificate would choose the host, and that host is in no grant. A server that leaves out an intermediate certificate is then `UnknownIssuer`. The manual says so, and that `roots` can supply the missing one.

**Handles.** Commit 4 makes the kind `.moves`. A connection never enters a preparation or a kept input.

**Limits.** One line has at most 1 MiB, or answers `TooLarge`. `roots` has at most 64 certificates in 1 MiB of PEM, or answers `InvalidRoots`.

## Reading while sending

A chat, mail or push client has to send at once while it waits for the server. One job waits for one thing at a time, so in the first version it would have to read with a short timeout, and `io_timeout` is fixed at connect. "Read and write one TCP connection from two jobs" (network/10) removes that: `halves!` turns a `Connection` into a `Reader` and a `Writer`, which move to two jobs. Nothing in this plan's API changes for it, because the two sides already have their own state, event and pin, and `halves!` is a new method whose results are new types. It follows network/09, which brings the moving. Until it lands, the manual shows a server that answers each request.

## Commits

2. **Lines.** `lines`, its buffer in the state and the model, its bench, and the check of live captures against the model.
3. **TLS.** `connect_tls!` and `roots`, the second catalog list, `TcpTrust.swift` with tests of certificate chains that need no connection, the bench of handshakes and the security chapter.
4. **Connections that move.** network/09, which deletes that plan.

network/07, network/08 and network/10 follow. Each commit deletes from this file what it built, and the third deletes the file.

## Modelling

Commit 2 adds the line buffer to `models/tcp_connection.qnt`: what is held never passes the line's limit while a line read waits, no line is lost or repeated across a read that timed out, and the search never starts again from the line's start. Commit 3 adds the trust check, whose answer after a cancel changes nothing.

Commit 2 also closes a gap that plain TCP left. The model is checked against `TcpState` and never against what macOS does in a real run, such as the order in which it reports a failure and the last bytes. So the lossless capture records each step of a connection with its counts and never a byte, and `test-models` checks the captures of the live specs, as it does for the delivery of streams.

`tests/star/tcp/` checks that the lines of a stream are those of its bytes however they were split, that every new answer code has one tag, and that their cost is linear.

## Tests

The server of the gate, `tests/tool/tcp_server.zig`, learns to send lines and to speak TLS. It has committed certificates whose root the fixture passes in `roots`, so no keychain is involved.

- Specs of `tests/apps/tcp`: 1,000 lines and a line of 1 MiB that comes in small parts, then a greeting over TLS.
- `host/tests/TcpTrustTests.swift`: a good chain, an expired one, one for another name, one with an unknown issuer, one without its intermediate, no PEM, too many certificates, and an answer after a cancel.

## Performance

What can grow: lines, how the peer splits them, and handshakes at once. The counters are those of plain TCP, and the bytes that a line read copies twice.

Benches in `bench/app`, each at three sizes:

- **Lines** (commit 2) of 16 bytes and of 1 MiB, whole and in small parts. The bytes searched and copied grow with the bytes received.
- **Handshakes** (commit 3), 1, 16 and 64 at once. No more than four threads check certificates.

Look for a search that starts again from the line's start, and a wait or a wake for each line.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Documentation

`docs/services.adoc` (the reference, whose warning about bytes that are not encrypted goes), `docs/connections.adoc` (reading lines, and TLS as the first choice), `docs/security.adoc` (what TLS checks, and that nothing is fetched), `docs/architecture-services.adoc`, `docs/architecture-build.adoc` (the libraries), `docs/wire-numbers.adoc`, `docs/captures.adoc` and the release note.

## Acceptance Criteria

- [ ] The API above works, each part landed by its own commit with the gate green.
- [ ] The catalog has the listed functions with their public pages as evidence, was reviewed before it changed, and has nothing from SDK files.
- [ ] The model holds, its traces replay against the host's code, and the captures of the live specs of plain TCP, lines and TLS pass against it.
- [ ] The captures of the benches show what "Performance" asks, and the commit names the largest costs that remain.
- [ ] The manual has the chapters above.

## References

- Windows: `platform/Tcp.roc`, `platform/TcpHost.roc`, `host/src/effects/tcp/`, `host/crates/host-net/`, `models/tcp_policy.qnt`, `docs/architecture.adoc` ("Effects that wait", "TCP and TLS").
- https://developer.apple.com/documentation/network/nw_framer_prepend_application_protocol(_:_:)
- https://developer.apple.com/documentation/security/sectrustsetnetworkfetchallowed(_:_:)
