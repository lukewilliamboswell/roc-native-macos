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

`scripts/release.roc archive` (lines 185-220) keeps writing every tracked file of every example, with the release URL in each header. Three things change.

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

   There is one application for each of the nine apps and one case per `(test …)` spec that `Spec.portable` accepts. The case's name is the spec's file name without `.scm`, and its `stdin` is `Spec.lower(Spec.portable(parsed))`. `dependencies` lists every bundle of the release, because `release-package test-archive` requires the list to equal the bundles beside the archive (`roc-automation/scripts/release_package.roc:1068-1071`). An app with no portable spec stops `archive` with a sentence naming it, since an application needs at least one case.

2. The ZIP holds files only (`zip -D`).
3. The archive's README gains one sentence that says what `spec.json` is and links to the manual. It stays a front door.

The suite's limits are far off. The 0.0.3 archive holds 12 examples and 63 specs in 2.4 MB and 180 members, with every path plain ASCII. The limits are 100 applications, 100 cases each, 50 MB and 10,000 members, and the nine apps bring the count of applications down.

### How the expected output is recorded

A new `record` step sits between `archive` and the tests. For each application it builds the archived example the way the runner will, `roc build <path> --no-cache --opt=dev` with Roc 0.1.0 and `--replace-dep <release URL> <served URL>`, runs each case from `examples/<name>/src/` with the case's `args` and `stdin`, and judges what the app printed with `Spec.judge`. Only output the tool's own judge passes is written into `spec.json` as `stdout`. So the tool stays the judge of what is right, and the nightly's byte comparison asks one thing: does a newer compiler still produce this.

`record` writes the ZIP last. Nothing changes it afterwards.

### How the release workflow proves the archive

`release-package test-archive` is roc-automation's own check of "the examples archive in dist/, unchanged, against the bundles in dist/". It serves each bundle from a loopback address, passes `--replace-dep` to the compiler, and runs the suite with the same `Examples.execute!` the nightly uses (`release_package.roc:1084`). The tools-0.14.0 release has `release-package-aarch64-darwin` and `release-package-x86_64-darwin`.

- `Blueprint.roc` fetches `release-package` by digest, as it fetches `roc-policy` and `roc-docs`, and a `release-suite` task runs it with `RP_OUTPUT=build/release`, `RP_COMPILER` naming `roc-stable`, and `RP_CASE_TIMEOUT_MS=300000`.
- `release.yml`, job `build` on `macos-15`: after "Archive the examples against the release URL" (line 135) come `record` and `release-suite`.
- `release.yml`, job `intel` on `macos-15-intel` (line 210): `release-suite` on the downloaded candidate, with the x86_64 executable installed outside Blueprint, as that job already runs its scripts (lines 205-208). This is where output recorded on Apple silicon is replayed on Intel.
- Pull requests run the same steps as a dry run under `0.0.1-dryrun` (`release.yml:9`, `:40`), so a change that makes a spec's output differ between the two Macs fails before it merges.

`scripts/release.roc test` stays. It is the release gate for what the suite leaves out: the measured expectations, the 13 Metal specs, the `--opt=speed --specialize=no` build an author gets, the `.app`, and an author's first steps. Its header rewrite for the served bundle (`scripts/release.roc:357-359`) can become `--replace-dep` in the same change, so that it also tests unchanged files.

### Fixtures stay out of the suite

The archive holds the nine apps. The fixture apps under `tests/apps/` are in neither the archive nor `spec.json`:

- `Release.examples` matches `examples/<name>/src/main.roc` only (`scripts/src/Release.roc:86-90`), so `archive` never picks one up.
- The suite contract admits an application only under `examples/` (`roc-automation/scripts/src/Compatibility.roc`, the path check on each application), and roc-automation's guidance keeps fixtures out of that directory.

"Move about, gallery, player and visualizer to tests/apps as fixtures" proposes a second asset, `roc-native-macos-fixtures-<version>.zip`. That name is safe beside the suite. The shared selection takes the one asset named exactly `roc-native-macos-examples-<tag>.zip`, and `test-archive` looks only at names that start with `roc-native-macos-examples-`, so neither sees it.

The fixtures are still tested with the pinned release before every publication. The gate's `fixtures` stage runs them, and if that second asset is published, `scripts/release.roc test` runs it on both kinds of Mac and on the cross-compiled apps. The nightly stops running them. Today it runs the specs of about, gallery, player and visualizer, 32 specs that become fixtures. Music keeps audio and surface drawing under the nightly compiler.

