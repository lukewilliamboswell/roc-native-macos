---
title: Upgrade a plain connection to TLS with `start_tls!`
area: network
kind: feature
size: M
depends_on: ["Open TCP and TLS connections from a worker job with `Tcp`", Replay TCP connections from fixtures in specs]
needs_roc_signals_release: no
touches: [platform/Tcp.roc, platform/TcpHost.roc, platform/main.roc, host/zig/src/tcp.zig, host/Tcp.swift, host/TcpState.swift, host/TcpFramer.swift, host/roc_swift_abi.h, host/RocGlue.swift, host/interfaces.json, host/tests/, models/tcp_connection.qnt, tests/star/tcp/, cli/Fixture.roc, tests/apps/tcp, docs/connections.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/ui.adoc, docs/security.adoc]
---

A job can start a connection in the clear, run a protocol's own negotiation and then switch it to TLS: SMTP submission on port 587, IMAP on 143, LDAP, PostgreSQL. After "Open TCP and TLS connections from a worker job with `Tcp`" a connection is plain for its whole life (`connect!`) or TLS from its first byte (`connect_tls!`), so none of those protocols can be spoken securely.

## Proposed API

```roc
ConnectProps := {
	...
	## Whether `start_tls!` may be called on a connection `connect!` opens.
	upgrade : [Never, StartTls] ?? Never,
}

## `UnreadPlaintext`: bytes arrived before the upgrade and were not
## read. They would be taken as protected, so nothing was sent and the
## connection is still plain. A failed handshake closes the connection.
StartTlsError : [
	Tls(TlsError),
	UnreadPlaintext({ bytes : U64 }),
	AlreadyTls,
	NotUpgradable,
	Closed,
	Truncated,
	Reset,
	TimedOut,
	Unavailable(Cause),
	WrongContext,
]

Connection :: { handle : EngineHost.HostHandle }.{
	...
	## Upgrade to TLS, checking the certificate against the name
	## connected to and the connection's `roots`. The handshake has the
	## connection's `connect_timeout`.
	start_tls! : Connection => Try({}, StartTlsError)
}
```

```roc
connection = Tcp.connect!({ host, port: 587, upgrade: StartTls }) ? |problem| Connect(problem)
greeting = read_reply!(connection)?
connection.write!("EHLO client.example\r\n".to_utf8()) ? |problem| Io(problem)
capabilities = read_reply!(connection)?
connection.write!("STARTTLS\r\n".to_utf8()) ? |problem| Io(problem)
go_ahead = read_reply!(connection)?
connection.start_tls!() ? |problem| Upgrade(problem)
```

One thing differs from Windows, where any plain connection can be upgraded (`platform/Tcp.roc`, `start_tls!`): a connection says at connect that it may upgrade, and `start_tls!` on one that did not answers `NotUpgradable`. Network.framework can add TLS to a running connection only from a protocol that was placed in its stack when it was created, so the host has to know at connect. See the first open question.

## Host work

This issue starts with a prototype, because the sequence below works by report and is not documented as a whole. Apple documents each function. The order comes from two Apple Developer Forums threads (129901 and 129962), where developers found it by trial and no Apple engineer confirmed it. The prototype is a host test that upgrades a connection to a local server on the pinned macOS. If it does not hold there, this issue stops with that finding, since the one other route, Secure Transport, is legacy and stops at TLS 1.2.

The route is a framer, Network.framework's way to add a protocol of one's own above TCP:

