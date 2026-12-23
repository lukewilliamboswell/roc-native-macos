---
title: Upgrade a plain connection to TLS with `start_tls!`
area: network
kind: feature
size: M
depends_on: ["Open TCP and TLS connections from a worker job with `Tcp`", Replay TCP connections from fixtures in specs]
needs_roc_signals_release: no
touches: [platform/Tcp.roc, platform/TcpHost.roc, platform/main.roc, host/zig/include/zl.h, host/zig/src/tcp.zig, host/bridging.h, host/effects/Tcp.swift, host/core/TcpState.swift, host/effects/TcpFramer.swift, host/roc_swift_abi.h, host/RocGlue.swift, host/interfaces.json, host/tests/, models/tcp_connection.qnt, tests/star/tcp/, cli/Fixture.roc, tests/apps/tcp, docs/connections.adoc, docs/services.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/security.adoc, docs/wire-numbers.adoc, docs/search-config.tsv]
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

One thing differs from `roc-native-windows`, where any plain connection can be upgraded (`roc-native-windows/platform/Tcp.roc`, `start_tls!`): a connection declares `upgrade: StartTls` at connect, and calling `start_tls!` on one opened with `upgrade: Never` answers `NotUpgradable`. Network.framework can prepend TLS to a running connection only when a framer was placed in its protocol stack at creation, so the host must know at `connect!`.

## Host work

A small program outside the tree has shown the sequence below on macOS 26.3 against a local server: the plain phase, the switch, and an echo protected by TLS 1.3. It has not run on macOS 15, our floor. So the first step here is that program as `host/tests/TcpStartTlsTests.swift`, on the gate's macOS 15 runner. If it fails there, nothing of network/06 changes. `start_tls!` would then answer with a tag on the systems that can't do it, or need TLS of our own above the plain connection, and that is decided before more is built. Secure Transport is not an answer, because it is legacy and stops at TLS 1.2.

The route is a framer (`host/effects/TcpFramer.swift`), Network.framework's mechanism for adding a protocol above TCP:

1. For `upgrade: StartTls`, `host/effects/Tcp.swift` builds the connection's stack with a framer from `nw_framer_create_definition` above TCP. Its start block returns `nw_framer_start_result_will_mark_ready`, keeping the connection from becoming ready until `nw_framer_mark_ready` is called. When the start block runs, TCP is connected and `connect!` answers `Ok(connection)`.
2. In the plain phase, the framer moves bytes. Its input handler reads via `nw_framer_parse_input` when a read asks for bytes, and hands them to `TcpState` (`host/core/TcpState.swift`) as a receive does, and `write!` sends via `nw_framer_write_output` inside a block scheduled by `nw_framer_async` (completing synchronously on the framer queue before waking `write!`, so no plaintext write remains buffered or half-sent when `write!` returns to Roc). The bound on what is kept and the line rule are unchanged. A read that finds nothing kept schedules the parse via `nw_framer_async`.
3. `start_tls!` checks `WrongContext` (`254`, page or `prepare!`), `Closed`, `AlreadyTls` (for `connect_tls!` or a second `start_tls!`), and `NotUpgradable` (`upgrade: Never`) first, then pins the slot (`HandleKind` `24`) and schedules one block on the framer's context via `nw_framer_async`. The block looks at what `TcpState` keeps and at what the framer holds: if unread plaintext bytes are present or a peer FIN arrived with unread bytes, it answers `UnreadPlaintext({ bytes })` and leaves the connection plain. Otherwise, inside that same block, it calls `nw_framer_prepend_application_protocol` with TLS options built identically to `connect_tls!` (minimum TLS 1.2, `SecPolicyCreateSSL`, `System` / `SystemAnd` anchors), then `nw_framer_pass_through_input`, `nw_framer_pass_through_output`, and `nw_framer_mark_ready`. Because the look for unread bytes and the protocol switch run sequentially inside one `nw_framer_async` block on the connection's queue, no `nw_framer_parse_input` can execute between them.
4. The connection's `ready` state signals that the TLS handshake succeeded (`Protected` phase), and subsequent reads and writes use `nw_connection_receive` and `nw_connection_send` as a `connect_tls!` connection does. A refused certificate leaves the connection in `waiting` with a TLS error and never reaches `failed`, so both states end the handshake. The error maps through `TcpTrust` (`Tls(...)`, `Reset`, `Truncated`, or `Unavailable`), closes the connection, and sets the event so all subsequent calls return `Closed`.

