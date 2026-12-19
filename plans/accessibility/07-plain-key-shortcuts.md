---
title: Stop plain-key shortcuts taking keys from the focused control
area: accessibility
kind: feature
size: S
depends_on: [Keep Tab order in step with the tree and keep focus when a control goes, Unit-test the Swift host in the check gate, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/window/Keys.swift, host/app/Host.swift, host/window/WindowHost.swift, host/app/App.swift, host/driver/Script.swift, host/tests/KeyOrderTests.swift (new), docs/ui.adoc, docs/architecture-views.adoc, docs/examples.adoc, docs/accessibility.adoc, docs/search-config.tsv, examples/starter, tests/star/ui, cli/Bundle.roc, examples/counter, examples/stopwatch, tests/apps/builders]
---

This fixes a defect in today's builders, read from code and not yet seen on a Mac. A shortcut on a key with no Command or Control, such as Left Arrow or Space, runs only when the focused control has no use for that key, so arrows still move a slider, a caret, and a list selection, and Space still presses a button or types into a field. Likewise, a Control-only shortcut (without Command) yields while a text editor is focused so macOS's standard Emacs text bindings (`Ctrl-A/E/K/D/H/F/B/P/N/T/Y/O`) and `Ctrl-Space` input-source switching keep working. Today the shortcut wins every time. `Ui.shortcut` builds its keymap with `Engine.Keymap.prevent(chords)` (`platform/Ui.roc`), whose entries match inside text entry as well as outside it. The host offers every key to the document handlers before AppKit sees it from a local event monitor (`host/app/Host.swift`), and a handler that prevents the key swallows it (`host/window/Keys.swift`).

Music (`examples/starter`), which `macos.roc init` writes, has both halves: plain Left and Right Arrow shortcuts that seek five seconds (`examples/starter/src/Player.roc`), beside a seek slider, a volume slider, a segmented control, and text fields (`examples/starter/src/Editor.roc`). By the code, Right Arrow on the focused volume slider seeks the track instead of nudging volume, and in a text field it seeks instead of moving the caret.

## Proposed API

`Ui.shortcut` keeps its signature over `Engine.Chord` (`platform/Ui.roc`), so chords stay one type across `Ui.shortcut`, `key.heard == Ui.command(...)` comparisons, and `Ui.menu_bar`'s `KeyEquivalent` (in `menus/03-menu-bar.md`). `Ui` adds `control`, `with_shift`, and `with_alt` helpers returning `Engine.Chord`:

```roc
## A window-wide keyboard shortcut. A chord with Command (primary) runs
## wherever focus is (after element keymaps and the menu bar). A Control-only
## chord runs immediately outside text entry and yields inside focused text
## editors so macOS Emacs bindings (`Ctrl-A/E/K/D/H/F/B/P/N/T/Y/O`) and
## `Ctrl-Space` stay intact. A chord without Command or Control runs only when
## the focused control does not use the key: arrows still move a slider, a caret
## or a list's selection, and Space still presses a focused button.
shortcut : List(Engine.Chord), ShortcutProps(ctx) -> Elem(ctx)

## The chord of Command (primary) and `key`.
command : Str -> Engine.Chord
command = |key| Engine.Chord.plain(key).with_primary()

## The chord of Control and `key`.
control : Str -> Engine.Chord
control = |key| Engine.Chord.plain(key).with_ctrl()

## The chord of `key` with no modifiers, such as `"Escape"` or `"ArrowRight"`.
plain_key : Str -> Engine.Chord
plain_key = |key| Engine.Chord.plain(key)

## Add Shift or Option (`alt`) to a chord.
with_shift : Engine.Chord -> Engine.Chord
with_shift = |c| c.with_shift()

with_alt : Engine.Chord -> Engine.Chord
with_alt = |c| c.with_alt()
```

`Ui.shortcut` keeps emitting one `"ui-shortcut"` element with `Engine.Keymap.prevent(chords)` (`Engine.on_document_key`). On the host side, `Keymap` (`host/window/Keys.swift`) already decodes every `Entry`'s modifiers (`P` primary/Command and `C` Control in `e.mods`), so the macOS host routes each entry by its decoded modifiers with zero duplicate `keymap-down` properties and zero extra wrapper elements.

