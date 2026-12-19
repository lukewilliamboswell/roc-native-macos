---
title: Replace http-fetch with Releases, a browser of a project's releases
area: examples
kind: docs
size: M
depends_on: ["Set the bar for examples and check its layout rules in the gate", "Move about, gallery, player and visualizer to tests/apps as fixtures", "Check pure Roc with roc-star correctness and performance suites", "Add Grants and refuse services an app did not declare", "Take roc-signals engine 0.10.0 and own the platform's services"]
needs_roc_signals_release: no
touches: [examples/releases (new), examples/http-fetch (moved to tests/apps/http), scripts/record_demos.roc, docs/images/releases.gif, docs/images/releases.png, docs/connections.adoc, docs/specs.adoc, docs/examples.adoc, docs/checking.adoc, docs/services.adoc, docs/architecture-services.adoc, README.md, scripts/star.roc]
---

Releases shows what a project has shipped: the user types `roc-lang/roc` and reads each release's name, date, notes, and downloadable files from GitHub's public REST API. It replaces `examples/http-fetch`, which is a raw URL field, a Fetch button, a `"Time out after 2 s"` spec checkbox, and a 400-byte body preview.

## What changes

`examples/http-fetch` moves whole to `tests/apps/http` with its three existing specs (`Repo.fixture_apps`). `examples/releases` is new and needs no new platform feature beyond engine 0.10.0 and `Grants`:

- Header and grants: `app [main, grants]` with `grants = Grants.use([Grants.http({ origins: ["https://api.github.com"] }), Grants.workers])` (checked with `expect Grants.check(grants) == Ok({})`), because JSON decoding runs in a `Worker.task`.
- Repository field (`owner/name`, opening on `"roc-lang/roc"`) with Return to load. Malformed input (missing `/`, multiple `/`, whitespace, `?`, `#`, `%`, `.` or `..`, leading/trailing `-` on owner, or out-of-bounds segment length) is refused inline under the field before any HTTP request is issued.
- One GET to `<api_origin>/repos/<owner>/<name>/releases` with a 10-second timeout (`Engine.http`). `api_origin` defaults to `"https://api.github.com"` and can be overridden in the demo/test constant so `scripts/record_demos.roc` serves `tests/fixtures/` on `127.0.0.1:8737` without touching the network. Calling Load again supersedes and cancels the in-flight request via `Engine.watch_latest`.
- Master-detail view: list of releases (`Engine.Rows.from_list` keyed by `release.id.to_str()`) beside the selected release's notes, `"Prerelease"` badge in words (never colour alone), and assets list (`Engine.Rows.from_list` keyed by `(index, asset.name)`).
- Every HTTP and decode outcome mapped to an actionable sentence with a next step:
  - 404: `"No repository named roc-lang/rock."`
  - Rate limit (403 or 429 with `x-ratelimit-remaining` == `"0"`): parses `x-ratelimit-reset` as epoch seconds (clamped/validated so missing, malformed, or past timestamps fall back cleanly to `"soon"` instead of printing a past time or crashing) and prints `"GitHub allows 60 requests an hour without signing in. Try again at 14:32."`
  - Timeout: `"GitHub did not answer in 10 seconds."` with Retry.
  - Decode failure (`NotJson` / `NotReleases`) or empty array (`[]`): `"This is not a list of releases."` / `"This project has no releases yet."`
  - Other 4xx/5xx or `Network` failure: plain sentence naming the status or failure without `Str.inspect`.
- JSON decoding in a worker task (`Worker.Task(Str, List(Release), [NotJson, NotReleases])`): response bodies can reach the host's cap (16 MiB before `network/01`, 8 MiB default / 256 MiB host cap after `network/01`), so `Release.decode` runs off the main thread.
- Recent repository history persisted in local storage (capped at 20 unique entries, deduplicated via `Dict`, ignoring corrupt lines on boot) and offered in a dropdown.
- `logic/main.roc` (`package [Repo, Release, Json, Outcome] {}`, zero `pf.` imports):
  - `logic/Repo.roc`: `RepoName :: { owner : Str, name : Str }`, `parse`, `to_url`.
  - `logic/Release.roc`: `ReleaseStatus : [Stable, Prerelease]`, `Asset := { name : Str, size_bytes : U64, download_url : Str, content_type : Str }`, `Release := { id : U64, tag_name : Str, name : Str, published_at : Str, status : ReleaseStatus, body : Str, assets : List(Asset) }`, `decode : Str -> Try(List(Release), [NotJson, NotReleases])`, `encode : List(Release) -> Str` (decodes `prerelease : Bool` into `ReleaseStatus` at the door, falls back empty `name` to `tag_name`, rejects non-array root or missing `tag_name`).
  - `logic/Json.roc`: pure JSON parser/encoder (adapted from `examples/starter/logic/JsonValue.roc`).
  - `logic/Outcome.roc`: case-insensitive header lookup (`find_header`), rate-limit header parser, and `sentence : { status_or_error : ..., now_epoch_s : U64 } -> Str`.
