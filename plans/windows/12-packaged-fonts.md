---
title: Use packaged fonts in text
area: windows
kind: feature
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, host/window/Views.swift, host/elements/Assets.swift, host/driver/Dump.swift, host/interfaces.json, host/PROVENANCE.md, host/tests/PackagedFontTests.swift (new), tests/star/text/ (new), tests/apps/windows/, examples/stopwatch/, sbom/examples.json, docs/ui.adoc, docs/files.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/architecture-build.adoc, docs/search-config.tsv]
---

An app can ship a static TrueType (`.ttf`) or OpenType (`.otf`) font file in its `assets/` directory and draw `Ui.text` with it: a display face for a readout or a brand face for a heading. Today every text uses the system font (`Host.font` in `host/window/Views.swift`), `TextProps` has no family prop, `docs/ui.adoc` ("Looks") marks font families unstyleable, and `host/interfaces.json` links nothing from Core Text.

## Proposed API

```roc
## Which face in a packaged font file to match.
FontFace : [Regular, Bold, Italic, BoldItalic]

## One face from a font file shipped in `assets/`: a static `.ttf` or `.otf`
## path inside `assets/`, the declared family name, and which face to select.
PackagedFontProps := {
	asset : Str,
	family : Str,
	face : FontFace ?? Regular,
}

## Font source for `Ui.text`.
TextFont : [SystemFont, PackagedFont(PackagedFontProps)]

TextProps := {
	# … the fields `Ui.text` has today …
	font : TextFont ?? SystemFont,
}

## Encode a `PackagedFontProps` attribute for the host; rejects empty values,
## line breaks, NUL bytes, and path traversal (`..`).
encode_packaged_font : PackagedFontProps -> Try(Str, [EmptyAsset, EmptyFamily, InvalidFontFieldCharacter, PathTraversal])
decode_packaged_font : Str -> Try(PackagedFontProps, [MalformedFontAttr(Str), UnknownFontFace(Str)])
```

```roc
readout : Ui.TextProps
readout = {
	size: Fixed(60),
	align: Center,
	width: Fill,
	font: PackagedFont({ asset: "fonts/IBMPlexMono-Medium.ttf", family: "IBM Plex Mono" }),
}

Ui.text(cells.elapsed_ms.signal().map(clock), readout)
```

`PackagedFontProps` and `TextProps.font` match `roc-native-windows` (`docs/ui.adoc`, "Packaged fonts"; `platform/Ui.roc`), with one file per face. Two details differ:

- `asset` is a path relative to `assets/`, matching `Ui.asset_image` (`host/elements/Assets.swift`), because macOS has no compiled asset catalog.
- `size_scale_pct` is omitted because `TextProps.size` already sets point size.

With `PackagedFont`, `Ui.text` keeps its `style` and `size`, while `weight` and `design` apply only to `SystemFont`. Window-wide fonts (`AppearanceProps.font`) and list cell fonts remain separate work.

## Host work

`Ui.text` calls `encode_packaged_font` (crashing with `"Ui.text: ..."` on invalid characters, empty strings, or `..` traversal) and sends no `font` attribute for `SystemFont`, or `"${face_word}\n${asset}\n${family}"` (`regular`, `bold`, `italic`, `bold-italic`) for `PackagedFont`.

When `apply` sets `font` on a `ui-text` node on `@MainActor`:

1. `Assets.lookup(asset)` validates non-empty relative paths without `.`, `..`, NUL bytes, or symlinks escaping `assets/` (`host/elements/Assets.swift`). A missing or non-regular file, or an extension other than `.ttf` / `.otf` (case-insensitive), stops with `fatal` naming the asset.
2. The host checks a process-wide `@MainActor` cache keyed by resolved path. On first use of a path, it calls `CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)` so registration stays private to the process and clears automatically on exit. On failure, the host takes ownership of the `Unmanaged<CFError>?` out-parameter via `error?.takeRetainedValue()` (Core Foundation Create Rule, preventing leaks in unit tests and ASan checks) before reporting the file path and Core Text error description in `fatal`.
3. `CTFontManagerCreateFontDescriptorsFromURL(url as CFURL)` lists the font's `CTFontDescriptor` values. The host reads `kCTFontFamilyNameAttribute`, `kCTFontTraitsAttribute`, and `kCTFontSymbolicTrait` via CoreText (`CTFontDescriptorCopyAttribute`) rather than `NSFontDescriptor.AttributeName` (keeping extra AppKit overlay symbols out of `host/interfaces.json`), and selects the descriptor whose family name equals `family` and whose symbolic traits match `face` (`Regular`: neither bold nor italic; `Bold`: bold and not italic; `Italic`: italic and not bold; `BoldItalic`: both bold and italic). If none matches, `fatal` names the file and lists every `(family, traits)` descriptor found in the file.
4. The chosen descriptor is cached by `(resolvedPath, family, face)` across reloads, and `NSFont(descriptor: descriptor as NSFontDescriptor, size: size)` builds the font at `Host.font`'s computed point size (stopping with `fatal` if `NSFont(descriptor:size:)` returns `nil`). Missing glyphs fall back through AppKit's standard font fallback.

