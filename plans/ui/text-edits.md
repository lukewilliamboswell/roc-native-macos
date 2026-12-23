---
title: Send only what changed when a person types
area: ui
kind: feature
size: L
depends_on: ["Update a prepared state without preparing it again", "Read a file's contents in jobs only"]
needs_roc_signals_release: yes
touches: [platform/Text.roc (new), platform/Ui.roc, platform/Engine.roc, platform/main.roc, host/elements/TextEditing.swift, host/elements/TextAreaKind.swift, host/driver/Spec.swift, host/tests/TextEditingTests.swift, models/text_field.qnt, bench/app/, tests/star/text/, tests/apps/builders/, tests/apps/menus/, examples/contacts/, examples/starter/, examples/todos/, cli/Bundle.roc, docs/ui.adoc, docs/controls.adoc, docs/architecture-views.adoc, docs/background.adoc, docs/search-config.tsv]
---

Once this lands, typing a character in a text area costs about the same in a
text of 128,000 characters as in one of 2,000. Today the host sends Roc the
whole text for each character. Roc also sent the whole text back, until the
echo was removed. That change lands before this one and sets the rule this
plan builds on: a handler that accepts what was typed sends no reply.

In a worker, `apply` must change the tree in place, or each character would copy
the text there. The first step of "Update a prepared state without preparing it
again" gives the counts that show it, and the form of the box they hold for.

Keeping a selection as ranges (`collections/16`) changes the same
engine files, so do not build both at once.

A `Str` cannot meet the bound. It is one contiguous buffer of UTF-8, so an
insertion moves every byte after it, even when nothing else holds the text.
Finding a character by its offset is a scan, and so is comparing two equal
texts. Sending only the edit would shrink the message and leave that work.
The app's state therefore needs a type of its own.

## Proposed API

```roc
## A text that is cheap to edit at any length.
Text :: { .. }.{
	empty : Text
	from_str : Str -> Text
	to_str : Text -> Str
	len : Text -> U64
	line_count : Text -> U64
	slice : Text, Range -> Str
	replace : Text, { range : Range, with : Str } -> Try(Text, [OutOfRange])

	## What turns `from` into `to`: nothing, a few edits, or all of it.
	changes : { from : Text, to : Text } -> [Same, Edits(List(Edit)), Whole]
	is_eq : Text, Text -> Bool
}

Ui.text_area : Signal(ctx, Text), TextAreaProps(ctx) -> Elem(ctx)
# and in TextAreaProps
on_input : HandlerOf(ctx, Text)
```

An app stores the `Text` it is handed, as it stores a `Str` today. An app
with a short text calls `Text.to_str` when it submits, and pays for the length
there, once. A long one is saved in a worker, as below. An app that calls it for each key, or shows
the same text in a label, still pays for the length on each key, and the
reference says so.

`Ui.text_area` takes only `Text`. With a `Str` form beside it, the slow form
would be the one that everybody picks. Single-line fields stay on `Str`: they
hold one line that a person types, and a key costs in proportion to that line.
The reference says that too.

## Where `Text` lives

`platform/Text.roc` is pure Roc and imports nothing from the platform or the
engine, so it can move to a package without a change. A search of GitHub and
the Roc package lists in December 2026 found no Roc package for ropes, piece
tables or text buffers. Search again before writing it.

It is a tree with a fixed maximum number of children in a node. A leaf holds
at most about 1 KB of UTF-8, and a leaf ends between two characters, never
inside one. Each node caches its length in bytes, UTF-16 units, characters
and lines, so any of the four finds its leaf by going down the tree. An edit
rebuilds one leaf and the nodes above it. The engine's own `Seq` and `PosSeq`
do not fit, because each keeps one flat list of chunks.

A `Text` also carries a stamp and a short journal. The stamp is a 128-bit
digest of how the text came about: of its bytes for `from_str`, and of the
earlier stamp and the edit for `replace`. The journal holds the last few
edits with the text they removed, up to a fixed size. `changes` compares
stamps, then looks for `from`'s stamp in `to`'s journal and for `to`'s in
`from`'s. It reads the bytes only when the lengths are equal and the stamps
are unrelated. That happens after an app has replaced the whole text, which
already cost its length.

