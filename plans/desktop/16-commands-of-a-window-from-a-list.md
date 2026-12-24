---
title: Give a window made from a list its own commands, paste and shortcuts
area: desktop
kind: feature
size: M
depends_on: []
needs_roc_signals_release: yes
touches: [platform/Ui.roc, host/tests, tests/apps/windows, examples/contacts, docs/windows.adoc, docs/ui.adoc, docs/releases/]
---

A person who has a contact's card in front presses Command-V, and the picture that they copied becomes the photo of that contact. Today it doesn't: *Paste* is dimmed there. It works in the sheet for a new contact, and in every card the person can choose a photo or drop it.

An app that opens a window for each item makes them with `Engine.each`, so the content of each is in a row's context. `Ui.paste_files`, `Ui.paste_text`, `Ui.edit_command` and `Ui.shortcut` ask for a context outside all rows (`outside_rows`), because a list could mount one for each of its rows, and the newest would win. That is right for a row of a list. It is wrong for a window, which has its own focus, and the host already takes the commands of the window in front alone.

## The change

The content of `Ui.window` counts as outside the rows around the window. A row inside that window is a row again. So the four builders work in every window with the types that they have now, and an app that mounts one in a list still doesn't compile.

The proof of `outside_rows` belongs to roc-signals' engine, and only the platform knows what a window is. So the engine gets a boundary that a platform can put around content, as `State` has one, and `Ui.window` uses it. An app's code around a window stays as it is, unless a helper names the context of the content. Try first whether the content can keep its context type. If not, compare that with a prop of `Ui.window` for the commands, before anything is built.

## Tests

- **Host tests:** two windows from one list each have a paste target, an edit command and a shortcut, and only the one in front runs. A window that closes takes its own along.
- **Specs:** in `tests/apps/windows`, the same three with a key press in each of two windows, and after the front one is closed. In Contacts, a picture is pasted in the second of two open cards, and the first has none.
- **Types:** the engine's own tests keep that a row of a list is refused, also in such a window.

## Documentation

- `docs/windows.adoc`, "Open a window for each item": a window made from a list can have commands, paste and shortcuts of its own.
- `docs/ui.adoc`: the sentence at each of the four builders about where it may stand.
- `docs/files.adoc`, "Show a picture that the user gave", and the release notes: paste works in every card of Contacts.

## Performance

**What can grow:** the open windows, and the shortcuts in them. **Record:** the scenario `shortcuts` in `bench/app`, which has several windows, with its windows made from a list. **Expected cost:** a key goes over the shortcuts of its own window that listen for its chord, as today, however many other windows are open. Opening a window mounts only its own.

## Done when

- [ ] `Ui.paste_files`, `Ui.paste_text`, `Ui.edit_command` and `Ui.shortcut` work in a window of `Engine.each`, and only for the window in front.
- [ ] They are still refused in a row of a list.
- [ ] Command-V in a card of Contacts takes a picture, and the comment in its editor that says otherwise is gone.