Packaging & `macos.json`: `cli/App.roc` (`macos.roc build`) already copies `assets/` into `.app/Contents/Resources/assets/` and `.macos/assets/`, and validates `macos.json` fields at build time without needing an `Info.plist` `ATSApplicationFontsPath` entry (which would miss bare `roc main.roc` and `macos.roc test` runs).

Catalog provenance (`host/interfaces.json`, `host/PROVENANCE.md`):

- Add framework library `CoreText` (`/System/Library/Frameworks/CoreText.framework/Versions/A/CoreText`) with Apple documentation evidence.
- Add `_CTFontManagerRegisterFontsForURL` (`https://developer.apple.com/documentation/coretext/ctfontmanagerregisterfontsforurl(_:_:_:)`), `_CTFontManagerCreateFontDescriptorsFromURL` (`https://developer.apple.com/documentation/coretext/ctfontmanagercreatefontdescriptorsfromurl(_:)`), `_CTFontDescriptorCopyAttribute`, `_kCTFontFamilyNameAttribute`, `_kCTFontTraitsAttribute`, and `_kCTFontSymbolicTrait` under `CoreText` with Apple documentation URLs. (If `CTFontManagerRegisterGraphicsFont` were ever used instead, it would require the same `CoreText` entry and Apple documentation evidence; no symbol is read from SDK `.tbd` files or headers.)
- Reading CoreText descriptor attributes directly avoids pulling AppKit `NSFontDescriptor.AttributeName` Swift overlay symbols into `host/interfaces.json` (only adding `_OBJC_CLASS_$_NSFontDescriptor` if flagged by the build audit).

## Modelling

Quint: none. The registration cache only grows on `@MainActor`, never deletes or unregisters, and has no off-thread or async transitions.

roc-star: `tests/star/text/` creates the `text` family (`correctness.roc` and `perf.roc`):

- `correctness.roc`: over generated `PackagedFontProps`, valid paths and families round-trip `decode_packaged_font(encode_packaged_font(props)) == Ok(props)` and the four `FontFace` cases yield four distinct words. Any `asset` or `family` containing `\n`, `\r`, `\0`, `""`, or `..` path segments returns `Err(...)` without crashing.
- `perf.roc`: `encode_packaged_font` and `decode_packaged_font` over 64 to 65,536 byte paths/families run with `max_growth: Linear`.

`host/tests/PackagedFontTests.swift` registers a checked-in font fixture, verifies face matching for `Regular`/`Bold`/`Italic`/`BoldItalic` via CoreText attributes, verifies the error list when `family` is wrong, verifies that a corrupt-file registration error releases the `Unmanaged<CFError>` via `.takeRetainedValue()` cleanly without leaks, and verifies that repeated lookups hit the cache without re-registering.

## Tests

