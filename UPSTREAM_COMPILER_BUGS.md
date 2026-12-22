# Roc compiler bugs and local workarounds

Keep the failing command, compiler version, smallest known trigger and
removal check here when a compiler problem affects the platform. Run the
checks in a disposable checkout with the workaround removed.

## Counter can crash when the compiler specializes the default button signal

With Roc 0.1.0 on Apple silicon and the platform built, remove
`enabled: Engine.const(Bool.True)` from Counter's Plus and Reset buttons. Run from
the checkout root.

```sh
roc build examples/counter/src/main.roc --no-cache --output=build/counter
```

The compiler can stop in `post-check lambda_solve` with `SIGSEGV` before
linking. This also happens when the app has an empty worker catalogue
and `Grants.none`. The explicit signals in the example and its README
snippet preserve the default value. The minus button takes its enabled
state from the count signal. Retry the command and all three
profiles with `--specialize=yes` before dropping them. See the Rows
and Workers cases below for related defaults.

## Menu mount suites can crash when the enabled signal is defaulted

On Apple silicon with Roc 0.1.0, omit the explicit always-enabled
signals from the menu actions and toggles in
`tests/star/menus/{correctness,perf}.roc` and prepare the pure test platform.
Run from the checkout root.

```sh
roc build --fuzz tests/star/menus/correctness.roc --output=build/menu-campaign
roc build --debug tests/star/menus/perf.roc --output=build/menu-measure
```

