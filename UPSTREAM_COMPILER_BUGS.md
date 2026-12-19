# Roc compiler bugs and local workarounds

Keep the failing command, compiler version, smallest known trigger and
removal check here when a compiler problem affects the platform. Run the
checks in a disposable checkout with the workaround removed.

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

Supplying both signals keeps the default optimized build. The interval
reuses its update list so the table write stays within the allocation
budget. Disabling specialization for this benchmark makes the write cost
grow with the table. Before removing the explicit defaults, build in both
modes and run `blueprint run check -- bench`. Five ticks should still
update 15 rows with the same allocation bounds at 2,000 and 200,000 rows.

## Workers crashes in two specialized matrix builds

The same Roc 0.1.0 compiler also stops in `post-check lambda_solve` on
the Workers example. To reproduce on Apple silicon, remove the explicit
always-enabled signals from the example and from the segmented control
inside `Ui.tabs`. Leave conditional signals in place. Run from
`examples/workers` with the platform built.

```sh
roc build src/main.roc --target=arm64mac --opt=speed --specialize=yes
roc build src/main.roc --target=arm64mac --opt=size --specialize=yes
```

Both builds succeed with explicit signals at the call sites and inside
`Ui.tabs`. Changing only one of those two sets still left a failing
build. Before removing this workaround, run `blueprint run check -- matrix`
and exercise the file preparation spec on both specialized binaries.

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
Compare the timings on a released compiler before changing the profile,
then check the current starter and record allocation bounds again.
See [roc#13412](https://github.com/roc-lang/roc/issues/13412) and
[roc#13413](https://github.com/roc-lang/roc/issues/13413).

## Raw builds of the workers fixture crash during lambda-set solving

On Apple silicon with Roc 0.1.0 and the native platform built, run these
commands from the checkout root.

```sh
cd tests/apps/workers
roc build src/main.roc --output=workers
```

The compiler exits with `SIGSEGV` in `post-check lambda_solve`, before
linking. The repository's build stage already selects the working Speed
profile for fixtures. The matrix tests the separate `examples/workers`
app and its profiles.

```sh
roc build src/main.roc --opt=speed --specialize=no --output=workers
```

The fixture builds with that profile and can run its specs. Retry the
raw build on the next compiler pin to check whether the compiler fix
has landed.
