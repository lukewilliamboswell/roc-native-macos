---
title: Join roc-automation's shared nightly workflow and its dashboard
area: foundation
kind: tooling
size: S
depends_on: []
needs_roc_signals_release: no
touches: [.github/workflows/nightly.yml, scripts/workflow.roc, scripts/src/Workflow.roc, scripts/release.roc, scripts/src/Release.roc, tests/star/release/correctness.roc, README.md, docs/get-started.adoc, docs/releasing.adoc, docs/conventions.adoc]
---

A person who reads the README sees from a badge whether the latest release works on the latest Roc nightly, and the project stands on roc-automation's dashboard beside the other Roc projects there. The daily run becomes a call of roc-automation's `nightly-compatibility.yml`, on Apple silicon and Intel, and this repository keeps less workflow code of its own.

No release needs this. Today's `nightly.yml` already tests the latest release on the latest nightly each day, on `macos-15`, and records a failure in issue `#14`, which the README and Get started link. It blocks no merge and no release. A release is proved on Roc 0.1.0 by `release.yml`.

## What it loses

Today's run also takes an author's first steps on the nightly (`beginner!` in `scripts/release.roc`): it installs the tool, creates an app, then builds, tests and packages it. It builds the examples with the flags that apps ship with. The shared workflow does neither. It builds each example with `--opt=dev` and compares the output of each case with a recording, byte for byte.

- `init` can move into the suite, because its output is the same on every machine. That keeps two things on the nightly: the tool compiles, and it writes an app.
- `build`, `test`, `star` and `ci package` can't. They print the compiler's times on standard output. They stay in the release gate, on Roc 0.1.0 only.
- Nothing then builds with `--opt=speed` on a nightly.

A second workflow of our own for these steps would keep the code that this plan removes, so there is none. If the loss matters more than the badge, keep today's `nightly.yml` and drop this plan.

## What it needs

None of this can be proved in a checkout. It needs the user's yes for each of these:

- A push to `main`, and a run started by hand there.
- A published release whose examples archive carries `spec.json`. Release 0.0.3 has none, and without it the run ends as a failed setup.
- A pull request in roc-automation, which adds this repository to its dashboard.

The badge is red for as long as a dependency of the release does not build on the current nightly. The engine's own report is open: [roc-signals#333](https://github.com/lukewilliamboswell/roc-signals/issues/333). Add the badges to the README after the first pass, not before.

## Host work

The Swift host does not change.

### The caller

`nightly.yml` becomes the one shape that the dashboard verifies: a single job with a literal `uses` at a full SHA, and no local job, condition or matrix.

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

The SHA is the one that the other workflows pin when this lands. The other inputs keep their defaults, and the shared workflow keeps `#14` up to date.

`scripts/workflow.roc` loses `select` and `download`, and `scripts/src/Workflow.roc` loses what only they use. `--nightly-report` leaves `scripts/release.roc`.

### The tool in the suite

The archive gets one more application, `examples/media-player/macos.roc`, with one case: `init my-app`. `scripts/release.roc archive` writes it, so the repository's `examples/media-player/` does not change. It is the last application in `spec.json`.

Find out first whether the archive's rules admit it. Each application must name, in its header, a bundle that the suite declares, and an installed tool names none today. If they don't admit it, leave the tool out, and add it to "What it loses".

### The badges

The pull request in roc-automation adds `roc-native-macos` to `DownstreamStatus.repositories` and to its README table. The README then shows two badges under its title:

```markdown
[![Latest release on the latest Roc nightly](https://img.shields.io/endpoint?url=https%3A%2F%2Flukewilliamboswell.github.io%2Froc-automation%2Fdownstream-status%2Froc-native-macos-compatibility.json)](https://lukewilliamboswell.github.io/roc-automation/downstream-status/)
[![roc-automation revision](https://img.shields.io/endpoint?url=https%3A%2F%2Flukewilliamboswell.github.io%2Froc-automation%2Fdownstream-status%2Froc-native-macos.json)](https://lukewilliamboswell.github.io/roc-automation/downstream-status/)
```

The first gives the verdict of the latest run. The second says whether the workflows pin roc-automation's current `main`.

## Modelling

Quint: none. No state is shared or re-entered.

roc-star: `tests/star/release/correctness.roc` holds that the tool's application is the last in the suite.

## Tests

- The `expect`s of `scripts/src/Workflow.roc` and `scripts/src/Release.roc` pass, and `pins` accepts the caller.
- The release's dry run replays the archive, with the tool's case, on `macos-15` and `macos-15-intel`.
- One run by hand on `main`: every example builds on both runners, its cases have a window session, and the report job ends as it should.
- Both badge addresses answer after roc-automation publishes its dashboard.

## Documentation

- `README.md`: the two badges, and the sentence about the nightly.
- `docs/get-started.adoc`: the same sentence, without a badge.
- `docs/releasing.adoc`, "Check nightly compatibility": the shared workflow, what it covers and what only the release gate covers, and what each badge can say.
- `docs/conventions.adoc`, "Blueprint tasks": what to do when the second badge asks for a review.
- Release notes: none.

## Examples

None change.

## Performance

- **What can grow:** Nothing in an app. This changes a workflow, scripts and documents, so there is no bench and no capture.
- **Expected cost:** Nothing is added to a smoke run. Each case stays inside its limit of 300 s on both runners.
- **Look for:** A job or script kept beside the shared workflow that does the same work.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] The user has said yes to the push, the release and the pull request in roc-automation, and to what the nightly run loses.
- [ ] `nightly.yml` is the single-job caller, and `select`, `download` and `--nightly-report` are gone.
- [ ] A run on `main` replays the published archive on both runners, and the dashboard verifies it.
- [ ] The README shows both badges, and the manual says what the run covers.
- [ ] `blueprint run check` passes.

## References

- `docs/nightly-compatibility.adoc` in roc-automation: "Publish the suite contract", "Read the downstream dashboard"
- `scripts/src/DownstreamStatus.roc` in roc-automation
- `beginner!` in `scripts/release.roc`
- `#14`