This departs from the engine's browser rule, where a document key handler that prevents a key takes it from the focused element. AppKit's rule is the other way for plain keys: the first responder gets the key, and what it does not use travels up the responder chain.

## Host work

On top of the ordered dispatch in `menus/02-key-order` (`hearInElements`, `hearInMenu`, `hearInDocument` in `host/window/Keys.swift`), `hearInDocument` takes a `DocumentShortcutScope`:

```swift
enum DocumentShortcutScope {
    case immediate       // Command (P) chords always; Control-only (C) chords when !inText
    case afterResponder  // plain/Shift chords always; Control-only (C) chords when inText
}
```

For any event with a given `inText` state, each `Keymap.Entry` (`host/window/Keys.swift`) belongs to exactly one scope: an entry is `.immediate` iff `(e.mods & primaryBit) != 0 || (!inText && (e.mods & controlBit) != 0)`, and `.afterResponder` otherwise, evaluated during matching inside `hearInDocument`:

1. In the local event monitor (`Host.key(_:)`):
   - Always check `hearInElements` first (for element-attached keymaps), except while an IME composition is active (`hasMarkedText() == true`, `flags |= 32`), where non-`every` keymaps never fire.
   - Next check `hearInMenu` (skipping plain/Shift-only keys when `inText` is true).
   - Call `hearInDocument(..., scope: .immediate)` and swallow the event only if prevented. Plain/Shift-only entries are always skipped in `.immediate` scope, and Control-only entries (without Command) are skipped in `.immediate` scope when `inText == true`, so the monitor returns the event to AppKit for the first responder (`NSSlider`, `NSTextField` field editor, `NSSecureTextView`, `NSTextView`, `NSPopUpButton`, `NSSegmentedControl`, `NSTableView`, `NSButton`), preserving macOS's standard Emacs text bindings (`Ctrl-A/E/K/D/H/F/B/P/N/T/Y/O`) and `Ctrl-Space` input-source switching inside focused text editors. Outside text entry (`!inText`), Control-only chords stay in `.immediate` scope alongside Command chords.
2. `HostWindow` (owned by `WindowHost`) overrides `keyDown(with:)` and `cancelOperation(_:)`: when AppKit's responder chain declines the key (e.g., `ArrowRight` on an `NSButton`, an unclaimed Control-only chord in a text field, or `Escape` when no `Cancel` button or field editor claimed it), `WindowHost` calls `hearInDocument(..., scope: .afterResponder)` and calls `super` only when no matching entry prevented it.

Four edge cases require explicit handling across the responder chain and monitor:

- While an input method has marked text (`hasMarkedText()`) inside `NSTextView` or a field editor (`NSTextField`, `NSSearchField`, `NSComboBox`), AppKit's `interpretKeyEvents` consumes typing, arrows, and Escape for the composition. `WindowHost.keyDown(with:)` is never reached, and `Host.key(_:)` passes all composing keys through (`flags & 32 != 0`).
- `Host.key(_:)` treats any `NSTextView` responder (including `NSSecureTextView`, where `text.isFieldEditor == true` and `text.delegate as? NSView` points to the `NSSecureTextField`) as `inText = true`, resolving back to the owning control node while never logging secure field characters.
- Pressing `Escape` inside a focused `NSTextField` or `NSSearchField` dispatches `cancelOperation(_:)` instead of `keyDown(with:)`. Overriding `cancelOperation(_:)` on `HostWindow` lets a plain `Escape` `Ui.shortcut` fire via `hearInDocument(..., scope: .afterResponder)` when no `Cancel` button or search field clear action consumed it, without duplicating `keyDown(with:)`.
- Because `Keymap.Entry` sets are partitioned cleanly by `(e.mods & primaryBit) != 0 || (!inText && (e.mods & controlBit) != 0)`, every entry runs in either `.immediate` or `.afterResponder` for a given `inText` value and never both, guaranteeing at most one engine turn per keystroke.

