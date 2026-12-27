# Roc compiler bugs and local workarounds

This file is where we collect compiler defects that affect the platform. Each
section has the failing command, a standalone reproducer, the versions it was
seen on, our workaround and what replaces it. It links an upstream issue where
one exists. Run the checks in a disposable checkout with the workaround
removed.

Each section starts with its name, the versions it was seen with, and the files
that have a `TODO(name)` for it, with the number of marks after a file that has
more than one, such as `main.roc` x2. The `TODO` is only a pointer: write
everything about the workaround here. The `pins` stage of the check compares the two, and
fails until every section above "Other upstream defects" names the Roc version
that `Blueprint.roc` pins. So when you move that pin, try each workaround again
with the new version. Then delete the section with its `TODO`s, or add the
version to "Seen with".

The `Upstream` line of a compiler section names its issue in roc-lang/roc, with
the state that the issue had on 23 December 2026. A closed issue has its fix in
no numbered release yet.

## Omitted signal defaults crash lambda-set solving

- Name: `omitted-signals`
- Seen with: 0.1.0
- Marked in: `bench/app/src/main.roc`, `docs/ui.adoc`,
  `examples/counter/src/main.roc`, `examples/mandelbrot/src/main.roc`,
  `examples/media-player/src/Commands.roc`, `examples/todos/src/main.roc`,
  `platform/Ui.roc`, `tests/apps/builders/src/main.roc`,
  `tests/apps/builders/stops/list-column-count.roc`,
  `tests/apps/builders/stops/list-section-count.roc`,
  `tests/apps/grants/stops/audio.roc`, `tests/apps/menus/src/main.roc`,
  `tests/apps/menus/stops/duplicate-toolbar-key.roc`,
  `tests/apps/menus/stops/empty-toolbar-key.roc`,
  `tests/apps/packages/src/main.roc`, `tests/apps/windows/src/main.roc`,
  `tests/apps/windows/stops/duplicate-dock-tile.roc`,
  `tests/apps/workers/src/main.roc`, `tests/star/menus/correctness.roc`,
  `tests/star/menus/perf.roc`, `tests/star/window/perf.roc`
