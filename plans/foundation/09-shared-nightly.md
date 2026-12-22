---
title: Adopt roc-automation's shared nightly workflow and show its badges
area: foundation
kind: tooling
size: S
depends_on: ["Publish the examples archive as a suite the shared nightly runner accepts"]
needs_roc_signals_release: no
touches: [.github/workflows/nightly.yml, scripts/workflow.roc, scripts/src/Workflow.roc, README.md, docs/get-started.adoc, docs/releasing.adoc, docs/conventions.adoc]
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

The SHA is `tools-0.14.0`, the pin from `foundation/01-scripts-on-roc-0-1-0.md`. The other inputs keep their defaults:

- `package-name` defaults to the repository's name, matching the examples archive prefix.
- `setup-command` and `install-blueprint` stay off. The published bundle carries the prebuilt host and linker inputs, so a runner needs only the compiler (`release.yml:229-232`).
- `test-environment` stays empty because `SpecRun` sets `TZ=UTC` and `ROC_SPEC`, and each case runs from its app directory.
- `report-issue` stays on, updating issue `#14` ("The latest release fails on the latest Roc nightly").

The cron schedule stays `17 13 * * *` (`nightly.yml:22`).

### What the three jobs did, and where each part goes

| Today's nightly | After |
|---|---|
| Selects the latest nightly and latest final release (`blueprint run workflow -- select`) | Handled by the shared workflow. `scripts/workflow.roc`'s `select` and `download` commands (`:35-36`) and `Workflow.selection` / unused helpers in `scripts/src/Workflow.roc` are removed. |
| Builds every archived example with the nightly | Handled by the shared runner (`roc check` and `roc build --opt=dev`, 300 s limit per command). Fixtures under `tests/apps/` stay out of the suite. |
| Runs every spec judged by the tool | Runs every portable spec in `spec.json` with byte-for-byte comparison. |
| `init`, `build`, and `test` with the release's tool | Moves out of `nightly.yml` temporarily (remaining in the release gate on Roc 0.1.0) until `foundation/10-first-steps-in-suite.md` adds those steps to `spec.json`. |
| Reports to `#14` with `actions/nightly-report` | Handled by the shared workflow's report job on `#14`. |

Until `foundation/10-first-steps-in-suite.md` lands, the nightly exercises `--opt=dev` only (not `--opt=speed --specialize=no`) and does not compile the tool itself.

### The runners and the window session

Every case opens a real window, so the runner starts each case inside a window session on `macos-15` and `macos-15-intel` (matching `.github/workflows/ci.yml:129`, `:157` and `release.yml:99`, `:212`) in its own process group so timeouts clean up the entire process tree. Confirm this on the first manual dispatch of `nightly.yml`.

### Registering for the badges

One PR in `roc-automation` adds `"roc-native-macos"` to `DownstreamStatus.repositories` (`roc-automation/scripts/src/DownstreamStatus.roc:288`) and its README table. `README.md` embeds the two generated shields.io endpoints under its title:

```markdown
[![Latest release on the latest Roc nightly](https://img.shields.io/endpoint?url=https%3A%2F%2Flukewilliamboswell.github.io%2Froc-automation%2Fdownstream-status%2Froc-native-macos-compatibility.json)](https://lukewilliamboswell.github.io/roc-automation/downstream-status/)
[![roc-automation revision](https://img.shields.io/endpoint?url=https%3A%2F%2Flukewilliamboswell.github.io%2Froc-automation%2Fdownstream-status%2Froc-native-macos.json)](https://lukewilliamboswell.github.io/roc-automation/downstream-status/)
```

- Compatibility badge: status of the latest scheduled canonical run (marked stale after 48 hours).
- Revision badge: `"matches main"` when every `roc-automation` SHA in workflows/actions matches `roc-automation`'s `main`, or `"review upgrade"` otherwise.

`README.md`, "Getting started" updates to: `"Install Roc 0.1.0. The latest release is also tested against the latest Roc nightly every day; the badge above shows the result, and #14 records any failure."`

### The badge and #14

Until a release carries `spec.json` and the engine's dependencies build on current nightlies ([roc-signals#333](https://github.com/lukewilliamboswell/roc-signals/issues/333)), an unverified or red badge with `#14` open is expected and blocks no merge or release.

## Modelling

Quint: none. No host state machine changes.

roc-star: none. This issue deletes `select` / `download` from `scripts/workflow.roc` (`scripts/src/Workflow.roc`) and adds no pure Roc logic.

## Tests

- Run one manual `workflow_dispatch` on `main` with empty inputs; verify all nine apps build on `macos-15` and `macos-15-intel`, all suite cases run in a window session, and `#14` updates.
- Verify both badge JSON endpoints return HTTP `200` after `roc-automation`'s deployment.
- Verify `roc-policy check` in the gate passes (`uses` pinned to a full SHA).
- Verify `scripts/src/Workflow.roc` `expect`s and `scripts/workflow.roc` usage text pass after removing `select` and `download`.

## Documentation

- `README.md`: the two badges and updated "Getting started" sentence.
- `docs/get-started.adoc`: matching nightly compatibility sentence linking to `#14` (without the badge).
- `docs/releasing.adoc`, "Nightly compatibility" (explanation): rewrite for the shared caller, what it covers vs the release gate, and badge states; add two how-tos, "Report a nightly failure" (read logs, file standalone reproducer on `roc-lang/roc`, link `#14`) and "Reproduce a nightly failure" (local `release-package test-archive` with `RP_COMPILER` set to `roc-nightly`).
- `docs/conventions.adoc`, "Blueprint tasks" (reference): explain `"review upgrade"` on the revision badge and update the pins row.
- Release notes: none (CI workflow and docs only).

## Examples

No app code changes; all nine apps in the archive are built nightly.

## Performance

- **What can grow:** Nothing in an app: this changes a CI workflow, scripts and documents. It runs no app code, so there is no spec, bench or capture to record.
- **Record:** Nothing. The pull request says so, as the method asks.
- **Expected cost:** Nothing is added to a smoke run. Removing `select` and `download` leaves the scripts stage with less to check. The nightly run's own time on the runners must stay inside its per-case limit.
- **Look for:** A second job or script kept beside the shared workflow that does the same work, and a suite case that builds the same app twice.
- **Queries:** None. Read the workflow run's step times after the manual dispatch.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `.github/workflows/nightly.yml` uses the canonical single-job `roc-automation` `nightly-compatibility.yml` caller at the pinned SHA with `["macos-15", "macos-15-intel"]` and `case-timeout-ms: '300000'`.
- [ ] `scripts/workflow.roc` and `scripts/src/Workflow.roc` remove `select` and `download` cleanly with passing `expect`s and `scripts` gate check.
- [ ] `README.md`, `docs/get-started.adoc`, `docs/releasing.adoc`, and `docs/conventions.adoc` are updated, `roc-policy check` passes, and manual workflow dispatch + badge endpoints succeed.
- [ ] `blueprint run check` passes.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-automation/docs/nightly-compatibility.adoc` at `tools-0.14.0`: "Configure the caller", "Read the downstream dashboard"
- `roc-automation/.github/workflows/nightly-compatibility.yml`
- `roc-automation/scripts/src/DownstreamStatus.roc:288`; `roc-automation/scripts/downstream_status.roc:40`, `:56-64`
- `roc-automation/actions/nightly-report/action.yml`
- `roc-gui`'s `.github/workflows/nightly.yml` (windowed caller on `macos-15` with `case-timeout-ms: '300000'`)
- `#14`
