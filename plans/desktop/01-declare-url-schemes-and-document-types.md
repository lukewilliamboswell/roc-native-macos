---
title: Declare URL schemes and document types in `macos.json`
area: desktop
kind: tooling
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [cli/Meta.roc, cli/App.roc, cli/MacOS.roc, docs/tool.adoc, tests/star/tool/, examples/todos, examples/checksum]
---

An app author can list the custom URL schemes and the file types their app opens, and `macos.roc build` writes them into the bundle's `Info.plist`, so Finder offers the app under "Open With" and `roc-todos://task/42` starts it. Today the tool writes nine fixed keys and three optional ones (`cli/App.roc:330-356`) and has no way to say either. `macos.json` is a flat object whose values must all be text (`cli/Meta.roc:4`, `cli/Meta.roc:258`), so a list is refused as `MetaNotText` (`cli/Meta.roc:78-83`).

This issue is the bundle half only. The host does nothing with an open request until "Deliver the URLs and files macOS asks an app to open" lands; until then macOS starts the app and the request is dropped.

## Proposed API

Two new fields in `macos.json`, both optional:

```json
{
  "name": "Todos",
  "id": "com.example.todos",
  "url_schemes": ["roc-todos"],
  "document_types": [
    {
      "name": "Comma-separated values",
      "types": ["public.comma-separated-values-text"],
      "role": "viewer",
      "rank": "alternate"
    }
  ]
}
```

`url_schemes` holds at most 16 schemes. Each is 2 to 32 bytes of `[a-z][a-z0-9+.-]*`, and a scheme the system or the web owns is refused: `http`, `https`, `file`, `ftp`, `ws`, `wss`, `data`, `javascript`, `mailto`, `tel` and the rest of the list Windows refuses, less its Windows-only entries. These are the rules of `Boot.url_scheme_catalogue` on Windows, where the declaration is `url_schemes` in `ProgramProps`. Here it moves to `macos.json` because macOS reads the declaration from the bundle before the app runs, and `build` cannot run the app to ask it.

`document_types` holds at most 16 entries. `name` is what Finder shows for the kind. `types` is 1 to 16 uniform type identifiers such as `public.plain-text` or `public.json`. `role` is `"viewer"` or `"editor"` and defaults to `"viewer"`. `rank` is `"owner"`, `"default"` or `"alternate"` and defaults to `"alternate"`, so an app that can read CSV does not ask to become the system's CSV app.

In `cli/Meta.roc` the two fields decode once into types the rest of the tool uses:

```roc
## A URL scheme the app answers to, checked when `macos.json` is read.
Scheme :: Str.{
	from_str : Str -> Try(Scheme, [SchemeMalformed(Str), SchemeReserved(Str)])
	to_str : Scheme -> Str
}

## A kind of file the app opens.
DocumentType : {
	name : Str,
	types : List(Str),
	role : [Viewer, Editor],
	rank : [Owner, Default, Alternate],
}
```

Neither field gets a command-line flag. The flags are derived from the text fields (`cli/Meta.roc:33-34`, `cli/Meta.roc:71-76`), and a list has no natural flag spelling.

## Host work

None in the Swift host. The work is in the tool.

`Meta`'s parser learns two more value shapes, a list of text and a list of objects of text and lists of text, and keeps reporting a mistake by its line and field. `Meta.check` refuses a malformed or reserved scheme, a duplicate scheme, an empty `types`, an unknown `role` or `rank`, and more than 16 of either. Each new failure gets its one sentence in `MacOS.explain`.

`App.info_plist` writes `CFBundleURLTypes` when there are schemes: one dictionary with `CFBundleURLName` set to the bundle identifier, `CFBundleTypeRole` `Viewer` and the schemes in `CFBundleURLSchemes`. It writes `CFBundleDocumentTypes` when there are document types: one dictionary each with `CFBundleTypeName`, `CFBundleTypeRole`, `LSItemContentTypes` and `LSHandlerRank`. Every string goes through `App.escape`. The tool only writes the file, so `build` still works on Linux and Windows.

