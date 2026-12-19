---
title: Stop plain-key shortcuts taking keys from the focused control
area: accessibility
kind: feature
size: S
depends_on: [Keep Tab order in step with the tree and keep focus when a control goes, Unit-test the Swift host in the check gate, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Keys.swift, host/Host.swift, host/App.swift, host/Script.swift, host/tests/KeyOrderTests.swift (new), docs/ui.adoc, docs/architecture-views.adoc, docs/examples.adoc, docs/accessibility.adoc, examples/starter, tests/star/ui, cli/Bundle.roc, examples/counter, examples/stopwatch, tests/apps/builders]
---

This fixes a defect in today's builders, read from code and not yet seen on a Mac. A shortcut on a key with no Command, such as Left Arrow or Space, runs only when the focused control has no use for that key, so the arrows still move a slider, a caret and a selection. Today the shortcut wins every time. `Ui.shortcut` builds its keymap with `Engine.Keymap.prevent(chords)` (`platform/Ui.roc:736`), whose entries match inside text entry as well as outside it (roc-signals 0.8.0-rc2, `platform/Core.roc:3025`, `outside: False`). The host offers every key to the document handlers before AppKit sees it, from a local event monitor (`host/Host.swift:146-149`), and a handler that prevents the key swallows it (`host/Keys.swift:155-181`).

The starter, which is what `roc macos.roc init` writes, has both halves: plain Left and Right Arrow shortcuts that seek five seconds (`examples/starter/src/Player.roc:249-250`), beside a seek slider and a volume slider (`217`, `223`), a segmented control (`49`) and text fields (`examples/starter/src/Editor.roc:38`). By the code, Right Arrow on the focused volume slider seeks the track, and in a text field it seeks where it should move the caret.

## Proposed API

No new API. `Ui.shortcut` keeps its signature (`platform/Ui.roc:733`). Its documentation gains the rule:

```roc
## A window-wide keyboard shortcut. A chord with Command runs wherever focus
## is. A chord without it runs only when the focused control does not use the
## key: arrows still move a slider, a caret or a list's selection, and Space
## still presses a focused button.
shortcut : List(Engine.Chord), ShortcutProps(ctx) -> Elem(ctx)
```

This departs from the engine's browser rule, where a document key handler that prevents a key takes it from the focused element. AppKit's rule is the other way for plain keys: the first responder gets the key, and what it does not use travels on. A Mac user expects that.

## Host work

Two changes.

1. In `platform/Ui.roc`, `shortcut` builds a chord without Command or Control with `Engine.Keymap.prevent(chords).outside_text()`, which exists at the pinned engine. Typing is then never taken, in this host or any other. The choice is one pure helper, `shortcut_scope : Engine.Chord -> [Everywhere, OutsideText]`, so it can be tested without an element.
2. In the host, a document handler hears a key without Command only after the responder chain has declined it. The event monitor (`host/Host.swift:146-149`) keeps delivering every key to the handlers of the focused element and its ancestors, and Command chords to the document handlers, as today. For any other key it lets the event through. `HostWindow` (`host/App.swift:14`) overrides `keyDown(with:)`, which AppKit calls when no responder used the key: it offers the key to the document handlers (`host/Keys.swift:178-180`) and calls `super` only when none heard it.

So a focused slider, text view, pop-up button or segmented control keeps the arrows, a table keeps Up and Down, and a button, which uses neither arrow, lets them through to the shortcut. Runs on the main thread, inside AppKit's own key dispatch. No new catalog symbols.

`keyup` for a key AppKit consumed is still not delivered, as `docs/architecture.adoc:708-710` says.

"Match a key against the focused element, the menu bar, then Ui.shortcut" reorders the same function for Command chords and puts the menu bar before the document handlers. The two changes fit together: that one fixes the order for chords with Command, this one moves the other keys behind the responder chain.

"Command" here is the modifier the pinned engine's chord carries. After "Take roc-signals engine 0.10.0 and own the platform's services", `Ui.command` builds the engine's primary chord, and the rule reads the same with "primary" in its place: a primary or Control chord runs everywhere, any other yields.

## Modelling

