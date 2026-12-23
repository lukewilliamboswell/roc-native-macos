---
title: Read and write one TCP connection from two jobs
area: network
kind: feature
size: S
depends_on: ["Open TCP and TLS connections from a worker job with `Tcp`", "Keep a TCP connection open between jobs"]
needs_roc_signals_release: no
touches: [platform/Tcp.roc, platform/TcpHost.roc, host/core/TcpState.swift, host/effects/Tcp.swift, host/core/HandleTable.swift, host/zig/src/tcp.zig, host/tests/, models/tcp_connection.qnt, tests/apps/tcp, bench/app, docs/connections.adoc, docs/services.adoc, docs/wire-numbers.adoc]
---

A chat, mail or push client sends while it waits for the server. A job waits for one thing at a time and a connection has one holder, so today such a client reads with a short timeout again and again, and what a person sends waits for the next pause. If both sides only write, both stop until the deadline.

## Proposed API

```roc
Connection.{
	## The two sides of the connection, for two jobs. `connection` answers
	## `Closed` from then on. Each side has its own timeout: a reader that
	## listens waits without one, and a writer still ends when the peer
	## does not read.
	halves! : Connection, { read_timeout : [Ms(Engine.Milliseconds), Unlimited], write_timeout : [Ms(Engine.Milliseconds), Unlimited] } => Try({ reader : Reader, writer : Writer }, IoError)
}

## `read!`, `chunks` and `lines` of a connection.
Reader :: { handle : EngineHost.HostHandle }

## `write!` of a connection, and `end!`, which tells the peer that no more comes.
Writer :: { handle : EngineHost.HostHandle }
```

A job connects, takes the halves and answers with them. A streaming task gets the reader and sends its lines to the page. Each message that the person sends is a job that gets the writer and gives it back.

## Host work

- A half is a handle of its own kind that moves. Both name one record, which already keeps the state, the event and the pin of each side apart.
- The connection closes when both halves are gone. A stop of one job ends its half. A stopped write also ends the reader with `Closed`, because nobody knows how much was sent. A reader that ends, by `Closed` or a stop, leaves the writer open, because a peer that has finished sending can still read.
- A reader that listens never rests, so a spec with a live server waits for what it shows and not for `(await-work)`. With network/07's fixtures the script plays the peer, and a job that waits for the script's next step is at rest.
- `halves!` refuses a connection with a call under way, as every move does. A receive that a timed-out read left goes with the reader.
- The two halves count as one connection towards the limits.
- `start_tls!` needs the whole connection, so it comes before `halves!`.

## Modelling

`models/tcp_connection.qnt` gains a holder for each side. It checks that a reader never sees a writer's event, that the connection closes once and only after both halves, and that a stop of either leaves no wait behind.

## Tests

The fixture chats with the gate's server: the server speaks at any time, the person sends while the reader waits, and each message goes out in the turn after it was sent. Host tests cover both sides under load at once, a stop of each half and a peer that ends.

## Performance

- **What can grow:** messages each way, and connections with both halves waiting.
- **Record:** a bench that echoes 100, 1,000 and 10,000 messages with the reader waiting throughout, against the same work through one job.
- **Expected cost:** a message costs one write and wakes only the job that it concerns. A half that waits holds no thread and no place in the pool.
- **Look for:** a write that wakes the reader, and a read that polls.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] A job can send on a connection while another waits for its bytes, with no timeout in between.
- [ ] The model, the host tests and the fixture's specs cover both halves and each way they end.
- [ ] The bench shows the cost above, and the manual's how-to uses halves for a client that listens.
