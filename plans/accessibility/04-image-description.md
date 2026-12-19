---
title: Give Ui.image a description and stop reading symbol names to VoiceOver
area: accessibility
kind: feature
size: S
depends_on: [Read the accessibility tree in a spec with expect-accessible]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/window/Views.swift, host/elements/Assets.swift, host/driver/Dump.swift, docs/ui.adoc, docs/architecture-views.adoc, docs/architecture-services.adoc, docs/conventions.adoc, docs/accessibility.adoc, docs/search-config.tsv, tests/apps/builders, examples/contacts, examples/todos, examples/starter, cli/Bundle.roc, tests/apps/assets]
---

This fixes a defect in today's builders. An author can say what a symbol means, or say it is decoration, and VoiceOver reads the first and skips the second. Today the host hands AppKit the symbol's own name as its accessibility description: `NSImage(systemSymbolName: $0, accessibilityDescription: $0)` for `Ui.image` and the same for a button's icon (`host/window/Views.swift`). So the search field's icon in `examples/contacts` is described as `magnifyingglass` and a contact's picture as `person.crop.circle.fill` (`examples/contacts/src/main.roc`), and `ImageProps` has no field to change that (`platform/Ui.roc`). The defect is read from code; what VoiceOver speaks for it is checked in the VoiceOver audit.

## Proposed API

```roc
## What a graphic is to VoiceOver: left out, or read by this text.
Description : [Decorative, Described(Str)]

image_description_word : Description -> Str
image_description_word = |desc|
	match desc {
		Decorative => ""
		Described(text) => text
	}

ImageProps := {
	description : Description ?? Decorative,
	color : Color ?? Label,
	style : TextStyle ?? Body,
	scale : SymbolScale ?? Medium,
	width : Length ?? Auto,
	height : Length ?? Auto,
	squeeze : Squeeze ?? Standard,
}

AssetImageProps := {
	description : Description,
	scaling : ImageScaling ?? Fit,
	width : Length ?? Auto,
	height : Length ?? Auto,
	squeeze : Squeeze ?? Standard,
}

# Decoration beside a field that has its own label:
Ui.image("magnifyingglass", { color: SecondaryLabel })

# A symbol that carries meaning alone:
Ui.image("checkmark.circle.fill", { description: Described("Done"), color: Green })
```

`AssetImageProps.label : Str ?? ""` (`platform/Ui.roc`) becomes a required `description : Description`, so the two image builders use one type, an empty string stops meaning "decorative", and an author decides for every picture. That is a breaking change with a line in the release notes.

Windows has `GraphicDescription(ctx) := [Described({ label, details }), Decorative]` (`roc-native-windows/platform/Ui.roc:2332-2338`). Here `Description` drops the record: `image_s` and `asset_image_s` already take the whole props as a signal, so the text can follow state without a signal inside it, and `details` belongs to drawing surfaces (`accessibility/13`).

A button's icon gets no description. Its title names the button, shown or hidden. When a dynamic `Described(text)` evaluates to an empty string (`""`), the host emits an empty `label` and leaves the image out of the accessibility tree rather than exposing a nameless `"image"` element; `expect-accessible` catches unintended empty descriptions on informative images.

## Host work

- `ui-image` reads a `label` attribute (listed in `paintOnly`, so changing a description skips layout), as `ui-asset-image` (`Picture` in `host/elements/Assets.swift`) does: non-empty text sets the accessibility label and marks it an accessibility element (`setAccessibilityElement(true)`), and an empty one clears the label and takes it out of the tree (`setAccessibilityElement(false)`). The wire keeps one attribute, `label`, empty for `Decorative`; the tag exists only in Roc.
- Both `NSImage(systemSymbolName:accessibilityDescription:)` calls (on `ui-image` and on `ui-button` / `ui-file-button` icons) pass `nil` for the description so AppKit never speaks SF Symbol names like `trash` or `magnifyingglass`.
- `NSImageView` is an `NSControl` whose `cell` may be the element AppKit reports. `applyAttr` applies `setAccessibilityLabel(_:)` and `setAccessibilityElement(_:)` to the `NSImageView` and its `cell` (if present), and re-applies `n.attrs["label"]` whenever `symbol` changes so replacing the `NSImage` never resets accessibility state. (Once `ElementKind` lands, this moves into `host/elements/ImageKind.swift`.)
- `host/driver/Dump.swift` prints `:label` for a described symbol (omitted for `Decorative`), matching `Picture`.

All of it runs on `@MainActor` in `applyAttr`. No new catalog symbols.

## Modelling

Quint: none. The description is an attribute set on one view when it changes; the host keeps no state for it and nothing interleaves.