- `assets/icon.png` (1024x1024 PNG), `macos.json` (naming the app `"Releases"`), `README.md` (at most 40 lines), and `tests/fixtures/roc-releases.json` (a trimmed public release payload of `roc-lang/roc` with provenance note in `tests/fixtures/README.md`, as factual release metadata requiring no SBOM entry).
- Top-level `##` doc comments explaining request construction, why a second load cancels the first, why decoding runs in a worker task, how status codes and failures become sentences, and how to adapt the app for another REST API.

Releases is the app for the network, and carries these features when they land:

| Feature | From |
|---|---|
| Typed `HttpFailure` tags and per-request `max_bytes` (`2 MiB` for release list) | "Give HTTP typed failures and a per-request body bound" |
| Download asset to disk with progress, Cancel, SHA-256, and Dock progress | "Send a file as an HTTP body and fetch a response body into a file", "Show a badge and progress on the Dock tile" |
| `NotGranted` tag and multi-origin download (`https://github.com` + asset host) | "Give HTTP a `NotGranted` tag, header rules and redirects a spec can drive" |
| First sandboxed example | "Let an app opt in to the App Sandbox" |
| Token read from declared environment variable at boot | "Read declared environment variables at boot, and set them in a spec" |
| Token in `Ui.secure_field` (5,000 req/hr), spinner, `"View on GitHub"` link | "Add Ui.secure_field, Ui.search_field and Ui.combo_box", "Replace Ui.progress and Ui.busy with one Progress state, and add a spinner", "Add Ui.tooltip, Ui.link and a help button", "Open URLs and files in other apps, and reveal files in Finder" |
| Locale-formatted dates, byte sizes, and elapsed time | "Answer clocks, regional settings and a machine identifier with `System`", "Port Format with its locale presets" |

Releases keeps no method picker, header editor, or request body field (`tests/apps/http` keeps those).

A use in the table above is written by whichever of its two issues lands second: this one where the feature exists by then, the feature's issue where this app does.

## Host work

None. `scripts/record_demos.roc` serves `examples/releases/tests/fixtures/` on `127.0.0.1:8737` (moving from `http-fetch` to `releases`) so recording `demo.scm` never reaches GitHub; `tooling/16` switches `record_demos.roc` from `screencapture` to host PNG frame capture while preserving this loopback fixture server.

## Modelling

Quint: none. No host state machine changes.

roc-star, over `logic/` (registered in `scripts/star.roc`):

- `examples/releases/tests/star/correctness.roc`:
  - `Release.decode` returns releases or a typed error for any UTF-8 string without crashing; `Release.decode(Release.encode(list)) == Ok(list)` round-trips.
  - `Repo.parse` accepts only single-slash `owner/name` strings with valid GitHub characters (`1..39` owner, `1..100` name) and rejects `.`, `..`, spaces, `?`, `#`, `%`, and leading/trailing `-`; `Repo.to_url` contains no unescaped reserved characters.
  - `Outcome.sentence` returns a non-empty string containing no `Str.inspect` artifacts for every HTTP status `100..599` and every failure tag; any formatted reset time is `>= now_epoch_s` (or `"soon"` for invalid/past reset headers).
- `examples/releases/tests/star/perf.roc`: `Release.decode` over JSON arrays from 1 KiB to 1 MiB (`max_growth: Linear`), with `expect` bounds.

## Tests

- Specs (every request simulated via `stub-http` with zero network access): `loaded`, `not-found` (404), `rate-limited` (403/429 with `x-ratelimit-remaining: 0`), `timeout`, `not-json` (malformed JSON body), `no-releases` (`[]`), `bad-name` (invalid `owner/name` refused with zero HTTP effects sent), `superseded` (second load cancels first), `keyboard`, and `demo.scm` (recording `docs/images/releases.gif` for root `README.md` only and `docs/images/releases.png` via `(screenshot ...)` for `examples/releases/README.md` and `docs/connections.adoc`). At least one spec stays portable (`Spec.portable`).
- `tests/apps/http` keeps its three specs (`Repo.fixture_apps`, run by `fixtures` stage).
- Unit `expect`s with `##` doc comments in `logic/{Repo,Release,Json,Outcome}.roc` and `src/main.roc` (`roc test`).

