---
title: Add accepted file types and a selection mode to `Ui.file_button`
area: files
kind: feature
size: S
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/Files.roc, host/Files.swift, host/Spec.swift, host/interfaces.json, docs/ui.adoc, docs/architecture-services.adoc, examples/starter, cli/Bundle.roc, tests/star/files, host/PROVENANCE.md, examples/checksum, tests/apps/files, tests/apps/audio, tests/apps/surface, tests/apps/workers, docs/files.adoc]
---

An app author can limit an open panel to the kinds of file the app reads and say whether one file or several may be chosen. Today `Ui.file_button` has neither option (`platform/Ui.roc:748-756`): the panel always allows several files of any kind (`host/Files.swift:424-427`), so a CSV importer is handed whatever the user clicks and must refuse it afterwards.

## Proposed API

In `platform/Files.roc`:

```roc
## A kind of file an open or save panel accepts. A string literal is a
## filename extension without its dot: `"csv"`. An extension is 1 to 31
## lower-case ASCII letters, digits, `_` or `-`, checked at compile time.
FileType :: [Extension(Str), Identifier(Str)].{
	from_quote : Str -> Try(FileType, [BadQuotedBytes(Str)])

	## A uniform type identifier, such as `"public.image"`, which
	## accepts every image format macOS knows: 1 to 255 ASCII letters,
	## digits, `.` or `-`.
	identifier : Str -> Try(FileType, [InvalidIdentifier])

	is_eq : _
}
```

In `platform/Ui.roc`, two new fields:

```roc
FileButtonProps(ctx) := {
	on_files : Engine.FilesHandler(ctx),
	## Whether the panel lets the user choose one file or several.
	selection : [SingleFile, MultipleFiles] ?? SingleFile,
	## The kinds of file the panel lets the user choose. Empty accepts
	## every file.
	types : List(Files.FileType) ?? [],
	bezel : Bezel ?? Push,
	icon : Icon ?? NoIcon,
	title_display : TitleDisplay ?? Visible,
	size : ControlSize ?? Regular,
	width : Length ?? Auto,
	squeeze : Squeeze ?? Standard,
}

Ui.file_button("Import…", { on_files: Engine.handle(imported), types: ["csv", "tsv"] })
```

`selection` and its default are Windows'. The default changes this platform's behaviour, which allows several files today, so each app and fixture that calls `file_button` says `selection: MultipleFiles` where it wants several.

Windows takes `filters : List(Files.FileFilter)`, each a label with its extensions, because its dialog shows a labelled filter list. An `NSOpenPanel` shows no such list: it takes one set of allowed types, and the panel's type pop-up (`showsContentTypes`, `currentContentType`) is documented as not used by `NSOpenPanel`. So the field is a flat `types`, and the element is a validated `FileType`, as roc-signals 0.10 has for `File.open`. A uniform type identifier is the Mac's own way to say "any image" without listing extensions.

A drop zone gets no `types`. A drop is filtered in the handler, where the app can tell the user why a file was left out.

## Host work

The element `ui-file-button` gains two attributes: `multiple` (`true` or `false`) and `types`, one type a line as `ext:csv` or `uti:public.image`. `pickFiles` (`host/Files.swift:422`) reads them from the node when the button is pressed, on the main thread, and sets `allowsMultipleSelection` and `allowedContentTypes`. Nothing else in the panel's flow changes.

`allowedContentTypes` takes `UTType` values, so this is the host's first use of the UniformTypeIdentifiers framework, which the media-type table was written to avoid (`host/Files.swift:565-567`). The framework is new to `host/interfaces.json`, with one symbol: the Objective-C class `UTType`, documented at Apple's `UTTypeReference` page with `+typeWithFilenameExtension:` and `+typeWithIdentifier:`. The host reaches it by that class name, which Swift imports as `UTTypeReference`, so that it links no symbol of the Swift overlay: the overlay is not one of the open-source modules `host/PROVENANCE.md` accepts as evidence for a Swift symbol. If Swift will only assign `allowedContentTypes` through the overlay's `UTType` struct, the host sets the property by key-value coding.

An extension macOS has no declared type for should still filter: `UTType` has `isDynamic` for a type "the system generates", and that is what an undeclared extension is expected to produce. The page for `+typeWithFilenameExtension:` does not say so outright, so the change includes a check by hand with an extension such as `"roc"`. If the constructor answers nil for a type Roc accepted, the host stops with an error naming it, so a filter is never dropped silently.

