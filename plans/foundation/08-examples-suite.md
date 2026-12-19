---
title: Publish the examples archive as a suite the shared nightly runner accepts
area: foundation
kind: tooling
size: M
depends_on: ["Run a spec from standard input, with its output and exit code as the verdict", "Gate the platform on Roc 0.1.0 and keep the nightly run as a report"]
needs_roc_signals_release: no
touches: [scripts/release.roc, scripts/src/Release.roc, Blueprint.roc, Blueprint.lock, .github/workflows/release.yml, tests/star/release/, docs/checking.adoc, docs/releasing.adoc, docs/get-started.adoc, AGENTS.md]
---

Each release's examples archive carries a `spec.json` that roc-automation's nightly runner can run as it stands, and the release workflow proves that exact archive on Roc 0.1.0, on both kinds of Mac, before it publishes. Today the archive is close but not admissible. The 0.0.3 archive has the right name and root (`roc-native-macos-examples-0.0.3.zip`, holding `roc-native-macos-examples-0.0.3/README.md` and `examples/`), and each `examples/<name>/src/main.roc` names the published bundle with no compiler constraint. It has no `spec.json`, and it holds 60 directory entries, which roc-automation's archive check refuses (`ReleasePackage.valid_examples_entry`, whose `expect` rejects `…/examples/`).

"Adopt roc-automation's shared nightly workflow and show its badges" then points the nightly run at this archive.

## Host work

The Swift host does not change. The work is in `scripts/release.roc`, `Blueprint.roc` and `release.yml`.

### What `archive` writes

`scripts/release.roc archive` (`:185-220`) keeps writing every tracked file of every example, with the release URL in each header. Three things change.

1. `spec.json` at the archive's root, in roc-automation's suite format:

   ```json
   {
     "schema_version": 1,
     "release": "0.0.4",
     "dependencies": [
       "https://github.com/lukewilliamboswell/roc-native-macos/releases/download/0.0.4/<hash>.tar.zst",
       "https://github.com/lukewilliamboswell/roc-native-macos/releases/download/0.0.4/init-macos-<hash>.tar.zst",
       "https://github.com/lukewilliamboswell/roc-native-macos/releases/download/0.0.4/macos-<hash>.tar.zst"
     ],
     "apps": [
       {
         "path": "examples/counter/src/main.roc",
         "cases": [
           {
             "name": "increment",
             "args": ["--spec", ".."],
             "stdin": "roc-spec 1\n0\ttime\t0\n1\tfind\t1\ttext\t0\n…",
             "stdout": "@1 obs\n|count 1\n|text 0\n…@done\n",
             "stderr": "",
             "exit_code": 0
           }
         ]
       }
     ]
   }
   ```

   ```roc
   ## Pure suite builder and validator in `scripts/src/Release.roc`.
   SuiteError : [
   	NoApplications,
   	EmptyCases(Str),
   	DuplicateCaseName({ app : Str, name : Str }),
   	NonPortableSpec({ app : Str, spec : Str }),
   	TooManyApps(U64),
   	TooManyCases({ app : Str, count : U64 }),
   	NonAsciiPath(Str),
   ]

   suite : { release : Str, dependencies : List(Str), apps : List(SuiteApp) } -> Try(Str, SuiteError)
   ```

   There is one application for each of the ten apps and one case per `(test …)` spec that `Spec.portable` accepts. Each case is named for the spec file without `.scm` (duplicate case names inside one app fail `Release.suite` with `DuplicateCaseName`). `dependencies` lists every bundle of the release, because `release-package test-archive` requires the list to equal the bundles beside the archive (`roc-automation/scripts/release_package.roc:1068-1071`; once `tooling/12` removes `init-macos`, `dependencies` adjusts to the bundles shipped). An app with no portable spec fails `archive` with `EmptyCases(app)`.

2. The ZIP holds file entries only (`zip -D`), no directory entries.
3. The archive's README gains one sentence explaining `spec.json` and linking to the manual. It stays a front door.

`Release.suite` enforces roc-automation's suite caps before writing `spec.json`: at most `100` applications, at most `100` cases per application, and ASCII-only paths (`archive` also checks `<= 10,000` ZIP members and `<= 50 MiB` archive size). The 0.0.3 archive held 12 examples and 63 specs in 2.4 MB and 180 members, well inside these bounds.

### How the expected output is recorded

A new `record` step sits between `archive` and the tests. For each application it builds the archived example the way the runner will (`roc build <path> --no-cache --opt=dev` with Roc 0.1.0 and `--replace-dep <release URL> <served URL>`), runs each case from `examples/<name>/src/` with the case's `args` and `stdin`, and judges stdout with `Spec.judge`. Only output `Spec.judge` passes is written into `spec.json` as `stdout`; any failed or timed-out case aborts `record` with one sentence naming the app and spec. So the tool stays the judge of correctness while the nightly byte comparison asks whether a newer compiler still produces the same judged output.

`record` writes the ZIP last. Nothing modifies it afterwards.

### How the release workflow proves the archive

`release-package test-archive` checks the exact `dist/` archive against the `dist/` bundles. It serves each bundle from a loopback address, passes `--replace-dep` to `roc`, and runs the suite with `Examples.execute!` (`release_package.roc:1084`). `tools-0.14.0` provides `release-package-aarch64-darwin` and `release-package-x86_64-darwin`.

- `Blueprint.roc` fetches `release-package` by digest beside `roc-policy` and `roc-docs`, and a `release-suite` task runs it with `RP_OUTPUT=build/release`, `RP_COMPILER` naming `roc-stable`, and `RP_CASE_TIMEOUT_MS=300000`.
- `release.yml`, job `build` on `macos-15`: after archiving the examples (`:135`), run `record` and `release-suite`.
- `release.yml`, job `intel` on `macos-15-intel` (`:210`): run `release-suite` on the downloaded candidate with the `x86_64` executable installed outside Blueprint (`:205-208`), verifying Apple silicon recordings replay identically on Intel.
- Pull requests run the same steps as a dry run under `0.0.1-dryrun` (`release.yml:9`, `:40`), catching cross-architecture spec drift before merge.