## Documentation

- `examples/releases/README.md`, new and at most 40 lines: what Releases is for, `docs/images/releases.png`, `"What the app may do"` (`Grants.http` + `Grants.workers`), run/test commands, and link to `docs/connections.adoc`.
- `docs/connections.adoc`: new section `[#fetch-web-api]`, `"Fetch from a web API"` (how-to, `// spec: examples/releases/tests/specs/loaded.scm`), including code from `examples/releases` covering request building, cancellation on supersede, worker decoding, and sentence formatting for every status/failure.
- `docs/specs.adoc` (`"Effects"`), `docs/services.adoc` (`"HTTP"`), `docs/architecture-services.adoc` (`"HTTP"`): link `stub-http` and HTTP examples to `examples/releases` (`tests/apps/http` for raw arbitrary requests).
- `docs/checking.adoc` (`"Demos"`): update the loopback fixture server target from `http-fetch` to `examples/releases/tests/fixtures/`.
- `docs/examples.adoc` (reference): Releases row with purpose, keys (`Return`), what its code teaches, and link to `docs/connections.adoc`.
- `README.md`: Releases tile (`docs/images/releases.gif`) replaces `http-fetch`.
- Release notes: "The `http-fetch` example is replaced by Releases, which lists a GitHub project's releases. The old screen moves to `tests/apps/http`."

## Examples

This is the example, Releases (`examples/releases`). Its code teaches one HTTP request end to end: declared in `grants`, validated before sending, cancelled when superseded, decoded in a worker job, and mapped cleanly to user-facing sentences.

## Decisions

- **Open on `roc-lang/roc` with a trimmed public fixture response**: Default the repository field to `"roc-lang/roc"` because its releases are the nightlies authors install. Store a trimmed snapshot of that public release JSON in `tests/fixtures/roc-releases.json` with a `tests/fixtures/README.md` provenance note (factual public data requiring no third-party SBOM entry).
- **Declare both `Grants.http` and `Grants.workers`**: Because `Release.decode` runs in a `Worker.task` off the main thread, `grants` explicitly declares both `Grants.http({ origins: ["https://api.github.com"] })` and `Grants.workers`.

## Acceptance Criteria

- [ ] `examples/http-fetch` is moved to `tests/apps/http` with its specs passing in `blueprint run check -- fixtures`.
- [ ] `examples/releases/logic/{Repo,Release,Json,Outcome}.roc` (zero `pf.` imports) implement strict `owner/name` parsing, UTF-8/JSON release decoding, case-insensitive header/rate-limit handling, and sentence mapping with `##`-documented `expect`s.
- [ ] `examples/releases/src/main.roc` exports `grants = Grants.use([Grants.http({ origins: ["https://api.github.com"] }), Grants.workers])`, registers the decode worker task, uses `Engine.watch_latest` cancellation, keys rows via `Engine.Rows.from_list`, and persists recent repos in local storage (capped at 20).
- [ ] `examples/releases/{macos.json,README.md,assets/icon.png}` and `tests/fixtures/roc-releases.json` pass `Repo.example_problems` (README <= 40 lines, icon 1024x1024 PNG).
- [ ] `examples/releases/tests/star/correctness.roc` and `perf.roc` (`Release.decode` `Linear` over 1 KiB..1 MiB) pass under `scripts/star.roc` and `macos.roc star`.
- [ ] Specs `loaded`, `not-found`, `rate-limited`, `timeout`, `not-json`, `no-releases`, `bad-name`, `superseded`, `keyboard`, and `demo` pass offline under `blueprint run check -- examples` (at least one portable spec), refreshing `docs/images/releases.{gif,png}`.
- [ ] `docs/connections.adoc`, `docs/specs.adoc`, `docs/checking.adoc`, `docs/examples.adoc`, `docs/services.adoc`, `docs/architecture-services.adoc`, and `README.md` are updated and pass `blueprint run check -- manual`, `blueprint run docs`, and `blueprint run check`.

## References

- GitHub REST API, "List releases": https://docs.github.com/en/rest/releases/releases#list-releases
- GitHub REST API, rate limits: https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api
- This repository: `docs/architecture-services.adoc` ("HTTP"), `examples/http-fetch/src/main.roc`.
