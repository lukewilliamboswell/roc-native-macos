---
title: Add accepted file types and a selection mode to `Ui.file_button`
area: files
kind: feature
size: S
depends_on: ["Check pure Roc with roc-star correctness and performance suites", "Give each element kind one file for its view, attributes and events", "Hold files by descriptor and raise the handle cap to 4096"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/Files.roc, platform/FileInternal.roc, host/elements/FileButtonKind.swift, host/effects/Files.swift, host/effects/FileService.swift, host/window/WindowHost.swift, host/driver/Spec.swift, host/driver/Dump.swift, host/interfaces.json, host/PROVENANCE.md, host/tests/FileButtonKindTests.swift, tests/star/files/, examples/starter, examples/checksum, cli/Bundle.roc, tests/apps/files, tests/apps/audio, tests/apps/surface, tests/apps/workers, docs/ui.adoc, docs/services.adoc, docs/files.adoc, docs/architecture-services.adoc, docs/search-config.tsv]
---

An app author can limit an open panel to the kinds of file the app reads and say whether one file or several may be chosen. Today `Ui.file_button` has neither option (`platform/Ui.roc`): the panel always allows several files of any kind (`host/effects/Files.swift`), so a CSV importer is handed whatever the user clicks and must refuse it afterwards.

## Proposed API

In `platform/Files.roc` (backed by `platform/FileInternal.roc`):

```roc
## A kind of file an open or save panel accepts. A string literal is a
## filename extension without its dot: `"csv"`. An extension is 1 to 31
## lower-case ASCII letters, digits, `_` or `-`, checked at compile time.
FileType :: [Extension(Str), Identifier(Str)].{
	from_quote : Str -> Try(FileType, [BadQuotedBytes(Str)])

	## A uniform type identifier, such as `"public.image"`, which
	## accepts every image format macOS knows: 1 to 255 ASCII letters,
	## digits, `.` or `-`, with non-empty dot-separated segments.
	identifier : Str -> Try(FileType, [InvalidIdentifier])

	to_inspect : FileType -> Str
	is_eq : _
	to_hash : _
}
```

In `platform/Ui.roc`, `FileButtonProps` gains two defaulted fields:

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

