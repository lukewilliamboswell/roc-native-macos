---
title: Name packages in the platform and document how an app uses one
area: pure-roc
kind: tooling
size: M
depends_on: []
needs_roc_signals_release: no
touches: [platform/main.roc, AGENTS.md, scripts/check_all.roc, scripts/src/Repo.roc, Blueprint.roc, THIRD_PARTY_LICENSES.md, sbom/composition.json, docs/develop.adoc, docs/controls.adoc, docs/architecture.adoc, docs/contributing.adoc, examples/checksum, examples/contacts, tests/apps/packages (new)]
---

An author who needs a date or a CSV writer takes it from a package named in the app's header, and where a platform builder carries such a value it takes the package's own type. The platform defines no date, time or weekday type and writes no CSV. Today the platform names one package, the engine (`platform/main.roc:26`), and no example names any: `examples/starter` has a local `logic` package and nothing else (`examples/starter/src/main.roc`). Windows names two, the engine and roc-graph-layout (`roc-native-windows/platform/main.roc:17-20`), and one of its fixtures names roc-time beside the platform (`roc-native-windows/tests/todos-fixture/src/main.roc:3`).

The rule for pure Roc is short. Where a maintained package already has a feature, the platform and its examples use the package. A module with no such package is copied from the Windows platform into `platform/`, and sharing it is later work. Four uses are settled by it:

- Dates, clock times and weekdays are roc-time's. The platform names roc-time.
- Graph layout under `Diagrams` is roc-graph-layout's. The platform names it in "Port Diagrams and add the roc-graph-layout package".
- CSV is roc-parser's. Apps name it; no platform module imports it.
- Spreadsheet, document and PDF files an app exports are roc-xlsx's, roc-docx's and roc-pdf's. Harbourline names them.

## Proposed API

No Roc API. The change is in two headers.

```roc
# platform/main.roc
packages {
	engine: "https://github.com/lukewilliamboswell/roc-signals/releases/download/0.10.0/engine-….tar.zst",
	time: "https://github.com/lukewilliamboswell/roc-time/releases/download/0.6.0/roc-time-EPUCLzWt4R5qArvySKHuGM1HM5Hc5q1X7pQwoQzx93jd.tar.zst",
}
```

```roc
# an app that uses a date picker
app [main] {
	pf: platform "…",
	time: "https://github.com/lukewilliamboswell/roc-time/releases/download/0.6.0/roc-time-EPUCLzWt4R5qArvySKHuGM1HM5Hc5q1X7pQwoQzx93jd.tar.zst",
}

import pf.Ui
import time.GregorianDate
```

Three rules follow from how the compiler resolves packages. They were read in the compiler's source and not tried in a build.

- A package is identified by its URL, and a module by the hash of its source and its imports (`src/compile/package_identity.zig:48-64`, `src/base/module_identity.zig:1-28` in roc-lang/roc). So the app's `time.GregorianDate` and the platform's are one type when both name one release, and a value made in the app goes straight to a builder.
- Within one release line (the same major version, or the same `0.minor`), the build uses the highest version named anywhere. An app's header pins exactly, so an app that names an older patch than the platform fails to build with the dependency chain in the message (`src/compile/package_resolution.zig:1-17`). The app names the platform's release or a later patch.
- Across release lines the app and the platform get two packages whose types differ. An app on roc-time 0.7 with a platform on 0.6 cannot hand its date to a picker. The platform moves to a new line in a release of its own.

A platform cannot list a package's module in `exposes` (`docs/contributing.adoc:468-476`). The engine is re-exposed through generated facades because every app needs it and none should name it. A package an app uses directly gets no facade: a facade copies every signature into `platform/`, and the app can name the package itself.

The platform names a package only when one of its own modules imports it. The first is roc-time, for the date and time pickers, `System`'s first day of the week, `Format`'s axis labels and the date fields of `Forms`. A package no platform module imports, such as roc-parser for CSV, is named by the app alone.

## Host work

None in Swift. The gate and the records change:

- The `pins` stage gains a check in `scripts/src/Repo.roc`: every package URL in `platform/main.roc` has an entry in `THIRD_PARTY_LICENSES.md` and in `sbom/composition.json`, as the engine has today (`THIRD_PARTY_LICENSES.md:24-31`, `sbom/composition.json:88`). It also reads every example's, fixture's and bench's app header, and one that names a package the platform names must name the same URL, byte for byte.
- `docs/develop.adoc` carries a table of the platform's packages and their URLs. The same check fails when the table and `platform/main.roc` differ.
- `macos.roc build` already only writes files and runs `roc`, and `roc` fetches packages on any system, so the tool needs nothing new. A version conflict is reported by the compiler with its chain, and the tool passes the message through.
- A package the platform names must build with the Roc release the gate uses. The nightly report builds each against the newest compiler, as it does the platform.

## Modelling

Quint: no model. Nothing here is host state.

roc-star, under "Check pure Roc with roc-star correctness and performance suites": `tests/star/scripts/correctness.roc` gains a target for the header reader. For any generated header text it finds every package name and URL or reports the line it could not read, and never crashes; a header with the platform's URL changed by one byte is always reported. No performance workload: a header is a few hundred bytes.

## Tests

- A fixture, `tests/apps/packages`, names roc-time and passes a `GregorianDate` it made to a platform builder. It builds and its spec passes. This is the build that shows the two copies are one type.
- The `pins` stage fails on a copy of that fixture whose URL names another release.
- The `pins` stage fails when a package is removed from `sbom/composition.json`.

## Documentation

- `AGENTS.md`, "Where things go": one bullet. A feature a maintained package has is taken from the package and never written again in `platform/`; the platform names a package only where one of its modules imports it.
- `docs/develop.adoc`: a how-to, "Use a package". Name it in the header; when its values go to a platform builder, name the release the platform names; the table of those releases.
- `docs/controls.adoc`: a how-to, "Export a table as CSV", written against Checksum with roc-parser's `CSV.encode`.
- `docs/contributing.adoc`, "The engine package" becomes "Packages" (how-to): take a newer release of any package by changing its URL, the licence entry, the SBOM entry and every example that names it, in one commit.
- `docs/architecture.adoc`, "How it fits together" (reference): the packages the platform names and which module imports each.
- Release note: "Dates and times are roc-time's types, and the platform names roc-time. CSV is written with roc-parser."

## Examples

- Checksum (`examples/checksum`), which replaces `file-inspector`: Save Report writes the verified files as CSV with roc-parser's `CSV.encode`. It is the first example whose header names a package, and its comments say why the URL is the one it is.
- Contacts (`examples/contacts`): Export writes the address book the same way. The reader sees a header row and rows built from records, with quoting left to the package.

`tests/apps/packages` holds the contrived case, a date made only to cross into a builder.

## Open questions

- Should a file name that starts with `=` be guarded against running as a formula when a spreadsheet opens Checksum's report? roc-parser's writer has no such option (`roc-parser/package/CSV.roc:380-392`). Recommendation: yes, and the guard is a writer option in roc-parser. Checksum's export follows the roc-parser release that has it.
- Should `macos.roc` explain a version conflict in a sentence of its own? Recommendation: no. The compiler's message names the chain, and parsing it would tie the tool to one compiler's wording.

## References

- roc-lang/roc: `src/compile/package_identity.zig`, `src/compile/package_resolution.zig`, `src/base/module_identity.zig`, `src/compile/module_discovery.zig:98-112` (only a package's own modules are exposed).
- `docs/contributing.adoc`, "The engine package".
- roc-time 0.6.0, roc-parser 8.0.0, roc-graph-layout 0.4.0: their repositories' `package/main.roc` and release notes.
