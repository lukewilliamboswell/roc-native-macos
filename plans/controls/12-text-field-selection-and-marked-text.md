---
title: Report and set a text field's selection, and never write over marked text
area: controls
kind: feature
size: L
depends_on: ["Add Ui.secure_field, Ui.search_field and Ui.combo_box", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, host/elements/TextEditing.swift (new), host/window/Views.swift, host/window/WindowHost.swift, host/app/Host.swift, host/driver/Dump.swift, host/driver/Spec.swift, host/interfaces.json, models/text_field.qnt (new), host/tests/TextFieldModelTests.swift (new), tests/star/controls/, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/controls.adoc, docs/architecture-views.adoc, docs/conventions.adoc, docs/specs.adoc, docs/search-config.tsv, tests/apps/builders]
---

An author can reformat a text field while the user types in it and place the caret: a phone number gains its spaces and the caret stays after the digit just typed. A user composing Japanese, Korean, or a dead-key accent never loses their marked text to an app update. Today neither holds. The host sets a field's `stringValue` whenever it differs from the engine's value (`host/window/Views.swift:437-438`), which AppKit documents aborts any active edit and destroys both the selection and IME marked text. The only event is `input` with the text alone (`host/window/Views.swift:1081-1084`), and a handler that leaves its value unchanged emits no attribute delta (`platform/Engine.roc`), leaving refused text visible on screen.

## Proposed API

```roc
## A range of a text field's text, counted in Unicode scalars from the
## start. A caret is a range whose `start` and `end` are equal.
TextRange := { start : U64, end : U64 }

## A caret before the scalar at `offset`.
caret_at : U64 -> TextRange

## A text field's text with its selection.
TextState := { text : Str, selection : TextRange }

CaretFieldProps(ctx) := {
	label : Signal(ctx, Str),
	## Receives the text and the selection after each edit: typing,
	## deleting, a paste, a drop, Undo, and text an input method commits.
	on_edit : HandlerOf(ctx, TextState),
	## Receives the selection when it moves with no edit. A handler that
	## ignores it pins the caret where `state` has it.
	on_select : HandlerOf(ctx, TextRange),
	placeholder : Str ?? "",
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	bezel : [Square, Rounded] ?? Square,
	size : ControlSize ?? Regular,
	width : Length ?? AtLeast(220),
	height : Length ?? Auto,
	squeeze : Squeeze ?? Standard,
}

## A single-line text field showing `state`: its text and, while the user
## is editing it, its selection. After `on_edit` or `on_select` has run,
## the field shows what `state` then holds.
caret_field : Signal(ctx, TextState), CaretFieldProps(ctx) -> Elem(ctx)
```

Pure wire codecs live in `platform/UiWords.roc`:

```roc
text_range_word : TextRange -> Str
parse_text_range : Str -> Try(TextRange, [InvalidTextRange(Str)])
parse_text_state : Str -> Try(TextState, [InvalidTextState(Str)])
```

```roc
Ui.caret_field(
	cells.phone.signal(),
	{
		label: "Phone",
		on_edit: Engine.handle_by(cells.phone.signal(), |shown, typed| [cells.phone.set(Phone.regroup({ shown, typed }))]),
		on_select: Engine.handle(|range| [cells.phone.update(|state| { ..state, selection: range })]),
	},
)
```

Every text control changes with no switch: `Ui.text_field`, `Ui.text_area`, `Ui.secure_field`, `Ui.search_field`, and `Ui.combo_box`. After an edit each control shows its app's value, composed IME text is never sent until committed, and app updates preserve caret position and active composition.

`caret_field` is a separate builder from `Ui.text_field` so ordinary fields do not store `TextState` or run turns on every cursor move.

Windows has `selection_range` (`anchor`/`focus`) on `text_edit` (`roc-native-windows/platform/AdvancedPrimitives.roc:548-567`, `roc-native-windows/platform/FormsMask.roc:252-306`). AppKit `selectedRange` is undirected (`start`..`end`). Both platforms count offsets in Unicode scalars.