Equal stamps count as equal texts. This rests on two different texts not
sharing a 128-bit digest. So the digest is a published hash with 128 bits of
output, checked against its test vectors, and not two weaker hashes joined.
The tests below compare the bytes.

## What the engine needs

The engine does not learn about trees. The edited attribute that the echo
removal adds takes three functions in place of its use of `Str`:

- `apply`, which gives the value after an edit;
- `changes`, which says what turns the shown value into the app's value;
- `whole`, which gives the `Str` to send when there is no shorter way.

It keeps a revision for each such attribute. A `Str` field supplies the same
functions over a `Str`, so there is one mechanism and no second path.

An edit event carries the revision it was made on, the start, the length
removed, the replacement, and the total length afterwards. Offsets are UTF-16
units, as AppKit counts them, and the tree converts them.

| What happens | Revision | Sent back |
|---|---|---|
| The handler accepts the edit | goes up by one on both sides | nothing |
| The handler stores the text with a further change | goes up again | the edits |
| The handler refuses | goes up again | the edit that reverses it |
| The app replaces the text | goes up again | the whole text |
| The base revision or a length does not match | unchanged | a request for the whole text |

The last row is expected in one case. The host holds back an app's write
while an input method is composing, and then the user commits text made on the
older revision. The host answers with the whole text, once, as it does for
each key today. The capture records each request, and specs can bound it.

## Host work

The host takes the edit from `NSTextStorageDelegate`, which reports the
changed range and the change in length. Several changes before the turn, and
all those of one composition, join into one range. The host sends that range
and stops comparing and copying the whole string. `TextEditing.swift` does
both for each key today.

### Undo

NSTextView keeps its own Undo, and the app's state never holds a history.

- **Undo and Redo** change the text storage, so each reaches Roc as an
  ordinary edit. The revision goes up. It never returns to an earlier number,
  so a late message cannot match it by accident.
- **An accepted edit** leaves the Undo history as it is.
- **A further change by the app**, sent as edits, goes through
  `shouldChangeText(in:replacementString:)` and `didChangeText()`, so AppKit
  registers it and earlier Undo steps still find the right ranges. Undo
  takes back the app's change first. If the handler makes the same change
  again, the user cannot undo past it. The reference tells authors to make
  such changes when the user submits.
- **A refusal and a whole replacement** clear the Undo history, as now. A
  refused edit must not come back through Redo.

## Saving, and sending to a worker

- **A long text lives in a worker too.** The page's `Text` is for typing. A
  job that saves, searches or parses works on a copy that the worker keeps,
  and that copy follows by edits. The page never passes over the text.
- **Where it starts.** A text from a file starts as the `File`. The worker's
  `prepare!` reads it with `chunks`, and the first question answers the leaves
  to the page once, because the control shows them. An empty text starts as nothing. So `Kept` holds a file or nothing,
  and never the text.
- **How it follows.** The app makes each edit it accepts with `Worker.edit`
  ("Update a prepared state without preparing it again"). `apply` is
  `Text.replace`, so an edit costs the edit in both places. The host keeps
  the order and the log.
- **How it is saved.** A save is a question over the kept text. The job
  writes the leaves as chunks into a file it builds. The page then writes
  that file over the chosen one and rebases. A save therefore costs the page
  one question and one answer at any length.
- **A short text.** `Text` still encodes as a string, so a saved form keeps
  its shape and old files open. It fits a note or an address, which costs its
  own length to encode. An input over the limit of a request answers
  `TooLarge`, so a long text can't take this way unnoticed.
- `Text.leaves : Text -> Iter(Str)` gives the leaves, so the job joins
  nothing before it writes.

A pass over the text on the page for each save was the other choice. It is
linear in the text, on the thread that draws the keys.

## Specs