1. For `upgrade: StartTls` the host builds the connection's stack with a framer from `nw_framer_create_definition` above TCP. Its start block answers `nw_framer_start_result_will_mark_ready`, which Apple documents as keeping the connection from becoming ready until `nw_framer_mark_ready` is called. The start block running is the host's sign that TCP is connected, and `connect!` answers then.
2. In the plain phase the framer moves the bytes. Its input handler reads with `nw_framer_parse_input` into the connection's inbox, and `write!` sends with `nw_framer_write_output` from a block scheduled by `nw_framer_async`. The inbox bound and the line rule are unchanged. When a read makes room in the inbox, Swift's collect function schedules another parse with `nw_framer_async` and returns.
3. `start_tls!` schedules one block on the framer's context. The block checks the inbox: if it holds unread bytes it answers `UnreadPlaintext` and does nothing else. Otherwise it calls `nw_framer_prepend_application_protocol` with TLS options built as `connect_tls!` builds them, then `nw_framer_pass_through_input`, `nw_framer_pass_through_output` and `nw_framer_mark_ready`. The check and the switch are one block, so no plaintext is parsed between them.
4. The connection's `ready` state then means the handshake is done, and reads and writes use `nw_connection_receive` and `nw_connection_send` as a `connect_tls!` connection does. A `failed` state is mapped through the trust check's result, and the connection is closed.

The `UnreadPlaintext` rule is a security rule. A server, or someone between the app and the server, can send bytes right after the go-ahead; a client that reads them after the handshake treats an attacker's plaintext as the server's protected answer. Windows refuses the same way (`host/crates/host-net`, the StartTLS guard).

A second `start_tls!`, or one on a `connect_tls!` connection, is `AlreadyTls`.

Threads. One hosted function is new, `TcpHost.start_tls! : U64 => List(U8)`, a Zig function beside the others in `host/zig/src/tcp.zig`. It pins the connection's slot, asks Swift to schedule the block of step 3 on the framer's context, which returns at once, and parks at the connection's event with `connect_timeout` as its deadline. The framer's blocks run on the connection's serial queue, `roc-native-macos.tcp`. The block that refuses, and the `ready` or `failed` state that ends the handshake, each write the record and set the event. A wait that ends on the deadline or on a stop force-cancels the connection, as a connect's does.

Catalog. Network gains 11 functions in `host/interfaces.json`, each with its page on developer.apple.com as evidence: `nw_framer_create_definition`, `nw_framer_create_options`, `nw_framer_set_input_handler`, `nw_framer_parse_input`, `nw_framer_write_output`, `nw_framer_async`, `nw_framer_prepend_application_protocol`, `nw_framer_pass_through_input`, `nw_framer_pass_through_output`, `nw_framer_mark_ready` and `nw_framer_mark_failed_with_error`. `nw_framer_prepend_application_protocol` needs macOS 10.15, below this platform's floor of macOS 15.

## Modelling

Quint. `models/tcp_connection.qnt` gains three phases, `PlainUpgradable`, `Upgrading` and `Protected`, and the actions `framerStarted`, `framerInput`, `framerOutput`, `startTls`, `switchToTls`, `handshakeDone` and `handshakeFailed`. The peer may send at any step, the go-ahead's trailing bytes included. It checks, beside the invariants it has:

- `invNoPlaintextReadAsProtected`: no byte that arrived before `switchToTls` is handed to Roc after it;
- `invCheckAndSwitchAreOne`: no `framerInput` runs between the inbox check and `switchToTls`;
- `invNoClearWriteAfterSwitch`: once `startTls` is accepted, no byte Roc writes leaves in the clear;
- `invUpgradeOnce`: a connection is switched at most once;
- `invFailedUpgradeCloses`: after `handshakeFailed` the connection is `Closed` and every later call answers `Closed`.

Witness runs to keep: `bytesAfterGoAheadRefusedTest`, `readThenUpgradeTest`, `stopDuringHandshakeTest`, `handshakeFailsThenReadTest`, `secondStartTlsTest`, `notUpgradableTest`. `host/tests/TcpConnectionModelTests.swift` gains the actions and the six witness runs as cases of the same names, and `host/tests/TcpStartTlsGuardTests.swift` generates arrival orders around the upgrade, as the guard's tests in `roc-native-windows/host/crates/host-net/tests/conn.rs` do.

Validated from captures, as the model already is. The framer's blocks run on the connection queue, which records `framerStarted`, `framerInput`, `framerOutput`, `switchToTls`, `handshakeDone` and `handshakeFailed` while it holds the record's lock. The executor running the job records `startTls`. The upgrade is a split crossing: `startTls` on the executor is the posted half and `switchToTls` on the queue the delivered half, with the count of unread bytes it found as an argument, so the validator checks `invCheckAndSwitchAreOne` on a real run. The job's `park` and `resume` around the handshake are the runtime's records, as for a read. `restore` and `matches` gain the three phases. Captures come from the prototype's host test against a local listener; the fixture's `starttls` specs run the scripted peer.

