---
title: Replace file-inspector with Checksum, an app that verifies downloads
area: examples
kind: docs
size: M
depends_on: ["Set the bar for examples and check its layout rules in the gate", "Move about, gallery, player and visualizer to tests/apps as fixtures", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [examples/checksum (new), examples/file-inspector (moved to tests/apps/files), docs/images/checksum.gif, docs/files.adoc, docs/examples.adoc, docs/ui.adoc, README.md, scripts/star.roc]
---

Checksum answers one question a person has after a download: is this the file its publisher made? The user drops a file, pastes the SHA-256 from the download page or drops the publisher's `SHA256SUMS` file, and reads "Matches" or "Does not match". It replaces `examples/file-inspector`, which exercises the same effects on a screen with no task: a list of picked files, an "Inspect" button on each row, 200 bytes of preview, and a row showing a `blob:` URL (`examples/file-inspector/src/main.roc:136`, `:177`). Its failures are shown as inspected Roc values (`:153`, `:170`, `:183`).

## What changes

`examples/file-inspector` moves whole to `tests/apps/files`, where its `inspect` spec keeps running as coverage for `read_utf8`, `sha256`, `object_url` and the save panel. `examples/checksum` is new and needs no new platform feature:

- A drop zone and a Choose Files… button (`Ui.drop_zone`, `Ui.file_button`). Each file becomes a row with its name, its size and its digest, computed by `Engine.sha256` as soon as the file arrives.
- An "Expected" field. Pasting a digest compares it with every row. Spaces, line breaks and upper case in the pasted text are accepted; anything that is not 64 hexadecimal digits is refused with "A SHA-256 is 64 letters and digits; this has 61."
- A dropped file named `SHA256SUMS`, or ending `.sha256` or `.sha256sum`, is read as a checksum list (`Engine.read_utf8`) in the GNU and BSD formats. Each file is then matched by name.
- A verdict on each row in words and a symbol: "Matches", "Does not match" with the two digests one above the other and the first differing digit marked, "Not in the list", "Could not be read".
- A summary line, "3 of 4 match", and a designed empty state that says what to drop.
- Save Report…, which writes the verdicts as text through the save panel (`Files.save_file`).
- Comments that explain what a file handle is and why the app never holds a path or the bytes, why the digest is asked of the host, how one outcome type becomes the words on a row, and what to change to check another kind of digest.
- `assets/icon.png`, `macos.json`, a short `README.md`, and fixtures: two small files, their `SHA256SUMS`, and a copy of one with a byte changed.

Checksum is the app for files and for the Finder. It carries these when they land:

| Feature | From |
|---|---|
| Hundreds of files in one drop; Open… on Command-O; a report save that says how it ended | "Hold files by descriptor and raise the handle cap to 4096", "Open the files panel from a menu or shortcut with `Files.pick_files`", "Report a save's outcome with `Files.save_file`" |
| A whole folder verified, shown as a tree; Create Checksums…; a failed download moved to the Trash; recent folders | "Add folder handles: choose a folder, list it and open its children", "Add Ui.outline for trees and tree tables", "Write, copy, rename and delete files inside a chosen folder", "Bookmark a folder so an app can reopen it in a later launch" |
| Attachments dragged from Mail, files pasted from Finder, Space to preview | "Accept promised files on a drop zone", "Deliver files pasted with Edit > Paste to a files handler", "Preview files in Quick Look" |
| Open With from Finder, Copy SHA-256, Show in Finder, Open Recent | "Declare URL schemes and document types in `macos.json`", "Deliver the URLs and files macOS asks an app to open", "Copy text, HTML, images and files to the pasteboard", "Open URLs and files in other apps, and reveal files in Finder", "Record opened files in the system's recent documents" |
| A digest copied from a download page filled in when the app comes forward | "Read the pasteboard and watch it for changes" |
| Check Signature, which runs `/usr/bin/codesign` and `/usr/sbin/spctl` on a dropped app or disk image and reports who signed it | "Run other programs from a worker task with `Cmd`", "Simulate programs in a spec with process fixtures" |
| A progress bar, a rate and Stop while a large file is hashed, under a memory limit | "Stream updates from a worker task to the page", "Stop a job that outgrows its `memory_limit`" |
| Sizes and times in the user's format; the report as CSV | "Port Format with its locale presets", "Report the user's number and currency conventions to Format", "Name packages in the platform and document how an app uses one" |

Its jobs arrive with those issues, and today's version has none: the digest is the host's work (`Engine.sha256`). The hashing job streams its progress, stops on Stop and runs under a memory limit. Check Signature is a job that starts a program and waits for it, with a timeout.

It does not print (Harbourline has printing), and it does not show a file's contents, a hex view or an object URL. Those stay in `tests/apps/files`. The collections area's `examples/outliner` and the workers area's `examples/network-utility` are folded into this app: the folder tree is its tree table, and checking a download's signature is its use for running a program.

A use in the table above is written by whichever of its two issues lands second: this one where the feature exists by then, the feature's issue where this app does. The earlier of the two covers itself in its fixture, and both say so.

## Host work

None.

## Modelling

Quint: none. No host state machine changes.

roc-star, over `logic/`, which holds `Digest` (reading a pasted digest), `Sums` (reading and writing a checksum list) and `Verdict` (matching files to expectations, and the report):

- `examples/checksum/tests/star/correctness.roc`: `Digest.parse` answers a digest or a reason for any text and never crashes; it accepts every 64-digit digest in either case with any white space around or inside it, and its answer is always 64 lower-case digits; `Sums.parse` answers for any bytes; a list written by `Sums.render` parses back to the same names and digests, for names with spaces and a leading `*`; `Verdict.of` is `Matches` exactly when the two digests are equal; the summary's counts add up to the number of files; the first differing digit it marks is the first index where the digests differ.
- `examples/checksum/tests/star/perf.roc`: `Sums.parse` over 250 to 16,000 lines, `max_growth: Linear`; matching 250 to 16,000 files against a list of the same length, `NLogN`, which fails a version that searches the list once a file.

## Tests

Specs: `empty` (the empty state's dump), `paste-match`, `paste-mismatch`, `not-a-digest`, `sums-file` (four files against the fixture list: three match, one is changed), `not-listed`, `report` (the saved text), `keyboard`, and `demo.scm`. `tests/apps/files` keeps `inspect.scm`.

## Documentation

- `examples/checksum/README.md`, new and short: what the app is for, its picture, the two commands that run it, a link to the how-to.
- `docs/files.adoc`: a new section, "Work with files the user gives the app" (how-to), written against Checksum with its fixtures: take a dropped file, ask for its digest, read a text file, save a report. It says that a file is a handle and the digest is the host's work, so a 4 GiB disk image never enters the page.
- `docs/ui.adoc`, "Effects" (reference): where `Ui.file_button` and `Ui.drop_zone` name `file-inspector` they link to the how-to.
- `docs/examples.adoc` (reference): the app's row, with what it is for, its keys and a link to the how-to.
- `README.md`: the tile.
- Release notes: "The file-inspector example is replaced by Checksum, which verifies downloads. The old screen is the fixture `tests/apps/files`."

## Examples

This is the example, Checksum (`examples/checksum`). Its code teaches files as handles: a digest, reading text, saving, and each outcome put in words. The files, desktop and workers drafts name it already; where one still says `file-inspector`, it means this app, and its contrived cases go to `tests/apps/files`.

## References

- GNU coreutils, `sha256sum` (the list format): https://www.gnu.org/software/coreutils/manual/html_node/sha2-utilities.html
- `examples/file-inspector/src/main.roc`; `platform/Ui.roc:746-775` (file button and drop zone).
