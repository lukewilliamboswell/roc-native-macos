---
title: Give Ui.image a description and stop reading symbol names to VoiceOver
area: accessibility
kind: feature
size: S
depends_on: [Read the accessibility tree in a spec with expect-accessible]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Views.swift, host/Dump.swift, docs/ui.adoc, docs/architecture-views.adoc, docs/conventions.adoc, docs/accessibility.adoc, tests/apps/builders, examples/contacts, examples/todos, examples/starter, cli/Bundle.roc, tests/apps/assets]
---

This fixes a defect in today's builders. An author can say what a symbol means, or say it is decoration, and VoiceOver reads the first and skips the second. Today the host hands AppKit the symbol's own name as its accessibility description: `NSImage(systemSymbolName: $0, accessibilityDescription: $0)` for `Ui.image` (`host/Views.swift:390`) and the same for a button's icon (`host/Views.swift:464`). So the search field's icon in `examples/contacts` is described as `magnifyingglass` and a contact's picture as `person.crop.circle.fill` (`examples/contacts/src/main.roc:40`, `67`), and `ImageProps` has no field to change that (`platform/Ui.roc:621-628`). The defect is read from code; what VoiceOver speaks for it is checked in "Audit every builder with VoiceOver and the keyboard, and record a baseline".

## Proposed API

```roc
## What a graphic is to VoiceOver: left out, or read by this text.
Description : [Decorative, Described(Str)]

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

`AssetImageProps.label : Str ?? ""` (`platform/Ui.roc:659`) becomes a required `description`, so the two image builders use one type, an empty string stops meaning "decorative", and an author decides for every picture. That is a breaking change with a line in the release notes.

Windows has `GraphicDescription(ctx) := [Described({ label, details }), Decorative]` (`roc-native-windows/platform/Ui.roc:2332-2338`). I kept the two tags and dropped the record: `image_s` and `asset_image_s` already take the whole props as a signal, so the text can follow state without a signal inside it, and `details` belongs to charts ("Describe a drawing surface and its regions to VoiceOver").

A button's icon gets no description. Its title names the button, shown or hidden.

## Host work

- `ui-image` reads a `label` attribute, as `ui-asset-image` does (`host/Assets.swift:137-140`): the text becomes the image view's accessibility label and makes it an element, and an empty one takes it out of the tree. The wire keeps one attribute, `label`, empty for `Decorative`; the tag exists only in Roc.
- Both `NSImage(systemSymbolName:accessibilityDescription:)` calls pass `nil` for the description.
- `NSImageView` is a control, so its cell may be the element AppKit reports. The fix sets the label and the element flag where `expect-accessible` shows they take effect, on the view or on its cell.
- `host/Dump.swift:92` prints `:label` for a described symbol, as line 95 does for an asset image.

All of it runs on the main thread in `applyAttr`. No new catalog symbols.

## Modelling

Quint: none. The description is an attribute set on one view when it changes; the host keeps no state for it and nothing interleaves.

roc-star: no suite. The Roc is one tag mapped to one attribute, `Decorative` to an empty `label` and `Described(text)` to the text. An `expect` beside `border_word`'s (`platform/Ui.roc:1601`) covers both tags, and generated inputs would reach nothing more.

## Tests

A spec reads the real tree AppKit builds for the driven window; nothing is simulated.

- `tests/apps/assets`, the fixture made of `about`, holds the image cases: an asset image described, one marked `Decorative`, and a description that changes with a signal. Its spec expects `(expect-accessible … :role image :label "The chosen image")` for the first and a recorded `expect-accessibility` tree without the second.
- `tests/apps/builders` gets one described symbol and one decorative one, with the same two expectations.
- A spec in To-Do (`examples/todos`) expects the row's Remove button to have the label "Remove" and no child or description named `trash` (`examples/todos/src/main.roc:172`).
- `host/Dump.swift:92` prints `:label` for a described symbol, so the recorded dumps that include one are re-recorded and their diffs reviewed.

## Documentation

- `docs/ui.adoc`, reference: the `ImageProps` and `AssetImageProps` rows of the props table (line 130), and the new `Description` type under "Looks".
- `docs/architecture-views.adoc`, explanation: the `label` attribute (`docs/architecture.adoc:194` today), now on `ui-image` too and empty for decoration.
- `docs/accessibility.adoc`, how-to: "Name every control" gains a step for graphics, with the test an author applies: if the picture were removed, would a reader lose anything.
- `docs/conventions.adoc`, reference: the graphics half of rule 1 in "What a builder must meet".
- An author is told that a symbol is decoration unless described, that an asset image must say which it is, and that a button's icon is never described because the title names the button.
- Release notes: "`Ui.asset_image`'s `label` is now a required `description`, `Described(text)` or `Decorative`. `Ui.image` takes the same field, and VoiceOver no longer reads a symbol's name."

## Examples

Two apps show this, and no new one is needed.

- Contacts (`examples/contacts`): the magnifying glass beside the search field and the picture above a contact's name are decoration, and VoiceOver stops being given `magnifyingglass` and `person.crop.circle.fill` for them (`examples/contacts/src/main.roc:40`, `67`). The symbols on a contact's lines, `envelope` and `mappin.and.ellipse` (`:70-71`), are described as "Email" and "City", since the text beside each does not say what it is. The comment on `line` says why one symbol is described and the other two are left alone, which is the judgement a reader copies.
- Music (`examples/starter`): its icon in the header is `Decorative`, since the title beside it names the app (`examples/starter/src/Player.roc:105`). Music is what `macos.roc init` writes, so `cli/Bundle.roc` is regenerated.

The asset-image cases that need a contrived screen are in the fixture `tests/apps/assets`.

## Open questions

- Should `description` be required on `asset_image`, as the sketch has it and as it is on Windows (`roc-native-windows/platform/Ui.roc:2364`)? I recommend yes for `asset_image`, whose pictures usually carry content, and the `Decorative` default for symbols, which are mostly decoration. The cost is one field at each `asset_image` call site.

## References

- `roc-native-windows/platform/Ui.roc` (`GraphicDescription`), `roc-native-windows/docs/accessibility.adoc` ("Labels, graphics, and announcements").
- https://developer.apple.com/documentation/appkit/nsimage/init(systemsymbolname:accessibilitydescription:)
- https://developer.apple.com/documentation/appkit/nsaccessibilityprotocol/setaccessibilitylabel(_:)
