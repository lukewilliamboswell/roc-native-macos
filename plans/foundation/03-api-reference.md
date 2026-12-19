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

   The four chapter pages exist on the published site under those names.
3. In `docs.yml`, run `blueprint run docs-api` after `blueprint run docs`, so the reference is uploaded in the same Pages artifact under `api/`. The build job already runs on `macos-15`, where the `dev` environment can be realised.
4. Link the reference from `docs/index.adoc` and from the README's getting-started section.

## Modelling

Quint: none. This issue adds no host state machine; it renders documentation.

roc-star: no suite, because the issue adds no Roc logic. `docs/search-config.tsv` is data, read by `roc docs`.

## Tests

`docs.yml` runs on every pull request, so a change to `platform/Ui.roc` that breaks `roc docs` fails review there. The check gate does not need a new stage. The step's only network use is fetching the engine package, which every build already does.

## Documentation

- `docs/index.adoc`: a link to the reference in the opening paragraph, beside the links to the chapters (lines 13-17). The generated pages are reference, organised like the modules.
- `docs/conventions.adoc`, "Blueprint tasks", reference: a row for `docs-api`, and a sentence saying that a new exposed module or a renamed entry needs its `term` rows revisited.
- `README.md`: the getting-started section links the reference.
- `docs/ui.adoc` stays the reference for behaviour, defaults and limits, and links to the generated entry for each builder's exact type. The reference is generated from doc comments, so a doc comment in `platform/Ui.roc` that only repeats the type gains a sentence on what the control does.

Release note: "The API reference is published with search at `/api/`."

## Examples

No home among the nine apps and no fixture: no app's code changes. An app's `README.md` stays a front door and links to its manual chapter; the manual links to the reference entries by the anchors above.

## Open questions

- Which entries get `term` rows first? I recommend one row per `Ui` builder and one per effect in `Engine`, `Files` and `Worker`, then adding rows when a search someone tried found nothing.
- Versioned references per release? roc-automation 0.14.0 has `actions/restore-release-docs` for that. I recommend publishing `main` only for now, since the manual does the same.

## References

- `roc-native-windows/Blueprint.roc:66`, `roc-native-windows/.github/workflows/docs.yml:44`, `roc-native-windows/docs/search-config.tsv`
- https://lukewilliamboswell.github.io/roc-native-windows/api/
- `roc docs --help` in Roc 0.1.0, for `--search-config`