### The budget

The runner allows 300 seconds for each `roc check` and `roc build`, up to 300 seconds a case, and 60 minutes a job. On an Apple silicon Mac with Roc 0.1.0, three examples from the 0.0.3 archive (Counter, Music and `workers`, which Mandelbrot replaces) each took 1 to 2 seconds to check and 2 to 3 seconds to build with `--opt=dev --no-cache`. The slow build this repository works around is lambda-set specialization, which plain `--opt=speed` runs (`cli/App.roc:115-128`); the runner builds with `--opt=dev` and never asks for it. A spec takes seconds: Music's 13 specs ran in about 30.

## Modelling

Quint: none. No host state machine changes.

roc-star: `Release.suite`, the pure function in `scripts/src/Release.roc` that turns the examples and their recorded output into `spec.json`, gets `tests/star/release/correctness.roc`:

- Every application's path is `examples/<name>/src/main.roc`, and case names within it are unique.
- Rendering then parsing the suite gives the same applications and cases, for any output text, including tabs, quotes and non-ASCII characters such as the `−` on Counter's button.
- A suite with no application, or an application with no case, is an error and never a file.

No performance suite: the suite holds some tens of cases and is rendered once a release.

## Tests

- The `release-suite` step on both runners is the test of the archive, in every release and every dry run.
- `expect`s beside `Release.suite` for the JSON's shape.
- A negative check in the dry run: change one byte of one case's `stdout` in a scratch copy and confirm `release-suite` fails and names the case.
- Once, after the first release that carries the suite: a manual run of the nightly workflow with `release-tag` set to that release.

Not yet run: `release-package test-archive` against this repository's files. The points I could not check are whether it accepts three bundles when each application names one of them, and whether its ZIP listing agrees with `zip -D` output.

## Documentation

- `docs/releasing.adoc` (today "Releasing", `docs/contributing.adoc:492`), a how-to: the `record` and `release-suite` steps in their place among the release's steps, with a Mermaid flow of the candidate from `archive` through `record` and the two `release-suite` runs to publication.
- `docs/checking.adoc`, "Specs" (`docs/contributing.adoc:331` today), explanation: what `spec.json` holds, why its output is recorded only after the tool's judge passes it, that the archive is never changed afterwards, and that fixtures are not in it. An app needs at least one portable spec.
- `docs/get-started.adoc`, "Try an example" (`docs/apps.adoc:447` today), tutorial: one sentence on `spec.json` for a reader who opens the ZIP, linking to "Specs".
- `AGENTS.md`, "Where things go": the line on a new example's spec says it must be portable.

Release note: "The examples archive carries `spec.json`, the suite the daily nightly-compatibility run replays."

## Examples

Home: all nine apps, as the suite's applications, with no change to their code. Counter (`examples/counter`), Music (`examples/starter`), To-Do (`examples/todos`), Contacts (`examples/contacts`), Stopwatch (`examples/stopwatch`), Checksum (`examples/checksum`), Releases (`examples/releases`), Mandelbrot (`examples/mandelbrot`) and Harbourline (`examples/business-dashboard`) each become one application. Each is then a standing promise that it builds and behaves the same on tomorrow's compiler, and each adds a check and a build to every nightly run on two runners.

No fixture is published in the suite; see "Fixtures stay out of the suite".

## Open questions

Should the fixtures have a nightly suite of their own? I recommend no. The run exists to find compiler bugs, and nine real apps give the compiler more varied code than the fixtures add. The alternative is a second caller workflow with `package-name: roc-native-macos-fixtures` and `report-issue: false`. Its archive would have to be named `roc-native-macos-fixtures-examples-<version>.zip` and lay the fixtures out under `examples/` inside it, and I do not know how roc-automation's dashboard treats a repository with two callers.

## References

- `roc-automation/docs/nightly-compatibility.adoc`, "Publish the suite contract"; `roc-automation/docs/examples.adoc`, "Build and test the exact archive"
- `roc-automation/scripts/release_package.roc:1024-1086` (`test_archive!`); `scripts/src/ReleasePackage.roc:221-222`, `:271-273`; `scripts/src/Compatibility.roc:66-76` (`published_suite`), `:117-146` (the limits)
- `scripts/release.roc:185-220` (`archive!`), `:262-320` (`test!`), `:349-366` (`build_each!`)
- `.github/workflows/release.yml:97-140`, `:205-227`
- The 0.0.3 release's `roc-native-macos-examples-0.0.3.zip`, read on 19 December