A sandboxed app needs nothing more for this than it needs for the open panel itself: `com.apple.security.files.user-selected.read-write`, the entitlement "Let an app opt in to the App Sandbox" writes for `Grants.files`.

## Modelling

Quint. This issue adds no state machine: the host reads the two attributes from the node at the moment the button is pressed, and nothing about them lasts beyond that turn.

roc-star. This issue starts the `files` family.

- `tests/star/files/correctness.roc`, target `file-types`. For any string, `FileType.from_quote` accepts it exactly when it is 1 to 31 bytes of lower-case ASCII letters, digits, `_` or `-`, and `FileType.identifier` accepts it exactly when it is 1 to 255 bytes of ASCII letters, digits, `.` or `-`; the suite states each rule a second time as a plain predicate and compares. For any list of accepted types, the text of the `types` attribute reads back to the same list, and no line of it is empty.
- `tests/star/files/perf.roc`, workload `types attribute`: building the attribute for 64 to 2048 types is `Linear`.

## Tests

A spec's `(files "path" …)` gives files with no panel (`host/Spec.swift:262-272`), so no spec exercises the filter itself; the pull request lists a check by hand that a panel for `["csv"]` dims a `.txt` file. Specs cover the rest:

- `(files …)` with two paths on a `SingleFile` button fails the step with one sentence, so a spec cannot give a button more than its panel would.
- The dump shows `:selection multiple` and `:types` on a file button when they differ from the defaults.

## Documentation

`docs/files.adoc`, "Work with files and folders", is a how-to chapter.

- `docs/ui.adoc` (reference): the `FileButtonProps` row in "Props", and the Files entry in "Effects", which gains the selection default, what `types` accepts, and that an empty list accepts every file.
- `docs/files.adoc`, "Limit a panel to the files an app reads" (how-to): when to name an extension and when a uniform type identifier, with Music's three panels as the worked case, and a link to the reference rows.
- `docs/architecture-services.adoc`, "Files" (explanation): the two attributes in the `ui-file-button` row, and why the host links UniformTypeIdentifiers.
- `host/PROVENANCE.md` records the new library and its evidence.
- Release notes: "`Ui.file_button` lets the user choose one file unless it says `selection: MultipleFiles`. Its new `types` limits the panel to the file types named."

## Examples

Music (`examples/starter`) and Checksum (`examples/checksum`).

Music has three panels and each gets the right one. Adding songs takes several files of `Files.FileType.identifier("public.audio")`, so a user can no longer pick a spreadsheet and be told it will not play. Import… takes one `["json"]` preset and Add lyrics… takes `["lrc"]`. The comments at the three call sites say why one names an identifier and two name extensions, and what to change for an app that reads other formats. `cli/Bundle.roc` is regenerated.

Checksum keeps `MultipleFiles` and every type, because any file can be verified and a `SHA256SUMS` file has no extension to filter on; its comment says so, which shows a reader when not to filter.

The fixtures that call `file_button` (`tests/apps/files`, `tests/apps/audio`, `tests/apps/surface`, `tests/apps/workers`) say `selection: MultipleFiles` where their specs give several files.

## Open questions

- `UTType` or the older property. `NSSavePanel.allowedFileTypes` takes extension strings and needs no new library, but Apple lists it under the panel's deprecated symbols. I recommend `UTType` and the one new catalog entry.
- Whether the media-type table should then give way to `UTType.preferredMIMEType`. I recommend keeping the table: its answers are the same on every macOS release, and specs assert them (today's `examples/file-inspector/tests/specs/inspect.scm`).

## References

- Windows: `platform/Ui.roc` (`FileButtonProps`: `selection`, `filters`), `platform/FilesInternal.roc` (`FileFilter`), `host/src/effects/pickers.rs` (`parse_filters`), `docs/ui.adoc`, "File pickers and drops".
- roc-signals `design.md`, "Entry selection and replacement": the checked `FileType` descriptor and its suffix rule.
- https://developer.apple.com/documentation/appkit/nsopenpanel
- https://developer.apple.com/documentation/appkit/nssavepanel/allowedcontenttypes
- https://developer.apple.com/documentation/appkit/nssavepanel-deprecated-symbols
- https://developer.apple.com/documentation/uniformtypeidentifiers/uttypereference
- https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.files.user-selected.read-only
