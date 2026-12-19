---
title: Declare URL schemes and document types in `macos.json`
area: desktop
kind: tooling
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [cli/Meta.roc, cli/App.roc, cli/MacOS.roc, docs/tool.adoc, tests/star/tool/, examples/todos, examples/checksum]
---

An app author can list the custom URL schemes and the file types their app opens, and `macos.roc build` writes them into the bundle's `Info.plist`, so Finder offers the app under "Open With" and `roc-todos://task/42` starts it. Today `App.info_plist` writes nine fixed keys and three optional ones (`cli/App.roc`) and has no way to say either. `macos.json` is a flat object whose values must all be text (`cli/Meta.roc`, `Meta.parse_object`), so a list is refused as `MetaNotText`.

This issue is the bundle half only. The host drops open requests until "Deliver the URLs and files macOS asks an app to open" lands; until then macOS starts the app and ignores the payload.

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

`url_schemes` holds at most 16 distinct schemes. Each is 2 to 32 ASCII bytes matching `[a-z][a-z0-9+.-]*`, and reserved web and system schemes are refused: `http`, `https`, `file`, `ftp`, `ftps`, `ws`, `wss`, `data`, `javascript`, `vbscript`, `mailto`, `tel`, `sms`, `about`, `blob`, `chrome`, `devtools`, `edge`, `ms-settings`, `smb`, `afp`, `nfs`, `ssh`, `sftp`, `itms`, `itms-apps`, `macappstore`, `applewebdata`, `x-apple-helpbasic`, `help`, `dict`, `feed`, `irc`, `news`, `nntp`, and `urn`. These match `Boot.url_scheme_catalogue` on Windows (`ProgramProps.url_schemes`), minus Windows-only schemes and plus macOS system schemes. The declaration lives in `macos.json` because macOS reads it from `Info.plist` before the app runs, and `build` cannot execute the app to query it.

`document_types` holds at most 16 entries. `name` is what Finder shows for the kind (1 to 128 UTF-8 bytes after trimming, non-empty, no control bytes `< 0x20` or `0x7F`). `types` holds 1 to 16 uniform type identifiers (each 1 to 255 ASCII bytes matching `[A-Za-z0-9.-]+`, with at least one `.` and no empty, leading, or trailing dot segments) such as `public.plain-text` or `public.json`. `role` is `"viewer"` or `"editor"` and defaults to `"viewer"`. `rank` is `"owner"`, `"default"` or `"alternate"` and defaults to `"alternate"`, so an app that reads CSV does not claim to become the system's default CSV app.

In `cli/Meta.roc` the two fields decode once at the door into validated types:

```roc
## A URL scheme the app answers to, checked when `macos.json` is read.
Scheme :: Str.{
	from_str : Str -> Try(Scheme, [SchemeMalformed(Str), SchemeReserved(Str)])
	from_quote : Str -> Try(Scheme, [BadQuotedBytes(Str)])
	to_str : Scheme -> Str
	to_inspect : Scheme -> Str
	is_eq : _
	to_hash : _
}

## A uniform type identifier (UTI), checked when `macos.json` is read.
Uti :: Str.{
	from_str : Str -> Try(Uti, [UtiMalformed(Str)])
	from_quote : Str -> Try(Uti, [BadQuotedBytes(Str)])
	to_str : Uti -> Str
	to_inspect : Uti -> Str
	is_eq : _
	to_hash : _
}

## A kind of file the app opens.
DocumentType := {
	name : Str,
	types : List(Uti),
	role : [Viewer, Editor],
	rank : [Owner, Default, Alternate],
}.{
	is_eq : _
}
```

Neither field gets a command-line flag. CLI flags in `cli/Meta.roc` map 1:1 from flat text fields (`Meta.flag_field`), and structured lists have no clean flag spelling.

## Host work

None in the Swift host. The work stays in the tool.

`Meta`'s parser adds two JSON value shapes: a list of strings (`url_schemes`), and a list of objects whose values are strings or lists of strings (`document_types`). It keeps tracking byte offsets to report syntax errors, wrong value types, unknown keys inside `document_types` entries, and duplicate fields with exact line numbers (`line_at`). `Meta.check` enforces:

- at most 16 `url_schemes`, with duplicate detection via `Dict` (O(N));
- valid `Scheme` syntax (uppercase letters are `SchemeMalformed`) and exclusion of reserved schemes (`SchemeReserved`);
- at most 16 `document_types`, with non-empty `name`, 1 to 16 valid `Uti` entries per `types` list, and valid `role` (`"viewer"` / `"editor"`) and `rank` (`"owner"` / `"default"` / `"alternate"`).

Each new error tag maps to a single-sentence explanation in `MacOS.explain`.

`App.info_plist` writes `CFBundleURLTypes` when `url_schemes` is non-empty: one dictionary with `CFBundleURLName` set to `meta.id`, `CFBundleTypeRole` set to `Viewer`, and every scheme under `CFBundleURLSchemes`. It writes `CFBundleDocumentTypes` when `document_types` is non-empty: one dictionary per entry with `CFBundleTypeName`, `CFBundleTypeRole`, `LSItemContentTypes`, and `LSHandlerRank`. When both lists are empty, `App.info_plist` emits the exact plist bytes it emits today. Every text value passes through `App.escape` (`&`, `<`, `>`). Because `build` only writes XML text, it continues to run on Linux and Windows without calling macOS binaries.

## Modelling

Quint: none. The tool reads `macos.json` and writes `Info.plist` deterministically with no host state machine.

roc-star: this issue extends `tests/star/tool/`, the family added by "Check pure Roc with roc-star correctness and performance suites".