roc-star: no suite. `image_description_word` is a two-branch pure mapper covered by `##`-documented `expect`s beside `border_word`'s in `platform/Ui.roc` (checking `Decorative`, `Described("Done")`, and `Described("")`).

## Tests

A spec reads the real tree AppKit builds for the driven window; nothing is simulated.

- `tests/apps/assets` (the fixture made from `about`) holds the image cases: a described asset image, one marked `Decorative`, and a description that changes with a signal (including toggling between `Described` and `Decorative`). Its spec expects `(expect-accessible … :role image :label "The chosen image")` for the first and a recorded `expect-accessibility` tree without the second.
- `tests/apps/builders` gets one described symbol and one decorative one, verifying both `expect-accessible` and omission from `expect-accessibility`, plus dynamic `symbol` updates preserving the description.
- A spec in To-Do (`examples/todos`) expects the row's Remove button to have the label `"Remove"` and no child or description named `trash`.
- `host/driver/Dump.swift` prints `:label` for a described symbol, so recorded dumps that include one are re-recorded with `blueprint run examples -- --update` and their diffs reviewed.

## Documentation

- `docs/ui.adoc` (reference): update `ImageProps` and `AssetImageProps` rows in the Props table, and add `Description` under "Looks"; add `Description` to `docs/search-config.tsv`.
- `docs/architecture-views.adoc` (explanation, "Looks"): document the `label` attribute on `ui-image` (empty for decoration); `docs/architecture-services.adoc` ("Assets") notes `Picture` uses the same `label` rule.
- `docs/accessibility.adoc` (how-to): `[#name-every-control]` gains a step for graphics with the test an author applies: if the picture were removed, would a reader lose anything.
- `docs/conventions.adoc` (reference): the graphics half of rule 1 in "What a builder must meet".
- Release notes: "`Ui.asset_image`'s `label` is now a required `description`, `Described(text)` or `Decorative`. `Ui.image` takes the same field, and VoiceOver no longer reads a symbol's name."

## Examples

Two apps show this, and no new one is needed.

- Contacts (`examples/contacts`): the magnifying glass beside the search field and the picture above a contact's name are `Decorative`, and VoiceOver stops being given `magnifyingglass` and `person.crop.circle.fill` for them. The symbols on a contact's lines (`envelope` and `mappin.and.ellipse`) are described as `"Email"` and `"City"`, since the text beside each does not say what it is. The comment on `line` says why one symbol is described and the other two are left alone.
- Music (`examples/starter`): its icon in the header is `Decorative`, since the title beside it names the app (`examples/starter/src/Player.roc`). Music is what `macos.roc init` writes, so `cli/Bundle.roc` is regenerated with `blueprint run check -- tool --update`.

The asset-image cases that need a contrived screen live in `tests/apps/assets`.

## Decisions

- **Require `description` on `AssetImageProps` and default `ImageProps.description` to `Decorative`**: Asset images usually carry content (`logo.png`, user photos) so the compiler forces an explicit choice, whereas SF Symbols are mostly icons beside text or button titles so `Decorative` avoids boilerplate.

## Acceptance Criteria

- [ ] `platform/Ui.roc` defines `Description : [Decorative, Described(Str)]`, makes `description : Description` required on `AssetImageProps`, defaults `ImageProps.description` to `Decorative`, and passes `expect` tests for `image_description_word`.
- [ ] `host/window/Views.swift` and `host/elements/Assets.swift` pass `accessibilityDescription: nil` for SF Symbols (on images and buttons), apply `label` on `NSImageView` and its `cell` (re-applied on `symbol` changes), omit `Decorative` images from the accessibility tree, and print `:label` in `host/driver/Dump.swift`.
- [ ] `tests/apps/assets`, `tests/apps/builders`, and `examples/todos` specs pass with `expect-accessible` and `expect-accessibility` verifying described, decorative, and dynamic image labels and `Remove` button silence on `"trash"`.
- [ ] `examples/contacts` and `examples/starter` are updated, `cli/Bundle.roc` is regenerated (`blueprint run check -- tool --update`), all affected dumps are re-recorded, and `docs/{ui,architecture-views,architecture-services,accessibility,conventions}.adoc` + `docs/search-config.tsv` are updated.
- [ ] `blueprint run check` passes.

## References

- `roc-native-windows/platform/Ui.roc` (`GraphicDescription`), `roc-native-windows/docs/accessibility.adoc` ("Labels, graphics, and announcements").
- https://developer.apple.com/documentation/appkit/nsimage/init(systemsymbolname:accessibilitydescription:)
- https://developer.apple.com/documentation/appkit/nsaccessibilityprotocol/setaccessibilitylabel(_:)