## Modelling

Quint: none. The issue changes only the tool, which reads one file and writes another, so the host gains no state.

roc-star: this issue extends `tests/star/tool/`, the family "Check pure Roc with roc-star correctness and performance suites" adds.

`correctness.roc` gains these properties:

- `Scheme.from_str` accepts a generated text exactly when a second check written in the suite does (2 to 32 bytes, the grammar, not reserved), and `to_str` gives the same text back.
- `Meta.from_json` answers a value or an error for any text, with lists and nested objects among the generated shapes, and never crashes.
- For any accepted metadata, `App.info_plist` holds each scheme once inside `CFBundleURLSchemes` and each document type once, and no `<`, `>` or `&` from a name reaches the file unescaped.
- Metadata with neither field gives the plist text it gave before this issue.

`perf.roc` gains two workloads with `max_growth: Linear`: `Meta.from_json` over a file whose size grows with its document types, and `App.info_plist` over 1 to 16 document types of 16 identifiers each.

## Tests

`expect`s in `cli/Meta.roc` cover each accepted shape and each refusal, with the line the parser reports. `expect`s in `cli/App.roc` compare the exact plist text for a bundle with schemes, with document types, and with neither.

The gate's tool stage builds a bundle through `macos.roc` as an author would. It builds Checksum (`examples/checksum`) with the field in its `macos.json` and checks that `Info.plist` holds the document type. Nothing here needs LaunchServices: the check reads the file the tool wrote.

## Documentation

- `docs/tool.adoc`, "`macos.json`" (reference): the two fields in the table and the example. It gives the limits (16 schemes, 16 document types, 16 identifiers a type), the scheme grammar and the reserved list, the defaults of `role` and `rank`, and that a document type names a system identifier such as `public.json` because the tool does not yet declare an app's own file extension.
- The how-to that uses the fields, "Open files and links from Finder" in `docs/desktop.adoc`, is written by "Deliver the URLs and files macOS asks an app to open". The metadata section links to it and says the fields only write the bundle: the app hears nothing until it subscribes with `Launch.events`.

Release notes: "`macos.json` takes `url_schemes` and `document_types`, and `build` writes them into `Info.plist`."

## Examples

Two apps carry the fields, and neither changes on screen in this issue.

- Checksum (`examples/checksum`) declares one document type in its `macos.json`: `public.data` as a viewer of rank `alternate`, so Finder lists Checksum under Open With for any file and the app never claims to be a file's default.
- To-Do (`examples/todos`) declares the scheme `roc-todos`.

A reader copies each file as the working form of its field. Checksum comes from "Replace file-inspector with Checksum, an app that verifies downloads" and To-Do's `macos.json` from "Polish todos into a to-do list a person would keep"; whichever of each pair lands second adds the field. What the apps do with a request comes with "Deliver the URLs and files macOS asks an app to open".

## Open questions

- An app's own file extension (`.todo`) needs a type declaration of its own, `UTExportedTypeDeclarations`, before a document type can name it. I recommend leaving it out of this issue and filing it once an app needs it; system types cover CSV, JSON, text, images and PDF.
- Whether `init`'s starter `macos.json` should show the fields. I recommend no: the starter opens no files, and a declared type it ignores would mislead.

## References

- Windows: `platform/Boot.roc` (`url_scheme_catalogue`, `forbidden_url_schemes`, `ProgramProps.url_schemes` and `launch_files`), `host/crates/host-desktop/src/launch.rs`, `docs/guide-desktop-integration.adoc` ("Single-instance activation, custom URLs, and launch files").
- https://developer.apple.com/documentation/bundleresources/information-property-list/cfbundleurltypes
- https://developer.apple.com/documentation/bundleresources/information-property-list/cfbundledocumenttypes
- https://developer.apple.com/documentation/appkit/nsapplicationdelegate/application(_:open:)