`correctness.roc` adds these properties:

- `Scheme.from_str` and `Scheme.from_quote` accept a generated string if and only if an independent oracle predicate in the suite accepts it (2 to 32 bytes, `[a-z][a-z0-9+.-]*`, not in the reserved set), `to_str` round-trips it verbatim, and `to_inspect` formats a concise summary.
- `Uti.from_str` and `Uti.from_quote` accept a string if and only if it is 1 to 255 ASCII bytes of non-empty `[A-Za-z0-9-]+` labels separated by `.`, and `to_inspect` formats a concise summary.
- `Meta.from_json` returns `Ok` or a typed `Err` for arbitrary generated inputs (including nested arrays, objects, NUL bytes, and invalid UTF-8) and never crashes.
- For any accepted `Meta.Resolved`, `App.info_plist` contains each scheme once inside `CFBundleURLSchemes` and each document type once, and no raw `<`, `>`, or `&` from a document type name leaks unescaped into the plist.
- Metadata with empty `url_schemes` and empty `document_types` produces the exact byte output of the pre-change plist formatter.

`perf.roc` adds two workloads with `max_growth: Linear`: `Meta.from_json` over files scaling from 1 to 16 document types (with 16 UTIs each), and `App.info_plist` over 1 to 16 document types of 16 UTIs each.

## Tests

`expect`s in `cli/Meta.roc` test each accepted shape, `Scheme`/`Uti` `from_quote` and `to_inspect`, defaults for `role` and `rank`, empty-list behavior, count > 16 refusal, reserved scheme refusal, duplicate scheme refusal, malformed UTI refusal, unknown nested key refusal, and exact reported line numbers for malformed JSON. `expect`s in `cli/App.roc` check the exact generated plist for bundles with schemes, with document types, with XML-special characters in `name`, and with neither field.

The gate's `tool` stage builds Checksum (`examples/checksum`) via `macos.roc` as an author would and verifies `Info.plist` contains its `CFBundleDocumentTypes` entry. No LaunchServices registration is needed here: the check inspects the written plist directly.

## Documentation

- `docs/tool.adoc`, "`macos.json`" (reference): document `url_schemes` and `document_types` in the schema table and example, including count limits (16 schemes, 16 document types, 16 UTIs per type), the `Scheme` grammar and reserved list, `role`/`rank` defaults, and that `document_types` accepts system/declared UTIs rather than custom extension exports.
- Link to "Open files and links from Finder" in `docs/desktop.adoc` (added by "Deliver the URLs and files macOS asks an app to open") and note that these keys only populate `Info.plist`; the app receives requests only once it subscribes to `Launch.events`.

Release notes: "`macos.json` takes `url_schemes` and `document_types`, and `build` writes them into `Info.plist`."

## Examples

Two apps declare the fields; neither changes on screen in this issue.

- Checksum (`examples/checksum`) declares one document type in `macos.json`: `public.data` with role `viewer` and rank `alternate`, so Finder lists Checksum under "Open With" for any file without making it the default handler.
- To-Do (`examples/todos`) declares `url_schemes: ["roc-todos"]`.

If Checksum or To-Do's `macos.json` lands in an earlier PR, whichever lands second adds its field. Runtime request handling lands in "Deliver the URLs and files macOS asks an app to open".

## Decisions

- **Defer `UTExportedTypeDeclarations` out of scope**: Exporting custom file extensions (such as `.todo`) requires declaring custom UTI schemas and icon assets; system UTIs cover CSV, JSON, plain text, images, and PDF, so custom UTI export waits for a dedicated follow-up plan.
- **Omit `url_schemes` and `document_types` from `macos.roc init`**: The starter scaffold handles no external open requests, and declaring unused schemes or document types in `Info.plist` would invite broken launches from Finder.

## Acceptance Criteria

- [ ] `cli/Meta.roc` exposes opaque `Scheme` and `Uti` types (`from_str`, `from_quote`, `to_str`, `to_inspect`, `is_eq : _`, `to_hash : _`) and `DocumentType`, parses `url_schemes` and `document_types` with line-accurate JSON errors, and enforces count (<= 16), grammar, duplicate, and reserved-scheme rules.
- [ ] `MacOS.explain` formats every new `Meta` error tag as a single-sentence failure message.
- [ ] `App.info_plist` emits XML-escaped `CFBundleURLTypes` and `CFBundleDocumentTypes` only when non-empty, leaving existing plists byte-identical otherwise, and works on Linux and Windows without macOS tools.
- [ ] `cli/Meta.roc` and `cli/App.roc` `expect`s, `tests/star/tool/correctness.roc` and `perf.roc` (`max_growth: Linear`), and the `tool` check building `examples/checksum` pass.
- [ ] `docs/tool.adoc`, `examples/checksum/macos.json`, and `examples/todos/macos.json` are updated, and `blueprint run check` + `blueprint run docs` pass.

## References

- Windows precedent: `roc-native-windows/platform/Boot.roc` (`url_scheme_catalogue`, `forbidden_url_schemes`, `ProgramProps.url_schemes` and `launch_files`), `roc-native-windows/host/crates/host-desktop/src/launch.rs`, `roc-native-windows/docs/guide-desktop-integration.adoc` ("Single-instance activation, custom URLs, and launch files").
- https://developer.apple.com/documentation/bundleresources/information-property-list/cfbundleurltypes
- https://developer.apple.com/documentation/bundleresources/information-property-list/cfbundledocumenttypes
- https://developer.apple.com/documentation/appkit/nsapplicationdelegate/application(_:open:)
