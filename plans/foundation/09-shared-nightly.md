---
title: Adopt roc-automation's shared nightly workflow and show its badges
area: foundation
kind: tooling
size: S
depends_on: ["Publish the examples archive as a suite the shared nightly runner accepts"]
needs_roc_signals_release: no
touches: [.github/workflows/nightly.yml, scripts/workflow.roc, README.md, docs/get-started.adoc, docs/releasing.adoc, docs/conventions.adoc]
---

The daily nightly-compatibility run becomes the one every Roc project uses: a single job that calls roc-automation's `nightly-compatibility.yml`, which builds the latest release's examples with the latest Roc nightly on `macos-15` and `macos-15-intel` and replays the archived suite. The README then shows two roc-automation badges, one for that verdict and one for whether the workflows' roc-automation pins match its `main`. Today `nightly.yml` has three jobs of its own because the shared runner could not run this repository's cases (`.github/workflows/nightly.yml:11-15`), it tests on `macos-15` only (line 70), and the README has no badge.

A release is proved on Roc 0.1.0 by the release workflow. This run exists to find compiler bugs early and report them to roc-lang/roc, and it blocks nothing.

## Host work

The Swift host does not change.

### The caller

`nightly.yml` becomes the canonical caller, the only shape roc-automation's dashboard verifies: one literal job-level `uses` at a full SHA, optional `with` and `permissions`, and no local jobs, conditionals or matrices.

```yaml
name: Nightly compatibility
on:
  schedule:
    - cron: '17 13 * * *'
  workflow_dispatch:
    inputs:
      nightly-tag:
        type: string
        default: ''
      release-tag:
        type: string
        default: ''
permissions: {}
jobs:
  compatibility:
    permissions:
      contents: read
      issues: write
    uses: lukewilliamboswell/roc-automation/.github/workflows/nightly-compatibility.yml@c554614bc0fe370558c10845ba94e9ef355fe11e
    with:
      nightly-tag: ${{ inputs.nightly-tag || '' }}
      release-tag: ${{ inputs.release-tag || '' }}
      runners: '["macos-15", "macos-15-intel"]'
      case-timeout-ms: '300000'
```

The SHA is tools-0.14.0, the pin "Move the scripts to Roc 0.1.0, Blueprint 0.15.0 and roc-automation 0.14.0" gives every other reference. The other inputs keep their defaults:

- `package-name` defaults to the repository's name, which is the archive's prefix.
- `setup-command` and `install-blueprint` stay off. The published bundle carries the prebuilt host and the linker inputs, so a runner needs only the compiler to build an example. The release's cross-compiling jobs already build every example that way, with "No checkout, no Xcode, no Swift, no Apple SDK" (`release.yml:229-232`).
- `test-environment` stays empty. A spec run sets its own time zone and takes its directory as an argument.
- `report-issue` stays on. The shared report keeps one issue titled "The latest release fails on the latest Roc nightly", which is #14's title, so #14 carries on as the tracking issue.

The cron line is today's (`nightly.yml:22`).

### What the three jobs did, and where each part goes

| Today's nightly | After |
|---|---|
| Selects the latest nightly and the latest final release (`blueprint run workflow -- select`) | The shared workflow's selection. `scripts/workflow.roc`'s `select` and `download` commands (lines 35-36) go; nothing else calls them. |
| Builds every archived example with the nightly | The shared runner's `roc check` and `roc build --opt=dev` of each of the nine apps, with its fetch retries and 300-second limit. The fixtures under `tests/apps/` are not in the suite. |
| Runs every spec, judged by the tool | The suite's cases: each portable spec, compared byte for byte |
| `init`, `build` and `test` an app with the release's `macos.roc` | Leaves the nightly with this issue. The release gate still runs it on Roc 0.1.0. "Take an author's first steps in the nightly suite with the release's tool" brings it back as suite cases. |
| Reports to #14 with `actions/nightly-report` | The shared workflow's report job, same issue |

Two things the nightly loses until that follow-up lands. The examples are built with `--opt=dev` only, where an author's `macos.roc build` uses `--opt=speed --specialize=no` ("Choose a build profile with `--profile dev`, `size` or `speed`"), so a compiler bug that shows only in the LLVM build is not reported. And the tool itself is no longer compiled by the nightly.

### The runners and the window session

Every case opens a real window, so the runner must start it inside a window session. GitHub's hosted `macos-15` and `macos-15-intel` runners give one to a process started from a job step: the gate runs every example's specs that way on both (`.github/workflows/ci.yml:129`, `:157`; both jobs passed in run 45551296212 on 25 November), and so does the release (`release.yml:99`, `:212`). The shared runner starts each case as a child of a job step too, in its own process group so that a timeout can end the whole tree. I have not seen a windowed case of this repository run under it; the first manual run shows it.