A spec acts on the control and reads the control, so `fill`, `type`,
`select-text` and `expect-text` keep their form and their meaning.
`expect-text` still compares the whole text. At the end of a turn with an
edit, a spec run also compares the control's text with Roc's, so a
disagreement fails there and not some keys later. That comparison costs the
length, so a run that measures leaves it out.

## Modelling

`models/text_field.qnt` gains the revision, an edit made on an older
revision, the request for the whole text, Undo and Redo. Its invariant is that
both sides hold the same text whenever no composition is open and no message
is waiting. The host's model test replays it.

## Tests

- roc-star, `tests/star/text`: arbitrary edits give the same text as the same
  edits on a `Str`, with characters outside the basic plane, combining marks
  and line endings. `changes` applied to `from` gives `to`. The three offsets
  convert there and back.
- roc-star performance: `replace` at the start, middle and end from 2,000 to
  1,000,000 characters, with `max_growth: Logarithmic`.
- The engine's fuzz target: random edits, refusals and app writes against an
  oracle that holds whole strings.
- `tests/apps/builders`: a long text is saved from its worker after twenty edits,
  and the file equals the control's text.
- `tests/apps/builders`: a spec each for refusal, a further change, Undo and
  Redo after each, and an app write during composition.
- `bench/app/tests/specs/text.scm`: remove its `growth 2` limit, and the one
  in `mixed.scm`. Each step declares `(expect-growth constant)`. The tree can be a level deeper at
  the largest size, and the step allows a small rise.

## Documentation

- `docs/ui.adoc`: `Text`, `text_area`, and the cost of a key in each kind of
  field.
- `docs/controls.adoc`: keep a long text in a worker, and save it from there.
- `docs/architecture-views.adoc`: the revision, the table above, and Undo.
- Release notes: "`Ui.text_area` takes a `Text`. Wrap a `Str` in
  `Text.from_str`, and call `Text.to_str` where you save it."

## Examples

Contacts, To-Do and the starter use text areas and move to `Text`. The
starter's preset editor parses its text on each key. That parse moves to a
worker, which keeps the text by its edits and answers the errors to show. A
new key makes the answer to an older one stale, and the page drops it.
This is the first example that asks a worker again and again about one input,
so it uses `Preparation.keep` and shows `Worker.explain_not_kept` when the text
is not kept. The fixture-only entry for that name in `scripts/src/Repo.roc`
then goes.
`docs/background.adoc` shows this example.

## Open questions

- Unspecialized builds with Roc 0.1.0 copy a list on each write. The nodes
  here are small, so the copy has a fixed bound. Confirm it with the bench.
- NSTextView lays out text itself, and no count in the capture shows that
  work. Look at the turn times at the largest size once the counts are flat.

## Performance

- **What can grow:** Characters and lines in one text, the size of one edit,
  keys a second and the number of text areas. A key must not depend on the
  length of the text, and neither may a save.
- **Record:** A spec of the starter's preset editor for ordinary use, and
  `text.scm` in `bench/app` typing at three lengths up to 128,000 characters,
  at the start, middle and end, and saving once at each length. The roc-star `replace` suite keeps logarithmic
  growth.
- **Expected cost:** An accepted key is 1 turn, a payload the size of the edit
  and no command back. Allocations and bytes stay flat across the sizes, apart
  from the deeper tree. No request for the whole text outside composition,
  which the spec bounds. A save and a parse are one question each, with the same
  page allocations and command bytes at each length, and their pass over the
  text is in the worker.
- **Look for:** The host or the engine still comparing or copying the whole
  string, `to_str` or a parse run by an example on every key, the journal or
  the Undo history growing without limit, and `changes` falling back to reading
  the bytes.
- **Queries:** `turns` (payload and command bytes), `syncs`, `allocations`,
  `input_latency` and, for the starter's parse, `workers`. No count shows
  `NSTextView`'s own layout, so read turn times at the largest size.

The method is in [Show that it is
efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Done when

- [ ] A key, a save and a parse cost the page the same at 2,000 and at 128,000
  characters, and no example passes over a long text on the page.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull
  request names the largest costs that remain with their reasons, and the best
  improvement left out.
