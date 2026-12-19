---
title: Ship the observatory query pack and read a capture with macos.roc observe
area: observatory
kind: tooling
size: M
depends_on: ["Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [observatory/queries/ (new), tests/star/observe/ (new), cli/MacOS.roc, cli/Observe.roc (new), cli/Queries.roc (new, generated), scripts/check_all.roc, scripts/src/Release.roc, host/ObserveSummary.swift, docs/observatory.adoc, docs/contributing.adoc, AGENTS.md, docs/captures.adoc, docs/tool.adoc, docs/conventions.adoc]
---

An author answers the usual questions about a capture with one command:
`roc macos.roc observe build/a.db turns` lists the app's handlers by total
time, and `observe build/a.db` says whether the capture can be trusted and
prints its percentiles. Today this repository has no queries, and an author
with a capture would have to read the schema and write SQL from nothing. The
Windows platform ships 13 queries in `observatory/queries/`, and 9 of them
run against a macOS capture as they are.

## Proposed API

```
roc macos.roc observe CAPTURE             # health, then summary
roc macos.roc observe CAPTURE turns       # one query
roc macos.roc observe CAPTURE compare OTHER
roc macos.roc observe CAPTURE transitions # each model's actions and how often each ran
roc macos.roc observe CAPTURE --seq 4412  # the transitions before one, with their turns
roc macos.roc observe --list              # the queries and what each answers
```

```roc
## A query of the pack, by the name its file has.
Query : [Health, Summary, SlowTicks, Turns, Syncs, Effects, Workers, Allocations, Transitions]

## What `observe` reads from a capture.
Reading : [Overview, One(Query), Compare({ other : Str }), Around({ seq : U64 }), ListQueries]
```

`Query` gains a tag when a later issue adds a file (`InputLatency`,
`Resources`, `SpecSteps`, `Frames`). `compare` reads two captures and
`--seq` takes a number, so each is its own case of `Reading`.

## Host work

None in the host beyond the summary's last line, which now names the
command.

Port the Windows query pack into `observatory/queries/`, one file a query,
with the same names and the same result columns. Every result keeps the
`evidence_status` and `evidence_reason` columns, so a query over a table this
platform has not filled yet answers `not known` with the reason and never
looks like a fast run.

Nine files port as they are: `health`, `summary`, `slow_ticks`, `turns`,
`syncs`, `effects`, `workers`, `allocations` and `compare`. Three name
Windows things and are written for macOS in the issues that fill their
tables: `input_latency.sql` names window messages by number,
`resources.sql` reads GDI and USER handle counts, and `spec_steps.sql`
reports them per step. `native.sql` reads `native_calls` and `messages`,
which macOS never records, and is not ported. The pack is a copy for now,
as the pure Roc modules are; sharing it between the platforms is a later
question.

Two files are new to this platform, for the `transitions` family.
`transitions.sql` lists, for each model and instance, how often each action
ran, the first and last sequence number and the number of snapshots, so an
action no real run reaches is visible. `transition_at.sql` takes a sequence
number, which the tool sets with `sqlite3`'s `.parameter set`, and lists
the ten transitions before it on any thread with the turn, tick and
handler each ran in. It is what a person opens when the validator in
"Validate logs of real host runs against the Quint models" names a refused
transition. `health.sql` gains the capture's `pressure`, and every query's
`evidence_reason` says when a capture was recorded with `lossless`, since
its timings include the waits.

The tool embeds the pack. `cli/Queries.roc` is generated from
`observatory/queries/` by the step that writes `cli/Bundle.roc`
(`blueprint run check -- tool --update`), and the check fails when it is
stale, so an author needs no checkout and no copied files. `observe` writes
the pack to `.macos/observatory/queries/`, where an author can edit a copy,
and runs `sqlite3 -readonly -header -column CAPTURE ".read FILE"`. `compare`
adds `-cmd "ATTACH 'OTHER' AS other"`. The tool finds `sqlite3` on `PATH`,
on any system. When it is missing, `MacOS.explain` says so in one sentence
and names the files it wrote, which any SQLite reads.

`observe` works on Linux and Windows too, since it only writes files and
runs `sqlite3`. It never starts the app.

## Modelling

Quint: none. `observe` reads a finished file and the host does not change.

roc-star: `tests/star/observe/correctness.roc` checks `cli/Observe.roc` over
generated paths and query names. Its properties: the capture's path is
always one argument to `sqlite3`, whatever spaces or quotes it holds; the
`ATTACH` text for `compare` quotes any path so that reading the literal
back gives the path; every `Query` tag names a different file, and each
file is in the generated pack; and an unknown query name is an error that
lists the names. `tests/star/observe/perf.roc` bounds building the
arguments as `Linear` in the path's length.

## Tests

`expect`s in `cli/Observe.roc` cover parsing each form and the `sqlite3`
arguments for each `Reading`. The `examples` stage of `blueprint run check`
runs every query against the counter's capture and fails on a SQL error or
a result without an `evidence_status` column. The `tool` stage checks that
`cli/Queries.roc` is current. The capture comes from a driven spec.

Whether `sqlite3` accepts a string in double quotes depends on the
reader's program: sqlite.org's refuses one since 3.41.0, and the one macOS
ships accepts it. A query that works on one and fails on the other must
not ship, so the gate's run of every query adds
`-cmd ".dbconfig dqs_dml off"` and `-cmd ".dbconfig dqs_ddl off"`, and a
query that quotes a string with double quotes fails there with SQLite's
own message. The program echoes each setting as one line, which the check
skips.

## Documentation

- `docs/observatory.adoc` gains "Find the slowest handler" and "Compare
  two captures" (how-to), written against Contacts (`examples/contacts`):
  after "Record a session", `roc macos.roc observe CAPTURE turns` names
  the handler a search costs most in.
- `docs/captures.adoc` gains "The query pack" (reference): a table of the
  queries and what each answers, and the meaning of `evidence_status` and
  `evidence_reason`.
- `docs/tool.adoc`, "Commands" (reference), gains the `observe` row, that
  it needs the `sqlite3` program, and where the tool writes the SQL files
  when that is missing.
- `docs/conventions.adoc` (reference) and `AGENTS.md` list
  `cli/Queries.roc` among the generated files.
- Release notes: "`macos.roc observe` reads a capture with the query
  pack."

## Examples

Contacts (`examples/contacts`) is the subject of the how-tos. No app's
code changes, and nothing is added to a README.

## Open questions

- Embed the pack in the tool, or scaffold the SQL files into every app with
  `init`? Recommendation: embed. `init` writes every tracked file of
  `examples/starter`, and a dozen SQL files there would be copied into every
  app and go stale with the next release.
- Should the ported files stay byte-identical to the Windows ones where they
  can, with a check that compares them? Recommendation: no check yet. Port
  them once, and decide when sharing between the platforms is decided.

## References

- Windows precedent: `observatory/queries/*.sql`; `docs/observatory.adoc`
  ("Read a capture with the query pack", "Compare startup and interactive
  work").
- This repository: `cli/Bundle.roc` and its generator
  (`scripts/src/Release.roc`, written by `scripts/check_all.roc:186-198`),
  `cli/MacOS.roc` (`explain`).
- https://www.sqlite.org/cli.html
- https://www.sqlite.org/quirks.html ("Double-quoted String Literals Are
  Accepted": off by default in the `sqlite3` program since 3.41.0)
