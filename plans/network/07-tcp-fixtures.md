---
title: Replay TCP connections from fixtures in specs
area: network
kind: tooling
size: M
depends_on: ["Open TCP and TLS connections from a worker job with `Tcp`", "Simulate programs in a spec with process fixtures"]
needs_roc_signals_release: no
touches: [cli/Fixture.roc, cli/MacOS.roc, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, platform/Tcp.roc, host/effects/Tcp.swift, host/core/TcpState.swift, host/driver/Spec.swift, host/driver/Simulated.swift, host/tests/, models/tcp_connection.qnt, tests/star/fixture/, tests/apps/tcp, docs/specs.adoc, docs/test.adoc, docs/tool.adoc, docs/services.adoc, docs/architecture-services.adoc]
---

An app that talks TCP can be tested in the gate without a server. A spec names a fixture file for an endpoint, and the fixture says how the connect goes, what the server sends, what it expects the app to write and how the connection ends. After "Open TCP and TLS connections from a worker job with `Tcp`" a granted connect in a spec can only answer `Unavailable(NoFixture)`, so a spec covers the denial and nothing after it. Previously a spec held HTTP requests, timers and intervals and no other effect (`host/driver/Simulated.swift`).

## Proposed API

A setup form and a fixture file. The format follows `roc-native-windows` (`roc-native-windows/docs/spec-runner.adoc`, "Simulate connections and processes"), in the file family "Simulate programs in a spec with process fixtures" brings.

```scheme
(test "an expired certificate is named"
  (setup
    (tcp-fixture "mail.example.com" 993 "tests/fixtures/mail.tcp"))
  (steps
    (click (button "Connect"))
    (await-work)
    (expect-visible (text "Tls(Expired)"))
    (click (button "Connect"))
    (await-work)
    (expect-visible (text "* OK IMAP4rev1 ready"))))
```

```text
roc-spec-io 1 tcp

connection
tls expired

connection
connect ok after 40
tls ok
send text "* OK IMAP4rev1 ready\r\n"
recv text "a1 LOGOUT\r\n"
send text "* BYE\r\na1 OK\r\n"
end clean
```

Each `connection` block serves the next connect to that endpoint, in order.

| Line | Meaning |
|---|---|
| `connect ok`, `refused`, `unreachable`, `name-not-found`, `timed-out`, `unavailable posix N`, `unavailable dns N` | How the connect ends. `after MS` delays it on the spec's clock. With no line, `ok`. |
| `tls ok`, `expired`, `unknown-issuer`, `name-mismatch`, `failed N` | How the handshake ends. Required for `connect_tls!` and refused for `connect!`. |
| `send text "…"`, `send hex …` | Bytes the server sends. |
| `recv text "…"`, `recv hex …` | Bytes the app must write next, compared byte for byte. |
| `wait MS` | The server pauses, on the spec's clock. |
| `end clean`, `reset`, `truncated` | How the connection ends. With no line, it stays open until the app closes it. |

`Tcp.Cause` gains two tags beside `NoFixture`: `FixtureExhausted`, for a connect with no block left or a read with nothing left to send, and `FixtureMismatch`, for a write that differs from the `recv` line or a `tls` line that does not fit the call. Windows reports these as `Unavailable` with the codes 160 to 163 (`roc-native-windows/host/crates/host-spec-io/src/codes.rs`), and its `unavailable CODE` takes one Win32 number where this one names the source.

`(live-effects tcp)` makes a spec's connections real, beside the kinds "Fire due timers when a spec's clock advances, and run chosen effects live" defines. `roc macos.roc record-fixtures`, from the process fixtures issue, also records the connections to the endpoints a spec's `tcp-fixture` forms name.

## Host work

The tool parses. `cli/Fixture.roc`, the pure parser and printer the process fixtures issue adds, gains the `tcp` family. `cli/Spec.roc` reads `(tcp-fixture HOST PORT FILE)` (validating `PORT` in `1..65535` and rejecting non-positive/overflowing `after MS` or `wait MS` delays), puts the host in canonical form with the rule `Grants.tcp` uses, parses the file and lowers its blocks to setup lines (copied byte-identically to `scripts/src/{Spec,SpecRun}.roc`). The host has no second parser, and `macos.roc test --check` reports a malformed fixture on Linux and Windows with line numbers. Lowered steps reach the host in the `ROC_SPEC` environment variable (`cli/SpecRun.roc`), which shares the system's 1 MiB limit on arguments and environment (`getconf ARG_MAX`), so the tool refuses a spec whose fixtures lower to more than 256 KiB with one sentence in `MacOS.explain`.

