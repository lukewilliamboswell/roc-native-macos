---
title: Use packaged fonts in text
area: windows
kind: feature
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Views.swift, host/Assets.swift, host/Dump.swift, host/interfaces.json, host/PROVENANCE.md, tests/star/text, tests/apps/windows, examples/stopwatch, sbom/examples.json, docs/ui.adoc, docs/files.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/architecture-build.adoc]
---

An app can ship a font file in its `assets/` and draw text in it: a display face for a readout, a brand face for a heading. Today every text is drawn in the system font. `Host.font` builds an `NSFont` from the text style, size, weight and one of three system designs (`host/Views.swift:586-611`), `TextProps` has no way to name another face (`platform/Ui.roc:383-394`), and `docs/ui.adoc:469-474` lists font families among the things an app cannot style. The host links nothing from Core Text, which is absent from `host/interfaces.json`.

## Proposed API

```roc
## One face from a font file the app ships: a static TrueType (.ttf) or
## OpenType (.otf) file inside `assets/`, the family name the file
## declares, and which of the family's faces the file holds.
PackagedFontProps := {
	asset : Str,
	family : Str,
	face : [Regular, Bold, Italic, BoldItalic] ?? Regular,
}

TextProps := {
	# … the fields `Ui.text` has today …
	font : [SystemFont, PackagedFont(PackagedFontProps)] ?? SystemFont,
}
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

The prop, its two tags and the record's three fields are those of roc-native-windows (`docs/ui.adoc`, "Packaged fonts"; `platform/Ui.roc:713-718`), with one file for each face as there. Two things differ:

- `asset` is a path inside `assets/`, the way `Ui.asset_image` names a file (`host/Assets.swift:39-55`). Windows names an entry of its asset catalog with `Ui.asset("response-font")`, and this platform has no such catalog.
- `size_scale_pct` is not ported: `TextProps.size` already sets a text's point size.

With a packaged font, the text keeps its `style` and `size`, and `weight` and `design` do not apply, because a static file is one face. See the open question.

Windows also sets a face for a whole window (`WindowFontProps` on `AppearanceProps`) and for the cells of a list. Neither is in this issue: AppKit's controls are drawn in the system font, and cell fonts belong with the list work.

## Host work

`Ui.text` sends a `font` attribute: absent for `SystemFont`, otherwise the face word (`regular`, `bold`, `italic`, `bold-italic`), the asset path and the family, separated by newlines, which neither a path nor a family name holds.

The first text that names a file registers it, on the main thread inside `apply`:

1. The path is resolved as any asset is (`host/Assets.swift:39-55`). A missing file is a fatal error naming it, as a missing image is (`host/Assets.swift:44`).
2. `CTFontManagerRegisterFontsForURL` registers the file for this process only (the `.process` scope), so nothing is installed on the person's Mac and the font is gone when the app ends.
3. `CTFontManagerCreateFontDescriptorsFromURL` lists the faces the file holds. The host picks the one whose family is `family` and whose bold and italic traits match `face`. When none matches, the fatal error names the file and lists the families and faces it does hold, so a wrong family name is fixed in one step.

The host keeps the chosen descriptor for each (file, family, face) and builds each text's font from it at the point size `Host.font` already computes, with `NSFont(descriptor:size:)`. A file is registered once however many texts use it, and stays registered across a reload. A file that fails to register, because it is not a font, is a fatal error with Core Text's message.

Glyphs the face lacks are drawn from the system's fallback fonts, which AppKit does for any font.

No `Info.plist` key is needed, and `macos.roc build` does not change: it already copies `assets/` into the bundle (`docs/apps.adoc:390-443`). The `ATSApplicationFontsPath` key registers a bundle's fonts at launch, but only inside a `.app`, and an app also runs as a bare program under `macos.roc test` and `roc main.roc`. Registering at first use works in both.

Core Text is a library new to `host/interfaces.json`: `CTFontManagerRegisterFontsForURL` and `CTFontManagerCreateFontDescriptorsFromURL` join in a reviewed edit that names the library's install name and the evidence for it, with a line in `host/PROVENANCE.md`. `NSFontDescriptor` is likely to join the AppKit entry; the build's audit names the exact symbols.

This needs nothing from the host's structure. The registration table belongs to the process, since Core Text's registration does.

## Modelling

Quint. This issue adds no state machine: the registration table only grows, every access is on the main thread, and nothing is cancelled or unregistered.

roc-star. This issue adds the `text` family, `tests/star/text/correctness.roc` and `tests/star/text/perf.roc`, for the `font` word. Over generated `PackagedFontProps`, the word decodes back to the same asset, family and face, including a family with spaces and an asset in nested directories, and the four faces have four distinct words. A second property covers what the encoding assumes: a path or family that holds a newline cannot be sent, so `Ui` crashes on it naming the field, and the check that decides this is a pure function the suite calls over generated strings. The performance suite measures the word over family names and paths of 64 to 65,536 bytes with `max_growth: Linear`.

A host test (see "Unit-test the Swift host in the check gate") registers a font fixture and checks the face it picks for each `face`, the list in the error for a wrong family, and that a second use registers nothing.

## Tests

Fonts load from files and need no system service, so specs run them for real. A dump's text node gains `:font "IBM Plex Mono Medium"`, the name of the font AppKit resolved, only when the text names a packaged font, so a spec proves the face was found and used.

Stopwatch (`examples/stopwatch`) has its existing specs with the new field in their dumps. The spec fixture app `tests/apps/windows`, which this issue adds if no earlier one has, covers the failures, each as a spec that expects the fatal sentence: a missing file, a file that is not a font, a family the file does not hold, and a face the file does not hold.

Text measurement differs between faces, so the widths in a dump that uses a packaged font come from that font; the fixture's font is checked in, and the widths are the same on every Mac.

## Documentation

- `docs/ui.adoc`, "Looks", a new "Packaged fonts" subsection (reference): the prop, one file for each face, that the family is the name the file declares and can differ from the file's name, the four failures and their sentences, and that `weight` and `design` apply to the system font only. The sentence at `docs/ui.adoc:469-474` that lists font families as not styleable changes to say what remains so: the fonts of controls.
- `docs/files.adoc`, "Ship assets and an icon with an app" (how-to): a new part, "Use your own font", that walks through adding a font file, naming its family and reading the fatal error when the family is wrong, and says the author must check that the font's licence permits redistribution and keep the licence text beside the file.
- `docs/specs.adoc`, "Dumps" (reference): `:font`.
- `docs/architecture-services.adoc`, "Assets" (explanation): registration at first use and its process scope. `docs/architecture-build.adoc`, "Linker inputs: no Apple SDK files" (explanation): Core Text in the catalog.
- Release notes: "`Ui.text` can use a font file from `assets/` with `font: PackagedFont(…)`."

## Examples

Stopwatch (`examples/stopwatch`) takes this as a leaf change. Its 60 point readout is drawn in IBM Plex Mono Medium, a monospaced face under the SIL Open Font License, so the digits keep their places as they change and the app has a look of its own. The font file and its licence text go in `examples/stopwatch/assets/fonts/`, and `sbom/examples.json` gains the font.

The new code is one text style record shared by the readout and the lap times. Its comments say why the face must be monospaced for a clock, and what to change to use another family. Stopwatch's `README.md` links to "Use your own font".

## Open questions

- `weight` and `design` beside a packaged font. Keeping the Windows shape means a text can say `weight: Bold` and name a regular file. I recommend that the file's face wins and the manual says so, which keeps one props record for both platforms' authors. The stricter choice is to fold the font into `design` as a fourth case, which makes the combination impossible to write and departs from Windows.
- Registering every file under `assets/fonts/` at launch would let a text name a family alone. I recommend the explicit path: the host then reads only the files an app uses, and the error can name the file.

## References

- roc-native-windows: `docs/ui.adoc` ("Packaged fonts"), `platform/Ui.roc:713-718`, `host/src/typeface.rs`.
- https://developer.apple.com/documentation/coretext/ctfontmanagerregisterfontsforurl(_:_:_:)
- https://developer.apple.com/documentation/coretext/ctfontmanagerscope/process
- https://developer.apple.com/documentation/coretext/ctfontmanagercreatefontdescriptorsfromurl(_:)
- https://developer.apple.com/documentation/appkit/nsfontdescriptor
- https://developer.apple.com/documentation/appkit/nsfont/init(descriptor:size:)
- https://developer.apple.com/documentation/bundleresources/information-property-list/atsapplicationfontspath