- Upstream: [roc#13835](https://github.com/roc-lang/roc/issues/13835) and
  [roc#13898](https://github.com/roc-lang/roc/issues/13898), both open.

A record field with a signal as its default can crash the compiler when a
caller omits the field. It exits 139 with `SIGSEGV` in `post-check
lambda_solve` before linking, except where the table names another phase. Each
case below builds once the caller passes the signals.
[roc#13835](https://github.com/roc-lang/roc/issues/13835), which is open,
covers most of them, and the rest are further programs for it.
[roc#13898](https://github.com/roc-lang/roc/issues/13898), also open, is
related. The cases with another phase may have another cause.

The workaround passes the default explicitly, such as
`enabled: Engine.const(Bool.True)`, `sort: Engine.const(Unsorted)`,
`kind: Engine.const(Item)` or `detail: Engine.const("")`. When the cases build
without them, remove the explicit defaults from every file listed above, and
the advice in `docs/ui.adoc`. `--specialize=no` in the Speed profile also
avoids these crashes for apps built with the tool (see "Large stores compile
slowly with specialization").

Run each command from the checkout root with the platform built, unless it
changes directory. First remove the signals it names. Rows was a bench that
`bench/app` replaced, so check out 7ac19965 for its commands.

| Remove | Failing command |
|---|---|
| `enabled` from Counter's Reset and Plus buttons | `roc build examples/counter/src/main.roc --no-cache --output=build/counter` |
| `enabled` from the menu actions and toggles in `tests/star/menus/correctness.roc` | `roc build --fuzz tests/star/menus/correctness.roc --output=build/menu-campaign` |
| `enabled` from the menu actions in `tests/star/menus/perf.roc` | `roc build --debug tests/star/menus/perf.roc --output=build/menu-measure` |
| `enabled` from the toolbar button in `tests/star/menus/perf.roc` | The same command, in `post-check lir_gen` |
| `enabled` from the toolbar `expect` in `platform/Ui.roc` | `roc glue glue/SwiftGlue.roc build/glue platform/main.roc` |
| `placeholder` from the text fields, or `value_of` or `spoken` from the slider, in the label, title and focus `expect`s in `platform/Ui.roc`, or `placeholder` from its toolbar search `expect` | The same command, in `post-check monotype` |
| `enabled` from Stop in `tests/apps/grants/stops/audio.roc` | `roc build tests/apps/grants/stops/audio.roc --output=build/check-grants-audio` |
| `enabled` from the text field and checkbox in `bench/rows/src/main.roc` | `cd bench/rows && roc build src/main.roc --opt=speed --specialize=yes --jobs=1 --output=rows`, and with `--opt=size --specialize=yes` |
| `enabled` from "Rewrite rows", or `kind` from both row builders, in the same file | `cd bench/rows && roc build src/main.roc --output=rows` |
| `sort` from the unsorted lists in Rows | `roc build bench/rows/src/main.roc --output=build/rows` |
| `sort` from the list in Packages | `roc build tests/apps/packages/src/main.roc --output=build/packages` |
| `sort` from the column-count stop | `roc build tests/apps/builders/stops/list-column-count.roc --output=build/column-count` |
| `enabled` from the controls in Workers, or from the segmented control in `Ui.tabs` | `cd tests/apps/workers && roc build src/main.roc --target=arm64mac --opt=speed --specialize=yes`, and with `--opt=size` |
| `badge` or `progress` from the tile in `tests/apps/windows/stops/duplicate-dock-tile.roc` | `roc build tests/apps/windows/stops/duplicate-dock-tile.roc --opt=speed --output=build/dock-tile` |
| `detail` from the alert in `tests/star/window/perf.roc` | `roc build --debug tests/star/window/perf.roc --output=build/alert-measure` |

Run `blueprint run prepare-star` before the commands under `tests/star/`.

Before removing the signals, repeat every command with the new compiler. Then
run the specs of those apps, `blueprint run check -- star bench fixtures
matrix` and `blueprint run check -- glue`. The stop fixtures must still stop with
their own diagnostics.

## Specialized builds of some apps crash

- Name: `specialized-crashes`
- Seen with: 0.1.0
- Marked in: `cli/BuildProfile.roc`, `scripts/src/BuildProfile.roc`,
  `scripts/src/Repo.roc`
- Upstream: none found.

These crash the compiler as they are, with their signals explicit, and build
with `--opt=speed --specialize=no`. Each exits 139 with `SIGSEGV` in
`post-check lambda_solve`:

| App | Failing command |
|---|---|
| Audio fixture | `cd tests/apps/audio && roc build src/main.roc --output=audio` |
| Workers fixture | `cd tests/apps/workers && roc build src/main.roc --opt=speed --specialize=yes --output=workers`, and the same with `--opt=size` |
| HTTP fixture | `roc build --no-cache --opt=speed --specialize=yes tests/apps/effects/src/main.roc --output=build/http-specialized` |
| Worker resources fixture | `cd tests/apps/worker-resources && roc build src/main.roc --output=workers` |
| Contacts | `roc build --no-cache --jobs=2 examples/contacts/src/main.roc --output=build/contacts` |
| Builders fixture | `roc build tests/apps/builders/src/main.roc --output=build/selection-actions` |

One more crashes in a later phase, `post-check lir_gen`:

| App | Failing command |
|---|---|
| Windows font stop | `roc build tests/apps/windows/stops/font.roc --output=build/check-windows-font` |

We have not reduced any of them, so we do not know that they share a cause with
each other or with the omitted signals. The phase is all that the first group
has in common with them, and the font stop does not share even that.

Two builds of the workers fixture did not crash, and did not end while we waited:
`cd tests/apps/workers && roc build src/main.roc --target=arm64mac --opt=dev
--specialize=yes --output=workers`, and the same with `--opt=interpreter`. The
first had not ended after 38 minutes and the second after 10, when we stopped
them, each with one core busy and gigabytes of memory in use. "Large stores compile slowly with
specialization" can be the cause. We have not shown it.

The workaround is `--specialize=no` in the tool's Speed profile. Keep it until
every command here builds. The check's `matrix` leaves out every specialized
build of the workers fixture, and lists them as left out. It stops a build that
does not end in 10 minutes, and names it. `--opt=dev`, `--opt=size` and
`--opt=interpreter` do not specialize unless you ask for it.

The workaround has a cost that goes when it goes. Code for a type that a
function takes as a variable then finds out at run time how to move and drop a
value. When a page encodes a long list of records for a worker, about half of the
samples of a profile are in that code. Worker inputs and answers use such
functions throughout, so a large input stays expensive for the main thread.

## Specialized optimized builds can write the wrong cell

- Name: `specialized-wrong-write`
- Seen with: 0.1.0
- Marked in: `cli/BuildProfile.roc`,
  `docs/tool.adoc`, `scripts/src/BuildProfile.roc`
- Upstream: probably [roc#13391](https://github.com/roc-lang/roc/issues/13391),
  closed on 2026-12-04, after 0.1.0. The link is not proven.

The program builds, runs and computes a wrong value, with no crash and no
message. That makes it worse than the crashes in "Specialized builds of some
apps crash", which `--specialize=no` also avoids. We do not know whether they
share a cause.

The workaround costs what "Specialized builds of some apps crash" says, and that
cost goes only when both defects are fixed.

A click should add one to each of four cells of a store, through a list of
writes made with `map` over the cells' handles. With each cell also shown as
text, the first cell gets its one. The other three stay as they were and a
fifth cell gets three.

| Build of the same page | Result |
|---|---|
| 0.1.0, `--opt=speed` or `--opt=size`, with `--specialize=yes` | wrong |
| 0.1.0, `--opt=speed --specialize=no` | right |
| 0.1.0, `--opt=dev`, with either `--specialize` | right |
| `nightly-2026-11-30-67e986d`, `--opt=speed`, with `--specialize=yes` | wrong |
| `nightly-2026-12-04-d94aa74`, `--opt=speed`, with `--specialize=yes` | right |
| `nightly-2026-12-21-7b8f42a`, `--opt=speed`, with `--specialize=yes` | right |
| `nightly-2026-12-22-a966966`, `--opt=speed`, with `--specialize=yes` | right |

The suite `block-readers` of roc-signals, whose clicks write through such a list too,
crashes in the build that gives the wrong value here, and passes with
`--specialize=no`. That it is the same defect is not proven.

It was fixed between the nightlies of 30 November and 4 December 2026, probably
by [roc#13663](https://github.com/roc-lang/roc/pull/13663), which was merged on
4 December and closed [roc#13391](https://github.com/roc-lang/roc/issues/13391).
There, a specialized `List.map` can write its results past the end of the list
it reuses when they hold functions. The link is not proven, because other
changes went in between the two nightlies:

- **For it:** with the list of writes built by a loop instead of `map`, the page
  is right on 0.1.0.
- **Against it:** the page stays wrong on 0.1.0 when the list given to `map` is
  used again afterwards. `map` should not reuse such a list.

We have no reproducer without the roc-signals engine. This one is a page from
its fuzz target `block-readers`, with the one input that showed it. The engine
of 0.10.0 fails on it too.

```sh
git clone https://github.com/lukewilliamboswell/roc-signals
cd roc-signals
git checkout --detach 7368f9fb
roc build --opt=speed fuzz/block-readers/main.roc --output=wrong
roc build --opt=speed --specialize=no fuzz/block-readers/main.roc --output=right
printf '\x2f\xb0\x46\xda\x01' > input.bin
./wrong replay input.bin --report-dir=wrong-report
./right replay input.bin --report-dir=right-report
```

The first replay prints `finding`, and `wrong-report/run.log` holds its message,
"left a page of 0 more readers unsettled". The second prints `passed`.

What we ruled out:

- **Still wrong** when the page has no rows, no popovers, no write to its table
  in the same list, no write to a local state in the same turn, or no cells
  between the four. We tried each by itself.
- **Right** in a page of only the buttons and five texts, and in programs that
  apply the same list to a store without a page, or without the engine. So we
  cannot name a way of writing a handler that is safe. An app cannot avoid
  `map` either: the engine and `platform/Ui.roc`, for the buttons of an alert,
  use it with results that hold functions.

The workaround is `--specialize=no` in the tool's Speed profile, which
`BuildProfile.specialization` holds. A direct `roc build` defaults to
`--opt=speed` with specialization, so `docs/tool.adoc` tells authors to add the
option. Do not turn specialization on again because the crashes are gone: this
input must pass too.

## Large stores compile slowly with specialization

- Name: `slow-lambda-sets`
- Seen with: 0.1.0
- Marked in: `bench/app/tests/specs/grid.scm`, `bench/app/tests/specs/interval.scm`,
  `bench/app/tests/specs/list.scm`, `cli/BuildProfile.roc`,
  `docs/tool.adoc`, `examples/stopwatch/tests/specs/start-stop-reset.scm`,
  `scripts/src/BuildProfile.roc`, `scripts/src/Repo.roc`
- Upstream: [roc#13412](https://github.com/roc-lang/roc/issues/13412), closed
  on 2026-12-15, and [roc#13413](https://github.com/roc-lang/roc/issues/13413),
  closed on 2026-12-13, both after 0.1.0.

The `speed` tool profile uses `--opt=speed --specialize=no`, for three reasons:
the build time below, the crashes in "Specialized builds of some apps
crash" and "Omitted signal defaults crash lambda-set solving", and the wrong
values in "Specialized optimized builds can write the wrong cell". Fixing one of
them is not enough to remove it.

Before the option goes, count the bytes of a fold that adds or removes many rows of
an `OrderedTable` in a specialized speed build. With Roc 0.1.0 it copies the table
each time there: 10.7 MB for 800 rows and 167 MB for 3,200. The cause is not known.

`BuildProfile.specialization` holds the option. The tool, the roc-star
campaigns and the demo recordings take it from there. The release
workflow repeats it, because its job has no checkout. `Repo.matrix_apps` builds
`workers` for this Mac only.
`docs/tool.adoc` explains the option to authors. Change them all together.
Then record the speed bounds again, those of the specs listed above among them.
The benches that `bench/app` replaced had lower ones: 14 allocations for a
selection, 81 for five intervals and 50 for three hovers.

To reproduce the original compile-time cost on an independent basic-cli program,
generate the 64-cell, 64-handler case from the repository history and
run the two builds in a scratch directory.

```sh
scratch=$(mktemp -d)
git show adba81e1a99832e04666a05c9f633c8c438aca93:patches/roc-compiler/handler-lambda-sets/gen.py > "$scratch/gen.py"
cd "$scratch"
python3 gen.py 64 64 > main.roc
time roc build main.roc --no-cache --opt=speed --specialize=no --output=plain
time roc build main.roc --no-cache --opt=speed --specialize=yes --output=specialized
```

With Roc 0.1.0 on Apple silicon the builds took 15.30 s and 1,086.82 s
respectively. Shared lambda-set solving accounted for 954.84 s of the
specialized build. The reproducer uses the older 0.8.0-rc2 engine.
The roc-star campaigns use `--specialize=no` for the same reason. Compare
`roc build --fuzz examples/contacts/tests/star/correctness.roc` with and
without the option.
A specialized speed build of `fuzz/structure` in roc-signals does not finish in
a reasonable time with 0.1.0 either. We stopped it, and have not shown that its
cause is the same.
Compare the timings on a released compiler before changing the profile,
then check the current media-player and record allocation bounds again.
Both issues were closed after 0.1.0, so repeat this with the first release
after it. See [roc#13412](https://github.com/roc-lang/roc/issues/13412) and
[roc#13413](https://github.com/roc-lang/roc/issues/13413).

## Formatting can move a rigid requirement into a parser ambiguity

- Name: `fmt-requires`
- Seen with: 0.1.0, nightly-2026-12-17-47f9cd2
- Marked in: `platform/main.roc`
- Upstream: none found.

`roc fmt` sorts the entries of a platform's `requires`. When it moves an entry
that starts with a type alias, such as `[Store : st] for`, below another entry,
the file no longer parses. Save this as `main.roc`.

```roc
platform ""
	requires {
		[Store : st] for main : List(st),
		grants : List(Str)
	}
	exposes []
	packages {}
	provides {
		"roc_main": main_for_host,
	}
	targets: {
		inputs_dir: "targets/",
		wasm32: {
			inputs: ["host.wasm", app],
			output: Shared,
			exports: [],
		},
	}

main_for_host : {} -> U64
main_for_host = |_| main.len() + grants.len()
```

```sh
roc check --no-cache main.roc  # No errors found
roc fmt main.roc
roc check --no-cache main.roc  # unexpected type syntax, expected function arrow
```

Formatting puts `grants` first. The parser then seems to read the comma and
`[Store : st]` as more function arguments of `grants`. The formatted file
should parse and mean the same.

Seen on Roc 0.1.0 and nightly-2026-12-17-47f9cd2, Apple silicon.

The workaround is in `platform/main.roc`: the first entry in the sorted order
declares the `Store` alias, and `main` refers to it. When the formatted
reproducer checks, declare the alias on `main`, which uses it. Then run
`blueprint run build -- glue --check` and
`roc check examples/media-player/src/main.roc`.

## Boxed derived record lists can copy the growing wire buffer

- Name: `record-list-codec`
- Seen with: 0.1.0, nightly-2026-12-17-47f9cd2, nightly-2026-12-21-7b8f42a
- Marked in: nothing
- Upstream: [roc#13667](https://github.com/roc-lang/roc/issues/13667), closed
  on 2026-12-13, after 0.1.0. None found for the list of records that it
  leaves.

Roc 0.1.0 on Apple silicon with roc-signals 0.10.0 and roc-star 0.10.0
shows near-quadratic cumulative allocation when encoding a list of
records with specialization off. Save this independent workload as
`contacts-codec.roc`.

```roc
app [target] {
	engine: "https://github.com/lukewilliamboswell/roc-signals/releases/download/0.10.0/engine-DEgjeYswFwzf74NtPnnwgoTVc2rToDkrsjxUhHRS5nAF.tar.zst",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import engine.WireCodec
import star.Bench
import star.Star

target = Star.suite([
	Bench.workload({
		name: "derived records",
		cases: [128, 256, 512, 1024, 2048],
		setup: |count| List.repeat({ name: "Roc Contact", note: "A short plain-text note" }, count),
		run: WireCodec.encode,
		max_growth: Linear,
	}),
	Bench.workload({
		name: "single wire string",
		cases: [128, 256, 512, 1024, 2048],
		setup: |count| Str.repeat("Roc Contact, A short plain-text note\n", count),
		run: WireCodec.encode,
		max_growth: Linear,
	}),
])
```

```sh
roc build contacts-codec.roc --opt=speed --specialize=no --debug --output=boxed
./boxed '--target=derived records' bench --time=1
./boxed '--target=single wire string' bench --time=1
roc build contacts-codec.roc --opt=speed --specialize=yes --debug --output=specialized
./specialized '--target=derived records' bench --time=1
```

The first benchmark should exit 1 on this compiler because its linear
growth check fails. At 2,048 records, the boxed run allocated about
717 MiB in total and peaked at 565 KiB live. With specialization it
allocated about 2 MiB in total.
Encoding a single string in the boxed build allocated about 76 KiB.
These are cumulative allocations, separate from peak memory.

Lists of numbers, text, tuples, tags and lists, and dictionaries, are
quadratic to encode in the same way. Decoding is linear.

The workaround is in roc-signals' `WireCodec`, after 0.10.0. It writes into one
buffer, which a derived encoder hands on in a list of one item. Roc 0.1.0 shares
the fields of a record and not that list, so the buffer changes in place. A job's
input, answer and update then cost in proportion to their items in every build. A
plain list of records needs no codec of its own.

Two reports cover this:
[roc#13667](https://github.com/roc-lang/roc/issues/13667), closed after 0.1.0,
and [roc-signals#325](https://github.com/lukewilliamboswell/roc-signals/issues/325),
which holds the `wire-encode-scaling` gate.

The fix for roc#13667 leaves one case. On nightly-2026-12-21-7b8f42a every list
above is linear except a list of records. Bytes requested by the first
benchmark at 1,024 and 2,048 records, on Apple silicon:

| Compiler | `--specialize=no` | `--specialize=yes` |
|---|---|---|
| 0.1.0 | 182.6 MiB, 717.2 MiB | 1.1 MiB, 2.0 MiB |
| nightly-2026-12-17-47f9cd2 | 74.7 MiB, 290.2 MiB | 0.9 MiB, 1.6 MiB |

On the nightly, 282 MiB of the 290 MiB comes from 4,096 allocations in
roc-cbor's `put_head`, which appends to the output list. That is two for each
record. Encoding the same records with roc-cbor's own `Cbor.encode` is linear
there. We have not reduced it below the two published packages.

The list of one item stays until a numbered release fixes both cases. A `TODO` at
`Enc` in `WireCodec` links the issue.

## A nested opaque parser triggers a duplicate definition diagnostic

- Name: `nested-parse`
- Seen with: 0.1.0
- Marked in: `cli/Spec.roc`, `scripts/src/Spec.roc`
- Upstream: [roc#14152](https://github.com/roc-lang/roc/issues/14152), open.

Roc 0.1.0 gives a duplicate definition diagnostic for two associated
functions named `parse` when one is inside a nested type. Save this as
`NestedParse.roc` and run `roc test NestedParse.roc`.

```roc
NestedParse := [].{
	parse : Str -> Str
	parse = |value| value

	Chord :: { key : Str }.{
		parse : Str -> Chord
		parse = |value| Chord.{ key: value }
		to_str : Chord -> Str
		to_str = |value| value.key
	}
}
expect NestedParse.Chord.parse("a").to_str() == NestedParse.parse("a")
```

The expect passes, but the diagnostic makes the command exit with status
2. The spec parser keeps `Spec.parse` and names its chord decoder
`Spec.SpecChord.from_str`. Rename it to `parse` when the program passes. Recheck the standalone expect and both
`Spec.roc` copies before renaming the chord decoder.
This is [roc#14152](https://github.com/roc-lang/roc/issues/14152), which is open.

## A mistake in a module of the platform crashes the check

- Name: `broken-platform-module`
- Seen with: 0.1.0
- Marked in: nothing
- Upstream: none found for this program.
  [roc#14186](https://github.com/roc-lang/roc/issues/14186), which is open, has
  the same crash in place of a syntax error.

`roc check` can crash where it should report a mistake. It needs a mistake in a
module that the platform exposes and other modules use. In the same program
outside a platform the mistake is reported. Replace all of
`platform/RowSet.roc` with these two lines and run the command.

```roc
	size : U64,
}.{
```

```sh
roc check platform/main.roc
```

It exits 139 with `SIGSEGV` in `post-check boxy_lowering`. A smaller mistake can
do the same. One was a record that names a field before the record it
extends, `{ start, ..found }`. Correct code isn't affected, so nothing works
around it. Take the last change back, or check the module by itself in another
directory, to see the message.

## A cached test run crashes on a type that is not declared

- Name: `cached-undeclared-type`
- Seen with: 0.1.0, nightly-2026-12-17-47f9cd2
- Marked in: nothing
- Upstream: none found.

With Roc 0.1.0, `roc test` can crash when an imported module has a record
field with a default and the field's type is not declared. Save these two
files in one directory.

```roc
# Store.roc
Store := [].{
	Props := { start : [Empty, From(Missing)] ?? Empty }
}
```

```roc
# Page.roc
import Store

Page := [].{}

expect 1.U64 == 1
```

```sh
roc test Page.roc
roc test --no-cache Page.roc
```

The first command exits 139 with `SIGSEGV` in `post-check boxy_lowering`. The
second reports the missing type, as both should. `roc test build/star/platform/Ui.roc` crashes
this way too, because the prepared copy cannot resolve its packages without
the platform's header. Test it with `roc test platform/Ui.roc` and
`roc test tests/star/ui/correctness.roc`. Both pass, so nothing in the code
works around this.

Seen on Roc 0.1.0 and nightly-2026-12-17-47f9cd2, Apple silicon.
[roc#13706](https://github.com/roc-lang/roc/issues/13706) also needs the cache,
but there the error is in a nested closure.

## Derived codecs do not support the empty tag union

- Name: `empty-union-codec`
- Seen with: 0.1.0, nightly-2026-12-17-47f9cd2
- Marked in: `platform/Worker.roc`
- Upstream: none found.

With Roc 0.1.0, a type that contains `[]`, or a named type over it, has no
derived codec. Save this as `main.roc` and run `roc check main.roc`.

```roc
Never := [].{
	encoder_for : _
}

Outcome : [Good(U64), Bad(Never)]

outcome : Outcome
outcome = Good(3)

main! = |_args| {
	echo!(Json.to_str(outcome))
	Ok({})
}
```

It reports that `[Bad(Never), Good(U64)]` has no `encoder_for`. `Bad([])` gives
the same error, and `Bad(U64)` checks. The compiler should derive both codecs:
the encoder is never called, and the parser always fails.

Seen on Roc 0.1.0 and nightly-2026-12-17-47f9cd2, Apple silicon. We checked
the encoder with this program, and `parser_for` only in a larger one.

`Worker.Never` therefore has handwritten codecs. Remove them when
`encoder_for : _` and `parser_for : _` check there, then run the Workers specs.

## A record builder needs two fields

- Name: `single-field-builder`
- Seen with: 0.1.0, nightly-2026-12-17-47f9cd2
- Marked in: `docs/conventions.adoc`, `docs/develop.adoc`,
  `docs/first-app.adoc`, `examples/media-player/src/Store.roc`
- Upstream: none found.

With one field, the compiler reports "This feature is not yet implemented:
single-field record builder (minimum 2 fields required)". `roc build` still
writes the program, which crashes with "runtime error". Save this as `main.roc`
and run `roc check main.roc`.

```roc
Check(a) := [Valid(a), Invalid(List(Str))].{
	map2 : Check(a), Check(b), (a, b -> c) -> Check(c)
	map2 = |left, right, combine| match (left, right) {
		(Valid(a), Valid(b)) => Valid(combine(a, b))
		(Invalid(a), Invalid(b)) => Invalid(a.concat(b))
		(Invalid(a), _) => Invalid(a)
		(_, Invalid(b)) => Invalid(b)
	}
}

name : Check(Str)
name = Valid("Ada")

form : Check({ name : Str })
form = { name: name }.Check

main! = |_args| {
	match form {
		Valid(fields) => echo!(fields.name)
		Invalid(_) => echo!("invalid")
	}
	Ok({})
}
```

A type with only `map2` cannot turn `Check(a)` into `Check({ name : a })`, so
one field may need a `map` method as well.

Seen on Roc 0.1.0 and nightly-2026-12-17-47f9cd2, Apple silicon.

A store therefore needs at least two cells, which `docs/develop.adoc` tells
authors. Remove that advice, and the comment on media-player's store, when a
store with one cell checks and runs.

## The watcher writes its cache where it runs

- Name: `watcher-cache`
- Seen with: 0.1.0
- Marked in: `cli/App.roc`
- Upstream: [roc#13420](https://github.com/roc-lang/roc/issues/13420), closed
  on 2026-12-13, after 0.1.0.

`roc src/main.roc` in Roc 0.1.0 makes a `.zig-cache/` directory in the
directory it runs in. `macos.roc dev` runs it from `.macos/` to keep the app's
directory clean (`App.dev_run`).
[roc#13420](https://github.com/roc-lang/roc/issues/13420) was closed after 0.1.0. With the
next release, run `roc src/main.roc` in `examples/counter`. If no `.zig-cache/`
appears, run `dev` from the app's directory.

## An open type in a store crashes an unspecialized build

- Name: `open-store`
- Seen with: 0.1.0, nightly-2026-12-17-47f9cd2
- Marked in: `docs/develop.adoc`
- Upstream: [roc#14023](https://github.com/roc-lang/roc/issues/14023), open.

A store with a cell whose type nothing settles, such as `Engine.cell([])` or
`Engine.cell(Engine.outbox({}))`, passes `roc check` and crashes the build.
It exits 139 with `SIGSEGV` in `post-check boxy_lowering`.
[roc#14023](https://github.com/roc-lang/roc/issues/14023), which is open,
reports it for an app with `Ui.file_button`, but the control and its handler
play no part. Save this as `build/open-store/main.roc` and run
`roc build --no-cache --opt=dev build/open-store/main.roc --output=build/open-store/app`.

```roc
app [grants, main] { pf: platform "../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

grants : Grants.Config
grants = Grants.none

store = Engine.store(Repro, { names: Engine.cell([]), spare: Engine.cell(0.U8) }.Engine.Cells)

main : Engine.Program(_)
main = Engine.program_store({}, |_| store, |_| Ui.text("x", {}))
```

`--opt=size`, `--opt=interpreter` and `--opt=speed --specialize=no`, which the
tool's Speed profile uses, crash too. `--specialize=yes` builds. The program
also builds when the page is `Ui.empty()`, or when a handler puts an item with
a known type in the list, so an app meets the crash early, before it fills the
list.

The workaround is to give every cell its type, with the annotation on `cells`
that `open-top-level` asks for:

```roc
cells : { names : Engine.Cell(_, List(Str)), spare : Engine.Cell(_, U8) }
cells = store.cells()
```

With 0.1.0 this is enough even when nothing uses `cells`. With the nightly the
app must also read the open cell. There, a list that is an annotated constant,
`none : List(Str)`, builds without that. We have not reproduced the crash
without this platform.
Remove the advice in `docs/develop.adoc` with the first release that builds
the program above.

## A top-level value with an open type is evaluated at every reference

- Name: `open-top-level`
- Seen with: 0.1.0
- Marked in: `bench/app/src/main.roc`, `bench/cells/src/main.roc`,
  `bench/ordered/src/main.roc`,
  `bench/waits/src/main.roc`, `docs/develop.adoc`, `docs/first-app.adoc`,
  `examples/checksum/src/main.roc`, `examples/contacts/src/State.roc`,
  `examples/design-system/src/State.roc`,
  `examples/mandelbrot/src/main.roc`, `examples/release-explorer/src/main.roc`,
  `examples/stopwatch/src/main.roc`, `examples/todos/src/main.roc`,
  `tests/apps/audio/src/main.roc`, `tests/apps/builders/src/main.roc`,
  `tests/apps/clocks/src/main.roc`, `tests/apps/cmd/src/main.roc`,
  `tests/apps/effects/src/main.roc`,
  `tests/apps/files/src/main.roc`, `tests/apps/folders/src/main.roc`,
  `tests/apps/grants/src/main.roc`,
  `tests/apps/grants/stops/audio.roc`,
  `tests/apps/http/src/main.roc`, `tests/apps/menus/src/main.roc`,
  `tests/apps/overtaken/src/main.roc`, `tests/apps/packages/src/main.roc`,
  `tests/apps/paged/src/main.roc`, `tests/apps/print/src/main.roc`,
  `tests/apps/quick-look/src/main.roc`,
  `tests/apps/sandbox/src/main.roc`,
  `tests/apps/sqlite/src/main.roc`,
  `tests/apps/stored-files/src/main.roc`, `tests/apps/streams/src/main.roc`,
  `tests/apps/surface/src/main.roc`, `tests/apps/tcp/src/main.roc`,
  `tests/apps/windows/src/main.roc`, `tests/apps/worker-waits/src/main.roc`,
  `tests/apps/workers/src/main.roc`,
  `tests/star/collections/GestureCases.roc`, `tests/star/ui/BuilderCost.roc`
- Upstream: no issue found.
  [roc#13549](https://github.com/roc-lang/roc/pull/13549), merged on 2026-11-26
  and not in 0.1.0, evaluates such a value once.

Roc 0.1.0 evaluates an annotated top-level value once at compile time.
When a list, table, outbox or tag leaves its type open, it treats the
value as generic and evaluates it again for each reference. If it cannot
finish that work at compile time, as with a store's cell lenses, the app
repeats it at run time. Save this as `Open.roc` and run
`roc build --no-cache --opt=dev Open.roc`.

```roc
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "0.1.0",
}

import cli.Stdout

numbers : U64 -> List(U64)
numbers = |n| {
	made = (0.U64).until(n).collect()
	dbg n
	made
}

open = { numbers: numbers(10), names: [], add: |n| n + 1.U64 }

closed : { numbers : List(U64), names : List(Str), add : U64 -> U64 }
closed = { numbers: numbers(20), names: [], add: |n| n + 1.U64 }

main! = |args| {
	at = args.len()
	Stdout.line!("${(open.numbers.get(at) ?? 0).to_str()} ${(open.numbers.get(at + 1) ?? 0).to_str()}")?
	Stdout.line!("${(closed.numbers.get(at) ?? 0).to_str()} ${(closed.numbers.get(at + 1) ?? 0).to_str()}")
}
```

The build prints `[dbg] 10` twice and `[dbg] 20` once. In Music each of
the 200 references to `cells` during the first mount built the store
again, which made 118,000 of its 131,000 allocations. The workaround is
the annotation on `cells` in each app, which names every cell's type.
A new cell missing from the annotation is a type error. Before removing
an annotation, compare the `allocations` that `roc run macos test --metrics`
reports for a spec of that app.
A nightly build from December 2026 evaluates both values once, so remove the
annotations with the first release after 0.1.0 that also builds the program
under `open-store`, which needs them too.
`docs/develop.adoc` and `docs/first-app.adoc` tell authors to annotate, and the
examples say why. Remove that too.

## An unspecialized build copies a list written through a generic record

- Name: `generic-record-write`
- Seen with: 0.1.0
- Marked in: `bench/ordered/tests/specs/ordered.scm`,
  `bench/cells/tests/specs/cells.scm`, `docs/develop.adoc`, `platform/Sqlite.roc`
- Upstream: none found.

With `--specialize=no`, a value held in a field of a generic record or tuple is
copied when it is written, because the record still counts as holding it during
the write. The two functions below have the same body, and only the first
leaves the types of the pair open. roc-star is here only to count the bytes.
Save this as `main.roc`.

```roc
app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}

import star.Fuzz
import star.Star

open : (a, b), (a -> a) -> (a, b)
open = |pair, f| match pair {
	(left, right) => (f(left), right)
}

closed : (List(U64), U64), (List(U64) -> List(U64)) -> (List(U64), U64)
closed = |pair, f| match pair {
	(left, right) => (f(left), right)
}

bump : List(U64) -> List(U64)
bump = |list| list.set(0, (list.get(0) ?? 0) + 1) ?? list

bytes! : ((List(U64), U64) -> (List(U64), U64)), U64 => U64
bytes! = |step, n| {
	warm = step((List.repeat(1, n), 7))
	m = Star.start_measure!("write")
	after = step(warm)
	stats = m.finish!()
	_ = after
	stats.requested_bytes
}

target = Fuzz.target_with!({
	name: "pair",
	examples: [Fuzz.example({ name: "one", revision: "1", make: || 1.U64 })],
	generator: Fuzz.u64_in(1, 2),
	test!: |_| crash "\nopen: ${bytes!(|p| open(p, bump), 1000).to_str()} at 1000, ${bytes!(|p| open(p, bump), 4000).to_str()} at 4000\nclosed: ${bytes!(|p| closed(p, bump), 1000).to_str()} at 1000, ${bytes!(|p| closed(p, bump), 4000).to_str()} at 4000",
	show: |n| n.to_str(),
})
```

```sh
roc build --opt=dev --specialize=no main.roc --output=pair
./pair check --report-dir=report
```

It crashes on purpose, to print the figures. With Roc 0.1.0 on Apple silicon,
`open` requests 8,008 bytes at 1,000 items and 32,008 at 4,000, and `closed`
requests none. With nightly-2026-12-21-7b8f42a both request none, and so does
either compiler with `--specialize=yes`.

The engine writes a table through such a record, so a write of one row copies
the table's column. The specs of `bench/app` show it: a step that writes one
row allocates bytes in proportion to the rows, although the number of
allocations does not grow. Each such step has a `growth` limit for
`:allocated-bytes` that names this section. These are the bytes that one write
of three rows allocates with `--opt=dev`, measured with an earlier bench:

| Compiler | 2,000 rows | 200,000 rows |
|---|---|---|
| 0.1.0 | 307,074 | 30,618,754 |
| nightly-2026-12-21-7b8f42a | 39,884 | 39,884 |

A move of a row of an ordered table to another chunk of its order writes the index
from each key to its chunk. These are the bytes of one such move with `--opt=dev`,
called with the two functions above and the table in the place of the list:

| The table is in | 8,000 rows | 64,000 rows |
|---|---|---|
| `closed` | 144 | 144 |
| `open` | 137,904 | 1,037,408 |
| `open`, with `--specialize=yes` | 88 | 88 |

"Move to the end" in `bench/ordered` grows by the same 16 bytes a row. A turn that removes or puts
back rows copies the rows once too, however many it writes: at 64,000 rows, 4.8 MB for 32 removed
rows and 7.5 MB for 2,000.

The app and the engine are the same in both rows of the first table, and with the nightly nothing
in a write follows the number of rows. So the growth comes from the compiler.
Whether this defect alone causes it, or it and others that the nightly also
fixes, is not known: "A closure returned from a generic function copies the list
it holds" has the same effect. The scenarios tried with `--specialize=yes`
(list, outline, timers, windows and handles) no longer grow, or grow only in
proportion where each row must be written.

A field of an open type is enough: the other fields may have closed types, and
taking them out in a function of its own doesn't help. For a list beside the open
value, a box around that value does: the record then has no field of an open type,
and its lists are written in place. The engine keeps the whole store that way
beside the state of the turn. Before, each answer copied the table of the requests in flight, 64,360
bytes with 1,000 requests and 257,512 with 4,000.

These are the bytes of one write to a list of numbers, with `--opt=dev` and with
`--opt=speed --specialize=no` alike. With `--specialize=yes` each is 0.

| The list is | 1,000 items | 4,000 items |
|---|---|---|
| beside a value of an open type, `{ value : a, list : List(U64) }`, for a number and for a text | 8,008 | 32,008 |
| beside such a value and a second one in a box | 8,008 | 32,008 |
| beside a value in a box alone, `{ value : Box(a), list : List(U64) }` | 0 | 0 |
| an argument of its own, beside an argument of an open type | 0 | 0 |
| in a record like the first one, which a returned function holds | 8,112 | 32,112 |
| the same with the value in a box | 104 | 104 |

So for a list beside open values each of them must be in a box, and one that is
left out is enough for the copy. Two places in the engine had one:

- **A view of a table** held the query and the view beside the columns of the
  drawn rows. The first write of a column copied it, 40 bytes for each row.
  Eight turns in one row took 104,176 bytes with 64 rows drawn and 386,800 with
  256. With both in a box they take 25,200 with either.
- **`remount_on`** held its key beside the block of its body. Eight turns in one
  state took 95,216 bytes beside 63 other states and 390,128 beside 255. With
  the key in a box they take 17,264 with either.

The target `turn-cost` of roc-signals compares such turns at two sizes.

A write of the open value itself is another case, and a box around it alone
doesn't stop the copy. These functions can take the place of `open` in the
program above:

```roc
In(outer, s) := { outer : outer, value : s }

Change(w, a) : { change : (w, (a -> a) -> w) }

by_match : In(outer, s), (outer -> outer) -> In(outer, s)
by_match = |i, f| match i {
	In.({ outer, value }) => In.{ outer: f(outer), value }
}

held_statement : U64 -> Change(In(outer, s), outer)
held_statement = |_| {
	change: |i, f| {
		{ outer, value } = i
		In.{ outer: f(outer), value }
	},
}

held_match : U64 -> Change(In(outer, s), outer)
held_match = |_| {
	change: |i, f| match i {
		In.({ outer, value }) => In.{ outer: f(outer), value }
	},
}

box : Box(a), (a -> a) -> Box(a)
box = |held, f| Box.box(f(Box.unbox(held)))

closed_box : Box(List(U64)), (List(U64) -> List(U64)) -> Box(List(U64))
closed_box = |held, f| Box.box(f(Box.unbox(held)))

one_box : (Box(a), b), (a -> a) -> (Box(a), b)
one_box = |pair, f| match pair {
	(left, right) => (Box.box(f(Box.unbox(left))), right)
}

two_boxes : (Box(a), Box(b)), (a -> a) -> (Box(a), Box(b))
two_boxes = |pair, f| match pair {
	(left, right) => (Box.box(f(Box.unbox(left))), right)
}

spare : Box(U8)
spare = Box.box(0)

beside_a_box : Box(a), (a -> a) -> Box(a)
beside_a_box = |held, f| match (held, spare) {
	(first, _) => Box.box(f(Box.unbox(first)))
}
```

The open value is a `List(U64)`, `value` and `right` are a `U64`, in a box for
`two_boxes`, and each write is `list.set(0, 7) ?? crash "in range"`. The bytes of
one write are the same with `--opt=dev` and with `--opt=speed --specialize=no`:

| Function | 1,000 items | 4,000 items |
|---|---|---|
| `by_match` | 8,008 | 32,008 |
| `held_statement`, called as a field of its record | 8,008 | 32,008 |
| `held_match`, called as a field of its record | 0 | 0 |
| `box` | 8,048 | 32,048 |
| `closed_box` | 40 | 40 |
| `one_box` | 8,048 | 32,048 |
| `two_boxes` | 40 | 40 |
| `beside_a_box` | 40 | 40 |

The reason isn't known, so measure a form that isn't in the table.

A write through a cell of the store meets it too. These are the bytes of one
turn with `--opt=dev` over a table of small rows, with one table in the store:

| Compiler | `--specialize` | Rows | One row | Eight rows, one write each | Eight rows in one write |
|---|---|---|---|---|---|
| 0.1.0 | `no` | 1,000 | 82,080 | 1,211,576 | 85,984 |
| 0.1.0 | `no` | 4,000 | 322,080 | 4,851,896 | 325,984 |
| 0.1.0 | `yes` | 1,000 and 4,000 | 408 | 3,336 | 1,824 |

`Table.update` outside a store allocates nothing in any of them. So until the
fix, an app that changes many rows in a turn does it in one `Cell.update`.
The engine's outbox met it too: each `OutboxCell.post` of a handler copied the posts
before it, so roc-signals now keeps them in trees (`PostStack`).

A speed build copies the table too, because it does not specialize either. Five
intervals that each write three rows allocate at most these bytes in one turn:
77,282 at 1,000 rows, 245,282 at 8,000 and 1,589,282 at 64,000. So
`interval.scm` has no fixed bound on bytes, only its `growth` limit.

Generic code that is not specialized also makes small allocations for each value
that passes through it. This program writes and reads rows of five fields with
roc-cbor and counts the allocations.

```roc
app [target] {
	cbor: "https://github.com/lukewilliamboswell/roc-cbor/releases/download/0.6.4-rc.1/32L5k5DXadhmQePQrTHxBbc2hnjPCMgB8mHp7xEDvcX.tar.zst",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import cbor.Cbor
import star.Fuzz
import star.Star

Row : (Str, Str, U64, U64, U64)

counts! : U64 => Str
counts! = |n| {
	rows : List(Row)
	rows = List.repeat(("file.txt", "", 5, 0, 5), n)
	writing = Star.start_measure!("encode")
	bytes = Cbor.encode(rows)
	written = writing.finish!()
	reading = Star.start_measure!("parse")
	back : Try(List(Row), [InvalidCbor(U64), MissingRequiredField(Str)])
	back = Cbor.parse(bytes)
	read = reading.finish!()
	if back != Ok(rows) {
		crash "The rows changed"
	}
	"${n.to_str()} rows: encode ${written.allocs.to_str()}, parse ${read.allocs.to_str()}"
}

target = Fuzz.target_with!({
	name: "rows",
	examples: [Fuzz.example({ name: "one", revision: "1", make: || 1.U64 })],
	generator: Fuzz.u64_in(1, 2),
	test!: |_| crash "\n${counts!(8)}\n${counts!(64)}",
	show: |n| n.to_str(),
})
```

```sh
roc build --opt=dev --specialize=no main.roc --output=rows
./rows check --report-dir=report
```

It crashes on purpose, and `report/report.json` has the counts. With
`--specialize=no`, 8 rows take 68 allocations to write and 64 rows take 516, so
each row takes 8. With `--specialize=yes` both take 1. Reading takes 3 and 2 at
both sizes.

The engine's `WireCodec` uses roc-cbor with sorted keys and strict checks, which
cost more than its defaults. These are the allocations for each added row with
`--opt=dev`. The tuple is the row above, and the record is
`{ a : Str, b : Str, c : U64, d : U64, e : Bool }`.

| Row | Codec | Write, `no` | Read, `no` | Write, `yes` | Read, `yes` |
|---|---|---|---|---|---|
| Tuple | `WireCodec` | 44 | 16 | 0 | 5 |
| Tuple | roc-cbor, same options | 20 | 5 | 0 | 5 |
| Tuple | roc-cbor, defaults | 8 | none | 0 | none |
| Record | `WireCodec` | 132 | 21 | 22 | 15 |
| Record | roc-cbor, same options | 108 | 16 | 22 | 15 |
| Record | roc-cbor, defaults | 8 | 1 | 0 | 0 |

So a layer of generic code around a codec costs again for each value, and
`--specialize=yes` removes that part. What a record still costs then is the
sorting of its keys and the checks. Until the fix, keep such layers thin, and
send many small values as one piece of bytes. `Sqlite.Rows` does:
a job that answers 100 rows of five columns as plain rows makes 11,994 allocations
of 6.3 MB, and the page 5,746 of 1.0 MB. The bytes in the job grow faster than the
rows. `bench/app/tests/specs/database-answer.scm` holds what the rows cost now.

A write of a store cell pays the same way. The engine keeps a store as nested
pairs, the first cell beside a pair of the second and all the rest, because that
gives each cell a type of its own. A write takes the pairs around its cell apart
and builds them again, and each is an allocation. This program does it without
the engine, for the first and the second-last of 64 cells.

```roc
app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}

import star.Fuzz
import star.Star

Cell(whole, a) : { get : (whole -> a), modify : (whole, (a -> a) -> whole) }

Cells(whole, st, h) := { init : st, make : ((whole -> st), (whole, (st -> st) -> whole) -> h) }.{
	map2 : Cells(whole, a, ha), Cells(whole, b, hb), (ha, hb -> hc) -> Cells(whole, (a, b), hc)
	map2 = |l, r, combine| {
		lm = l.make
		rm = r.make
		{
			init: (l.init, r.init),
			make: |get, modify| combine(
				lm(|w| left(get(w)), |w, f| modify(w, |(a, b)| (f(a), b))),
				rm(|w| right(get(w)), |w, f| modify(w, |(a, b)| (a, f(b)))),
			),
		}
	}
}

left : (a, b) -> a
left = |(a, _)| a

right : (a, b) -> b
right = |(_, b)| b

cell : a -> Cells(whole, a, List(Cell(whole, a)))
cell = |init| { init, make: |get, modify| [{ get, modify }] }

## Each adds cells before those of `rest`, as a longer record does.
one = |rest| Cells.map2(cell(0.U64), rest, List.concat)

seven = |rest| one(one(one(one(one(one(one(rest)))))))

all = seven(seven(seven(seven(seven(seven(seven(seven(seven(cell(0.U64))))))))))

cells : List(Cell(_, U64))
cells = (all.make)(|w| w, |w, f| f(w))

test! : U64 => Fuzz.Outcome
test! = |n| {
	first = cells.get(0) ?? crash "There are 64 cells"
	last = cells.get(62) ?? crash "There are 64 cells"
	start = Box.box((first.modify)(all.init, |x| x + n))
	writing_first = Star.start_measure!("first")
	next = Box.box((first.modify)(Box.unbox(start), |x| x + n))
	a = writing_first.finish!()
	writing_last = Star.start_measure!("last")
	end = Box.box((last.modify)(Box.unbox(next), |x| x + n))
	b = writing_last.finish!()
	crash "\n${(last.get)(Box.unbox(end)).to_str()}: first ${a.allocs.to_str()}/${a.requested_bytes.to_str()}, last ${b.allocs.to_str()}/${b.requested_bytes.to_str()}"
}

target = Fuzz.target_with!({
	name: "cells",
	examples: [Fuzz.example({ name: "one", revision: "1", make: || 1.U64 })],
	generator: Fuzz.u64_in(1, 2),
	test!,
	show: |n| n.to_str(),
})
```

It crashes on purpose, and prints allocations and bytes. With `--opt=dev`:

| Compiler | `--specialize` | First cell | Second-last cell |
|---|---|---|---|
| 0.1.0 | `no` | 5 / 1,672 | 67 / 5,648 |
| 0.1.0 | `yes` | 1 / 520 | 1 / 520 |

With `cells` made inside `test!`, the program takes 4 in either place, also with
`--specialize=no`. That does not help an app: the engine keeps a write in a
handler, and there each pair is an allocation again wherever the store is made.

The engine shows the same with 200 cells in one record. A turn that writes the
first of them takes 16 allocations, and one that writes the last takes 215.

Before you turn specialization on with a newer Roc, look at the compile time too.
In a specialized build it grows much faster than the number of cells: the gate
below builds quickly with 32 cells, takes many times as long with 64, and did not
finish with 200 before we stopped it. See "Large stores compile slowly with
specialization".

roc-signals holds what a cell adds in `fuzz/cell-cost`. Until the fix, an app with
many cells groups them (`docs/develop.adoc`, "Recover from common mistakes"), as
Music and `bench/app` do. In an app that keeps 64 cells in groups of 8, a write of
the last takes 18 allocations instead of 67. Remove that advice with the fix, and
make the write step of `bench/cells` `constant`.

The box in the engine is the only workaround. With the next compiler, run
`blueprint run check -- bench`, which reports each limit that no step needs any
more. Remove those, and name the closure section in the ones that remain if the
defect here is gone.

## A closure returned from a generic function copies the list it holds

- Name: `generic-closure-write`
- Seen with: 0.1.0, nightly-2026-12-21-7b8f42a
- Marked in: nothing
- Upstream: none found with these programs.
  [roc#14072](https://github.com/roc-lang/roc/issues/14072), open, describes
  the same kind of copy.

With `--specialize=no`, a closure that holds a `List(a)`, writes one element
when it is called and returns the closure that holds the result copies the
whole list on every call, although the list has one owner. The copy goes away
when the same code is written for `U64` in place of `a`, or with
`--specialize=yes`. roc-star is here only to count the bytes. Save this as
`main.roc`.

```roc
app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}

import star.Fuzz
import star.Star

## A function that holds a list, writes one element when it is called and
## returns the function that holds the result.
Open(a) := [Open((a -> Open(a)))]

open : List(a) -> Open(a)
open = |values| Open(|x| open(values.set(0, x) ?? values))

Closed := [Closed((U64 -> Closed))]

closed : List(U64) -> Closed
closed = |values| Closed(|x| closed(values.set(0, x) ?? values))

call_open : Open(a), a -> Open(a)
call_open = |Open(f), x| f(x)

call_closed : Closed, U64 -> Closed
call_closed = |Closed(f), x| f(x)

numbers : U64 -> List(U64)
numbers = |n| List.repeat(1, n)

bytes_open! : U64 => U64
bytes_open! = |n| {
	warm = call_open(open(numbers(n)), 7)
	m = Star.start_measure!("open")
	after = call_open(warm, 8)
	stats = m.finish!()
	_ = call_open(after, 9)
	stats.requested_bytes
}

bytes_closed! : U64 => U64
bytes_closed! = |n| {
	warm = call_closed(closed(numbers(n)), 7)
	m = Star.start_measure!("closed")
	after = call_closed(warm, 8)
	stats = m.finish!()
	_ = call_closed(after, 9)
	stats.requested_bytes
}

target = Fuzz.target_with!({
	name: "issue",
	examples: [Fuzz.example({ name: "one", revision: "1", make: || 1.U64 })],
	generator: Fuzz.u64_in(1, 2),
	test!: |_| crash "\nopen: ${bytes_open!(1000).to_str()} at 1000, ${bytes_open!(4000).to_str()} at 4000\nclosed: ${bytes_closed!(1000).to_str()} at 1000, ${bytes_closed!(4000).to_str()} at 4000",
	show: |n| n.to_str(),
})
```

```sh
roc build --opt=dev --specialize=no main.roc --output=repro
./repro check --report-dir=report
```

It crashes on purpose, to print the figures. Bytes requested by one call, with
`--opt=dev` or `--opt=size`, on Apple silicon:

| Compiler | `--specialize` | `open`, 1,000 items | `open`, 4,000 items | `closed` |
|---|---|---|---|---|
| 0.1.0 | `no` | 8,104 | 32,104 | 72 |
| 0.1.0 | `yes` | 0 | 0 | 0 |
| nightly-2026-12-21-7b8f42a | `no` | 8,008 | 32,008 | 0 |
| nightly-2026-12-21-7b8f42a | `yes` | 0 | 0 | 0 |

`open` should write in place, as `closed` does. We have not run
`--opt=speed`. [roc#13667](https://github.com/roc-lang/roc/issues/13667) is
similar, but it needed a callee in another module and did not occur with
`--opt=dev`.

Neither of two changes to the program helps. We gave `Open` a second function,
`(U64 -> Try(a, [OutOfBounds]))`, and we gave it a second variant, as
roc-signals does for [roc#13374](https://github.com/roc-lang/roc/issues/13374).
Both still request over 8,000 bytes at 1,000 items.

A function defined inside another one does the same. `write` below takes a
function out of a list, calls it and puts the result back. Add this to the
program above, and print `bytes_inner!` and `bytes_outer!` as it prints the
others.

```roc
outer : List(Closed), U64 -> List(Closed)
outer = |sites, x| {
	{ list, prev } = sites.replace(0, closed([])) ?? crash "empty"
	list.set(0, call_closed(prev, x)) ?? crash "empty"
}

bytes_outer! : U64 => U64
bytes_outer! = |n| {
	warm = outer(outer([closed(numbers(n))], 7), 8)
	m = Star.start_measure!("outer")
	after = outer(warm, 9)
	stats = m.finish!()
	_ = outer(after, 1)
	stats.requested_bytes
}

bytes_inner! : U64 => U64
bytes_inner! = |n| {
	write = |sites, x| {
		{ list, prev } = sites.replace(0, closed([])) ?? crash "empty"
		list.set(0, call_closed(prev, x)) ?? crash "empty"
	}
	warm = write(write([closed(numbers(n))], 7), 8)
	m = Star.start_measure!("inner")
	after = write(warm, 9)
	stats = m.finish!()
	_ = write(after, 1)
	stats.requested_bytes
}
```

With 0.1.0, `--opt=dev` and `--specialize=no`, `inner` requests 8,176 bytes at
1,000 items and 32,176 at 4,000, and `outer` requests 144 at both. With
`--specialize=yes` both request none. If the inner function only calls `outer`,
nothing is copied. So write a list in a function of its own at the top level
and give its types.

This is the likely cause of a copy that every app has. A site that draws a
table is a closure from a generic function, and it holds the drawn rows. Each
turn that changes one drawn row therefore copies columns of all drawn rows. A
Shift-Down in a list costs about 190 bytes for each drawn row, which is about
8 kB with 40 of them. It does not grow with the table: with 40 rows drawn, one
key press requests 25,390 bytes at 1,000 rows, 25,414 at 10,000 and 27,214 at
100,000, and roc-signals' `view-selection-scaling key-press-scrolled` holds
that. A specialized build copies none of it. The same gate's `key-press`, which
draws every row, is a known defect there, and it passes when the compiler has
the fix.

None of the cases in this section has been reported.

A second case looks like the same defect, but we have not shown that it is. Here
the state is held behind an ordinary type, `One`, `Only` or `Two`, that does not
name it, and the three differ in how many functions hold it and what they do.
Save this as `main.roc` in a directory of its own, and build and check it with
the two commands above.

```roc
app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}

import star.Fuzz
import star.Star

## One function edits the state it holds, or reads it.
One := { call : ([Edit(U64), Read] -> { next : One, answer : U64 }) }

one : state, (state, U64 -> state), (state -> U64) -> One
one = |state, apply, read| {
	call: |ask| match ask {
		Edit(x) => { next: one(apply(state, x), apply, read), answer: 0 }
		Read => {
			answer = read(state)
			{ next: one(state, apply, read), answer }
		}
	},
}

edit_one : Box(One), U64 -> Box(One)
edit_one = |boxed, x| {
	{ call } = Box.unbox(boxed)
	Box.box(call(Edit(x)).next)
}

## One function only edits it.
Only := { edit : (U64 -> Only) }

only : state, (state, U64 -> state) -> Only
only = |state, apply| { edit: |x| only(apply(state, x), apply) }

edit_only : Box(Only), U64 -> Box(Only)
edit_only = |boxed, x| {
	{ edit } = Box.unbox(boxed)
	Box.box(edit(x))
}

## One function edits it and another reads it.
Two := { edit : (U64 -> Two), read : ({} -> U64) }

two : state, (state, U64 -> state), (state -> U64) -> Two
two = |state, apply, read| { edit: |x| two(apply(state, x), apply, read), read: |_| read(state) }

edit_two : Box(Two), U64 -> Box(Two)
edit_two = |boxed, x| {
	{ edit, .. } = Box.unbox(boxed)
	Box.box(edit(x))
}

write : List(U64), U64 -> List(U64)
write = |list, x| list.set(0, x) ?? list

first : List(U64) -> U64
first = |list| list.get(0) ?? 0

bytes! : a, (a, U64 -> a) => { bytes : U64, after : a }
bytes! = |start, step| {
	warm = step(start, 7)
	m = Star.start_measure!("edit")
	after = step(warm, 8)
	stats = m.finish!()
	{ bytes: stats.requested_bytes, after }
}

row! : U64 => Str
row! = |n| {
	a = bytes!(Box.box(one(List.repeat(1, n), write, first)), edit_one)
	b = bytes!(Box.box(only(List.repeat(1, n), write)), edit_only)
	c = bytes!(Box.box(two(List.repeat(1, n), write, first)), edit_two)
	kept = (Box.unbox(a.after).call)(Read).answer + (Box.unbox(c.after).read)({})
	_ = edit_only(b.after, 9)
	"${n.to_str()} items: one ${a.bytes.to_str()}, only ${b.bytes.to_str()}, two ${c.bytes.to_str()} (check ${kept.to_str()})"
}

target = Fuzz.target_with!({
	name: "held",
	examples: [Fuzz.example({ name: "one", revision: "1", make: || 1.U64 })],
	generator: Fuzz.u64_in(1, 2),
	test!: |_| crash "\n${row!(1000)}\n${row!(4000)}",
	show: |n| n.to_str(),
})
```

It also crashes on purpose, to print the figures. Bytes requested by one edit
with `--opt=dev` on Apple silicon, at 1,000 and at 4,000 items:

| Compiler | `--specialize` | `one` | `only` | `two` |
|---|---|---|---|---|
| 0.1.0 | `no` | 136, 136 | 128, 128 | 248, 248 |
| 0.1.0 | `yes` | 128, 128 | 8,032, 32,032 | 240, 240 |
| nightly-2026-12-21-7b8f42a | `no` | 8,032, 32,032 | 8,032, 32,032 | 248, 248 |
| nightly-2026-12-21-7b8f42a | `yes` | 24, 24 | 24, 24 | 240, 240 |

All three should write in place. Only `two` does in every build, so a worker
that keeps a state for edits holds it in that form (see
`plans/workers/17-update-a-prepared-state.md`).

A third case writes nothing. A function given to `fold` or `map_ok` that looks
a key up in a table copies all the rows of the table, whether it holds the
table itself or calls a local function that does. It happens when the values of
the table hold a reference, such as a `Str`, and the call that makes the
function is the last use of the table. The copy comes at the start of that
call, so it is there also when the call takes another branch. The same lookup
in a loop copies nothing, and neither do local functions that only call each
other. We have not shown that it is the same defect. Save this as `main.roc` in a
directory of its own, and build and check it with the two commands above.

```roc
app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}

import star.Fuzz
import star.Star

Table(k, v) := { rows : Dict(k, { row : v, serial : U64 }) }

serial_of : Table(k, v), k -> U64
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
serial_of = |table, key| match table.rows.get(key) {
	Ok({ serial, .. }) => serial
	Err(_) => 0
}

## The function given to `fold` holds the table. Nothing calls it for `Skip`.
folded : [Skip, Look], Table(k, v), List(k) -> U64
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
folded = |how, table, keys| match how {
	Skip => 1
	Look => keys.fold(0, |sum, key| sum + serial_of(table, key))
}

## The function given to `map_ok` calls a local function that holds the table.
mapped : [Skip, Look], Table(k, v), k -> U64
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
mapped = |how, table, key| match how {
	Skip => 1
	Look => {
		found : Try(k, [None])
		found = Ok(key)
		one = |asked| serial_of(table, asked)
		found.map_ok(|asked| one(asked)) ?? 0
	}
}

## Local functions that hold the table call each other.
local : [Skip, Look], Table(k, v), k -> U64
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
local = |how, table, key| match how {
	Skip => 1
	Look => {
		one = |asked| serial_of(table, asked)
		same = |asked| if (one(asked) == 1) one(asked) else 0
		same(key)
	}
}

made : U64 -> Table(U64, Str)
made = |n| { rows: List.repeat({}, n).map_with_index(|_, i| i).fold(Dict.empty(), |rows, i| rows.insert(i, { row: "a", serial: i })) }

Case : [Fold, Mapped, Local]

bytes! : U64, Case, [Skip, Look] => U64
bytes! = |n, which, how| {
	table = made(n)
	m = Star.start_measure!("look")
	sum = match which {
		Fold => folded(how, table, [1])
		Mapped => mapped(how, table, 1)
		Local => local(how, table, 1)
	}
	stats = m.finish!()
	if (sum == 1) stats.requested_bytes else crash "wrong sum"
}

line! : Str, Case => Str
line! = |name, which| "${name}: look ${bytes!(1000, which, Look).to_str()}, ${bytes!(4000, which, Look).to_str()}, skip ${bytes!(1000, which, Skip).to_str()}, ${bytes!(4000, which, Skip).to_str()}"

target = Fuzz.target_with!({
	name: "look",
	examples: [Fuzz.example({ name: "one", revision: "1", make: || 1.U64 })],
	generator: Fuzz.u64_in(1, 2),
	test!: |_| crash "\n${line!("fold", Fold)}\n${line!("map_ok", Mapped)}\n${line!("local", Local)}",
	show: |n| n.to_str(),
})
```

It crashes on purpose, to print the figures. Bytes requested by one call with
0.1.0 and `--opt=dev` on Apple silicon, at 1,000 and at 4,000 rows:

| `--specialize` | Branch | `fold` | `map_ok` | `local` |
|---|---|---|---|---|
| `no` | `Look` | 79,360, 325,120 | 79,496, 325,256 | 0, 0 |
| `no` | `Skip` | 79,360, 325,120 | 79,360, 325,120 | 0, 0 |
| `yes` | both | 0, 0 | 0, 0 | 0, 0 |

None should copy the rows. The `fold` copies the same with `--opt=speed`. We
have not run it with a nightly. The rules of a selection in roc-signals
(`SelectionCore` and `Gestures`) look keys up in loops and in functions of the
module for this reason, and its `fuzz/settle-scaling`, which is in the routine
run there, fails when they don't. Try the shorter forms again with a new
compiler.

Nothing works around the first two cases. The engine meets the first in the site
of a request, a function that holds the list of the requests it waits for. An
answer that overtakes others removes an item from the middle and copies the
list, 32 bytes for each request, while an answer in order copies nothing. The
check of `bench/waits` allows for that. Once a compiler writes that list in
place, the check holds the bytes of an answer flat. In a program with the
engine's shape the copy stays when the values of an open type are in a box or
behind functions of their own. It goes when the function that makes the closure
takes only the list, and the items hold functions in place of those values. That
would change how the engine keeps every kind of request. No gate of roc-signals
shows this defect: `cell-turn-scaling row-item` and `row-cell`, once taken for
it, pass since the engine keeps its store in a box (`generic-record-write`). To
see whether a new compiler has the fix, run the three programs above.

## An unspecialized loop over a range allocates for each number

- Name: `range-loop`
- Seen with: 0.1.0
- Marked in: `examples/mandelbrot/logic/Bands.roc`, `platform/Audio.roc`,
  `platform/Sqlite.roc` x2
- Upstream: [roc#12886](https://github.com/roc-lang/roc/issues/12886), closed
  on 2026-12-10, after 0.1.0.

With `--specialize=no`, a loop over a range of numbers allocates once for each
number, about 112 bytes, whether it is a `for` or a `fold`. A `while` that
counts allocates nothing, and a loop over a list allocates once or twice in
all. roc-star is here only to count. Save this as `main.roc`.

```roc
app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}

import star.Fuzz
import star.Star

## Each adds the numbers below `n`.
until_fold : U64 -> U64
until_fold = |n| (0.U64).until(n).fold(0, |sum, k| sum + k)

for_range : U64 -> U64
for_range = |n| {
	var $sum = 0
	for k in 0.U64..<n {
		$sum = $sum + k
	}
	$sum
}

counted : U64 -> U64
counted = |n| {
	var $sum = 0
	var $k = 0.U64
	while $k < n {
		$sum = $sum + $k
		$k = $k + 1
	}
	$sum
}

list_fold : List(U64) -> U64
list_fold = |keys| keys.fold(0, |sum, k| sum + k)

for_list : List(U64) -> U64
for_list = |keys| {
	var $sum = 0
	for k in keys {
		$sum = $sum + k
	}
	$sum
}

list_iter : List(U64) -> U64
list_iter = |keys| keys.iter().fold(0, |sum, k| sum + k)

cost! : (a -> U64), a, U64 => Str
cost! = |f, input, want| {
	m = Star.start_measure!("loop")
	sum = f(input)
	stats = m.finish!()
	if (sum == want) "${stats.allocs.to_str()}/${stats.requested_bytes.to_str()}" else crash "wrong sum"
}

row! : U64 => Str
row! = |n| {
	keys = List.repeat(1.U64, n)
	below = n * (n - 1) // 2
	"${n.to_str()}: until.fold ${cost!(until_fold, n, below)} | for range ${cost!(for_range, n, below)} | while ${cost!(counted, n, below)} | list.fold ${cost!(list_fold, keys, n)} | for list ${cost!(for_list, keys, n)} | list.iter.fold ${cost!(list_iter, keys, n)}"
}

target = Fuzz.target_with!({
	name: "range",
	examples: [Fuzz.example({ name: "one", revision: "1", make: || 1.U64 })],
	generator: Fuzz.u64_in(1, 2),
	test!: |_| crash "\n${row!(1000)}\n${row!(4000)}",
	show: |n| n.to_str(),
})
```

```sh
roc build --opt=dev --specialize=no main.roc --output=loops
./loops check --report-dir=report
```

It crashes on purpose, to print the figures. Allocations of one loop with
`--opt=dev` on Apple silicon, at 1,000 and at 4,000 numbers:

| Compiler | `until(n).fold` | `for k in 0..<n` | `while` | `for` over a list |
|---|---|---|---|---|
| 0.1.0 | 1,002, 4,002 | 1,002, 4,002 | 0, 0 | 1, 1 |
| nightly-2026-12-21-7b8f42a | 3, 3 | 2, 2 | 0, 0 | 1, 1 |

With `--specialize=yes` neither compiler allocates in any of them. We have not
run this program with `--opt=speed`, but the two loops below allocate the same
number of times with `--opt=speed --specialize=no` as with `--opt=dev`.

Two loops use a counting `while` instead: the one over the pixels of a line in
Mandelbrot, and the one that reads the numbers of a sound's measurements. In
each, the count follows the picture or the sound. On 0.1.0 a job that draws ten
lines of 320 pixels went from 3,263 allocations to 43, and one reading of 88
measurements from 98 to 4. Write them over a range again
once the pinned compiler has the fix, `for x in (0.U32).until(view.width)` in
the first. Other loops over a range in the examples and benches are left as
they are, because they are short or run once.

## `List.concat` loses the room reserved on an empty list

- Name: `concat-reserve`
- Seen with: 0.1.0
- Marked in: `platform/FileInternal.roc`
- Upstream: [roc#13607](https://github.com/roc-lang/roc/issues/13607), closed
  on 2026-12-16, after 0.1.0.

`List.with_capacity(n).concat(xs)` returns `xs` with no room beyond its own
length, so the next `append` allocates again. It happens only when the first
list is empty.
[roc#13607](https://github.com/roc-lang/roc/issues/13607) has a program that
prints the capacities, and
[roc#13947](https://github.com/roc-lang/roc/pull/13947), merged on 2026-12-16,
fixes it, after 0.1.0.

`range_payload` calls `reserve` on the list that comes first, which keeps the
room. Once the pinned compiler has the fix, either form works, so remove the
mark. No other list in this repository is reserved, joined to another while it
is empty and then extended.

## A call that gets one value twice can change it while it is read

- Name: `one-value-twice`
- Seen with: 0.1.0
- Marked in: `docs/lists.adoc`, `platform/Worker.roc`
- Upstream: none found with this program.

In a build that is not specialized, a function that gets one value as two
arguments can see its first argument change when it writes the second. The
compiler counts one holder too few, so the write goes to the memory that is
still read. The value is wrong, and nothing says so. When the write makes the
memory larger, the function can read memory that has been freed. Save this as
`twice.roc`:

```roc
## Writes `state`, then reads `list`, which must still hold its own value.
write_then_read : List(U64), List(U64) -> U64
write_then_read = |list, state| {
	written = state.set(3, 100) ?? state
	(list.get(3) ?? 0) + (written.get(0) ?? 0) * 0
}

expect {
	list = List.repeat(5.U64, 4)
	write_then_read(list, list) == 5
}

expect {
	list = List.repeat(5.U64, 4)
	list.fold(list, |state, value| if (value == 100) (state.set(0, 7) ?? state) else (state.set(3, 100) ?? state)) == [5, 5, 5, 100]
}

expect {
	list = List.repeat(5.U64, 4)
	var $state = list
	for value in list {
		$state = if (value == 100) ($state.set(0, 7) ?? $state) else ($state.set(3, 100) ?? $state)
	}
	$state == [5, 5, 5, 100]
}

expect {
	list = List.repeat(5.U64, 4)
	list.fold({ list: list }, |{ list: state }, value| { list: if (value == 100) (state.set(0, 7) ?? state) else (state.set(3, 100) ?? state) }).list == [5, 5, 5, 100]
}
```

```sh
roc test twice.roc
roc test --opt=dev twice.roc
roc test --opt=size twice.roc
roc test --opt=speed --specialize=no twice.roc
roc test --opt=interpreter twice.roc
roc test --opt=speed twice.roc
roc test --opt=dev --specialize=yes twice.roc
```

In the first five, the first two tests fail, and the last two tests pass. In the
last two commands, all four pass. The builds that the tool makes are not specialized,
so they have the defect. The value must be made while the program runs and must
have no other holder.

| Call, where the function writes one of its arguments and then reads the other | Result |
|---|---|
| `f(x, x)`, also with another argument between them or under two names | wrong |
| `f(r, r)` and `f(r.items, r)` for a record | wrong |
| `f(table, table)` for a `Table` of roc-signals, in dev and size | wrong for most writes |
| `g(r.table, r)`, where `g` puts a text that `r` holds into the table, in dev | wrong |
| the same in size and `speed --specialize=no` | right, because the write copies the table (see below) |
| `list.fold(list, …)`, `list.fold_rev(list, …)`, `dict.fold(dict, …)` | wrong |
| `r.items.fold(r, …)` that writes `items` | wrong |
| `f(x, { items: x })`, and the same with a tuple, a tag or a list around `x` | right |
| `list.fold({ list: list }, …)` | right |
| `f(x, \|\| write(x))`, and `list.map(…)` with a function that holds `list` | right |
| `for value in x` that starts from `x` | right |
| `a.concat(a)`, `dict.insert_all(dict)`, `set.union(set)`, `set.difference(set)` | right |

`Table.fold` and `OrderedTable.fold` in roc-signals' engine put what they walk
in a record first, as in the fourth test, so
`table.fold(table, |kept, key, row| …)` is right. The scaling gate
`table-walk-scaling` there holds that in every kind of build.

A cell has kept a second holder of its value in every case measured so far, and
that hides the defect. These are updates of a cell in dev and size builds without
specialization. The update before each one had made the value. The first engine is
that of roc-signals 8bb5db11. The second, a787eebd, writes a store in place:

| In the update of a cell | Engine that copies | Engine that writes in place |
|---|---|---|
| `f(list, list)`, for a list in a store or in a local state | right | right |
| `list.fold(list, …)`, in a store or in a local state | right | right |
| `r.items.fold(r, …)` that writes `items`, for a record in a store | right | right |
| a fold of `drop_if` over the list that it starts from, in a store or in a local state | right | right |
| `Table.fold` with `remove`, for a table in a store | right | right |
| `f(table, table)`, for a table in a store | right | wrong in dev and size |
| `g(r.table, r)`, where `r` is made in the update around the table of a store | right | wrong in dev, right in size |

An answer had no such holder. The engine decoded it and gave it to the app's
function, and nothing else held it. So a `resolve` of `resource`, a reaction
(`react`, `on_result`) or a function given to `Ask.map` that folded the answer over
itself, with the step of the second test, gave [7, 5, 5, 100] in place of
[5, 5, 5, 100]. A list of dropped files did the same.

| What the app's function gets | Wrong with roc-signals | In builds |
|---|---|---|
| An answer, in `resolve` or a reaction | 8e159ebe, 45b468f9 and 04318e7c | dev and size |
| An answer, in `Ask.map` | an engine before f99073aa | dev; not measured in size |
| A list that comes with an event, such as dropped files | 04318e7c, the only one measured | dev and size |
| A message from outside the page | the code has the same form; not measured | |
| The text of a field, or a service's update | right | |

Since roc-signals f99073aa the engine keeps such a value in a list, `[value]`, and
asks for the length of that list after the app's function has returned
(`kept_until` in `engine/Core.roc`). A record around the value, `{ value: value }`,
didn't help in a small program. The gate `update-values` there has 30 cases of what
an app's function gets, those of a cell included, and all are right in dev, size and
`speed --specialize=no`.

The engine can't hold a value that a function of the app made. In
`signal.map(g).map(f)`, `f` gets the new list of `g` and nothing else holds it, so
`list.fold(list, …)` in `f` is wrong. This loop is right in all three builds:

```roc
var $next = list
for value in list {
	$next = step($next, value)
}
```

The input of a worker's job had no other holder either. A job, a stream that starts
from its input, a preparation and a job over a prepared state each got [7, 5, 5, 100]
from the same fold. The platform now holds the input while the job runs. It doesn't
when the input carries a database, because that must close with its last holder. So a
job with such an input must still use each value once, as the loop above does, and an
app must not rely on a second holder.

The spec `rewrite` of the fixture app `workers` has these cases, with a step that
also counts how often it ran. With Roc 0.1.0, in dev and in `speed --specialize=no`,
those four were wrong before and are right now. A stream whose updates read an input
that its function holds, and a prepared state, were right before too. The body of a
job, run alone in the same two builds on a list beside a database, was still wrong.
Not measured: a size build.

Nothing can protect a function of the app that gets one value twice, or a fold
over a plain list or dictionary. The marked section of the manual tells authors
how to write those.

The defect also stops two larger changes. Both have been written and work, and
both take away the second holder that hides this defect in the builds that apps
ship. Take them up again when the pinned compiler has the fix.

- **An engine that writes a large list or table of a store in place.** With it,
  "Clear Completed" in To-Do left completed tasks in the list. So a write to a
  store still copies (see "An unspecialized build copies a list written through a
  generic record"). A second such engine was put aside for the two wrong results in
  the table of updates.
- **Keyed writes that own their table.** In size and `speed --specialize=no` a caller that
  holds the text of a row keeps its hold on the table that it gives to a write, so
  each write copies the table (a form of roc-lang/roc#13624). With the change,
  `g(r.table, r)` is wrong there too.

The examples therefore list their changes and give them to `Table.apply`, which
writes once. In a size build, "Clear Completed" as a fold of `remove` requested
4,985,080 bytes for 256 tasks and 78,314,496 for 1,024. With `apply` it requests
173,552 and 805,160 bytes, and makes 72 and 78 allocations in place of 823 and 3,127.

The entries of the platform don't copy the tables of the requests, although
`event_for_host` gives the engine `Box.unbox(boxed)` in the call itself. The scaling
gate of roc-signals showed such copies because it called the entry through a closure
that held the page. No app does that. These are the bytes of one turn of the pages
`answers` and `posts` of `bench/app`, with a button added that starts a request and
cancels it. They were built with `speed --specialize=no` and roc-signals f99073aa, and
recorded through the Swift host. The last two columns are from a platform that was
changed to hold the page during the call:

| Turn | 64 | 256 | 1,024 | Page held, 64 | Page held, 1,024 |
|---|---|---|---|---|---|
| A click that starts a request, by the requests in flight | 11,864 | 11,864 | 11,864 | 19,168 | 126,688 |
| A click that cancels one, by the requests in flight | 9,674 | 9,674 | 9,674 | 10,818 | 26,178 |
| One answer, by the requests in flight | 12,650 | 12,794 | 12,938 | 17,906 | 94,994 |
| A click that puts a request in line, by those that wait | 12,936 | 12,936 | 12,936 | 13,048 | 13,048 |
| A click that takes one out of the line, by those that wait | 9,650 | 9,650 | 9,650 | 9,762 | 9,762 |
| One answer that lets one leave the line, by those that wait | 12,546 | 12,690 | 12,834 | 602,522 | 602,810 |

In the last three rows 4,096 requests are in flight, so the answer copies their table
at every length of the line when the page is held. The clicks in those rows don't copy
the line even then, so they don't show that such a copy would be seen. An entry must not use the page
after it has given it to the engine. Not measured: `handles_for_host`, which has the form
of the entry for clicks.

When all four tests pass with the new compiler, remove the records from the two
folds, `kept_until` from the engine and, with `can_share`, from `platform/Worker.roc`,
and the section from the manual. Keep the gate, the spec and the tests.

## An unspecialized build frees a tree that is still used

- Name: `tuple-match-boxes`
- Seen with: 0.1.0
- Marked in: nothing
- Upstream: none found with this program.
  [roc#14025](https://github.com/roc-lang/roc/issues/14025),
  [roc#14092](https://github.com/roc-lang/roc/issues/14092) and
  [roc#14337](https://github.com/roc-lang/roc/issues/14337), all open, are
  other programs in which a value is released too early.

A function can give a wrong value, crash or never end, and the compiler says
nothing. We know one shape that does it, and every part is needed:

- a generic function matches a tuple of two of its parameters, and both hold
  a box;
- it unboxes both;
- one branch passes the record of one box, and the original parameter of the
  other, to a second function;
- the second function calls the first;
- another branch reads the record of the other box.

The branch with the call does not have to run. Save this as `boxes.roc`:

```roc
Tree(a) := [Leaf(a), Fork(Box({ bit : U8, left : Tree(a), right : Tree(a) }))]

meet : Tree(a), Tree(a) -> Tree(a)
meet = |first, second| match (first, second) {
	(_, Leaf(_)) => first
	(Leaf(value), _) => beside(second, value)
	(Fork(a), Fork(b)) => {
		one = Box.unbox(a)
		two = Box.unbox(b)
		if one.bit > 100 {
			# No tree has such a bit, so this never runs.
			under(two, first)
		} else {
			fork(one.bit, meet(one.left, two.left), meet(one.right, two.right))
		}
	}
}

under : { bit : U8, left : Tree(a), right : Tree(a) }, Tree(a) -> Tree(a)
under = |{ bit, left, right }, node| fork(bit, meet(left, node), right)

beside : Tree(a), a -> Tree(a)
beside = |node, value| fork(0, node, Leaf(value))

fork : U8, Tree(a), Tree(a) -> Tree(a)
fork = |bit, left, right| Fork(Box.box({ bit, left, right }))

show : Tree(a) -> Str
show = |tree| match tree {
	Leaf(_) => "."
	Fork(boxed) => {
		{ bit, left, right } = Box.unbox(boxed)
		"${bit.to_str()}(${show(left)} ${show(right)})"
	}
}

expect {
	leaf = |text| Leaf(text)
	first = fork(3, leaf("a"), fork(2, leaf("a"), leaf("a")))
	second = fork(2, fork(1, leaf("a"), fork(0, leaf("a"), leaf("a"))), leaf("a"))
	got = show(meet(first, second))
	dbg got
	got == "3(0(1(. 0(. .)) .) 2(. .))"
}
```

```sh
roc test boxes.roc
roc test --opt=size boxes.roc
roc test --opt=speed --specialize=no boxes.roc
roc test --opt=speed boxes.roc
roc test --opt=dev --specialize=yes boxes.roc
roc test --opt=interpreter boxes.roc
```

The first three fail with `2(0(1(. 0(. .)) .) 2(. .))`. This includes the
unspecialized speed build that the manual tells authors to ship. The last
three pass. The tree itself has the right bits. A box is released once too
often, and its count is then taken down in memory that by now holds the text,
so `3` becomes `2`. Whether a program shows the fault depends on what uses the
memory next. With a host that fills freed memory and never uses it again, a
smaller tree crashes every time.

The fault was found in the index of requests in roc-signals,
`engine/IdIndex.roc`, before that was released. The workaround is to match one
value and then the other, not a tuple. `meet` does so there, and an `expect` of
the module fails with the tuple. Under the host just described, the index gives
the right trees and releases every block once, in the dev and in the
unspecialized speed build.

On 23 December 2026 we searched the engine, `platform/`, `cli/`, `examples/`,
`tests/`, `bench/` and `scripts/` for a match on a tuple that unboxes a value
inside. The only one is `same` in `engine/IdIndex.roc`, which does not use its
parameters again. Once the pinned compiler has a fix, the tuple can come back.

## A check with a cache crashes on a version of the engine

- Name: `cached-engine-check`
- Seen with: 0.1.0
- Marked in: nothing
- Upstream: none found.

`roc check` crashes on one version of roc-signals' engine when it may use its
cache, and passes with `--no-cache`. The ref
`refs/roadmap/evidence/boxy-lowering-crash` of our roc-signals clone holds that
version. In a checkout of it, with an empty cache:

```sh
XDG_CACHE_HOME=$(mktemp -d) roc check engine/Core.roc
roc check --no-cache engine/Core.roc
```

The first command exits with `SIGSEGV` in `post-check boxy_lowering`, at the
address `0xfffffffffffffffc`. It does so in every run, also with
`engine/main.roc`. The second finds no errors, and so does `--no-cache` with
`engine/main.roc`.

The version adds one generic function, `state_done`, which gets the block of a
site and a union of functions, and is called from eight places. Three functions
that don't take the block, in its place, check with the cache too, and the engine
has those. So nothing here is marked.

We have no small program. The crash stays when the comments and all `expect`s
go. Taking out what nothing in `Core.roc` uses leaves 19,976 lines that also
crash, but `--no-cache` finds 43 errors in them, so they are no example of this
bug. We stopped there because the engine no longer needs the function.

`cached-undeclared-type` crashes in the same phase and also needs the cache, but
there a type is missing. Whether both have one cause is not known. When the
compiler moves, run the first command again, and delete this section if it
passes.

## A derived encoder faults when its state has a type that nothing names

- Name: `open-type-in-hooks`
- Seen with: 0.1.0
- Marked in: nothing
- Upstream: none found.

A function gets an encoder with `encoder_for`, and its state has a type variable
that occurs only in the state and in the result. When the caller drops that part
of the result, nothing says what the type is. The check finds no error, and the
program ends with a memory fault. roc-signals' codec did so in `roc test`, in a
dev build and with `--opt=speed --specialize=no`.

```roc
Small := [].{
	Out(scope) :: { count : U64, held : List(scope) }

	Format :: {}.{
		rename_field : Format, Str -> Str
		rename_field = |_, name| name

		encode_u64 : U64, Out(scope) -> Try(Out(scope), [])
		encode_u64 = |_, Out.(out)| Ok(Out.({ ..out, count: out.count + 1 }))

		encode_list : Out(scope), U64, (Out(scope), (Out(scope), (Out(scope) -> Try(Out(scope), err)) -> Try(Out(scope), err)) -> Try(Out(scope), err)) -> Try(Out(scope), err)
		encode_list = |out, _, write| write(out, |inside, item| item(inside))

		encode_record : Out(scope), U64, (Out(scope), (Out(scope), Str, (Out(scope) -> Try(Out(scope), err)) -> Try(Out(scope), err)) -> Try(Out(scope), err)) -> Try(Out(scope), err)
		encode_record = |out, _, write| write(out, |inside, _, item| item(inside))
	}

	written : a -> { count : U64, held : List(scope) } where [a.encoder_for : Format -> (a, Out(scope) -> Try(Out(scope), []))]
	written = |value| {
		Shape : a
		Ok(Out.(out)) = Shape.encoder_for(Format.{})(value, Out.({ count: 0, held: [] }))
		out
	}
}

Node := { label : U64, kids : List(Node) }.{
	encoder_for : _
}

Value : { id : U64, tree : Node }

open : Value -> U64
open = |value| Small.written(value).count

named : Value -> U64
named = |value| {
	out : { count : U64, held : List({}) }
	out = Small.written(value)
	out.count
}

expect open({ id: 1, tree: Node.{ label: 1, kids: [Node.{ label: 2, kids: [] }] } }) > 0
```

`roc test` faults on this file. With `named` in the last line in place of `open`
it passes. So it does with `{ kids : List(Node) }` as the type `Node`, and with a
`Value` of `tree` alone. A decoder has the same fault. A `where` rule for the
type variable doesn't make the open call an error.

That codec, for the payloads of workers, has such a state, with the type of the
handles' scope in it. Its two functions therefore take a value of that type, so a
call can't leave it open, and the comment there names this entry. When the
compiler moves, run the example again, and drop the argument if it passes.

## A dev build loses what a passed local function holds

- Name: `passed-local-function`
- Seen with: 0.1.0
- Marked in: `docs/lists.adoc`
- Upstream: none found. We looked through the issues of roc-lang/roc with four
  descriptions of it on 24 December 2026.

An app built with `--opt=dev` stops on signal 11 when its page mounts, and
`roc check` says nothing. A local function that is passed on is called without
the values it holds, and reads through a null pointer. We know one shape that
does it, and every part is needed:

- a function that is generic over its context, such as a page or a part of a
  page without an annotation, or with `Engine.Elem(_)`;
- in a row in it, a local function that holds the row;
- a function given to `Engine.switch` or `Engine.when`, which holds the local
  function and passes it to a third function;
- the third function calls it.

Save this as `build/passed-local/src/main.roc`.

```roc
app [grants, main] { pf: platform "../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

grants : Grants.Config
grants = Grants.none

part = |number, case| if (case == 0) Ui.text(number().map(U64.to_str), {}) else Ui.text("odd", {})

page = || Ui.vstack(
	{},
	[
		Engine.each(
			Engine.const(Engine.Rows.distinct([1.U64, 2], U64.to_str)),
			|row| {
				number = || row.field(|n| n)
				Ui.hstack({}, [Engine.switch(number().map(|n| n % 2), [0, 1], |case| part(number, case))])
			},
		),
	],
)

main : Engine.Program(_)
main = Engine.program(page)
```

Save this as `build/passed-local/tests/specs/mount.scm`.

```scheme
(test "mount"
  (steps
    (expect-visible (text "2"))))
```

Build the platform with `blueprint run build -- --platform --native`. Then run
`roc ../../cli/main.roc test --profile dev` in `build/passed-local`. The spec
fails with "the app stopped on signal 11 at the address 0xb". With
`--profile size` it passes. With `--opt=speed --specialize=no`, as the Speed
profile builds, we ran the same shape on the engine alone, which stops in dev
too, and it passed.

An annotation of `part` or of `number` changes nothing. The program runs when:

- `page` has a type that names its root, or its text stands in `main`;
- the body of `part` stands in the function given to `switch`;
- `part` is called in the row and not in a `switch`;
- `number` is the signal itself, `row.field(|n| n)`, and not a function;
- `part` gets the row and calls `row.field`.

We have no program without the engine. Five attempts with the same shape, one
with a small copy of its types, did not crash.

The workaround is to give the helper the row, or the signal itself. No app,
bench or listing of ours has the shape. Remove the section
"Give a helper the row, not a function" of `docs/lists.adoc` with the first
release that runs the program above.

## A dev build stops when two handlers write a tag union

- Name: `two-tag-handlers`
- Seen with: 0.1.0
- Marked in: `bench/app/src/main.roc`
- Upstream: none found. We searched roc-lang/roc with nine descriptions of it on
  24 December 2026.

An app built with `--opt=dev` stops on signal 11 when its page mounts, and
`roc check` says nothing. The state has a field that is a tag union. One handler
puts a text of the state into a tag of it, and another puts there what it got
by a `match` on a second field. No handler has run when the app stops.

Save this as `build/two-handlers/src/main.roc`.

```roc
app [grants, main] { pf: platform "../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

grants : Grants.Config
grants = Grants.none

main : Engine.Program(_)
main = Engine.program(page)

page : () -> Engine.Elem(_)
page = || Engine.state(
	{ words: "abc", number: None, wanted: Nothing, said: "" },
	|st| Ui.vstack(
		{},
		[
			Ui.button("Go", { on_press: st.update(|now| { ..now, said: "went", wanted: Words(now.words) }) }),
			Ui.button(
				"Number",
				{
					on_press: st.update(
						|now| match now.number {
							Some(n) => { ..now, wanted: Number(n) }
							None => now
						},
					),
				},
			),
			Ui.text(st.signal().map(|{ said, .. }| said), {}),
		],
	),
)
```

Save this as `build/two-handlers/tests/specs/mount.scm`.

```scheme
(test "mount"
  (steps
    (click (button "Go"))
    (expect-visible (text "went"))))
```

Build the platform with `blueprint run build -- --platform --native`. Then run
`roc ../../cli/main.roc test --profile dev` in `build/two-handlers`. The spec
fails with "the app stopped on signal 11". With `--profile size` it passes.

The order of the two buttons changes nothing, and neither does a `match` inside
the update of the record. The program runs when:

- the second button stands alone;
- the first one writes `Number(2)` and not a text of the state;
- `number` is a `U64`, and the second handler has no `match`;
- the first state is a value of its own at the top level, and not a record here or
  the answer of a function.

We have no program without the engine.

The workaround is a field for each thing in place of one tag union, as in the
scenario `copies` of the bench. When a release runs the program above, delete
this section and its `TODO`.

## Freeing a list of lists in an unspecialized build allocates

- Name: `free-work-stack`
- Seen with: 0.1.0
- Marked in: `bench/app/tests/specs/select-all.scm`,
  `bench/ordered/tests/specs/ordered.scm`
- Upstream: [roc#13827](https://github.com/roc-lang/roc/pull/13827), merged on
  2026-12-10, after 0.1.0.

An unspecialized build frees a nested value with a walk in the runtime
(`decrefComposite` in `src/boxy_runtime/walk.zig`). In 0.1.0 the walk puts
every item of a freed list on its work stack at once. The stack has room for 32
items, and for more it allocates 2,560 bytes and copies itself each time it
grows. With the fix, a freed list takes one place on the stack.

The selection of a table is a list with one item for every 4,096 rows. From
28 items on, a change of the selection therefore allocates those 2,560 bytes
once, when the old list is freed. It is one fixed allocation, but
`select-all` runs at sizes on both sides of it, and reads it as growth. To see
it, take the `growth 3` limit out of the spec and run it in `bench/app`:

```console
roc run macos test --profile dev --observe select-all
```

A longer list costs more. When 4,096 rows or files go at once, the stack grows to
327,680 bytes, and all its steps together allocate 652,800. A table that is copied
costs that once more each time an old copy is freed.

An ordered table keeps its keys in chunks, a list of lists. With 64,000 rows it has
more than 32 of them, and a move of one row then allocates 17,920 bytes (2,560, 5,120
and 10,240) in the `ordered` scenario. With 8,000 rows it allocates none of them.

We have no smaller program. In those we tried, compiled code freed the lists,
and not the walk.

The spec accepts that growth, and also bounds the bytes at 200,000 rows, so a
click that costs even one byte a row fails. With a compiler that has the fix,
the limit is unneeded and the spec says so. Remove it and the mark.

## `roc glue` crashed once

- Name: `glue-crashed-once`
- Seen with: 0.1.0
- Marked in: nothing
- Upstream: not reported. There is no reproducer.

On 24 December 2026, `blueprint run build -- glue --check` ended once with exit code 139 while
Contacts was being changed. The same command passed in every later run, so this
is no input that always crashes:

```
RUN roc glue glue/SwiftGlue.roc build/glue platform/main.roc

Segmentation fault (SIGSEGV) in the Roc compiler.
Fault address: 0x30

Work in progress on thread 41409045 (main), outermost first:
  post-check    monotype
```

The crash in "Omitted signal defaults crash lambda-set solving" is also in `post-check monotype`, but it comes at every run. Nobody has
shown that the two have one cause. If this happens again, keep the sources as they were
and run the command several times before you change anything. Delete this section
with the next Roc release if it has not come back.

## Roc links every app for the macOS 11 SDK

- Name: `roc-sdk-version`
- Seen with: 0.1.0
- Marked in: `cli/Stamp.roc`
- Upstream: not reported. `main` is the same on 24 December 2026.

Roc's linker writes 11.0 as the SDK version into each macOS program, whatever its host was
built with (`macos_deployment` in `src/target/mod.zig`, which `src/cli/linker.zig` passes as the
oldest macOS and as the SDK). No flag, platform field or object file changes it. Build any app
and read it:

```sh
roc build --opt=dev --specialize=no --output=counter examples/counter/src/main.roc
vtool -show-build counter
```

It prints `sdk 11.0`. AppKit reads this version and keeps the behaviour that such an old
program expects. Save this as `well.swift`:

```swift
import AppKit

print(NSColorWell(frame: .zero).intrinsicContentSize)
```

```sh
swiftc well.swift -o well -Xlinker -platform_version -Xlinker macos -Xlinker 15.0 -Xlinker 11.0
./well
```

It prints `(-1.0, -1.0)`, which means that a colour well has no size. With 14.0 or later in place
of the last 11.0 it prints `(38.0, 24.0)`. The Swift runtime reads it too: a program that names
an SDK before macOS 15 may enter code of the main actor from another thread.

The tool writes 15.0 into each program after `roc build`. The programs that Roc starts itself
keep 11.0. Remove `cli/Stamp.roc` when Roc lets a platform or a build name the SDK version, apart
from the lowest macOS. A program that names 26.0 or later also needs a UUID, which Roc
leaves out (`roc-no-uuid`), or macOS does not start it.

## Roc links every app without a UUID

- Name: `roc-no-uuid`
- Seen with: 0.1.0
- Marked in: `cli/Stamp.roc`
- Upstream: not reported.

A macOS program that Roc links has no `LC_UUID` load command. Apple's linker writes one into
each program. Build any app and read it:

```sh
roc build --opt=dev --specialize=no --output=counter examples/counter/src/main.roc
otool -l counter | grep -A 2 LC_UUID
```

It prints nothing. For a program from `swiftc` it prints the command with the UUID. Apple's technical note
[TN3179](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)
says that local network privacy uses the UUID of the main executable, and that it may behave
weirdly when a program has none or shares it with another.

The tool adds the command after `roc build`, in the unused bytes after the header's other
commands. The programs that Roc starts itself have none. Remove `Stamp.identify` when Roc
writes a UUID that differs between two apps with the same code.

# Other upstream defects

These are not in the Roc compiler.

## AppKit leaves a heading's accessibility sort direction unknown

- Name: `appkit-sort-direction`
- Seen with: macOS 26.3
- Marked in: `host/elements/Lists.swift`

A table has a column with a `sortDescriptorPrototype`. Setting
`table.sortDescriptors` to that descriptor leaves the heading's accessibility
sort direction at unknown, so VoiceOver does not say how the table is sorted.
Save this as `sort.js` and run `osascript -l JavaScript sort.js`.

```js
ObjC.import('AppKit');
$.NSApplication.sharedApplication.setActivationPolicy(2);
var t = $.NSTableView.alloc.initWithFrame($.NSMakeRect(0, 0, 300, 200));
var s = $.NSScrollView.alloc.initWithFrame($.NSMakeRect(0, 0, 300, 200));
s.documentView = t;
var d = $.NSSortDescriptor.sortDescriptorWithKeyAscending($('a'), true);
var c = $.NSTableColumn.alloc.initWithIdentifier($('a'));
c.sortDescriptorPrototype = d;
t.addTableColumn(c);
t.sortDescriptors = $([d]);
var h = t.headerView.accessibilityChildren.objectAtIndex(0);
ObjC.unwrap(h.accessibilityAttributeValue($('AXSortDirection')));
```

It prints `AXUnknownSortDirection`. `AXAscendingSortDirection` is correct. Seen
on macOS 26.3.

`updateAccessibleSort` in `host/elements/Lists.swift` calls
`setAccessibilitySortDirection` on the header cell, after every change of the
sort, a restored state and a refused request included. Remove it when the
script prints the right direction.

## AppKit leaves a disclosure triangle's expanded property false

- Name: `appkit-disclosure-expanded`
- Seen with: macOS 26.3
- Marked in: `host/elements/DisclosureKind.swift`

VoiceOver reads a disclosure triangle from the button's cell. AppKit gives the
cell's accessibility value the state, 0 or 1, but the cell's expanded property
stays false when the triangle is open. Save this as `triangle.swift` and run
`swift triangle.swift`. It shows no window.

```swift
import AppKit

let button = NSButton(title: "Details", target: nil, action: nil)
button.setButtonType(.pushOnPushOff)
button.bezelStyle = .disclosure
let cell = button.cell!
for state in [NSControl.StateValue.off, .on] {
	button.state = state
	print(state.rawValue, "value:", cell.accessibilityValue() ?? "nil", "expanded:", cell.isAccessibilityExpanded())
}
cell.setAccessibilityExpanded(true)
print("after setAccessibilityExpanded(true):", cell.isAccessibilityExpanded())
```

It prints `expanded: false` for both states, and `true` only after the call.

`DisclosureKind` calls `setAccessibilityExpanded` on the cell after each change
of the state, and `DisclosureGroupTests` checks both. Remove the call when the
script prints `expanded: true` for state 1 without it.

## AppKit measures a new control before its app can ask

- Name: `appkit-new-control-size`
- Seen with: macOS 26.3
- Marked in: nothing
- Upstream: not reported.

AppKit works out a checkbox's size twice while it makes the checkbox, before
its title is final and before anything asks for a size. It also lays out the
inside of each button again when it gives the view its layer, before the first
drawing. Save this as `checkbox.swift` and run `swift checkbox.swift`. It shows
no window.

```swift
import AppKit

final class CountingCell: NSButtonCell {
	static var sizes = 0
	override func cellSize(forBounds rect: NSRect) -> NSSize {
		Self.sizes += 1
		return super.cellSize(forBounds: rect)
	}
}
final class Checkbox: NSButton {
	override class var cellClass: AnyClass? { get { CountingCell.self } set {} }
}
func count(_ what: String, _ work: () -> Void) {
	CountingCell.sizes = 0
	work()
	print(what, CountingCell.sizes)
}
var box: Checkbox!
count("made:") { box = Checkbox(checkboxWithTitle: "Keep", target: nil, action: nil) }
count("size:") { _ = box.intrinsicContentSize }
count("the same size again:") { _ = box.intrinsicContentSize }
count("first baseline:") { _ = box.firstBaselineOffsetFromTop }
```

It prints `made: 2`. A button that measures itself only when it is asked would
print 0.

The cost is a constant for each control, so there is no workaround. A turn that
makes hundreds of controls still takes most of its time here. The limits of
`bench/app/tests/specs/churn.scm` and `examples/media-player/tests/specs/broken.scm`
name this section, because such a turn can be a freeze in a dev build on a slow
Mac. Remove a limit when its spec says that it is unneeded.

## URLSession loses an answer that comes before the body is sent

- Name: `urlsession-early-answer`
- Seen with: macOS 26.3
- Marked in: nothing
- Upstream: not reported.

A server can answer a request before it has the whole body, for instance with 413, and close
the connection. For a long body `URLSession` sometimes takes the bytes of that answer and
tells its delegate nothing: no response, no error and no end, until `timeoutInterval`
has passed. Save this as `early.swift` and run `swiftc early.swift && ./early`. It talks only to itself.

```swift
import Foundation

let listener = socket(AF_INET, SOCK_STREAM, 0)
var room: Int32 = 32_768
setsockopt(listener, SOL_SOCKET, SO_RCVBUF, &room, 4)
var address = sockaddr_in()
address.sin_family = sa_family_t(AF_INET)
address.sin_addr.s_addr = in_addr_t(INADDR_LOOPBACK).bigEndian
var size = socklen_t(MemoryLayout<sockaddr_in>.size)
withUnsafeMutablePointer(to: &address) {
	$0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
		_ = bind(listener, $0, size)
		_ = getsockname(listener, $0, &size)
	}
}
listen(listener, 16)
Thread.detachNewThread {
	while true {
		let peer = accept(listener, nil, nil)
		var head: [UInt8] = [], byte: UInt8 = 0
		while !head.suffix(4).elementsEqual([13, 10, 13, 10]), read(peer, &byte, 1) == 1 { head.append(byte) }
		let answer = Array("HTTP/1.1 413 Content Too Large\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
		_ = write(peer, answer, answer.count)
		shutdown(peer, SHUT_WR)
	}
}
let configuration = URLSessionConfiguration.ephemeral
configuration.connectionProxyDictionary = [:]
let session = URLSession(configuration: configuration)
var request = URLRequest(url: URL(string: "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))/")!)
request.httpMethod = "POST"
request.timeoutInterval = 3
var ends: [String: Int] = [:]
for _ in 0..<80 {
	let done = DispatchSemaphore(value: 0)
	nonisolated(unsafe) var end = ""
	session.uploadTask(with: request, from: Data(count: 32 << 20)) { _, response, error in
		end = (response as? HTTPURLResponse).map { "status \($0.statusCode)" } ?? "error \((error as NSError?)?.code ?? 0)"
		done.signal()
	}.resume()
	done.wait()
	ends[end, default: 0] += 1
}
print(ends)
```

In one run 62 of the 80 ended with `error -1001`, a timeout, and not with `status 413`. The metrics of such a
task count the bytes of the answer's head. How often it happens depends on the server. On one Mac, over HTTP/1.1:

- With a server that stops reading and keeps the connection, or closes only its own side, it is common.
- With one that closes at once it is rare. The connection is gone, and the task still doesn't end.
- With one that takes a part of the body and then refuses and closes, it happens too.
- With one that reads the rest of the body after its answer it was not seen in 40 tries.

Five tries over HTTP/2 all got their answer, which is too few to say that it can't happen there.

It happens with a body from a file, from memory and from a stream. It was seen with 4 MiB and more, and not in 60
tries with 1 MiB. `HttpServiceTests.aServerThatWantsNoFile` therefore sends 1 MiB.

The host works around nothing. To it, such a task looks the same as one whose server is slow to read or to answer,
so a shorter limit would also end good uploads. Every task that was seen ended at the request's `timeout`, or
after the time without any movement that `timeoutInterval` allows. The host sets that to 10 minutes, or to the
request's `timeout` if it is longer. The manual says so where it describes uploads.

`Expect: 100-continue` lets a server refuse before the body is sent. But `URLSession` then waits about 5 seconds for
an HTTP/1.1 server that doesn't know the question, on every long upload to such a server, and a refusal in the
middle of the body can still be lost.

## roc-docs refuses a manual of this size

- Name: `roc-docs-run-limit`
- Seen with: roc-docs tools-0.14.0
- Marked in: `scripts/docs.py`

roc-docs (tools-0.14.0) refuses a PDF with more than 16,384 text runs. This
manual has about 21,000.

```
Program exited with error: BuildRejected("PdfRejected(Pdf.Error.InvalidDocument (1 diagnostic):
  document.content_limit at contents[19].contents[1380]: The document needs 16404 content occurrences but the facade accepts at most 16384. No PDF bytes were emitted.)")
```

The number is where the count crossed the limit, not the document's total. Each
stretch of text in one style counts as one, so a sentence with one code name is
three. Each list marker and each printed line of a listing counts too.

The workaround prints the manual as three books, a guide and a reference for
app authors and one for contributors, so that each stays under the limit. The `manual` stage counts the
runs of each book in `scripts/docs.py` and warns above 90%.

roc-pdf 0.4.0 has the limit as a constant, `facade_occurrences` in
`package/Pdf.roc`. Since roc-pdf 0.5.0 it is an option with the same default,
`Pdf.Options : { budgets: { max_content_items: 65536 }, ... }`. The fix is for
roc-docs to move to a newer roc-pdf and set it. This manual then meets a second
limit, 16,000,000 bytes of page content (`max_content_bytes`). A limit that
grows with the source would suit both.

roc-pdf 0.5.0 and later use unicode 4.4.0. roc-parser 7.0.0 and 8.0.0 are
written for unicode 4.3.3, and with 4.4.0 their four calls of `Case.to_lower`
and `Case.fold` do not compile, because the limits moved into an options
record. A roc-parser release on unicode 4.4.0 has to come first. In roc-docs,
`Pdf.prepare_with_report(document, options)` becomes
`Pdf.prepare_with_report(document, { options: options })`.

roc-docs at tools-0.14.0 with roc-pdf 0.8.0, roc-parser 8.0.0 with those four
calls changed, and these budgets builds the manual as written:

```roc
budgets: {
	max_content_items: 65536,
	max_content_bytes: 64000000,
	max_payload_bytes: 96000000,
	max_objects: 300000,
	max_text_units: 16000000,
}
```

Only the first two were seen to be needed. This was an unoptimised build on
Apple silicon, and only its exit code was checked, not the look of the pages.
When a roc-docs release builds the whole manual as one PDF, remove the count and
its warning. The books can stay, because each has its own readers or use.

## roc-docs refuses a page with more than 1 MiB of source

- Name: `roc-docs-source-limit`
- Seen with: roc-docs tools-0.14.0
- Marked in: `scripts/docs.py`

The limit counts a page's own source and everything that it includes, so it
stops an `index.adoc` that includes a long manual, although each chapter is
short. In an empty folder:

```sh
mkdir probe
printf '= Probe\n' > probe/index.adoc
for name in a b c d e f g h; do
	{ printf '= Part %s\n\n' $name; yes 'A line of text.' | head -n 10000; } > probe/$name.adoc
	printf '\ninclude::%s.adoc[leveloffset=+1]\n' $name >> probe/index.adoc
done
roc-docs build --workspace . --docs-directory probe --pdf-filename a.pdf --output-directory out
```

```
Preprocessing(ExpandedSourceTooLarge(1048576))
```

This no longer stops the manual. The first page of its site lists the chapters
and does not hold their text, and the longest chapter uses about an eighth of
the limit. The `manual` stage warns above 90%.

## Two builds with Swift can differ in a loop over a list literal

- Name: `swift-unrolled-loop`
- Seen with: Apple Swift 6.2.4 (Xcode 26.3)
- Marked in: `host/core/WorkerSchedule.swift`

Two clean builds of the arm64 host differed in one function, `EarliestFirst.sink`.
It looped over the list of an entry's two children. Save this as `heap.swift`:

```swift
struct Heap {
    typealias Entry = (key: UInt64, value: UInt64)
    private var entries: [Entry] = []

    mutating func removeFirst() {
        guard let last = entries.popLast(), !entries.isEmpty else { return }
        entries[0] = last
        sink(0)
    }

    private mutating func sink(_ start: Int) {
        var parent = start
        while true {
            var least = parent
            for child in [2 * parent + 1, 2 * parent + 2] where child < entries.count && entries[child].key < entries[least].key {
                least = child
            }
            if least == parent { return }
            entries.swapAt(parent, least)
            parent = least
        }
    }
}
```

Compile it many times and count the forms of the output:

```sh
for n in $(seq 1500); do
	swiftc -target arm64-apple-macos15.0 -O -parse-as-library -module-name Heap -emit-sil heap.swift | shasum -a 256
done | sort | uniq -c
```

With the whole heap of the host in the file, 16 of 1,500 compiles gave `sink` a
second form, which lacks a bounds check in the swap. Both forms are correct. With
`SWIFT_DETERMINISTIC_HASHING=1` it still came, in 1 of 200. The x86_64 compiler
does it too: one of 20 compiles of `WorkerSchedule.swift` gave `sink` another form.

Upstream: [swiftlang/swift#93936](https://github.com/swiftlang/swift/issues/93936) is
probably the same defect. There too a loop over a list literal compiles to one of
two forms. The issue traces it to the pass that unrolls loops, which goes through a
table in the order of its addresses. It is closed, fixed by
[swiftlang/swift#87001](https://github.com/swiftlang/swift/pull/87001) in Swift 6.4.
We haven't confirmed that `sink` differs for that reason.

`sink` compares the two children without a loop, and none of 1,500 compiles gave that
a second form. Other loops over a list literal in the host are as they were,
because no build has differed there. When the pinned Xcode has Swift 6.4 or later,
remove the mark and this section. The code can stay.