roc-star. `tests/star/tcp/correctness.roc` gains `StartTlsError` in its answer generator, so every code decodes to one tag and `UnreadPlaintext`'s count survives. No workload is added to `tests/star/tcp/perf.roc`: the Roc here is one decoder. The SMTP reply reader the fixture uses is a few lines with `expect`s; with no example there is no app suite to extend.

## Tests

- The fixture format gains one line, `starttls ok`, `expired`, `unknown-issuer`, `name-mismatch` or `failed N`, Windows' line of that name. `send` bytes before it that the app has not read make `start_tls!` answer `UnreadPlaintext`.
- Specs in the fixture `tests/apps/tcp`: a mail server that greets, lists `STARTTLS`, gives the go-ahead and upgrades; one whose certificate has expired at the upgrade; one that sends bytes after the go-ahead, which shows `UnreadPlaintext`.
- The same fixture calls `start_tls!` on a connection opened without `upgrade: StartTls` and shows `NotUpgradable`.
- The prototype stays as a test in `host/tests/` that upgrades a connection to a listener in its own process, with a committed test certificate and its root given as `SystemAnd`. If a listener with a certificate needs a keychain item, the test moves to `tests/apps/tcp/tests/live/` and runs by hand.

## Documentation

- `docs/ui.adoc`, "TCP and TLS" (reference): `upgrade`, `start_tls!` and each tag of `StartTlsError`.
- `docs/connections.adoc`, "Talk to a server over TCP" (how-to), gains "Upgrade with StartTLS": the SMTP exchange step by step, and the rule to read everything the server sent before upgrading. Its code is included from `tests/apps/tcp/src/`.
- `docs/specs.adoc`, "Setup", "Fixture files", "TCP" (reference): the `starttls` line.
- `docs/architecture-services.adoc`, "TCP and TLS" (explanation): the framer, the four steps, where the sequence comes from and why the check and the switch are one block. A Mermaid sequence diagram shows the upgrade between the job, the framer on the connection queue and the server.
- `docs/security.adoc` (explanation): the `UnreadPlaintext` rule and the attack it stops.
- Release notes: "`Tcp.Connection.start_tls!` upgrades a connection opened with `upgrade: StartTls`."

## Examples

This ships with a fixture and no example. The fixture `tests/apps/tcp` gains a Mail preset that runs the exchange above against port 587 and logs each reply and the result of the upgrade. The task that does it is the code "Upgrade with StartTLS" includes, with comments that say why each reply is read to its last line before the next command, and what changes for IMAP or LDAP.

## Open questions

- Should a connection declare at connect that it may upgrade? Recommendation: yes. The alternative is a framer on every plain connection, which keeps Windows' shape exactly and removes `upgrade` and `NotUpgradable`, but puts every plain connection's bytes through the sequence that is known only by report.
- If the prototype fails on macOS 15, is StartTLS dropped? Recommendation: yes, until Network.framework documents a way. Secure Transport should not be linked.

## References

- Windows precedent: `platform/Tcp.roc` (`start_tls!`, `StartTlsError`), `host/src/effects/tcp/`, `host/crates/host-net/src/conn.rs`, `docs/spec-runner.adoc` (`starttls OUTCOME`) in roc-native-windows.
- https://developer.apple.com/documentation/network/nw_framer_prepend_application_protocol(_:_:)
- https://developer.apple.com/documentation/network/nw_framer_start_result_t
- https://developer.apple.com/documentation/network/nw_framer_mark_ready(_:)
- https://developer.apple.com/documentation/network/nw_framer_pass_through_input(_:)
- https://developer.apple.com/forums/thread/129901
- https://developer.apple.com/forums/thread/129962
- https://developer.apple.com/documentation/security/secure-transport