The `UnreadPlaintext` rule stops StartTLS injection attacks where a server or active attacker pipelines bytes right after the plaintext go-ahead; reading them after the handshake would treat attacker plaintext as authenticated TLS data (`roc-native-windows/host/crates/host-net` StartTLS guard).

Threads. One hosted function joins `host/zig/src/tcp.zig`: `TcpHost.start_tls! : U64 => List(U8)` (`roc_tcp_start_tls`, excluded from `RocHostedFunctions`). `host/zig/include/zl.h` (included by `host/bridging.h`) declares `@_cdecl("zl_host_tcp_start_tls")` and `zl_host_tcp_poll_start_tls`, paired with unreachable `zl.h` calls in `host/effects/TcpFramer.swift` / `Tcp.swift` verified by `Build.defined_for_zig`. `roc_tcp_start_tls` verifies context (`WrongContext` `254`), pins the connection's `HandleTable` slot, calls `zl_host_tcp_start_tls` to schedule step 3 on the framer's context (returning immediately without holding locks across the park), and parks on `zl_event_wait(event, connect_timeout_ms)`. On return `0`, it re-checks `TcpState` under lock via `zl_host_tcp_poll_start_tls`; on `2` (handshake timeout), it force-cancels and closes the connection and answers `TimedOut`; on `1` (job stop), it force-cancels, unpins, and unwinds via `_longjmp`. All framer callbacks run on the connection's queue.

Catalog. Network gains 11 functions in `host/interfaces.json`, each with its page on developer.apple.com as evidence (zero Apple SDK `.tbd` or header material): `nw_framer_create_definition`, `nw_framer_create_options`, `nw_framer_set_input_handler`, `nw_framer_parse_input`, `nw_framer_write_output`, `nw_framer_async`, `nw_framer_prepend_application_protocol`, `nw_framer_pass_through_input`, `nw_framer_pass_through_output`, `nw_framer_mark_ready`, and `nw_framer_mark_failed_with_error`. `nw_framer_prepend_application_protocol` requires macOS 10.15+, well below this platform's macOS 15 floor.

## Modelling