### Registering for the badges

roc-automation's dashboard builds badges only for the repositories in its list. One pull request there adds `"roc-native-macos"` to `DownstreamStatus.repositories` (`roc-automation/scripts/src/DownstreamStatus.roc:288`) and a row to the "Downstream status" table in its README. That is the whole change in roc-automation: an entry in a list, with no new kind of caller and no change to the workflow.

Its daily deployment then writes two shields.io endpoint files, and `README.md` shows them under the title:

```markdown
[![Latest release on the latest Roc nightly](https://img.shields.io/endpoint?url=https%3A%2F%2Flukewilliamboswell.github.io%2Froc-automation%2Fdownstream-status%2Froc-native-macos-compatibility.json)](https://lukewilliamboswell.github.io/roc-automation/downstream-status/)
[![roc-automation revision](https://img.shields.io/endpoint?url=https%3A%2F%2Flukewilliamboswell.github.io%2Froc-automation%2Fdownstream-status%2Froc-native-macos.json)](https://lukewilliamboswell.github.io/roc-automation/downstream-status/)
```

- The compatibility badge reads the verdict of the newest scheduled run of the canonical caller. A pass older than 48 hours reads as stale.
- The revision badge reads "matches main" while every roc-automation SHA in this repository's workflows and actions equals roc-automation's `main`, and "review upgrade" otherwise.

The sentence in the README's "Getting started" becomes: "Install Roc 0.1.0. The latest release is also tested against the latest Roc nightly every day; the badge above shows the result, and #14 records any failure."

### The badge and #14

A red badge with #14 open is the expected state at first. Release 0.0.3 has no `spec.json`, so until a release carries the suite the run cannot reach a verdict and the badge reads as unverified. After that release the badge will be red for as long as the engine package's dependencies fail to build on current nightlies ([roc-signals#333](https://github.com/lukewilliamboswell/roc-signals/issues/333)). Neither state blocks a merge or a release. The badge shows today's state and links to the run; #14 holds the history and the links to the roc-lang/roc bugs a failure turns into.

## Modelling

Quint: none. No host state machine changes.

roc-star: no suite. This issue deletes Roc (`select` and `download` in `scripts/workflow.roc`) and adds none.

## Tests

- One manual run from `main` with both inputs empty. It should build the nine apps on each runner, run the suite's cases, and comment on #14.
- After roc-automation's next deployment, both endpoint URLs answer 200. On 19 December `…/roc-native-macos-compatibility.json` answered 404.
- `roc-policy check` in the gate still passes: the one `uses` is pinned to a full SHA.

## Documentation

- `README.md`: the two badges and the sentence above. The README stays a front door; what the badges mean is in the manual.
- `docs/get-started.adoc` (today "Get started", `docs/apps.adoc:10`), tutorial: the same sentence without the badge, linking to #14.
- `docs/releasing.adoc`, "Nightly compatibility" (`docs/contributing.adoc:651` today), explanation, rewritten: what the run is for, that it is roc-automation's shared workflow, what it covers and leaves to the release gate, and what each badge state means.
- `docs/releasing.adoc` gains two how-tos that "Nightly compatibility" links to. "Report a nightly failure" covers a red badge: read the run's preserved command logs, report a compiler bug to roc-lang/roc with a standalone reproducer, and link it from #14. "Reproduce a nightly failure" covers the local run: put the release's bundles and examples archive in an empty directory and run `release-package test-archive` with `RP_COMPILER` naming the nightly, which is the `roc-nightly` of `Blueprint.roc`.
- `docs/conventions.adoc`, "Blueprint tasks" (`docs/contributing.adoc:161` today), reference: a "review upgrade" badge means roc-automation's `main` has moved, and the row for the pins says where they are.

Release note: none. Nothing in the platform changes.

## Examples

No home among the nine apps and no fixture: no app's code changes. The nine are what the run builds every night.

## References

- `roc-automation/docs/nightly-compatibility.adoc` at tools-0.14.0: "Configure the caller", "Read the downstream dashboard"
- `roc-automation/.github/workflows/nightly-compatibility.yml` (the inputs and their defaults)
- `roc-automation/scripts/src/DownstreamStatus.roc:288`; `roc-automation/scripts/downstream_status.roc:40`, `:56-64`
- `roc-automation/actions/nightly-report/action.yml` (the tracking issue's default title)
- roc-gui's `.github/workflows/nightly.yml`, a windowed platform that is a canonical caller on `macos-15` with `case-timeout-ms: '300000'`
- #14