The host plays. Under `ROC_SPEC`, `connect!` and `connect_tls!` run every real check first and in the real order: the context (`WrongContext` `254`), endpoint validity (`InvalidEndpoint`), the grant (`NotGranted` `253`), and the caps (`TooManyConnections`). Where the host would create a connection it takes the next block for the canonical `(host, port)` endpoint in deterministic sequential order. A simulated connection is the same `TcpState` record (`host/core/TcpState.swift`) with a scripted peer in place of Network.framework, so the inbox bound, the line rule, the half-closed state and the close paths are the real ones:

- `send` delivers bytes into the inbox in bounded chunks up to the 1 MiB inbox cap as a receive completion does;
- `recv` compares bytes across arbitrary `write!` chunk boundaries (so splitting a write into 1-byte or 64 KiB calls matches identically, failing with `FixtureMismatch` on the first differing byte or EOF mismatch);
- `wait` and `after` are points on the spec's virtual clock, which `(advance-time MS)` moves, as in the process fixtures issue. Deadlines are points on it too, so `connect timed-out` and a read that outlasts `io_timeout` fire deterministically in virtual time without real waiting;
- `end clean` is the peer's end, `reset` answers `Reset`, and `truncated` answers `Truncated` (`connect!` rejects `tls` lines with `FixtureMismatch`, and `connect_tls!` without a `tls` line fails with `FixtureMismatch`).

The Zig functions (`host/zig/src/tcp.zig`) do not know which peer they have. Swift's start function (`host/effects/Tcp.swift`) either starts a Network.framework operation or steps the script, and both end by setting the connection's event with `zl_event_set`, so the loop, the slot pin and the three wait outcomes (`0` event, `1` stop unwind, `2` deadline) are the real ones. A `wait`, an `after` or a deadline parks the job at the connection's event with a point on the spec's clock, and `(advance-time MS)` on the main thread sets the event of each job whose point has passed, which is the case "Simulate programs in a spec with process fixtures" adds to the runtime's waits. The script is stepped inside the hosted call, on the executor running the job. No socket is opened and no symbol joins the catalog.

Recording writes each connect's outcome, what the job wrote and what it read, in order. A TLS failure cannot be recorded from a loopback server, so those blocks are written by hand, as on Windows (`roc-native-windows/examples/tcp/tests/fixtures/example-failures.tcp`).

## Modelling

Quint. `models/tcp_connection.qnt` gains a scripted peer: `peerSends`, `peerExpects`, `peerWaits` and `peerEnds` are taken from a script in order, and the model's existing invariants are checked with it in place of the queue's callbacks. Three invariants are new:

- `invFixtureAskedLast`: a connect that the context, endpoint rule, the grant or a cap refuses consumes no block;
- `invBlocksInOrderOnce`: the blocks of one endpoint are served in order, each to one connect;
- `invSimulatedOpensNothing`: a simulated connect creates no connection and asks no resolver.

Witness runs to keep: `twoConnectsTakeTwoBlocksTest`, `mismatchedWriteTest`, `readPastScriptTest`, `waitThenSendOnSpecClockTest`, `deniedConnectKeepsBlockTest`. `host/tests/TcpConnectionModelTests.swift` restates these five as cases of the same names and runs the model's earlier witness runs a second time against the player. The spec clock in a job is modelled by the process fixtures issue, in `models/worker_pool.qnt` (`advanceTime`, `awaitWork`, `invDueWaitsWake`).

Validated from captures, as the model already is. Under `ROC_HOST_OBSERVE=lossless`, the player runs inside the hosted call, so the executor running the job records `peerSends`, `peerExpects`, `peerWaits` and `peerEnds` with the block's number and byte counts, and no crossing is added. Captures come from every spec of `tests/apps/tcp` that names a fixture.

roc-star. `tests/star/fixture/correctness.roc`, which the process fixtures issue adds over `cli/Fixture.roc`, gains the `tcp` family with four properties: for any generated fixture (blocks, outcomes, text with quotes and newlines, hex of any bytes), `parse(print(fixture)) == Ok(fixture)`; for any bytes at all, `parse` answers a fixture or an error that names a line, and never crashes; a line after `end`, a `tls` line after a `send`, and a `connect` line that is not first in its block are each an error; negative or overflowing `after`/`wait` delays are rejected. `tests/star/fixture/perf.roc` gains two `Bench.workload`s, parsing n blocks and parsing one block of n `send` lines, both `max_growth: Linear` over 64 to 65,536.

## Tests

- `expect`s with `##` doc comments in `cli/Fixture.roc` and `cli/Spec.roc` for each line, hex parsing, chunked `recv` matching, delay overflow rejection, and the lowered form.
- Specs in the fixture `tests/apps/tcp`, one for each outcome: a greeting read, a refused port, a name not found, a connect that times out after `(advance-time 5000)`, an expired certificate, a certificate for another name, an unknown issuer, a stream cut short, and a server that pauses mid-greeting.
- A spec that writes other bytes than `recv` shows `FixtureMismatch`, a multi-chunk `write!` matching one `recv` succeeds, and one with two connects and one block shows `FixtureExhausted`.
- A spec with `(live-effects tcp)` against a listener is kept in `tests/apps/tcp/tests/live/`, outside the gate.