Quint. `models/tcp_connection.qnt` gains three phases (`PlainUpgradable`, `Upgrading`, `Protected`) and actions `framerStarted`, `framerInput`, `framerOutput`, `startTls`, `switchToTls`, `handshakeDone` and `handshakeFailed` (called directly in `step`'s `any { ... }` with matching `nondet` names). The peer may send at any step, including trailing bytes after the go-ahead. It checks:

- `invNoPlaintextReadAsProtected`: no byte that arrived before `switchToTls` is handed to Roc after it;
- `invCheckAndSwitchAreOne`: no `framerInput` runs between the look for unread bytes and `switchToTls`;
- `invNoClearWriteAfterSwitch`: once `startTls` is accepted, no byte Roc writes leaves in the clear;
- `invUpgradeOnce`: a connection is switched at most once (`AlreadyTls` on a second call);
- `invFailedUpgradeCloses`: after `handshakeFailed` or handshake `TimedOut`, the connection is `Closed` and every later call answers `Closed`.

Witness runs to keep: `bytesAfterGoAheadRefusedTest`, `readThenUpgradeTest`, `stopDuringHandshakeTest`, `handshakeFailsThenReadTest`, `secondStartTlsTest`, `notUpgradableTest`. `host/tests/TcpConnectionModelTests.swift` gains the actions and the six witness runs as cases of the same names, and `host/tests/TcpStartTlsGuardTests.swift` generates arrival orders around the upgrade, matching `roc-native-windows/host/crates/host-net/tests/conn.rs`.

Validated from captures, as the model already is. Under `ROC_HOST_OBSERVE=lossless`, the framer's blocks run on the connection's queue, which records `framerStarted`, `framerInput`, `framerOutput`, `switchToTls`, `handshakeDone` and `handshakeFailed` while holding the record's lock. The executor running the job records `startTls`. The upgrade is a split crossing: `startTls` on the executor is the posted half and `switchToTls` on the queue is the delivered half, with the unread byte count as an argument, so the validator checks `invCheckAndSwitchAreOne` on real runs. The job's `park` and `resume` around the handshake use the runtime's records. `restore` and `matches` gain the three phases. Captures come from the live specs of `tests/apps/tcp`; its other `starttls` specs run the scripted peer.

roc-star. `tests/star/tcp/correctness.roc` gains `StartTlsError` in its answer generator, so every code decodes to one tag and `UnreadPlaintext({ bytes })` survives intact. No workload is added to `tests/star/tcp/perf.roc`: the Roc here is one decoder. The SMTP reply reader the fixture uses has `expect`s with `##` doc comments.

## Tests

- `cli/Fixture.roc` and the `tcp` fixture format gain `starttls ok`, `expired`, `unknown-issuer`, `name-mismatch` or `failed N`, matching `roc-native-windows/docs/spec-runner.adoc`. Unread `send` bytes before `starttls` make `start_tls!` answer `UnreadPlaintext({ bytes })`.
- Specs in the fixture `tests/apps/tcp`: a mail server that greets, lists `STARTTLS`, gives the go-ahead and upgrades; one whose certificate has expired at the upgrade; one that sends bytes after the go-ahead, which shows `UnreadPlaintext`; one calling `start_tls!` twice (`AlreadyTls`); one calling `start_tls!` on `connect!` without `upgrade: StartTls` (`NotUpgradable`); and one calling `start_tls!` from the page (`WrongContext`).
- `host/tests/TcpStartTlsTests.swift` holds what the program showed, against a listener in the same process:
  - a good chain upgrades, and the bytes after it arrive;
  - an unknown issuer and another name are each refused with their own tag at once, although the connection is in `waiting`, and no byte of the app's leaves after the refusal;
  - bytes that come in one piece with the go-ahead, and bytes that come just after it and before the switch, answer `UnreadPlaintext`, and no handshake begins;
  - a handshake that passes `connect_timeout`, and a stop during one, close the connection.
- The gate's loopback server gains StartTLS, with its committed certificate and root. Specs with `(live-effects tcp)` upgrade against it, so a capture has the real handshake: `startTls`, `switchToTls` and `handshakeDone`.

## Documentation

- `docs/services.adoc`, "TCP and TLS" (reference): `upgrade`, `start_tls!` and each tag of `StartTlsError`.
- `docs/connections.adoc`, "Talk to a server over TCP" (how-to), gains "Upgrade with StartTLS": the SMTP exchange step by step, and the rule to read everything the server sent before upgrading. Its code is included from `tests/apps/tcp/src/` with `[specs=…]`.
- `docs/specs.adoc`, "Setup", "Fixture files", "TCP" (reference): the `starttls` line.
- `docs/architecture-services.adoc`, "TCP and TLS" (explanation): the framer (`TcpFramer.swift`), the four steps, and why the check and the switch are one block. A Mermaid sequence diagram shows the upgrade between the job, the framer on the connection queue and the server.
- `docs/security.adoc` (explanation): the `UnreadPlaintext` rule and the injection attack it stops.
- `docs/wire-numbers.adoc`: `roc_tcp_start_tls` and `StartTlsError` answer codes.
- `docs/search-config.tsv`: add `term` row for `start_tls!`.
- Release notes: "`Tcp.Connection.start_tls!` upgrades a connection opened with `upgrade: StartTls`."

## Examples

This ships with a fixture and no example. The fixture `tests/apps/tcp` gains a Mail preset that runs the exchange above against port 587 and logs each reply and the result of the upgrade. The task that does it is the code "Upgrade with StartTLS" includes, with comments that say why each reply is read to its last line before the next command, and what changes for IMAP or LDAP.

## Decisions

- Require `upgrade: StartTls` at connect time (`upgrade : [Never, StartTls] ?? Never` on `ConnectProps`) rather than wrapping every plain TCP connection in a framer. Wrapping every plain connection puts ordinary non-TLS traffic through an undocumented framer path, whereas opt-in keeps plain connections simple and gives explicit `NotUpgradable` feedback.
- Run the program on macOS 15 before anything else here is built, and do not fall back to Secure Transport.

## Performance

- **What can grow:** bytes in the plain phase, reads after the upgrade and connections upgrading together. A connection that never asks for `StartTls` must cost what it cost before.
- **Record:** the live and scripted `starttls` specs in `tests/apps/tcp`. Add a scenario in `bench/app` that moves 64 KiB, 1 MiB and 16 MiB after an upgrade against the loopback server, with and without the framer.
- **Expected cost:** one park and one resume for the handshake, one switch, and one trust evaluation. Plain connections have no framer, so their counts do not change (`compare`). After the switch, copies and allocations for each read match `connect_tls!`.
- **Look for:** an extra copy of every byte through the framer after the switch, a parse scheduled when no read asks or in a loop, and the roots' certificates decoded again for the upgrade.
- **Queries:** `compare`, `workers`, `allocations`, `resources` and `transitions`. The live specs record the handshake.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Tcp.roc` and `platform/TcpHost.roc` expose `ConnectProps.upgrade`, `StartTlsError`, and `start_tls!`, with `host/zig/include/zl.h` (via `host/bridging.h`) and `host/zig/src/tcp.zig` implementing `roc_tcp_start_tls` and `@_cdecl("zl_host_tcp_start_tls")` / `zl_host_tcp_poll_start_tls` (passing `Build.defined_for_zig`, `Build.park_check`, `WrongContext` `254`, slot pinning, timeout cancellation, and `_longjmp` unwind).
- [ ] `host/interfaces.json` adds the 11 `nw_framer_*` symbols with developer.apple.com evidence and zero Apple SDK material; `blueprint run build -- host --reproduce` passes for `arm64mac` and `x64mac`.
- [ ] `host/effects/TcpFramer.swift` and `host/core/TcpState.swift` enforce `NotUpgradable`, `AlreadyTls`, atomic `UnreadPlaintext` check inside `nw_framer_async`, TLS >= 1.2 + `TcpTrust` verification, and closing on failed/timed-out handshake.
- [ ] `models/tcp_connection.qnt` passes `quint test` and `quint run --mbt` (all 5 new invariants and 6 witnesses); `host/tests/TcpConnectionModelTests.swift`, `host/tests/TcpStartTlsGuardTests.swift`, and `host/tests/TcpStartTlsTests.swift` pass under plain/ASan/TSan; capture validation passes.
- [ ] `tests/star/tcp/correctness.roc`, `cli/Fixture.roc` (`starttls` lines), `tests/apps/tcp` specs, and `docs/` (`services`, `connections`, `specs`, `architecture-services`, `security`, `wire-numbers`, `search-config.tsv`) pass `blueprint run check` and `blueprint run docs`.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `platform/Tcp.roc` (`start_tls!`, `StartTlsError`), `host/src/effects/tcp/`, `host/crates/host-net/src/conn.rs`, `docs/spec-runner.adoc` (`starttls OUTCOME`) in roc-native-windows.
- https://developer.apple.com/documentation/network/nw_framer_prepend_application_protocol(_:_:)
- https://developer.apple.com/documentation/network/nw_framer_start_result_t
- https://developer.apple.com/documentation/network/nw_framer_mark_ready(_:)
- https://developer.apple.com/documentation/network/nw_framer_pass_through_input(_:)
- https://developer.apple.com/forums/thread/129901
- https://developer.apple.com/forums/thread/129962
- https://developer.apple.com/documentation/security/secure-transport