Fonts load from files without a system service, so specs run them directly. `Host.dumpWindow()` adds `:font "IBM Plex Mono Medium"` (AppKit's resolved `font.fontName`) to `ui-text` nodes only when `PackagedFont` is used.

- Stopwatch (`examples/stopwatch`): existing specs gain `:font` in their text dumps, proving the monospace font loaded and measured consistently across Macs.
- `tests/apps/windows`: four failure specs expect `fatal` sentences for (1) missing asset file, (2) non-font file (corrupt/text `.ttf`), (3) family absent from the file, and (4) face absent from the file.
- `platform/UiWords.roc` and `platform/Ui.roc`: `##`-documented `expect`s for encoding, decoding, and negative validation cases.

## Documentation

- `docs/ui.adoc`, "Looks", new "Packaged fonts" subsection (reference): `PackagedFontProps`, `FontFace`, `TextProps.font`, one file per face, exact declared family name rule, four failure cases, and that `weight`/`design` apply only to `SystemFont`. Update the "unstyleable" list in "Looks" so only control fonts remain unstyleable. Add `PackagedFont`, `FontFace`, `PackagedFontProps` to `docs/search-config.tsv`.
- `docs/files.adoc`, "Ship assets and an icon with an app" (how-to): add "Use your own font", covering placing `.ttf`/`.otf` in `assets/`, finding the family name from errors, and bundling font licence files.
- `docs/specs.adoc`, "Dumps" (reference): `:font` attribute on dumped `text` nodes.
- `docs/architecture-services.adoc`, "Assets" (explanation): lazy process-scoped registration on `@MainActor`. `docs/architecture-build.adoc`, "Linker inputs: no Apple SDK files" (explanation): Core Text catalog entry and provenance.
- Release notes: "`Ui.text` can use a font file from `assets/` with `font: PackagedFont(…)`."

## Examples

Stopwatch (`examples/stopwatch`) draws its 60 pt readout and lap times in IBM Plex Mono Medium (`examples/stopwatch/assets/fonts/IBMPlexMono-Medium.ttf`) with its SIL Open Font License 1.1 text (`OFL.txt`) beside it and registered in `sbom/examples.json`. Comments explain why a clock readout uses a monospaced face and how to swap families. `examples/stopwatch/README.md` links to "Use your own font".

## Decisions

`weight` and `design` remain separate from `font` on `TextProps` for compatibility with `roc-native-windows`; when `PackagedFont` is selected, the file's own face wins and `weight`/`design` do not apply. Fonts register lazily by explicit `asset` path rather than bulk-scanning `assets/fonts/` at launch, so only used fonts load and errors name the exact file and family at the call site. On `CTFontManagerRegisterFontsForURL` failure, the host calls `.takeRetainedValue()` on the `Unmanaged<CFError>?` out-parameter (following the Core Foundation Create Rule so unit tests never leak `CFError` objects), and reads `kCTFontFamilyNameAttribute` and trait attributes directly via CoreText instead of `NSFontDescriptor.AttributeName` to keep extra AppKit overlay symbols out of `host/interfaces.json`.

## Acceptance Criteria

- [ ] `platform/Ui.roc` and `platform/UiWords.roc` define `FontFace`, `PackagedFontProps`, `TextFont`, `TextProps.font`, `encode_packaged_font`, and `decode_packaged_font` with `##`-documented happy and negative `expect`s.
- [ ] `host/` validates paths via `Assets.lookup`, verifies `.ttf`/`.otf` extensions, registers fonts once per process via `CTFontManagerRegisterFontsForURL(..., .process, ...)` (calling `.takeRetainedValue()` on the `Unmanaged<CFError>?` out-parameter on error), matches descriptors via `CTFontManagerCreateFontDescriptorsFromURL` and CoreText `kCTFontFamilyNameAttribute`/symbolic traits (not `NSFontDescriptor.AttributeName`), caches descriptors across reloads, and produces actionable `fatal` messages for all four failure modes.
- [ ] `host/interfaces.json` and `host/PROVENANCE.md` add `CoreText` and its CoreText descriptor/attribute symbols from public Apple documentation without reading Apple SDK `.tbd`s or headers and without unnecessary AppKit `NSFontDescriptor.AttributeName` overlay symbols.
- [ ] `host/tests/PackagedFontTests.swift` passes under plain, ASan, and TSan builds; `tests/star/text/{correctness,perf}.roc` (`Linear`), `examples/stopwatch` specs, `tests/apps/windows` error specs, and `sbom/examples.json` updates pass.
- [ ] `docs/ui.adoc`, `docs/files.adoc`, `docs/specs.adoc`, `docs/architecture-services.adoc`, `docs/architecture-build.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.

## References

- `roc-native-windows`: `docs/ui.adoc` ("Packaged fonts"), `platform/Ui.roc`, `host/src/typeface.rs`.
- `CTFontManagerRegisterFontsForURL`: https://developer.apple.com/documentation/coretext/ctfontmanagerregisterfontsforurl(_:_:_:)
- `CTFontManagerScope.process`: https://developer.apple.com/documentation/coretext/ctfontmanagerscope/process
- `CTFontManagerCreateFontDescriptorsFromURL`: https://developer.apple.com/documentation/coretext/ctfontmanagercreatefontdescriptorsfromurl(_:)
- `CTFontDescriptorCopyAttribute` & `kCTFontFamilyNameAttribute`: https://developer.apple.com/documentation/coretext/ctfontdescriptorcopyattribute(_:_:)
- `NSFontDescriptor`: https://developer.apple.com/documentation/appkit/nsfontdescriptor
- `NSFont.init(descriptor:size:)`: https://developer.apple.com/documentation/appkit/nsfont/init(descriptor:size:)
- `ATSApplicationFontsPath`: https://developer.apple.com/documentation/bundleresources/information-property-list/atsapplicationfontspath