## Documentation

- `docs/specs.adoc`, "Setup" (reference): `tcp-fixture` and `(live-effects tcp)`. "Fixture files" gains "TCP" with the table of lines above and the 256 KiB lowered bound.
- `docs/test.adoc` gains "Test an app that uses TCP" (how-to): write a fixture for a greeting and one for a failure, read a fixture line by line, record one against a local server, and the rule that the grant is checked before a fixture is asked. Its spec and fixtures are included from `tests/apps/tcp/` with `// spec:`.
- `docs/tool.adoc`, "Commands" (reference): `record-fixtures` records connections too.
- `docs/services.adoc`, "TCP and TLS" (reference): the three `Cause` tags a spec can produce.
- `docs/architecture-services.adoc`, "TCP and TLS" (explanation): the player, where it stands in for the transport, deterministic virtual-clock replay, and the 256 KiB bound.
- Release notes: "A spec can replay TCP connections from a fixture file with `(tcp-fixture …)`."

## Examples

This ships with a fixture and no example. The specs and fixture files of `tests/apps/tcp` are what "Test an app that uses TCP" shows: one fixture file for each kind of outcome, blocks written by hand for the TLS failures, which a loopback recording cannot produce, and a recorded one for the greeting. Each fixture file opens with a comment that says what it replays and whether it was recorded or written.

## Decisions

- Use typed `Cause` tags (`NoFixture`, `FixtureExhausted`, `FixtureMismatch`) rather than numeric Win32-style codes. Numeric codes in `Unavailable` look like `errno` values on macOS, whereas named tags match `Cmd.Cause` (`workers/08`) and let apps and fixtures inspect spec failures directly.

## Performance

- **What can grow:** fixture blocks, lines and bytes, and spec clock steps. Serving one block or matching one write must not depend on the blocks before it.
- **Record:** the specs in `tests/apps/tcp` that name a fixture. Add a scenario in `bench/app` whose fixture sends 100, 1,000 and 10,000 lines. The two parsing workloads in `tests/star/fixture/perf.roc` check linear growth.
- **Expected cost:** the app's captured reads, parks and allocations have the same growth with a fixture as over a real connection. `(advance-time)` wakes only the jobs that are due. A shipped run reads no fixture and does no work for one. The tool's parsing is linear and runs outside the app.
- **Look for:** the script copied or searched from its start on each step, `recv` bytes compared again from the first chunk, and a player that waits in real time or polls the spec clock.
- **Queries:** `workers`, `allocations`, `transitions` and `spec_steps`. A smoke run gains the fixture specs and the parsing suite.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `cli/Fixture.roc`, `cli/Spec.roc`, `cli/SpecRun.roc` (copied byte-identically to `scripts/src/{Spec,SpecRun}.roc`) parse `(tcp-fixture ...)` and `roc-spec-io 1 tcp` files, reject malformed syntax/delays on any OS with line-numbered errors, and reject lowered fixtures over 256 KiB in `MacOS.explain`.
- [ ] `platform/Tcp.roc` adds `FixtureExhausted` and `FixtureMismatch` to `Tcp.Cause`; `host/effects/Tcp.swift` and `host/core/TcpState.swift` run context, endpoint, grant, and cap checks before consuming a block, match `recv` across arbitrary write chunking, and drive `wait`/`after`/deadlines deterministically on the spec clock.
- [ ] `models/tcp_connection.qnt` passes `quint test` and `quint run --mbt` (`invFixtureAskedLast`, `invBlocksInOrderOnce`, `invSimulatedOpensNothing`, and all 5 new witnesses); `host/tests/TcpConnectionModelTests.swift` passes under plain/ASan/TSan; capture validation passes on `tests/apps/tcp`.
- [ ] `tests/star/fixture/{correctness,perf}.roc` (`max_growth: Linear`), `cli/Fixture.roc` / `cli/Spec.roc` `expect`s, and `tests/apps/tcp` specs pass; `docs/specs.adoc`, `docs/test.adoc`, `docs/tool.adoc`, `docs/services.adoc`, `docs/architecture-services.adoc`, and release notes are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `docs/spec-runner.adoc` ("Simulate connections and processes"), `host/crates/host-spec-io/`, `examples/tcp/tests/specs/`, `examples/tcp/tests/fixtures/`, `examples/tcp/README.md` in roc-native-windows.
- "Simulate programs in a spec with process fixtures" for `cli/Fixture.roc`, the spec clock in a job and `record-fixtures`.
