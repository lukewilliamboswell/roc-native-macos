---
title: Publish a searchable API reference at /api/
area: foundation
kind: docs
size: S
depends_on: ["Gate the platform on Roc 0.1.0 and keep the nightly run as a report"]
needs_roc_signals_release: no
touches: [Blueprint.roc, docs/search-config.tsv, .github/workflows/docs.yml, docs/index.adoc, docs/conventions.adoc, README.md]
---

An app author can search every exposed module (`Audio`, `Engine`, `Files`, `Layout`, `Ui`, `Wire`, `Worker`) and the manual's chapters from one page at `https://lukewilliamboswell.github.io/roc-native-macos/api/`. Today that URL answers 404 (checked 19 December), while the Windows platform's `/api/` is live. The docs workflow only renders the manual (`.github/workflows/docs.yml:34`), and `Blueprint.roc` has no task that runs `roc docs` (`Blueprint.roc:150-152`).

## Host work

The Swift host does not change. The work is one Blueprint task, one search file and one workflow step.

`roc docs` in Roc 0.1.0 writes a static site with client-side search, and `--search-config=<file>` adds documents and curated terms to its index. I ran `roc docs --output=<dir> platform/main.roc` with Roc 0.1.0 on a copy of `platform/`: it exits 0 and writes 2.4 MB, a page for each of the seven exposed modules, with an anchor per entry such as `Ui/#Ui.Area`. `Engine`'s entries come through the generated facade with the engine package's doc comments (`platform/Engine.roc:1-7`).

1. Add a Blueprint task beside `docs`, as the Windows platform has (`roc-native-windows/Blueprint.roc:66`):

   ```roc
   Task("docs-api", [Use("dev"), Run(["roc", "docs", "--output=.docs-out/site/api", "--search-config=docs/search-config.tsv", "platform/main.roc"])]),
   ```

   It uses the `dev` environment because the `docs` environment has no compiler (`Blueprint.roc:86-92`).
2. Write `docs/search-config.tsv`. A `document` row indexes one chapter of the manual, and a `term` row maps words an author might type to one entry (format in `roc-native-windows/docs/search-config.tsv:1-4`):

   ```
   document	guides	Build a macOS app	../apps.html	apps.adoc
   document	guides	The Ui reference	../ui.html	ui.adoc
   document	guides	Architecture	../architecture.html	architecture.adoc
   document	guides	Contributing	../contributing.html	contributing.adoc
   term	api	Ui.button	Ui/#Ui.button	push button action press click
   ```

   The four chapter pages exist on the published site under those names (and when M1 #16 "Organise the manual into one chapter per purpose and check it in the gate" deletes `docs/apps.adoc` and splits the manual, #16 updates these `document` rows to the split `.html`/`.adoc` chapter paths).
3. In `docs.yml`, run `blueprint run docs-api` after `blueprint run docs`, so the reference is uploaded in the same Pages artifact under `api/`. The build job already runs on `macos-15`, where the `dev` environment can be realised.
4. Link the reference from `docs/index.adoc` and from the README's getting-started section.

## Modelling

Quint: none. This issue adds no host state machine; it renders documentation.

roc-star: no suite, because the issue adds no Roc logic. `docs/search-config.tsv` is data, read by `roc docs`.

## Tests

`docs.yml` runs on every pull request, so a change to `platform/Ui.roc` or `docs/search-config.tsv` that breaks `roc docs` fails review there. Verify the generated `.docs-out/site/api/index.html` and module pages exist locally via `blueprint run docs-api`, and verify every `term` row anchor resolves in the generated HTML. The check gate does not need a new stage. The step's only network use is fetching the engine package, which every build already does.

## Documentation

Note: pre-M1 #16 sections in `docs/contributing.adoc` ("Blueprint tasks") move to `docs/conventions.adoc` in M1 #16 (`11-organise-the-manual.md`, governed by `plans/README.md`).

- `docs/index.adoc`: a link to the reference in the opening paragraph, beside the links to the chapters (lines 13-17). The generated pages are reference, organised like the modules.
- `docs/contributing.adoc` (post-#16: `docs/conventions.adoc`), "Blueprint tasks", reference: a row for `docs-api`, and a sentence saying that a new exposed module or a renamed entry needs its `term` rows revisited.
- `README.md`: the getting-started section links the reference.
- `docs/ui.adoc` stays the reference for behaviour, defaults and limits, and links to the generated entry for each builder's exact type. The reference is generated from doc comments, so any doc comment in `platform/Ui.roc` that only repeats the type gains a concrete behavior/contract sentence (units, defaults, and bounds) without leaking internal wire/host terms.

Release note: "The API reference is published with search at `/api/`."

## Examples

No home among the nine apps and no fixture: no app's code changes. An app's `README.md` stays a front door and links to its manual chapter; the manual links to the reference entries by the anchors above.

## Decisions

- **Seed `term` rows for every `Ui` builder and primary effect**: Populate `docs/search-config.tsv` with one `term` row per `Ui` builder and one per effect in `Engine`, `Files`, and `Worker`, expanding synonyms as missing search terms appear.
- **Publish `main` only without per-release versioned snapshots**: Deploy `/api/` from `main` alongside the manual rather than using `actions/restore-release-docs`, keeping docs deployment unified until versioned manual snapshots are adopted.

## Acceptance Criteria

- [ ] `Blueprint.roc` defines `Task("docs-api", [Use("dev"), Run(["roc", "docs", "--output=.docs-out/site/api", "--search-config=docs/search-config.tsv", "platform/main.roc"])])`.
- [ ] `docs/search-config.tsv` contains valid tab-delimited `document` rows matching current manual pages and `term` rows for every `Ui` builder and `Engine`/`Files`/`Worker` effect, each pointing to an existing `#Module.symbol` anchor.
- [ ] `.github/workflows/docs.yml` runs `blueprint run docs-api` after `blueprint run docs` so `/api/` publishes in the GitHub Pages artifact.
- [ ] `docs/index.adoc`, `README.md`, `docs/ui.adoc`, `docs/contributing.adoc` (post-#16: `docs/conventions.adoc`), and `platform/Ui.roc` doc comments are updated cleanly.
- [ ] `blueprint run docs` and `blueprint run docs-api` succeed locally on macOS with zero `roc docs` errors.

## References

- `roc-native-windows/Blueprint.roc:66`, `roc-native-windows/.github/workflows/docs.yml:44`, `roc-native-windows/docs/search-config.tsv`
- https://lukewilliamboswell.github.io/roc-native-windows/api/
- `roc docs --help` in Roc 0.1.0, for `--search-config`