Both builds stopped with SIGSEGV in `post-check lambda_solve`. The call
sites in the suites, menu fixture and examples supply the default signal
explicitly. This is the same class of omitted signal default described in
[roc#13835](https://github.com/roc-lang/roc/issues/13835) and
[roc#13898](https://github.com/roc-lang/roc/issues/13898). Before removing
the explicit defaults, build the suites, Menu fixture, Music and To-Do
and rerun the menu campaign and mount workloads.

The same debug build stopped in `post-check lir_gen` with SIGSEGV
when the new toolbar workload omitted `enabled` on its button command.
Keep `enabled: Engine.const(Bool.True)` there and repeat the build
and all three mount measurements before removing the workaround.

With those signals omitted from the toolbar builder `expect` in
`platform/Ui.roc`, `roc glue glue/SwiftGlue.roc build/glue platform/main.roc`
also stopped in `post-check lambda_solve`. Before restoring the defaults,
repeat `blueprint run check -- glue` and the platform tests.

## Hosted task callbacks survive an empty worker catalogue

Roc 0.1.0 on Apple silicon emits calls to the hosted task functions for
the platform's worker entry points even in Counter, which exports
`Grants.none`. With the platform built, inspect the linked executable.

```sh
roc build examples/counter/src/main.roc --opt=speed --specialize=no --output=build/counter
nm -U build/counter | grep -E ' _roc_task_| _roc_engine_work| _zl_'
```

The seven `_roc_task_*` exports remain. Moving `Effects.job` behind
a grant, attaching it to the task catalogue, supplying inactive effect
functions, and capturing it in the worker dispatcher all retained those
exports in both Dev and Speed. Keeping just the ABI callbacks and
protocol in `RocGlueHosted.swift` lets the worker procedures, pool,
coroutine runtime and concrete file implementation drop. Each callback
uses the hooks installed by the workers grant.

Before simplifying the hooks, repeat the symbol check in Dev, Speed
and Size. Check that Workers still runs the file and preparation specs
and that Counter still contains the spec driver.

## Building the audio app with the default profile

On Apple silicon, Roc 0.1.0 stopped in `post-check lambda_solve` with
`SIGSEGV` before linking the audio fixture. With the platform built,
run these commands from the checkout root.

```sh
cd tests/apps/audio
roc build src/main.roc --output=audio
```

The gate already builds this app with `--opt=speed --specialize=no`.
Adding those flags to the same command produced a working binary.
Recheck the default command and the audio specs on a newer compiler
before relying on specialization for this fixture.

## The audio refusal fixture can crash lambda-set solving

On Apple silicon with Roc 0.1.0, remove `enabled: Engine.const(Bool.True)`
from the Stop button in `tests/apps/grants/stops/audio.roc`, leaving its
handler and `on_post` unchanged. From the repository root run

```sh
roc check tests/apps/grants/stops/audio.roc
roc build tests/apps/grants/stops/audio.roc --output=build/check-grants-audio
```

The check passed and the default build exited 139 in `post-check
lambda_solve`. Related signal default cases are recorded below. Supplying
the default explicitly built successfully. Only remove it when the
ordinary build works and the one-step spec in `scripts/check_all.roc`
still stops with the `Grants.audio` diagnostic.

## Specialized builds of Rows crash during lambda-set solving

On Apple silicon with Roc 0.1.0 and roc-signals 0.10.0, omit the explicit
`enabled: Engine.const(Bool.True)` on the text field and checkbox in
`bench/rows/src/main.roc`. With the platform built, run these commands
from `bench/rows`.

```sh
roc check src/main.roc
roc build src/main.roc --opt=speed --specialize=yes --jobs=1 --output=rows
roc build src/main.roc --opt=size --specialize=yes --output=rows
```

The check passes. Compilation can stop with `SIGSEGV` during
`post-check lambda_solve`, before linking. This also happens with the
native host inputs removed. Related reports cover omitted defaults that
produce signals or closures in [roc#13835](https://github.com/roc-lang/roc/issues/13835)
and [roc#13898](https://github.com/roc-lang/roc/issues/13898).

The same failure occurs in the budget fixture with both signals present
if `Ui.button("Rewrite rows", ...)` uses the default for `enabled`.
After removing only that button's explicit signal, `roc build src/main.roc
--output=rows` stops in `lambda_solve`. Retry the default build as well
as the two specialized builds above before removing this workaround.

Supplying all three signals keeps the default optimized build. The interval
reuses its update list so the table write stays within the allocation
budget. Disabling specialization for this benchmark makes the write cost
grow with the table. Before removing the explicit defaults, build in both
modes and run `blueprint run check -- bench`. Five ticks should still
update 15 rows with the same allocation bounds at 2,000 and 200,000 rows.

The `kind` signal on `Ui.row` has the same failure mode. With Roc
0.1.0 on Apple silicon, remove `kind: Engine.const(Item)` from the two
row builders in `bench/rows/src/main.roc`, build the platform, then run
`roc build src/main.roc --output=rows` in `bench/rows`. The compiler can
stop in `post-check lambda_solve` before linking.

Keep both explicit `kind` signals. With `--opt=speed --specialize=no`
the benchmark builds, but five ticks allocate about 1.5 MB at 2,000
rows and 153 MB at 200,000 rows. The specialized build passes both
original allocation budgets. Recheck the raw build and `blueprint run
check -- bench` before removing the signals.

## An omitted list sort signal also crashes lambda-set solving

On the same Roc 0.1.0 build on Apple silicon, remove only the explicit
`sort: Engine.const(Unsorted)` arguments from the two unsorted lists in
Rows, the Packages fixture and the column-count stop fixture. Leave the
explicit `enabled` arguments in place. From the repository root, after
building the platform, run each command separately.

```sh
roc build bench/rows/src/main.roc --output=build/rows
roc build tests/apps/packages/src/main.roc --output=build/packages
roc build tests/apps/builders/stops/list-column-count.roc --output=build/column-count
```

The default specialized builds can stop with `SIGSEGV` in
`post-check lambda_solve`. Explicit sort signals let all three build.
See the related default-argument reports
[roc#13835](https://github.com/roc-lang/roc/issues/13835) and
[roc#13898](https://github.com/roc-lang/roc/issues/13898). Larger apps
such as Builders and Contacts can still hit that compiler phase on a
direct specialized build. Keep the tool's `--specialize=no` speed profile
for those apps. The Rows allocation checks require specialization.

Before removing the explicit signals, repeat all three builds with
the defaults omitted and run `blueprint run check -- bench fixtures`.
Check that Packages displays both dates and that the malformed row still
stops with the expected two-column diagnostic.

## Workers crashes in two specialized matrix builds

The same Roc 0.1.0 compiler also stops in `post-check lambda_solve` on
the Workers fixture. To reproduce on Apple silicon, remove the explicit
always-enabled signals from the fixture and from the segmented control
inside `Ui.tabs`. Leave conditional signals in place. Run from
`tests/apps/workers` with the platform built.

```sh
roc build src/main.roc --target=arm64mac --opt=speed --specialize=yes
roc build src/main.roc --target=arm64mac --opt=size --specialize=yes
```

Both builds succeed with explicit signals at the call sites and inside
`Ui.tabs`. Changing only one of those two sets still left a failing
build. Before removing this workaround, run `blueprint run check -- matrix`
and exercise the file preparation spec on both specialized binaries.

## The HTTP fixture crashes with speed specialization enabled

On Apple silicon, Roc 0.1.0 can fail in `post-check lambda_solve` with
`SIGSEGV` on the HTTP fixture. The fixture source from the staged baseline
also reproduces the crash against the updated platform. With the platform
built, run from the checkout root.

```sh
roc build --no-cache --opt=speed --specialize=yes tests/apps/effects/src/main.roc --output=build/http-specialized
```

Use the repository's speed profile (`--opt=speed --specialize=no`) for
this fixture. Before re-enabling specialization, build both ways and run
the HTTP fixture specs against each binary.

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
See [roc#13412](https://github.com/roc-lang/roc/issues/13412) and
[roc#13413](https://github.com/roc-lang/roc/issues/13413).

## Raw builds of the worker-resources fixture crash during lambda-set solving

On Apple silicon with Roc 0.1.0 and the native platform built, run these
commands from the checkout root.

```sh
cd tests/apps/worker-resources
roc build src/main.roc --output=workers
```

The compiler exits with `SIGSEGV` in `post-check lambda_solve`, before
linking. The repository's build stage already selects the working Speed
profile for fixtures. The matrix tests the separate `tests/apps/workers`
app and its profiles.

```sh
roc build src/main.roc --opt=speed --specialize=no --output=workers
```

The fixture builds with that profile and can run its specs. Retry the
raw build on the next compiler pin to check whether the compiler fix
has landed.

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

## A derived list of Mandelbrot band drawings crashes at mount

On Apple silicon, Roc 0.1.0 checks and builds the Mandelbrot app when a
surface derives a `List(Drawing)`, then the app crashes at mount with
`roc-native-macos: Roc crashed: dispatch on a value that can never exist`.

The reproduced source was `examples/mandelbrot/src/groupplot.roc`. To
recreate it, copy the app's `src/main.roc` to `src/groupplot.roc`, set
`bands_per_layer` to four and remove the named `Layer` type. In
`layer_view`, derive a list from the band table and flatten it in the
scene signal. Leave the surface's properties and the rest of the app
in place.

```roc
drawing = cells.bands.signal().map(
    |bands| first.until(first + bands_per_layer)
        .map(|key| bands.get(key) ?? blank_drawing)
        .collect(),
)
# Pass this result to Ui.surface inside Engine.derive(drawing, ...).
scene.map(|layer| layer.fold([], |marks, d| marks.concat(d.marks)))
```

With the native platform built, run from the checkout root.

```sh
roc check examples/mandelbrot/src/groupplot.roc
roc build --opt=speed --specialize=no examples/mandelbrot/src/groupplot.roc --output=build/plot-group
printf 'roc-spec 1\n0\ttime\t0\n1\tawait-work\n' |
  (cd examples/mandelbrot && ../../build/plot-group --spec .)
```

A named `Layer` record with one `Drawing` field per band and explicit
equality allows the dev and speed builds to mount and paint. The
app gives each layer four fields, one for every fifth band.
Keep the record until the list variant passes the native `home` and `places` specs
on the pinned compiler.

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
These are cumulative allocations, separate from peak memory. The
difference follows the compiler mode. The cause within lowering or
the derived codec remains open.

Contacts passes a typed `Contact.Batch` with a length-prefixed text
representation across the worker boundary. Its round-trip tests cover
the six fields. Retry both modes on the next compiler and remove the
extra representation once the derived list is linear and the native
`import` spec still meets its allocation bound.

## Omitting the alert detail can crash specialization in a benchmark

Roc 0.1.0 on Apple silicon stopped with `SIGSEGV` in `post-check lambda_solve`
when compiling the alert message benchmark. The same workload passed
`roc test`. To retry, remove `detail: Engine.const("")` in
`tests/star/window/perf.roc`, keep its other props and run these commands.

```sh
blueprint run prepare-star
roc build --debug tests/star/window/perf.roc --output=build/alert-measure
build/alert-measure bench --time=1
```

The explicit signal has the default value. Remove it when the omitted
detail builds and the mount workload stays linear through 65,536 bytes.

## Aliased Dock signal types can break optimized builds

On Apple silicon with Roc 0.1.0, spell `Ui.DockBadge` and `Ui.Progress`
as aliases of `UiWords.DockBadge` and `UiWords.Progress` in `Ui.roc`.
Use this body in an app's `main`, with the usual platform imports and
`Grants.none`.

```roc
main = Engine.program(|| Ui.vstack({}, [Ui.text("Dock probe", {}), Ui.dock_tile({ progress: Engine.const(Indeterminate) })]))
```

Build and start the app with the pinned compiler and a built platform.

```sh
roc build src/main.roc --opt=speed --specialize=no --output=build/dock-probe
printf 'roc-spec 1\n1\tdump\n' | build/dock-probe --spec .
```

The app can stop at startup with `Roc crashed: runtime error`. The
specialized build can also stop in `post-check lambda_solve`, including
for a tile with both signals omitted. Naming default signal constructors
did not resolve the specialization failure. Typed top-level signal
constants are rejected because their context must be polymorphic.

Declaring the structural tag unions directly in `Ui` preserves the props
API and lets the app tool's speed profile build and run with either or both
signals omitted. Keep the declarations in sync with `UiWords`. Before
forwarding them again, check each combination of omitted and explicit
signals in an optimized native build, then run the timer and badge specs.

Specialized speed builds can still fail in `lambda_solve` when a Dock
signal is omitted, even with the direct declarations. Use both explicit
signals in specialized builds. The app tool uses `--specialize=no` for
its speed profile, and the dev profile also accepts all four call shapes.

## Building the Windows font fixture can crash during lowering

With Roc 0.1.0 on Apple silicon and the platform built, run from the checkout root.

```sh
roc build tests/apps/windows/stops/font.roc --output=build/check-windows-font
```

The fixture passes `roc check` but the default build can exit 139 in
`post-check lir_gen` when a stateful `Ui.text_s` receives font props from
button handlers. The stop-spec harness builds using `--opt=speed --specialize=no`.
On a newer compiler, retry the default command and verify all four
font stop specs before removing the flags.

## Raw specialized builds of Contacts can fail during lambda-set solving

With Roc 0.1.0 on Apple silicon and the platform built, the following
command uses Roc's default optimized build with specialization. It
exited 139 in `post-check lambda_solve` before linking.

```sh
roc build --no-cache --jobs=2 examples/contacts/src/main.roc --output=build/contacts
```

The app tool's Dev profile uses `--opt=dev`, and its Speed profile uses
`--opt=speed --specialize=no`. Both profiles build Contacts. Run the
app's specs in both profiles from the checkout root.

```sh
cd examples/contacts
roc ../../cli/main.roc test
roc ../../cli/main.roc test --profile speed
```

Retry the raw build when updating the compiler, then run the Contacts
specs on the resulting binary.

The builders fixture can hit the same phase on Roc 0.1.0 on Apple
silicon. With the grouped-list gallery in place, the first command
stopped with `SIGSEGV` in `post-check lambda_solve`. The fixture gate
uses the Speed profile flags shown in the second command. The Dev
profile also runs the grouped-list spec.

```sh
roc build tests/apps/builders/src/main.roc --output=build/selection-actions
roc build tests/apps/builders/src/main.roc --opt=speed --specialize=no --output=build/selection-actions
```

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

## Direct tests of the copied Ui module crash during lowering

In the #111 candidate on `f1f30db` with staged tree
`8c4f2ce6abba3946e7801de950f77c78fcf9daa0`, run
`blueprint run prepare-star`, then `roc test build/star/platform/Ui.roc`.
Roc 0.1.0 segfaults at `0x101010101010101` during
`post-check boxy_lowering`. The same crash occurs with the staged versions
of `Ui.roc` and `UiWords.roc` in a separate copy of that prepared platform.

Run `roc test platform/Ui.roc` for the production module's expects and
`roc test tests/star/ui/correctness.roc` for the prepared test platform.
Both pass. The prepared platform substitutes the hosted stub for
`Hosted.roc`, so testing the copied module directly exercises a different
import tree.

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
