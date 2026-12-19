---
title: Replace http-fetch with Releases, a browser of a project's releases
area: examples
kind: docs
size: M
depends_on: ["Set the bar for examples and check its layout rules in the gate", "Move about, gallery, player and visualizer to tests/apps as fixtures", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [examples/releases (new), examples/http-fetch (moved to tests/apps/http), scripts/record_demos.roc, docs/images/releases.gif, docs/connections.adoc, docs/specs.adoc, docs/examples.adoc, docs/contributing.adoc, README.md, scripts/star.roc]
---

Releases shows what a project has shipped: the user types `roc-lang/roc`, and reads each release's name, date, notes and downloadable files, fetched from GitHub's public API. It replaces `examples/http-fetch`, which is a URL field, a Fetch button and a status badge over the first 400 bytes of whatever came back (`examples/http-fetch/src/main.roc:23`, `:71`). That screen has a checkbox, "Time out after 2 s", that exists so a spec can time a request out (`:61`), and its request record is `{ serial, url, timeout : Bool, active : Bool }` (`:15`).

## What changes

`examples/http-fetch` moves whole to `tests/apps/http` with its three specs. `examples/releases` is new and needs no new platform feature:

- A repository field holding `owner/name`, with Return to load. Text that is not that shape is refused under the field before any request is made.
- One GET to `https://api.github.com/repos/<owner>/<name>/releases` with a 10 second timeout (`Engine.http`). A second load cancels the first.
- A list of releases beside the selected release's notes and its files with their sizes. A pre-release is marked in words.
- Every outcome in a sentence with a next step: "No repository named roc-lang/rock" for 404; "GitHub allows 60 requests an hour without signing in. Try again at 14:32." when the limit is reached (status 403 or 429 with `x-ratelimit-remaining: 0`, the time from `x-ratelimit-reset`); "GitHub did not answer in 10 seconds" with Retry; "This is not a list of releases" when the body does not decode; "This project has no releases yet" for an empty list.
- The response decoded in a job. A body may be up to 16 MiB (`docs/architecture.adoc:790`), and decoding it is the one cost in the app that grows with what the server sends, so `Release.decode` runs as a task whose input is the body and whose answer is the releases or `NotReleases`.
- The repositories loaded before, kept in local storage and offered in a dropdown.
- `logic/` holds `Repo` (reading `owner/name`), `Release` (decoding the response), `Json` (a copy of the starter's `JsonValue`, 401 lines, `examples/starter/logic/JsonValue.roc`), and `Outcome` (the sentence for each status and failure).
- Comments that explain how a request is built and why a second load cancels the first, why the response is decoded in `logic/`, how each status and failure becomes a sentence, and what to change to call another API.
- `assets/icon.png`, `macos.json`, a short `README.md`, and a recorded response in `tests/fixtures/`.

Releases is the app for the network. It carries these when they land:

| Feature | From |
|---|---|
| Failures as tags the app matches, and a body bound for each request | "Give HTTP typed failures and a per-request body bound" |
| Download of a release's file to disk with progress, Cancel and its SHA-256; progress on the Dock icon | "Send a file as an HTTP body and fetch a response body into a file", "Show a badge and progress on the Dock tile" |
| The origins it may reach, the two requests a download takes, and `NotGranted` | "Add Grants and refuse services an app did not declare", "Give HTTP a `NotGranted` tag, header rules and redirects a spec can drive" |
| The first sandboxed example | "Let an app opt in to the App Sandbox" |
| A token read from a declared environment variable at launch | "Read declared environment variables at boot, and set them in a spec" |
| A token in a secure field, which raises the limit to 5,000 an hour; a spinner while loading; "View on GitHub" | "Add Ui.secure_field, Ui.search_field and Ui.combo_box", "Replace Ui.progress and Ui.busy with one Progress state, and add a spinner", "Add Ui.tooltip, Ui.link and a help button", "Open URLs and files in other apps, and reveal files in Finder" |
| Dates, sizes and elapsed time in the user's format | "Answer clocks, regional settings and a machine identifier with `System`", "Port Format with its locale presets" |

It does not offer a method picker, a header editor or a body field. A screen that sends any request is the fixture `tests/apps/http`. The security area's proposed `examples/forecast` is folded into this app: both show one granted origin and typed failures, and GitHub's API needs no key and has files to download.

A use in the table above is written by whichever of its two issues lands second: this one where the feature exists by then, the feature's issue where this app does. The earlier of the two covers itself in its fixture, and both say so.

## Host work

None. `scripts/record_demos.roc` serves the checkout on `127.0.0.1:8737` so the `http-fetch` demo has something to fetch (`docs/contributing.adoc`, "Demos"). The Releases demo must not depend on GitHub answering. The script serves the recorded response from `tests/fixtures/` on that port, and the app reads its API origin from one constant that the demo's build overrides. "Record a demo with `macos.roc record`, without ffmpeg or Screen Recording" replaces that script; whichever lands second keeps the fixture server working.

## Modelling

Quint: none. No host state machine changes.

roc-star, over `logic/`:

- `examples/releases/tests/star/correctness.roc`: `Release.decode` answers releases or an error for any bytes and never crashes; a release list it encodes decodes to the same list; `Repo.parse` accepts exactly the texts with one slash and GitHub's permitted characters on each side, and the URL built from an accepted name contains no character that needs escaping; `Outcome.sentence` is non-empty and holds no inspected Roc value for every status from 100 to 599 and every failure; the reset time it shows is never before the request's time.
- `examples/releases/tests/star/perf.roc`: `Release.decode` over responses of 1 KiB to 1 MiB, `max_growth: Linear`.

## Tests

Specs, each answering the request with `stub-http` as `examples/http-fetch/tests/specs/answer.scm` does: `loaded` (the fixture response, the list and the first release's notes), `not-found`, `rate-limited`, `timeout`, `not-json`, `no-releases`, `bad-name` (no request leaves), `superseded` (a second load cancels the first), `keyboard`, and `demo.scm`. No spec reaches the network.

## Documentation

- `examples/releases/README.md`, new and short: what the app is for, its picture, the two commands that run it, a link to the how-to.
- `docs/connections.adoc`: a new section, "Fetch from a web API" (how-to), written against Releases: build the request, cancel a superseded one, decode the body, and say each failure in words.
- `docs/specs.adoc`, "Effects" (reference): its account of `stub-http` links to the `loaded` and `rate-limited` specs as worked cases.
- `docs/contributing.adoc`, "Driving an app" > "Demos" (how-to): the fixture server serves the recorded response.
- `docs/examples.adoc` (reference): the app's row, with what it is for, its keys and a link to the how-to.
- `README.md`: the tile.
- Release notes: "The http-fetch example is replaced by Releases, which lists a GitHub project's releases. The old screen is the fixture `tests/apps/http`."

## Examples

This is the example, Releases (`examples/releases`). Its code teaches one HTTP request from end to end: built, cancelled, decoded, and every failure turned into a sentence. The network drafts name it already.

## Open questions

- Which repository does the app open on? I recommend `roc-lang/roc`: its releases are the nightlies an author of this platform installs. The fixture is a trimmed copy of that response, which is facts about public releases; the SBOM needs no entry for it, and a comment in the fixture's directory says where it came from.

## References

- GitHub REST API, "List releases": https://docs.github.com/en/rest/releases/releases#list-releases
- GitHub REST API, rate limits (60 requests an hour unauthenticated, 5,000 with a token; `x-ratelimit-remaining`, `x-ratelimit-reset`; 403 or 429 when exceeded): https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api
- `docs/architecture.adoc:790` (a response body is read to at most 16 MiB).