Ui.file_button(Engine.const("Import…"), { on_files: Engine.handle(imported), types: ["csv", "tsv"] })
```

`selection` and its default match Windows. The default changes this platform's current behavior, which allows several files, so each app and fixture that calls `file_button` passes `selection: MultipleFiles` where it wants several.

Validation at the door:

- `FileType.from_quote` accepts 1 to 31 bytes matching `[a-z0-9_-]`. Empty strings, uppercase letters, dots, slashes, whitespace, and NUL bytes fail at compile time (`BadQuotedBytes`).
- `FileType.identifier` accepts 1 to 255 ASCII bytes matching `[A-Za-z0-9.-]`, where splitting on `.` yields non-empty segments (no leading `.`, trailing `.`, or `..`). Empty strings, whitespace, control/NUL bytes, and longer identifiers return `Err(InvalidIdentifier)`.

Windows takes `filters : List(Files.FileFilter)`, each a label with its extensions, because its dialog shows a labelled filter list. An `NSOpenPanel` shows no such list: it takes one set of allowed types, and the panel's type pop-up (`showsContentTypes`, `currentContentType`) is documented as unused by `NSOpenPanel`. So the field is a flat `types`, and the element is a validated `FileType`, as roc-signals 0.10 has for `File.open`. A uniform type identifier is the Mac's own way to say "any image" without listing extensions.

`Files.save_file` gains the same list in this change: `SaveFileProps` gets `types : List(FileType) ?? []`, the kinds of file that the panel offers. The first gives the name its extension when the user types none, through `NSSavePanel.allowedContentTypes`. Music then asks for `json` and Checksum for `csv`.

A drop zone gets no `types`. A drop is filtered in the handler, where the app can tell the user why a file was left out.

## Host work

`ui-file-button` moves into `host/elements/FileButtonKind.swift` (with `ElementKind`), and gains two attributes: `multiple` (`"true"` or `"false"`, default `"false"`) and `types` (newline-separated lines formatted as `ext:<ext>` or `uti:<id>`, empty string for `[]`). When `types` is empty, `allowedContentTypes` is `[]` and every regular file is selectable.

When the button is pressed on `@MainActor`, `FileButtonKind` resolves its `WindowHost` via `host.window(of: node)`, checks `Grants.has(.files)` (once `security/02` lands), reads `multiple` and `types` from the node's attributes, and configures `NSOpenPanel`:

- `panel.canChooseFiles = true`
- `panel.canChooseDirectories = false`
- `panel.allowsMultipleSelection = (multiple == "true")`
- `panel.allowedContentTypes = parsedTypes`

The chosen URLs go to `deliverFiles`. The entries come from the opening path that "Hold files by descriptor and raise the handle cap to 4096" gives every delivery: `deliverFiles` returns at once, `realpath`, `open` and `fstat` run on a host queue, and the main actor gets all the entries in one ordered answer. This change adds no other.

If `multiple` is anything other than `"true"` or `"false"` (when present), or if any non-empty line in `types` lacks the `ext:`/`uti:` prefix or produces a `nil` `UTType`, the host stops via `fatal` naming the malformed attribute so a filter is never dropped silently.

`allowedContentTypes` takes `UTType` values, so this is the host's first use of the `UniformTypeIdentifiers` framework, which the static `mimeType` table was written to avoid (`host/effects/Files.swift`). `UniformTypeIdentifiers.framework` joins `host/interfaces.json` with one symbol: the Objective-C class `UTType` (`_OBJC_CLASS_$_UTType`), documented at Apple's `UTTypeReference` page with `+typeWithFilenameExtension:` and `+typeWithIdentifier:`. The host reaches it via `UTTypeReference` in Foundation/UniformTypeIdentifiers without linking any Swift overlay symbol, because the Swift overlay is not an open-source module accepted by `host/PROVENANCE.md`. If Swift's compiler requires the overlay type to assign `allowedContentTypes`, the host sets the property via key-value coding (`setValue(_:forKey: "allowedContentTypes")`).

An extension macOS has no declared type for still filters: `UTType` creates a dynamic type (`isDynamic == true`) for undeclared extensions. The `+typeWithFilenameExtension:` page does not guarantee this in writing for all inputs, so this change includes a manual check with an undeclared extension such as `"roc"` before merge.

A sandboxed app needs only `com.apple.security.files.user-selected.read-write`, the entitlement `security/06-app-sandbox.md` writes for `Grants.files`.

## Modelling

Quint. None: the host reads the two attributes from the node at the moment the button is pressed, and nothing persists across turns beyond the panel interaction covered when `files/03-pick-files-ask.md` adds `models/file_panels.qnt`.

roc-star. This issue starts the `files` family:

- `tests/star/files/correctness.roc`, target `file-types`: for arbitrary strings, `FileType.from_quote` accepts iff the input is 1..31 bytes in `[a-z0-9_-]`, and `FileType.identifier` accepts iff the input is 1..255 bytes in `[A-Za-z0-9.-]` with non-empty dot-separated segments. Each rule is cross-checked against a plain reference predicate. Encoding a list of `FileType` values into the `types` attribute round-trips cleanly and emits no empty lines, and `FileType.to_inspect` formats a concise summary distinguishing extensions and identifiers.
- `tests/star/files/perf.roc`, workload `types attribute`: building the attribute text for 64 to 2,048 types declares `max_growth: Linear` (using `Str.join_with`).

## Tests

A spec's `(files "path" …)` delivers files with no panel (`host/driver/Spec.swift`), so no spec exercises AppKit's panel dimming; the pull request records a manual check verifying that a `["csv"]` panel dims `.txt` files and accepts `"roc"` dynamically. Automated checks cover the rest:

- In `host/tests/FileButtonKindTests.swift`: `UTType` resolution for extensions (`"csv"`, `"roc"`), UTIs (`"public.image"`), empty `types`, and `fatal` behavior on malformed attribute payloads.
- In `tests/apps/files`: `(files "a.txt" "b.txt")` targeting a `SingleFile` button fails the step with one sentence, and `(files)` with zero paths is refused with one sentence.
- Dump assertions verify `:selection multiple` and `:types` appear on `ui-file-button` when they differ from defaults (`SingleFile`, `[]`), and stay omitted at defaults.

## Documentation

- `docs/ui.adoc` (reference): update `FileButtonProps` in "Props" and `ui-file-button` in the element table.
- `docs/services.adoc` ("Files", reference): document `Files.FileType` (`from_quote`, `identifier`, `to_inspect`), `SingleFile` default, empty `types` accepting any file, and the length/character bounds.
- `docs/files.adoc` ("Limit a panel to the files an app reads", how-to): when to name an extension and when a uniform type identifier, with Music's three panels as the worked case, linking to `docs/ui.adoc` and `docs/services.adoc`.
- `docs/architecture-services.adoc` ("Files", explanation): document the `multiple` and `types` attributes on `ui-file-button` and why the host links `UniformTypeIdentifiers` through `UTTypeReference`.
- `docs/search-config.tsv`: add `FileType` and `FileButtonProps` entries.
- `host/PROVENANCE.md`: record `UniformTypeIdentifiers` and its Apple documentation evidence.
- Release notes: "`Ui.file_button` lets the user choose one file unless it says `selection: MultipleFiles`. Its new `types` limits the panel to the file types named."

## Examples

Music (`examples/starter`) has three panels, each configured for its format:

- Adding songs uses `selection: MultipleFiles` and `types: [Files.FileType.identifier("public.audio")]` (failing loudly with `crash` only if the static literal failed, or constructing via a verified constant), preventing users from picking spreadsheets or images.
- `Import…` uses `SingleFile` (default) and `types: ["json"]`.
- `Add lyrics…` uses `SingleFile` (default) and `types: ["lrc"]`.

Comments at the three sites explain when to pick a UTI versus an extension and how to add formats. `cli/Bundle.roc` is regenerated via `blueprint run check -- tool --update`.

Checksum (`examples/checksum`) keeps `selection: MultipleFiles` and `types: []`, because any file can be hashed and `SHA256SUMS` has no extension; its comment explains when to leave `types` empty.

Fixtures calling `file_button` (`tests/apps/files`, `tests/apps/audio`, `tests/apps/surface`, `tests/apps/workers`) add `selection: MultipleFiles` where specs pass multiple paths.

## Decisions

- **Use `UTTypeReference` over deprecated `allowedFileTypes`**: Use `UniformTypeIdentifiers`'s `UTType` (`UTTypeReference`) rather than `NSSavePanel.allowedFileTypes`, which Apple lists under deprecated symbols; this adds one catalog entry with clean Apple documentation provenance.
- **Keep the static `mimeType` table**: Retain the host's static extension-to-MIME table instead of delegating to `UTType.preferredMIMEType` so media-type strings stay deterministic across macOS releases and spec assertions (`examples/checksum` / `tests/apps/files`).

## Performance

- **What can grow:** the types in one button's list, the buttons in a window and the files the user then picks. A signal that does not change the types must send nothing, whatever the list's length.
- **Record:** `tests/apps/files` for a single and a multiple pick, and Music for its three buttons. Add a scenario in `bench/app` with a row of file buttons at 10, 100 and 1,000 rows, each with a list of types, that updates one title. The `types` workload in `tests/star/files/perf.roc` covers 64 to 2,048 types, linearly.
- **Expected cost:** the `types` and `multiple` attributes are built and applied once, when a button mounts. A button at its defaults sends neither. A later title change applies one attribute at every size (`expect-work`). Nothing resolves a `UTType` until the button is pressed. A pick opens its files off the main thread, and is one turn.
- **Look for:** the attribute text rebuilt on every page update, types parsed into `UTType` values at mount or on each apply, and a constant type list allocated once for each row.
- **Queries:** `syncs` for `attr-apply`, `turns` for command bytes, and `allocations`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Files.FileType` (`from_quote`, `identifier`, `to_inspect`, `is_eq : _`, `to_hash : _`) and `Ui.FileButtonProps` (`selection : [SingleFile, MultipleFiles] ?? SingleFile`, `types : List(Files.FileType) ?? []`) enforce all length and byte rules at compile time or at the door.
- [ ] `host/elements/FileButtonKind.swift` configures `NSOpenPanel.allowsMultipleSelection` and `allowedContentTypes` via `UTTypeReference` on `WindowHost` (`host.window(of: node)`), calling `fatal` on invalid attribute values or `nil` `UTType` results.
- [ ] `Files.SaveFileProps.types` sets the panel's `allowedContentTypes`, and a spec shows the name that a save proposes.
- [ ] `host/interfaces.json` and `host/PROVENANCE.md` add `UniformTypeIdentifiers.framework` (`_OBJC_CLASS_$_UTType`) with no Swift overlay symbol and no Apple SDK material.
- [ ] `tests/star/files/{correctness,perf}.roc` pass `file-types` properties and `max_growth: Linear` (`64..2048` types); `host/tests/FileButtonKindTests.swift` passes; `(files …)` rejects `>1` path on `SingleFile` and `0` paths in `tests/apps/files`.
- [ ] `examples/starter` (with `cli/Bundle.roc` regenerated), `examples/checksum`, and all `tests/apps/*` fixtures pass specs and dumps; `blueprint run check` and `blueprint run docs` (`docs/ui.adoc`, `docs/services.adoc`, `docs/files.adoc`, `docs/architecture-services.adoc`) pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `platform/Ui.roc` (`FileButtonProps`: `selection`, `filters`), `platform/FilesInternal.roc` (`FileFilter`), `host/src/effects/pickers.rs` (`parse_filters`), `docs/ui.adoc`, "File pickers and drops".
- roc-signals `design.md`, "Entry selection and replacement": the checked `FileType` descriptor and its suffix rule.
- https://developer.apple.com/documentation/appkit/nsopenpanel
- https://developer.apple.com/documentation/appkit/nssavepanel/allowedcontenttypes
- https://developer.apple.com/documentation/appkit/nssavepanel-deprecated-symbols
- https://developer.apple.com/documentation/uniformtypeidentifiers/uttypereference
- https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.files.user-selected.read-write
