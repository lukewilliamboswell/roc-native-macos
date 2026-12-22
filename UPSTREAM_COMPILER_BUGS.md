# Roc compiler bugs and local workarounds

Keep the failing command, compiler version, smallest known trigger and
removal check here when a compiler problem affects the platform. Run the
checks in a disposable checkout with the workaround removed.

## Omitted signal defaults crash lambda-set solving

A record field with a signal as its default can crash the compiler when a
caller omits the field. We assume that the cases below share one cause,
because each builds once the signals are explicit or specialization is off.
That is not proven. Related reports, both open:
[roc#13835](https://github.com/roc-lang/roc/issues/13835) and
[roc#13898](https://github.com/roc-lang/roc/issues/13898).

All of them are with Roc 0.1.0 on Apple silicon and the platform built. The
compiler exits 139 with `SIGSEGV` in `post-check lambda_solve` before linking,
except where the table names another phase.

There are two workarounds. The first passes the default explicitly, such as
`enabled: Engine.const(Bool.True)`, `sort: Engine.const(Unsorted)`,
`kind: Engine.const(Item)` or `detail: Engine.const("")`. `TODO(omitted-signals)`
in `platform/Ui.roc` marks it. The second is `--specialize=no` in the tool's
Speed profile, which is also there for its build time (see the next section).

Run each command from the checkout root, unless it changes directory. To
reproduce a case in the first group, first remove the signals it names.

| Remove | Failing command |
|---|---|
| `enabled` from Counter's Reset and Plus buttons | `roc build examples/counter/src/main.roc --no-cache --output=build/counter` |
| `enabled` from the menu actions and toggles in `tests/star/menus/correctness.roc` | `roc build --fuzz tests/star/menus/correctness.roc --output=build/menu-campaign` |
| `enabled` from the menu actions in `tests/star/menus/perf.roc` | `roc build --debug tests/star/menus/perf.roc --output=build/menu-measure` |
| `enabled` from the toolbar button in `tests/star/menus/perf.roc` | The same command, in `post-check lir_gen` |
| `enabled` from the toolbar `expect` in `platform/Ui.roc` | `roc glue glue/SwiftGlue.roc build/glue platform/main.roc` |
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

These fail as they are, and build with `--opt=speed --specialize=no`:

| App | Failing command |
|---|---|
| Audio fixture | `cd tests/apps/audio && roc build src/main.roc --output=audio` |
| HTTP fixture | `roc build --no-cache --opt=speed --specialize=yes tests/apps/effects/src/main.roc --output=build/http-specialized` |
| Worker resources fixture | `cd tests/apps/worker-resources && roc build src/main.roc --output=workers` |
| Windows font stop, in `post-check lir_gen` | `roc build tests/apps/windows/stops/font.roc --output=build/check-windows-font` |
| Contacts | `roc build --no-cache --jobs=2 examples/contacts/src/main.roc --output=build/contacts` |
| Builders fixture | `roc build tests/apps/builders/src/main.roc --output=build/selection-actions` |

Rows needs its explicit signals even though `--specialize=no` builds it.
Without specialization a write costs more as the table grows: five ticks
allocate about 1.5 MB at 2,000 rows and 153 MB at 200,000. Checked again on
22 December 2026, with the signals explicit.

Before removing a workaround, repeat every command with a newer compiler and
the signals omitted. Then run the specs of those apps, `blueprint run check --
star bench fixtures matrix` and `blueprint run check -- glue`. Five ticks of
Rows must keep the same allocation bounds at both sizes, and the stop
fixtures must still stop with their own diagnostics.

## Large stores compile slowly with specialization

The `speed` tool profile uses `--opt=speed --specialize=no`. To reproduce
the original compile-time cost on an independent basic-cli program,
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
Compare the timings on a released compiler before changing the profile,
then check the current starter and record allocation bounds again.
Both issues were closed after 0.1.0, so repeat this with the first release
after it. See [roc#13412](https://github.com/roc-lang/roc/issues/13412) and
[roc#13413](https://github.com/roc-lang/roc/issues/13413).

## Formatting can move a rigid requirement into a parser ambiguity

With Roc 0.1.0 on Apple silicon, copy the platform directory and replace
its `requires` section with the following two entries. Keep the other
header sections and files intact:

```roc
requires {
	[Store : st] for main : Engine.Program(st),
	grants : Grants.Config
}
```

`roc check platform/main.roc` succeeds. Run `roc fmt platform/main.roc`
and repeat the check. Formatting puts `grants` first, and the parser
reads the comma followed by `[Store : st]` as the start of additional
function arguments. It reports unexpected type syntax at the colon and
an expected function arrow at `Grants.Config`. The pair of required
entries suffices to trigger the problem, independently of app code.

Declare the platform's `Store` alias in the first entry and reference it
from `main`, so the formatted signatures keep their intended types.
Before removing this workaround, restore the two original entries in a
disposable checkout, format and check the platform, and run
`blueprint run build -- glue --check` and
`roc check examples/starter/src/main.roc`.

No issue yet. Its title will be "`roc fmt` sorts `requires` into an order that
does not parse".

## Boxed derived record lists can copy the growing wire buffer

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

Only Contacts sends a list whose length follows the user's data. It passes a
typed `Contact.Batch`, one length-prefixed text, across the worker boundary,
and its round-trip tests cover the six fields. A new job that sends such a list
needs the same treatment until this is fixed.

Two reports cover this:
[roc#13667](https://github.com/roc-lang/roc/issues/13667), closed after 0.1.0,
and [roc-signals#325](https://github.com/lukewilliamboswell/roc-signals/issues/325),
which holds the `wire-encode-scaling` gate. With nightly-2026-12-21-7b8f42a
every list above is linear except a list of records, which is still quadratic:
encoding 20,000, 40,000 and 80,000 records of three texts took 1.0, 5.3 and
43 s. So `Batch` stays until that is fixed too. No issue yet for the records.
Its title will be "`--specialize=no`: a derived list encoder still copies its
output for every item after the fix for #13667".

Retry on the next compiler. Send a plain `List(Contact)` once the first
benchmark passes and the native `import` spec still meets its allocation bound.

## A nested opaque parser triggers a duplicate definition diagnostic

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
`Spec.SpecChord.from_str`. Recheck the standalone expect and both
`Spec.roc` copies before renaming the chord decoder.
This is [roc#14152](https://github.com/roc-lang/roc/issues/14152), which is open.

## A cached test run crashes on a type that is not declared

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
second reports the missing type. `roc test build/star/platform/Ui.roc` crashes
this way too, because the prepared copy cannot resolve its packages without
the platform's header. Test it with `roc test platform/Ui.roc` and
`roc test tests/star/ui/correctness.roc`. Both pass, so nothing in the code
works around this.

No issue yet. Its title will be "`roc test` segfaults in boxy_lowering when an
imported module has a defaulted field with an undeclared type".

## Derived codecs do not support the empty tag union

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

It reports that `[Bad(Never), Good(U64)]` has no `encoder_for`.
`Worker.Never` therefore has handwritten codecs. Remove them when
`encoder_for : _` and `parser_for : _` check there, then run the Workers specs.

No issue yet. Its title will be "Derived codecs do not support the empty tag
union `[]`".

## A record builder needs two fields

With Roc 0.1.0, `roc check` rejects a record builder with one field, such as
`{ a: Engine.cell(0) }.Engine.Cells`, with "This feature is not yet
implemented: single-field record builder". A store therefore needs at least
two cells, which `docs/develop.adoc` tells authors. Remove that advice, and the
comment on the starter's store, when a store with one cell checks and runs.

No issue yet. Its title will be "Record builder with one field is not
implemented".

## The watcher writes its cache where it runs

`roc src/main.roc` in Roc 0.1.0 makes a `.zig-cache/` directory in the
directory it runs in. `macos.roc dev` runs it from `.macos/` to keep the app's
directory clean (`App.dev_run`).
[roc#13420](https://github.com/roc-lang/roc/issues/13420) was closed after 0.1.0. With the
next release, run `roc src/main.roc` in `examples/counter`. If no `.zig-cache/`
appears, run `dev` from the app's directory.

## A top-level value with an open type is evaluated at every reference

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
the annotation on `cells` in each example, which names every cell's type.
A new cell missing from the annotation is a type error. Before removing
an annotation, compare the `allocations` that `roc run macos test --metrics`
reports for a spec of that app.
A nightly build from December 2026 evaluates both values once, so remove the
annotations with the first release after 0.1.0. We found no issue for it.
`docs/develop.adoc` holds the `TODO`.