`scripts/release.roc test` stays as the release gate for what the suite omits: measured bounds, the 13 Metal specs, `--opt=size`/`--opt=speed --specialize=no` builds, the `.app` bundle, and an author's first steps. Its header rewrite (`scripts/release.roc:357-359`) switches to `--replace-dep` so it tests unchanged source files too.

### Fixtures stay out of the suite

The archive holds the ten apps. Fixture apps under `tests/apps/` stay out of both the archive and `spec.json`:

- `Release.examples` matches `examples/<name>/src/main.roc` only (`scripts/src/Release.roc:86-90`).
- `roc-automation`'s suite contract admits applications only under `examples/` (`Compatibility.roc`).

The second asset `roc-native-macos-fixtures-<version>.zip` (`examples/02-move-fixtures.md`) stays invisible to `test-archive` and the shared nightly selector, which match only `roc-native-macos-examples-`. Fixtures remain gated by `blueprint run check -- fixtures` and `scripts/release.roc test` on both Macs and cross-compile targets, while the nightly drops running them.

### The budget

The runner allows 300 seconds per `roc check`, `roc build`, and case, and 60 minutes per job. On Apple silicon with Roc 0.1.0, Counter, Music, and `workers` each took 1–2 s to check and 2–3 s to build with `--opt=dev --no-cache` (avoiding slow lambda-set specialization in `--opt=speed`), and Music's 13 specs ran in ~30 s.

## Modelling

Quint: none. No host state machine changes.

roc-star: `Release.suite` in `scripts/src/Release.roc` gets `tests/star/release/correctness.roc`:

- Every application path matches `examples/<name>/src/main.roc`, and case names per app are unique.
- Rendering then parsing `spec.json` round-trips every application and case verbatim, including tabs, quotes, backslashes, and non-ASCII characters (`−` on Counter's button).
- Empty app lists, empty case lists, duplicate case names, non-ASCII paths, and over-limit counts (>100 apps or cases) return typed `SuiteError` values and never crash.

No performance suite: `Release.suite` renders tens of cases once per release.

## Tests

- `release-suite` on `macos-15` and `macos-15-intel` in every release and dry-run PR.
- `expect`s beside `Release.suite` for JSON shape and every `SuiteError` variant.
- A negative check in the dry run: mutate one byte of one case's `stdout` in a scratch copy and verify `release-suite` fails and names the offending app and case.
- Verify with `release-package test-archive` that three bundles and `zip -D` output are accepted cleanly before merging.
- After the first release carrying `spec.json`, run the nightly workflow once manually with `release-tag` set to that release.

## Documentation

- `docs/releasing.adoc` (how-to): add `record` and `release-suite` in sequence, with a Mermaid flowchart from `archive` through `record` and both `release-suite` runs to publication.
- `docs/checking.adoc`, "Specs" (explanation): what `spec.json` holds, why `Spec.judge` gates recording, immutability of the ZIP afterward, why apps need at least one portable spec, and why fixtures stay out.
- `docs/get-started.adoc`, "Try an example" (tutorial): one sentence on `spec.json` for readers opening the ZIP, linking to `docs/checking.adoc`.
- `AGENTS.md`, "Where things go": clarify that a new example's spec must be portable (`Spec.portable`).
- Release note: "The examples archive carries `spec.json`, the suite the daily nightly-compatibility run replays."

## Examples

All ten apps (`counter`, `starter`, `todos`, `contacts`, `stopwatch`, `checksum`, `releases`, `mandelbrot`, `design-system`, `business-dashboard`) become suite applications with unchanged source code. No fixture enters the suite.

## Decisions

- **Keep fixtures out of the nightly suite**: Ten real apps give the nightly compiler broad coverage without duplicating downstream `nightly-compatibility.yml` callers or altering `roc-automation`'s single-package dashboard status. Fixtures stay gated in `check -- fixtures` and `scripts/release.roc test` on the pinned compiler.

## Acceptance Criteria

- [ ] `scripts/release.roc archive` + `record` produces a `zip -D` archive (zero directory entries, `<= 50 MiB`, `<= 10,000` entries) containing `spec.json` with all ten examples and every portable `(test ...)` spec judged by `Spec.judge`.
- [ ] `Release.suite` enforces non-empty apps/cases, unique case names, ASCII paths, and the 100-app/100-case caps, returning typed `SuiteError` values.
- [ ] `release.yml` runs `release-suite` (`release-package test-archive`) on both `macos-15` and `macos-15-intel` on releases and PR dry runs, and fails when a byte of expected `stdout` is altered.
- [ ] `tests/star/release/correctness.roc`, `Release.suite` `expect`s, `docs/releasing.adoc`, `docs/checking.adoc`, `docs/get-started.adoc`, and `AGENTS.md` are updated; `blueprint run check` passes.

## References

- `roc-automation/docs/nightly-compatibility.adoc`, "Publish the suite contract"; `roc-automation/docs/examples.adoc`, "Build and test the exact archive"
- `roc-automation/scripts/release_package.roc:1024-1086` (`test_archive!`); `scripts/src/ReleasePackage.roc:221-222`, `:271-273`; `scripts/src/Compatibility.roc:66-76` (`published_suite`), `:117-146`
- `scripts/release.roc:185-220` (`archive!`), `:262-320` (`test!`), `:349-366` (`build_each!`)
- `.github/workflows/release.yml:97-140`, `:205-227`
