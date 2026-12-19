---
title: Add Ui.token_field to edit a list of tokens in an NSTokenField
area: controls
kind: feature
size: L
depends_on: ["Report and set a text field's selection, and never write over marked text", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate", "Check pure Roc with roc-star correctness and performance suites", "Polish contacts into an address book"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, host/elements/TokenField.swift (new), host/window/Views.swift, host/app/Host.swift, host/driver/Dump.swift, host/driver/Spec.swift, host/interfaces.json, models/token_field.qnt (new), host/tests/TokenFieldModelTests.swift (new), tests/star/controls/, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/controls.adoc, docs/architecture-views.adoc, docs/conventions.adoc, docs/specs.adoc, docs/search-config.tsv, examples/contacts, tests/apps/builders]
---

An author can let a user build a list of short texts in one field, the way Mail takes recipients. Each text becomes a token the user can select, delete, cut, paste, and reorder by dragging, and the app can offer completions as the user types. Today `platform/Ui.roc` has no token field (`platform/Ui.roc:29-53`), `makeView` has no case (`host/window/Views.swift:195-293`), and `NSTokenField` is not in `host/interfaces.json`.

## Proposed API

```roc
## Completions for the token a user is typing.
TokenCompletions(ctx) := {
	## The completions to list, best first.
	matches : Signal(ctx, List(Str)),
	## Receives the text of the token being typed, on every edit to it.
	on_typing : Handler(ctx),
}

TokenFieldProps(ctx) := {
	label : Signal(ctx, Str),
	## Receives the list the user asks for whenever they add, remove,
	## move, cut, or paste a token.
	on_change : HandlerOf(ctx, List(Str)),
	completions : [NoCompletions, Completing(TokenCompletions(ctx))] ?? NoCompletions,
	placeholder : Str ?? "",
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	size : ControlSize ?? Regular,
	width : Length ?? FillAtLeast(220),
	squeeze : Squeeze ?? Standard,
}

## A field showing `tokens`, each drawn as a token. It shows exactly the
## list the app holds: `on_change` receives what the user asks for, and
## the app writes back what it accepts.
token_field : Signal(ctx, List(Str)), TokenFieldProps(ctx) -> Elem(ctx)
```

Pure wire helpers live in `platform/UiWords.roc`:

```roc
token_lines : List(Str) -> Str
parse_token_lines : Str -> List(Str)
```

```roc
Ui.token_field(
	cells.tags.signal(),
	{
		label: "Tags",
		on_change: Engine.handle(|asked| [cells.tags.set(Tags.accepted(asked))]),
		completions: Completing({
			matches: cells.tag_matches.signal(),
			on_typing: Engine.handle_by(cells.known_tags.signal(), |known, typed| [cells.tag_matches.set(Tags.matching(known, typed))]),
		}),
	},
)
```

`UiWords.token_lines` sanitizes each token by replacing `\n` and `\r` with spaces, trimming leading/trailing whitespace, and dropping empty strings; `parse_token_lines` splits `"change"` payloads on `\n`, trimming and dropping empty entries. Validation (lowercasing, deduplication, length caps) lives in the app's `on_change`.

Windows implements `Forms.tag_picker` in pure Roc (`roc-native-windows/platform/FormsChoice.roc:62-73`, `135-156`, `881-887`). Here `token_field` wraps `NSTokenField` directly with `Str` tokens so pasteboard cut/copy/paste/drag preserves token identity cleanly.

## Host work

All host work runs `@MainActor` on the main thread (`host/elements/TokenField.swift`, `host/window/Views.swift`, `host/app/Host.swift`, `host/driver/`).

`ui-token-field` is an `NSTokenField` (`host/elements/TokenField.swift`) with the host (or kind) as its `NSTokenFieldDelegate` (which extends `NSTextFieldDelegate`). Guard all `NSTextField` switches in `Views.swift`, `Dump.swift`, and `Spec.swift` by `n.name == "ui-token-field"`.

- Attributes and events: `tokens` and `completions` (`Host.choices`), `label` (`paintOnly` -> `setAccessibilityLabel`), `placeholder`, `enabled`, `size`. Events: `change` (newline-joined asked list) and `typing` (current untokenized substring).
- Represented objects and delimiters: `TokenText` (an `NSObject` subclass holding `let text: String`) distinguishes committed tokens from untokenized typing (`String`) inside `objectValue`. Leave `tokenizingCharacterSet` at AppKit's default (`,`). `tokenField(_:representedObjectForEditing:)` trims whitespace and returns `nil` for empty/whitespace-only text (preventing empty tokens) or `TokenText(trimmed)`. `displayStringForRepresentedObject` and `editingStringForRepresentedObject` return `token.text`. Implement `tokenField(_:writeRepresentedObjects:to:)` (writing comma-joined strings to `.string`) and `tokenField(_:readFrom:)` (splitting `.string` on `,`, trimming, and dropping empty items) so drag, cut, copy, and paste work reliably across fields and apps.
- Adds (`tokenField(_:shouldAdd:at:)`): extracts `[String]` from `TokenText` items, splices the new tokens at clamped `index`, and dispatches `change` synchronously (`Host.send` finishes the turn before `shouldAdd` returns). While `inDelegateCall` is true, `applyAttr("tokens", ...)` records the updated list without mutating `objectValue`. After `send` returns:
  - If the node was removed during the turn (`!n.isAlive`), return `[]` immediately and skip any write.
  - If the engine's updated token list equals `oldTokens` with an accepted prefix/sublist inserted at `index`, return those `TokenText` objects so AppKit completes the insertion cleanly.
  - Otherwise (duplicates dropped, case normalized, sorted, or truncated), return `[]` and schedule/run a whole-list `objectValue` reconcile right after `shouldAdd` returns.
- Removals, cuts, and moves: on `controlTextDidChange` and `controlTextDidEndEditing`, compare committed `TokenText` strings (`committed.map(\.text)`) against the engine's token list (`!=`). If different, dispatch `change`; if the engine refuses or rewrites after the turn, reconcile `objectValue` immediately (even if untokenized text exists, preventing stale deleted tokens from lingering).
- Focus, selection, and marked text: when writing `objectValue` to a focused field (non-driven runs only, never calling `makeFirstResponder` when `driven` is true), defer the write (`waiting = true`) if the editor holds untokenized text or `editor.hasMarkedText() == true` (except for refused removals/moves). After replacing `objectValue` on a focused non-driven field, restore first responder and place the insertion point at the end (`selectedRange = NSRange(location: editor.string.utf16.count, length: 0)`).
- Completions (`tokenField(_:completionsForSubstring:indexOfToken:indexOfSelectedItem:)`): dispatch `typing` synchronously with the substring, set `*selectedIndex = -1` (so typing `,` keeps the user's text instead of auto-picking the first suggestion), and return `completions` (or `[]` if the node was removed during the turn).
- Return key: in `control(_:textView:doCommandBy:)`, return `false` for `insertNewline(_:)` on `ui-token-field` when the editor holds untokenized text so Return commits the token; submit the enclosing `ui-form` only when Return is pressed with no untokenized text.

Catalog (`host/interfaces.json`): add `_OBJC_CLASS_$_NSTokenField` (and `_NSPasteboardTypeString` if referenced by `writeRepresentedObjects`/`readFrom`) in AppKit (`/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit`) with Apple developer documentation as evidence.

## Modelling

Quint: `models/token_field.qnt` (`module token_field_rules` with `const` bounds imported by `module token_field`, `step = any { nondet ... }` without `lastAction`, and `allInvariants`) models one token field across user edits, AppKit delegates, and engine turns (replay only: `@MainActor`).

- State: `engineTokens`, `committedTokens`, `hasUntokenizedText`, `hasMarkedText`, `waiting`, `inDelegate`, `alive`, `eventsSent`.
- Actions: `applyTokens`, `reconcile`, `shouldAdd(tokens, index)`, `engineAccepts`, `engineRefuses`, `engineRewrites`, `controlTextDidChange(committed)`, `completionsForSubstring(typed)`, `controlTextDidEndEditing`, `engineWrites`, `removeNode`.
- Invariants: `invSettledShowsEngine`, `invNothingEntersUnasked`, `invOneChangePerUserChange`, `invNoWriteInsideDelegate`, `invTypedTextKept`.
- Witness runs: `addAcceptedTest`, `addRefusedTest`, `addRewrittenTest`, `duplicateDroppedTest`, `pasteThreeTest`, `removeAcceptedTest`, `removeRefusedIsWrittenBackTest`, `moveTest`, `appSortsOnAddTest`, `engineWriteWaitsForTypingTest`, `removedWhileTypingTest`, `removedInsideDelegateTest`.

`host/tests/TokenFieldModelTests.swift` builds a real `NSTokenField` in an off-screen window, verifies AppKit's `objectValue` semantics (plain `String` beside `TokenText` while typing, `controlTextDidChange` on delete/cut/drop, `makeFirstResponder` recovery after `objectValue = ...`, Return/Tab/paste reaching `shouldAdd`, and pasteboard `writeRepresentedObjects`/`readFrom` round-trip), replays generated Quint traces and all 12 witnesses, and runs a seeded walk under plain, ASan, and TSan `host-tests`.

roc-star: `tests/star/controls/correctness.roc` adds target `token-lists` (generating strings with commas, spaces, `\n`, `\r`, and whitespace-only entries; asserting `parse_token_lines(token_lines(xs))` has no line breaks, no leading/trailing spaces, drops whitespace-only items, and leaves clean lists unchanged). `tests/star/controls/perf.roc` adds workload `token lines` over 16 to 4096 12-byte tokens (`max_growth: Linear`).

## Tests

Spec grammar, in `cli/Spec.roc` (copied byte-identically to `scripts/src/Spec.roc`):

- `(token-field "Tags")` locates by `label` (plus `(token-field)` and `(token-field K)`).
- `(add-token LOC "text")`, `(remove-token LOC "text")`, `(move-token LOC "text" INDEX)` (`INDEX >= 0` validated in `Spec.roc`), `(type LOC "wo")` (triggers completions), `(choose LOC "work")` (picks a completion), `(expect-tokens LOC "family" "work")`, and `(expect-completions LOC "work" "workshop")`.
- Dumps (`host/driver/Dump.swift`) print `(token-field "Tags" :tokens ("family" "work"))` (with `:enabled #f` when disabled).
- `fill` on a token field fails naming `add-token`; `submit` and `expect-disabled` (`Host.controls`) accept it.
- Specs: Contacts adds `"climbing"`, adds `" Work "` -> `"work"`, adds duplicate `"work"` (dropped), types `"cl"` and asserts completions, removes and reorders tags. `tests/apps/builders` covers a field that refuses removals and a field that sorts tokens on add.
- Release walkthrough (`docs/releasing.adoc`, "Checks by hand"): verify comma/Return/Tab tokenization, Delete, drag-reorder, cut/paste between fields, Japanese IME inside a token, and VoiceOver readout.

## Documentation

- `docs/ui.adoc`, "Builders", "Props", and "Events" (reference): `token_field`, `TokenFieldProps`, `TokenCompletions`. Document trimming/newline sanitization, `on_change` validation, comma/Return tokenization vs form submit, and VoiceOver behavior.
- `docs/controls.adoc`: add "Edit a list of tags" (how-to, against Contacts with `// spec:` and `include::`): hold tags in a cell, normalize/deduplicate in `on_change`, and complete from known tags.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" and "Text editing" (reference/explanation): `ui-token-field`, `tokens`, `completions`, `change`, `typing`, and the no-write-inside-delegate invariant.
- `docs/conventions.adoc`, "The models" (reference): add `models/token_field.qnt` (replay only).
- `docs/specs.adoc`, "Locators", "Steps", "Expectations", and "Dumps" (reference): `(token-field ...)`, `add-token`, `remove-token`, `move-token`, `expect-tokens`, `expect-completions`, and `:tokens`.
- `docs/search-config.tsv`: add `term` rows for `Ui.token_field`, `Ui.TokenFieldProps`, and `Ui.TokenCompletions`.
- Release notes: "New: `Ui.token_field`."

## Examples

Home: Contacts (`examples/contacts`), adding a "Tags" `token_field` in the contact editor (lowercased, deduplicated, max 10 tags in `logic/Tags.roc`) with `examples/contacts/tests/star/correctness.roc` properties (`Tags.accepted` idempotence, no duplicates/uppercase, length <= 10). No README changes.

## Decisions

- **Plain `Str` tokens over keyed objects**: Represent tokens as trimmed strings so AppKit drag, cut, copy, and paste preserve identity across fields without custom UTI pasteboard encoding; apps with unique keys map them in Roc.
- **Keep `selectedIndex = -1` in `completionsForSubstring`**: Do not auto-select the first completion so pressing `,` or Return accepts what the user actually typed unless they explicitly pick a completion.

## Acceptance Criteria

- [ ] `platform/Ui.roc` exports `TokenCompletions`, `TokenFieldProps`, and `token_field`, and `platform/UiWords.roc` implements `token_lines` and `parse_token_lines` with `##`-documented `expect`s.
- [ ] `host/elements/TokenField.swift` implements `ui-token-field` under `@MainActor` with `TokenText`, `writeRepresentedObjects`/`readFrom` pasteboard support, `shouldAdd` deferred whole-list reconcile, removal/move diffing, `hasMarkedText()` protection, non-driven focus restoration, and Return-to-submit only when untokenized text is empty.
- [ ] `host/interfaces.json` adds `_OBJC_CLASS_$_NSTokenField` (and `_NSPasteboardTypeString` if used) with AppKit Apple documentation evidence.
- [ ] `models/token_field.qnt` passes `quint parse`, `quint typecheck`, `quint test` (all 12 witnesses), and `quint run --invariant=allInvariants --mbt`; `host/tests/TokenFieldModelTests.swift` passes under plain, ASan, and TSan `host-tests`.
- [ ] `tests/star/controls/{correctness,perf}.roc` verify `token-lists` and `Linear` `token lines` growth; `cli/Spec.roc` (`scripts/src/Spec.roc`), Contacts (`star` + specs), and `tests/apps/builders` specs pass.
- [ ] `docs/{ui,controls,architecture-views,conventions,specs,releasing}.adoc` and `docs/search-config.tsv` are updated; `blueprint run check` passes.

## References

- `roc-native-windows/platform/FormsChoice.roc:62-73`, `135-156`, `328-351`, `881-887`; `roc-native-windows/platform/Forms.roc:629-649`
- https://developer.apple.com/documentation/appkit/nstokenfield
- https://developer.apple.com/documentation/appkit/nstokenfielddelegate
- https://developer.apple.com/documentation/appkit/nstokenfielddelegate/tokenfield(_:shouldadd:at:)
- https://developer.apple.com/documentation/appkit/nstokenfielddelegate/tokenfield(_:completionsforsubstring:indexoftoken:indexofselecteditem:)
- https://developer.apple.com/documentation/appkit/nstokenfielddelegate/tokenfield(_:representedobjectforediting:)
- https://developer.apple.com/documentation/appkit/nscontrol/objectvalue
- https://developer.apple.com/design/human-interface-guidelines/token-fields
- https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/TokenField_Guide/Introduction/Introduction.html, with its chapters "How Token Fields Work", "Displaying the Completion List" and "Returning Represented Objects"