Runs synchronously on `@MainActor` inside AppKit's key dispatch. No new catalog symbols.

`keyup` for a key AppKit consumed is still not delivered, as `docs/architecture-views.adoc` ("Keys") states.

## Modelling

Quint: no model of its own. Which handler hears a key is a pure function of one event, the focused view, its marked-text state, and the mounted keymaps, with no state carried between events. `host/tests/KeyOrderTests.swift` tests `Keymap.Entry` scope partitioning (`.immediate` vs `.afterResponder` as a function of `inText`) and the full `(focused view, chord)` matrix (none, button, slider, text field, secure field, composing field editor with `hasMarkedText`, text view, and table across plain, Shift, Escape, Command, Control-only including `Ctrl-A`/`Ctrl-E`/`Ctrl-K`/`Ctrl-Space`, and Command+Control chords), verifying the exact recipient and that the engine is told at most once per keystroke. Focus itself is modelled in `models/key_focus.qnt`, and key-order precedence with menus in `models/key_dispatch.qnt`.

roc-star: `platform/Ui.roc` includes `##`-documented `expect`s verifying `command`, `control`, `plain_key`, `with_shift`, `with_alt`, and that `Ui.shortcut` emits a single `"ui-shortcut"` element with `Engine.Keymap.prevent(chords)` wire bytes encoding `P`/`C`/`S`/`A` prefixes. `tests/star/ui/correctness.roc` verifies `Engine.Keymap.prevent` / `Ui` chord modifier wire-byte invariants over generated keys and modifier combinations (preserving relative chord order and never duplicating `keymap-down` attributes); `tests/star/ui/perf.roc` checks `Engine.Keymap.prevent` over `n` chords (`n` from 8 to 512, `max_growth: Linear`).

## Tests

A spec's `press` uses `focus` from `accessibility/06` (`host/driver/Script.swift`) so when a control has focus, `press` dispatches a real `NSEvent` through `WindowHost`'s key dispatch (`Host.key` + `HostWindow.keyDown(with:)` / `cancelOperation(_:)`) in a window that is never key. Nothing else is simulated.

- Music (`examples/starter`): focus the volume slider, press Right Arrow, expect the volume changed and `:heard false`; focus the Play button, press Right Arrow, expect `:heard true`.
- Text field & secure field & IME & Control-only chords: focus a text field, press Right Arrow (`:heard false`, caret moves); press `ctrl+a` / `ctrl+e` / `ctrl+k` / `ctrl+space` against a `Ui.control(...)` shortcut (`:heard false` inside text entry, Emacs bindings stay intact, while `ctrl+a` with a button or nothing focused fires in `.immediate` with `:heard true`); compose marked text (`compose`), press Escape/Space (`:heard false`); focus a secure field, press Space (`:heard false`).
- With nothing focused, `(press "ArrowRight" :heard true)` holds as before.
- `cmd+l` (`Ui.command("l")`) is heard even with a text field focused (`:heard true`).
- `tests/apps/builders` covers a plain key against a focused list, a pop-up button, a segmented control, and a `Cancel` button vs plain `Escape` shortcut.

## Documentation

- `docs/ui.adoc` (reference, "Keys"): document the responder-yielding rule on `Ui.shortcut` (Command chords run everywhere; Control-only chords run immediately outside text entry and yield inside focused text editors to preserve macOS Emacs bindings and `Ctrl-Space`; plain/Shift chords yield to focused controls), plus `Ui.control`, `Ui.with_shift`, and `Ui.with_alt`; add the new helpers to `docs/search-config.tsv`.
- `docs/architecture-views.adoc` (explanation, "Keys"): state where a plain or Control-only key goes, how `DocumentShortcutScope` (`.immediate` in the monitor vs `.afterResponder` in `HostWindow.keyDown(with:)` / `cancelOperation(_:)`, keyed on `inText` for Control-only chords) interacts with IME/field editors, and that `keyup` for an AppKit-consumed key is not delivered. Share the Mermaid flowchart with `menus/02`: element keymaps, menu bar, immediate document handlers, responder chain, then after-responder document handlers.
- `docs/accessibility.adoc` (how-to): `[#make-every-action-work-from-the-keyboard]` gains a step on choosing a shortcut's key: Command for an action that works everywhere (even while typing), Control outside text entry, and a plain key only for an action that yields to focused controls.
- `docs/examples.adoc`: Music's row lists its keys and marks the two arrows as yielding to a focused control.
- Release notes: "A `Ui.shortcut` without Command or Control no longer takes its key from a focused control that uses it, and Control-only shortcuts yield inside focused text editors so macOS Emacs bindings keep working."