Quint: no model of its own. Which handler hears a key is a function of one event, the focused view and the mounted keymaps, with no state carried between events, so there is nothing to interleave. The order is a table in `host/tests/KeyOrderTests.swift` under "Unit-test the Swift host in the check gate": for each kind of focused view (none, button, slider, text field, text view, table) and each kind of chord (plain, Shift, Command, Control), the one place that hears it, and that the engine is told at most once. Focus itself is modelled in `models/key_focus.qnt`.

roc-star: `tests/star/ui/correctness.roc` gains a target `shortcut-scope`, under "Check pure Roc with roc-star correctness and performance suites". Over generated chords it checks that `shortcut_scope` answers `Everywhere` exactly when the chord has Command or Control, whatever its key and its other modifiers, and that splitting a generated list by scope loses no chord and keeps their order. `tests/star/ui/perf.roc` gains a workload that splits `n` chords, `n` from 8 to 512, with `max_growth: Linear`. The target reads a chord's modifiers; if `Engine.Chord` does not let a package read them, the helper takes the modifiers `Ui.command` and `Ui.plain_key` were given.

## Tests

A spec's `press` calls the key handlers directly today (`host/Script.swift:43-44`), so it cannot show this. With `focus` from "Keep Tab order in step with the tree and keep focus when a control goes", `press` sends a key event through the window's own dispatch when a control has focus, in a window that is never key. Nothing else is simulated.

- Music (`examples/starter`): focus the volume slider, press Right Arrow, expect the volume changed and `:heard false`; focus the Play button, press Right Arrow, expect `:heard true`.
- The same for a text field: the key is not heard, and the caret moves.
- With nothing focused, `(press "ArrowRight" :heard true)` holds as before.
- Command-L, a chord with Command, is heard with a text field focused.
- `tests/apps/builders` gains the cases no app has: a plain key against a focused list, a pop-up button and a segmented control.

## Documentation

- `docs/ui.adoc`, reference: "Keys" (lines 607-614) states the rule in the entry for `Ui.shortcut`.
- `docs/architecture-views.adoc`, explanation: "Keys" says where a plain key goes, in order, and that a `keyup` for a key AppKit consumed is still not delivered (`docs/architecture.adoc:708-710` today). The order is a Mermaid flowchart shared with "Match a key against the focused element, the menu bar, then Ui.shortcut": element keymaps, the menu bar, the responder chain, then document handlers.
- `docs/accessibility.adoc`, how-to: "Make every action work from the keyboard" gains a step on choosing a shortcut's key: Command for an action that must work everywhere, a plain key only for one that can yield.
- `docs/examples.adoc`: Music's row lists its keys and marks the two arrows as yielding to a focused control.
- An author is told that a shortcut without Command yields to the focused control, and that a shortcut meant to work everywhere needs Command.
- Release notes: "A `Ui.shortcut` without Command no longer takes its key from a focused control that uses it."

## Examples

Music (`examples/starter`) is the app this fixes, and it is what every author starts from. Its arrow keys seek the track (`examples/starter/src/Player.roc:249-250`). After this change they still do while a button or nothing has focus, and they move the volume slider, the EQ sliders and a text field's caret when one of those has focus. The comment on `Player.shortcuts` says which of its three chords yields and why, so a reader adding a fourth knows which kind to pick. `cli/Bundle.roc` is regenerated.

Counter (`examples/counter`) and Stopwatch (`examples/stopwatch`) use plain keys once "Polish counter into the smallest complete app" and "Polish stopwatch into a stopwatch and a timer" land. Neither needs a change for this issue, and each gains one spec that shows the rule. Counter's Up Arrow is heard with a button focused, since a button uses no arrow. Stopwatch's Space is the case to know about: with a button focused, Space presses that button, as it does in every Mac app, and the shortcut is not heard. Its spec focuses Lap, presses Space and expects a lap taken. A user who Tabs to a button and presses Space gets that button, and Stopwatch's comment on its shortcuts says so.

No new example is needed.

## Open questions

- Should Control chords count as plain? I recommend treating them as Command chords are: Control-Tab and Control-arrows have system meanings, but a control rarely uses them, and an app that binds one means it.

## References

- roc-signals 0.8.0-rc2 `design.md` ("Keyboard input"), `platform/Core.roc` (`Keymap.prevent`, `Keymap.outside_text`).
- https://developer.apple.com/documentation/appkit/nsresponder/keydown(with:)
- https://developer.apple.com/documentation/appkit/nsevent/addlocalmonitorforevents(matching:handler:)