## Host work

All host work runs `@MainActor` on the main thread (`host/elements/TextEditing.swift`, `host/window/Views.swift`, `host/app/Host.swift`, `host/driver/`).

An `NSTextField` delegates active editing to the window's shared field editor (`currentEditor()`, an `NSTextView`, or `nil` when unfocused); `ui-text-area`'s `NSTextView` is its own editor. `host/elements/TextEditing.swift` owns the editing state machine across all text controls (`ui-text-field` including `caret_field`, `ui-text-area`, `ui-secure-field`, `ui-search-field`, `ui-combo-box`). For each text control node, it tracks `told` (last text/selection agreed with the engine) and `waiting` (whether an incoming batch was deferred due to marked text).

**UTF-16 (`NSRange`) vs Unicode scalar vs UTF-8 offset conversion**:
- AppKit `NSTextView.selectedRange()` and `setSelectedRange(_:)` operate in **UTF-16 code units** (`NSRange`), while Roc `Str` stores **UTF-8 bytes** and `TextRange` counts **Unicode scalars** (for example, `"😀"` is 1 scalar, 2 UTF-16 code units, and 4 UTF-8 bytes; `"e\u{0301}"` is 2 scalars, 2 UTF-16 units, 1 grapheme cluster).
- `TextEditing` translates explicitly between UTF-16 `NSRange` and scalar offsets using Swift `String.UTF16View` and `String.UnicodeScalarView` indices:
  - Outgoing (`NSRange` -> scalars): clamp `location` and `location + length` to `[0, utf16.count]`, step through `String.Index(utf16Offset:in:)` (falling back to nearest scalar boundary if an `NSRange` lands inside a surrogate pair), and count distance in `text.unicodeScalars`.
  - Incoming (`TextRange` scalars -> `NSRange`): normalize `lo = min(start, end)`, `hi = max(start, end)`, clamp both to `[0, text.unicodeScalars.count]` (handling empty `""` -> `(0, 0)` cleanly), convert to `utf16` offsets, and expand any endpoint landing inside a composed character sequence (`NSString.rangeOfComposedCharacterSequence(at:)`) to the sequence boundary so AppKit never splits a base character from combining marks or breaks surrogate pairs.

**Events (`edit`, `select`, `input`)**:
- `controlTextDidChange` (and `NSTextViewDelegate.textDidChange` for `ui-text-area`): if `editor.hasMarkedText()` is true, return immediately and dispatch nothing. Otherwise, if the editor text differs from `told.text`, update `told` and dispatch `edit` (`"start,end\n" + text`) for a `caret_field` (listening for `edit`/`select`) or `input` (`text`) for all other text controls. This unifies the clear-button and combo-box once-only checks.
- `NSTextView.didChangeSelectionNotification` (observed via selector-based `NotificationCenter.default.addObserver(_:selector:name:object:)` and removed in `deinit` / `Host.forget`): ignore unless the notifying `NSTextView` is the active editor (or `ui-text-area` view) of a `caret_field`, `!applyingHostWrite`, `!editor.hasMarkedText()`, `editor.string == told.text`, and the converted scalar range differs from `told.selection`. That guarantees one keystroke produces one `edit` with no spurious `select`.

**Batching and post-turn reconcile**:
`value` and `selection` attributes record onto the node and mark it dirty for reconciliation once after `Host.apply` finishes and once after any turn started by that field (even if the batch emitted zero attributes, snapping back a refused edit). Reconcile runs three branches:

1. **Not being edited (`editor == nil`)**: write `field.stringValue` if it differs from engine `value`; retain `selection` attribute for focus start.
2. **IME composition active (`editor.hasMarkedText()`)**: write nothing and set `waiting = true`. When a later `controlTextDidChange`/`textDidChange` finds `!hasMarkedText()`, dispatch the committed edit first so the engine hears it before `reconcile` applies the deferred write. Also reconcile a `waiting` field on `didChangeSelectionNotification` (once `!hasMarkedText()`) and `controlTextDidEndEditing`.
3. **Editing without marked text**: bracketed by `applyingHostWrite = true` so notifications send nothing, when `editor.string != engineValue`: save `let savedTypingAttributes = editor.typingAttributes`, replace text via `editor.string = engineValue` (never `field.stringValue`), restore `editor.typingAttributes = savedTypingAttributes` (AppKit resets `typingAttributes` to default styling when `editor.string` becomes empty `""`, so restoring them keeps the field's font and color intact for subsequent typing), and clear `editor.undoManager?.removeAllActions()` on text replacement (leaving Undo intact when the engine accepted typed text unchanged). For `NSSearchField`, call `editor.didChangeText()` (still guarded by `applyingHostWrite = true`) and sync the search field cell so `NSSearchFieldCell`'s clear (`×`) button appears or hides accurately when populated or cleared programmatically. Then set `editor.setSelectedRange(targetNSRange)` (`caret_field` uses clamped/aligned `selection`; other text controls preserve distance from the end in UTF-16/grapheme boundaries), call `editor.scrollRangeToVisible(targetNSRange)`, and update `told`.

Catalog (`host/interfaces.json`): add `_NSTextViewDidChangeSelectionNotification` in AppKit and `_OBJC_CLASS_$_NSNotificationCenter` in Foundation with Apple developer documentation as evidence (using selector-based `addObserver(_:selector:name:object:)` avoids Swift overlay closure symbols).

## Modelling

Quint: `models/text_field.qnt` (`module text_field_rules` with `const` bounds imported by `module text_field`, `step = any { nondet ... }` without `lastAction`, and `allInvariants`) models one text control across user edits, IME marked text, and engine turns (replay only: `@MainActor`).

- State: `valueAttr`, `selectionAttr`, `editorText`, `editorSel`, `hasMarkedText`, `editing`, `told`, `waiting`, `pendingReconcile`, `eventsSent`.
- Actions: `applyValue`, `applySelection`, `reconcile`, `controlTextDidChange`, `engineAccepts`, `engineRewrites`, `engineIgnores`, `selectionDidChange`, `setMarkedText`, `unmarkText`, `cancelMarkedText`, `beginEditing`, `endEditing`, `engineWrites`, `removeNode`.
- Invariants: `invNoWriteWhileMarked`, `invSettledShowsEngine`, `invNoComposingTextSent`, `invOneEventPerEdit`, `invWaitingNeverDropped`.
- Witness runs: `acceptedEditWritesNothingTest`, `rewriteSetsCaretTest`, `ignoredEditSnapsBackTest`, `selectionBeforeValueInBatchTest`, `caretMoveCorrectedByAppTest`, `writeWaitsForCompositionTest`, `commitIsHeardBeforeWaitingWriteTest`, `cancelledCompositionAppliesWaitingWriteTest`, `timerWriteWhileEditingTest`, `removedWhileComposingTest`.

`host/tests/TextFieldModelTests.swift` builds real `NSTextField` (plain, secure, search, combo), `NSTextView`, and `caret_field` controls in an off-screen window (`makeFirstResponder`), replays generated Quint traces and all 10 witnesses, runs a seeded walk, and verifies: UTF-16 surrogate-pair/combining-mark clamping, `hasMarkedText()` protection, `controlTextDidChange` during marked-text edits/commit/cancel, `removeAllActions()` after rewrites, preservation of `editor.typingAttributes` across programmatic `editor.string = ""` and non-empty writes, `NSSearchFieldCell`'s clear (`×`) button staying in sync via guarded `editor.didChangeText()` / cell update when cleared programmatically (without emitting a spurious `input`), and that setting `editor.string` + `selectedRange` keeps first-responder status.

roc-star: `platform/UiWords.roc` implements `text_range_word`, `parse_text_range`, and `parse_text_state` (`##`-documented `expect`s for valid/reversed/empty/malformed cases).

- `tests/star/controls/correctness.roc`: add target `text-states`, generating `TextState` with multi-byte scalars, emoji surrogate pairs, commas, and line breaks. Verify `parse_text_state("${text_range_word(s.selection)}\n${s.text}") == Ok(s)` and refusal of payloads missing a newline, missing a comma, or containing non-numeric offsets.
- `tests/star/controls/perf.roc`: add workload `edit payloads` decoding 16 to 4096 bytes with `max_growth: Linear`.

## Tests

Spec grammar, in `cli/Spec.roc` (copied byte-identically to `scripts/src/Spec.roc`):

- `(type LOC "text")`: makes the field first responder inside the driven window (without making the window key) and inserts text at the selection through the editor.
- `(select-text LOC START END)`: validates `0 <= START`, `0 <= END` in `Spec.roc`; sets the editor's scalar selection.
- `(compose LOC "text")` (sets marked text; `""` cancels it) and `(commit LOC "text")` (commits marked text).
- `(expect-text-range LOC START END)`: reads editor selection in Unicode scalars.
- `fill` uses the same editor path as `type`.
- Dumps (`host/driver/Dump.swift`) print `(text-field "0412 345 678" :selection (4 4))` when a `caret_field` is first responder; other text controls' dumps do not change.
- `tests/apps/builders`: adds four fields/specs testing digit grouping (`12345` -> `1234 5` caret `6`, mid-string insert `9` -> `1293 45` caret `3`), digit filtering + uppercase transform caret preservation, and IME composition (`に` after `abc`) blocking an engine clear until composition cancels.
- Release walkthrough (`docs/releasing.adoc`, "Checks by hand"): add manual verification with Japanese/Korean IME, dead keys, press-and-hold accents, emoji picker, dictation, and Undo before/after rewrites.

## Documentation

- `docs/ui.adoc`, "Builders", "Props", and "Events" (reference): `caret_field`, `CaretFieldProps`, `TextRange`, `caret_at`, `TextState`. Update state ownership (`docs/ui.adoc:540-543`): every text control reflects app state after edits, defers writes/events while composing marked text, counts `TextRange` in Unicode scalars, pins ignored `on_select`, and clears Undo on rewrites.
- `docs/controls.adoc`: add "Format text as the user types" (how-to, against `tests/apps/builders` with `// spec:` and `include::`): hold `TextState`, rewrite in `on_edit`, and update caret offset.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" and new section "Text editing" (explanation with Mermaid sequence diagram): `selection`, `edit`, `select`, `NSTextView` field editor, UTF-16 <-> scalar translation, `told`, post-turn reconcile, `typingAttributes` preservation across programmatic writes, guarded `NSSearchField` clear-button synchronization, and `hasMarkedText()` protection.
- `docs/conventions.adoc`, "The models" (reference): add `models/text_field.qnt` (replay only).
- `docs/specs.adoc`, "Steps", "Expectations", and "Dumps" (reference): `type`, `select-text`, `compose`, `commit`, `expect-text-range`, and `:selection`.
- `docs/search-config.tsv`: add `term` rows for `Ui.caret_field`, `Ui.caret_at`, `Ui.TextRange`, and `Ui.TextState`.
- Release notes: "New: `Ui.caret_field`. Changed: every text control shows its app's value after an edit, sends composed text only once it is committed, and keeps its caret and its composition when the app updates it."

## Examples

No example adds `caret_field` directly here (`Forms` masked input adds it to Contacts later). Every existing text control across the examples inherits marked-text protection and refused-edit snapback automatically.

## Decisions

- **Buffer marked text until committed**: Do not emit `input`/`edit` while `hasMarkedText()` is true, keeping app state free of half-composed syllables (matching Windows).
- **Clear Undo manager on host rewrites**: Call `removeAllActions()` when replacing `editor.string` so Command-Z does not replay rejected edits that immediately re-trigger rewrites.
- **Preserve `typingAttributes` and sync `NSSearchField` on programmatic writes**: AppKit resets `editor.typingAttributes` when `editor.string` becomes empty, so saving and restoring `typingAttributes` keeps the field's styling intact; for `NSSearchField`, calling `editor.didChangeText()` (under `applyingHostWrite = true`) and updating the cell keeps `NSSearchFieldCell`'s clear (`×`) button synchronized when cleared programmatically without firing a feedback event.
- **Count `TextRange` in Unicode scalars**: Match Windows `FormsMask.roc` scalar offsets at the Roc API and convert cleanly to/from AppKit's UTF-16 `NSRange` in `TextEditing.swift`.

## Acceptance Criteria

- [ ] `platform/Ui.roc` exports `TextRange`, `caret_at`, `TextState`, `CaretFieldProps`, and `caret_field`, and `platform/UiWords.roc` implements `text_range_word`, `parse_text_range`, and `parse_text_state` with `##`-documented `expect`s.
- [ ] `host/elements/TextEditing.swift`, `host/window/Views.swift`, and `host/app/Host.swift` enforce `hasMarkedText()` protection, UTF-16 <-> scalar offset translation with `rangeOfComposedCharacterSequence(at:)`, post-turn reconciliation across all text controls, `removeAllActions()` on rewrites, `editor.typingAttributes` save/restore around programmatic `editor.string` writes, and guarded `editor.didChangeText()` / cell sync for `NSSearchField` clear (`×`) button accuracy under `@MainActor`.
- [ ] `host/interfaces.json` adds `_NSTextViewDidChangeSelectionNotification` and `_OBJC_CLASS_$_NSNotificationCenter` with Apple documentation evidence.
- [ ] `models/text_field.qnt` passes `quint parse`, `quint typecheck`, `quint test` (all 10 witnesses), and `quint run --invariant=allInvariants --mbt`; `host/tests/TextFieldModelTests.swift` passes (including `typingAttributes` preservation and `NSSearchField` clear-button sync checks) under plain, ASan, and TSan `host-tests`.
- [ ] `tests/star/controls/{correctness,perf}.roc` verify `text-states` and `Linear` `edit payloads` growth; `cli/Spec.roc` (`scripts/src/Spec.roc`) and `tests/apps/builders` specs pass.
- [ ] `docs/{ui,controls,architecture-views,conventions,specs,releasing}.adoc` and `docs/search-config.tsv` are updated; `blueprint run check` passes.

## References

- `roc-native-windows/platform/AdvancedPrimitives.roc:548-567`, `roc-native-windows/platform/Primitive.roc:482-497`, `roc-native-windows/platform/FormsMask.roc:252-306`
- `roc-native-windows/host/crates/host-scene/src/text_edit.rs:548-624` and `1202-1235` (a value and a selection deferred while composing), `roc-native-windows/models/scene_input.qnt`
- https://developer.apple.com/documentation/appkit/nscontrol/stringvalue
- https://developer.apple.com/documentation/appkit/nscontrol/currenteditor()
- https://developer.apple.com/documentation/appkit/nstextview/didchangeselectionnotification
- https://developer.apple.com/documentation/appkit/nstextview/setselectedrange(_:)
- https://developer.apple.com/documentation/foundation/nsstring/rangeofcomposedcharactersequence(at:)
- https://developer.apple.com/documentation/foundation/undomanager/removeallactions()
- https://developer.apple.com/documentation/foundation/notificationcenter
- https://developer.apple.com/library/archive/documentation/TextFonts/Conceptual/CocoaTextArchitecture/TextEditing/TextEditing.html