## Examples

Music (`examples/starter`) is the app this fixes, and it is what every author starts from. Its arrow keys seek the track (`examples/starter/src/Player.roc`): they still do while a button or nothing has focus, and they move the volume slider, the EQ sliders, and a text field's caret when one of those has focus. The comment on `Player.shortcuts` says which of its chords yield and why. `cli/Bundle.roc` is regenerated via `blueprint run check -- tool --update`.

Counter (`examples/counter`) and Stopwatch (`examples/stopwatch`) gain specs showing the rule: Counter's Up Arrow is heard with a button focused (buttons do not use Up Arrow); Stopwatch's Space presses the focused Lap button (`:heard false`) instead of hijacking it for the window shortcut.

## Decisions

- **Yield Control-only chords when `inText == true`**: Command chords stay in `.immediate` scope everywhere, and Control-only chords stay in `.immediate` scope outside text entry (where non-text controls rarely claim custom Control chords), but when `inText == true` Control-only chords (without Command) move to `.afterResponder` so standard macOS Emacs text bindings (`Ctrl-A/E/K/D/H/F/B/P/N/T/Y/O`) and `Ctrl-Space` input-source switching are never hijacked inside focused text editors.

## Acceptance Criteria

- [ ] `platform/Ui.roc` keeps `Engine.Chord` on `Ui.shortcut`, `Ui.command`, `Ui.plain_key`, and adds `Ui.control`, `Ui.with_shift`, and `Ui.with_alt` (with `##`-documented `expect`s), emitting one `"ui-shortcut"` element with `Engine.Keymap.prevent(chords)`.
- [ ] `host/window/Keys.swift` and `host/window/WindowHost.swift` (`DocumentShortcutScope`, `HostWindow.keyDown(with:)`, and `cancelOperation(_:)`) dispatch `.immediate` document shortcuts (Command chords everywhere, and Control-only chords when `!inText`) in the monitor and `.afterResponder` document shortcuts (plain/Shift chords always, and Control-only chords when `inText == true`) only after the responder chain declines them, preserving macOS Emacs text bindings and `Ctrl-Space` inside text editors, respecting IME composition (`hasMarkedText()`), field editors, and `NSSecureTextView`, with at most one engine turn per keystroke.
- [ ] `host/tests/KeyOrderTests.swift` verifies `Keymap.Entry` scope partitioning (including Control-only chords yielding when `inText == true` vs running in `.immediate` when `!inText`) and every `(focused view, chord)` matrix cell (including IME composition, Emacs bindings, and secure fields) in plain, ASan, and TSan builds.
- [ ] `tests/star/ui/correctness.roc` (`Keymap.prevent` / chord modifier wire-byte invariants) and `tests/star/ui/perf.roc` (`Linear` up to 512 chords) pass via `macos.roc star`.
- [ ] `examples/starter` (with `cli/Bundle.roc` regenerated), `examples/counter`, `examples/stopwatch`, `tests/apps/builders`, `docs/{ui,architecture-views,examples,accessibility}.adoc`, `docs/search-config.tsv`, and `blueprint run check` pass.

## References

- roc-signals 0.10.0 `design.md` ("Keyboard input"), `engine/Engine.roc` (`Chord`, `Keymap.prevent`, `Keymap.outside_text`).
- https://developer.apple.com/documentation/appkit/nsresponder/keydown(with:)
- https://developer.apple.com/documentation/appkit/nsevent/addlocalmonitorforevents(matching:handler:)
