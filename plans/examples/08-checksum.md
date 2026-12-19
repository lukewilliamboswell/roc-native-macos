---
title: Replace file-inspector with Checksum, an app that verifies downloads
area: examples
kind: docs
size: M
depends_on: ["Set the bar for examples and check its layout rules in the gate", "Move about, gallery, player and visualizer to tests/apps as fixtures", "Check pure Roc with roc-star correctness and performance suites", "Add Grants and refuse services an app did not declare", "Take roc-signals engine 0.10.0 and own the platform's services"]
needs_roc_signals_release: no
touches: [examples/checksum (new), examples/file-inspector (moved to tests/apps/files), docs/images/checksum.gif, docs/images/checksum.png, docs/files.adoc, docs/examples.adoc, docs/ui.adoc, docs/services.adoc, README.md, scripts/star.roc]
---

Checksum answers one question a person has after a download: is this the file its publisher made? The user drops a file, pastes the SHA-256 from the download page or drops the publisher's `SHA256SUMS` file, and reads `"Matches"` or `"Does not match"`. It replaces `examples/file-inspector`, which exercises `read_utf8`, `sha256`, `object_url`, and the save panel without a cohesive task and shows failures as `Str.inspect(err)`.

## What changes

`examples/file-inspector` moves whole to `tests/apps/files`, where `inspect.scm` keeps covering `read_utf8`, `sha256`, `object_url`, and the save panel (`Repo.fixture_apps`). `examples/checksum` is new and needs no new platform feature beyond engine 0.10.0:

- Header and grants: `app [main, grants]` with `grants = Grants.none` (checked with `expect Grants.check(grants) == Ok({})`; "Put the file picker, drop zone and Save behind Grants.files" later adds `Grants.files`).
- Drop zone (`Ui.drop_zone`) and `Choose Files…` button (`Ui.file_button`): each accepted `File` gets a monotonic `U64` row ID so dropping two files with the same basename from different directories keeps both rows distinct (`Engine.Rows.from_list` by row ID). Each file row shows its name, formatted size, and SHA-256 digest computed via `Engine.sha256`.
- Handle cap and I/O failures: if `Received.refused > 0` (past the 64-handle limit), a banner explains `"Could not open N files because at most 64 files can be held at once."` If `Engine.sha256` fails (`FileFailed`), the row shows `"Could not be read"` rather than `Str.inspect(err)`.
- `"Expected"` digest field: accepts spaces, line breaks, and uppercase ASCII hex; anything else is refused inline with an actionable message (`"A SHA-256 is 64 letters and digits; this has 61."` or `"Expected hex digits (0–9, a–f); found '?'."`).
- Sum-list files (`SHA256SUMS`, or `.sha256` / `.sha256sum`): read via `Engine.read_utf8` (bounded at 256 MiB) in GNU (`<hex>  <name>`, `<hex> *<name>`) and BSD (`SHA256 (<name>) = <hex>`) formats. Corrupt/binary sum files (`InvalidUtf8`, `EmptyList`, `MalformedLine`, or `TooLarge`) keep existing file digests intact and display a one-sentence error naming the fault and line number. Each hashed file is matched by basename via an O(N) `Dict` index rather than linear scanning.
- Verdict on each row in words and a symbol: `"Matches"`, `"Does not match"` (showing both digests stacked with the first differing hex digit marked), `"Not in the list"`, `"Checking…"`, or `"Could not be read"`.
- Summary line (`"3 of 4 match"`), designed empty state telling the user what to drop, and `Save Report…` writing verdicts as CSV with roc-parser via `Engine.command(File.save(...))` (`Files.save_file` once "Report a save's outcome with `Files.save_file`" lands).
- `logic/main.roc` (`package [Digest, Sums, Verdict] {}`, zero `pf.` imports):
  - `logic/Digest.roc`: opaque `Digest :: Str` with `from_str : Str -> Try(Digest, [WrongLength({ expected : U64, actual : U64 }), InvalidHex({ index : U64, char : Str })])`, `to_str : Digest -> Str`, `first_diff : Digest, Digest -> [Identical, DiffersAt(U64)]`, `is_eq : _`, `to_hash : _`.
  - `logic/Sums.roc`: `SumEntry := { name : Str, digest : Digest, mode : [Text, Binary] }`, `parse : List(U8) -> Try(List(SumEntry), [InvalidUtf8, EmptyList, MalformedLine({ line : U64, reason : Str })])`, `render : List(SumEntry) -> Str`, `to_dict : List(SumEntry) -> Dict(Str, Digest)`. Refuses invalid UTF-8 at the door with `InvalidUtf8`.
  - `logic/Verdict.roc`: `FileOutcome : [Pending, Hashed(Digest), ReadError(Str)]`, `MatchState : [WaitingForExpected, Matches, Mismatch({ actual : Digest, expected : Digest, diff_at : U64 }), NotInList, Unreadable(Str)]`, `evaluate`, `summary`, `format_report`.
- `assets/icon.png` (1024x1024 PNG), `macos.json` (naming the app `"Checksum"`), `README.md` (at most 40 lines), and `tests/fixtures/`: two small files, their `SHA256SUMS`, a copy of one with a byte changed, and a malformed/non-UTF-8 sum file.
- Top-level `##` doc comments explaining what a `File` handle is and why the app never holds paths or file bytes, why the digest runs in the host (`Engine.sha256`), how `MatchState` maps to row text, and where to support another digest algorithm.

Checksum is the app for files and for the Finder, and carries these features when they land:

| Feature | From |
|---|---|
| Hundreds of files in one drop; Open… on Command-O; save outcome reporting | "Hold files by descriptor and raise the handle cap to 4096", "Open the files panel from a menu or shortcut with `Files.pick_files`", "Report a save's outcome with `Files.save_file`" |
| Folder tree verification, `Create Checksums…`, Trash failed download, recent folders | "Add folder handles: choose a folder, list it and open its children", "Add Ui.outline for trees and tree tables", "Write, copy, rename and delete files inside a chosen folder", "Bookmark a folder so an app can reopen it in a later launch" |
| Mail promised drops, Finder pasted files, Space Quick Look | "Accept promised files on a drop zone", "Deliver files pasted with Edit > Paste to a files handler", "Preview files in Quick Look" |
| Open With from Finder, Copy SHA-256, Reveal in Finder, Open Recent, pasteboard watch | "Declare URL schemes and document types in `macos.json`", "Deliver the URLs and files macOS asks an app to open", "Copy text, HTML, images and files to the pasteboard", "Open URLs and files in other apps, and reveal files in Finder", "Record opened files in the system's recent documents", "Read the pasteboard and watch it for changes" |
| `Check Signature` (`/usr/bin/codesign`, `/usr/sbin/spctl`) | "Run other programs from a worker task with `Cmd`", "Simulate programs in a spec with process fixtures" |
| Streaming worker hash with progress, rate, Stop, and `memory_limit` | "Stream updates from a worker task to the page", "Stop a job that outgrows its `memory_limit`" |
| Locale-formatted sizes/times | "Port Format with its locale presets", "Report the user's number and currency conventions to Format" |

Checksum does not print (Harbourline does) and does not show raw file contents, a hex view, or object URLs (`tests/apps/files` keeps those).

A use in the table above is written by whichever of its two issues lands second: this one where the feature exists by then, the feature's issue where this app does.

## Host work

None.

## Modelling

Quint: none. No host state machine changes.

roc-star, over `logic/` (registered in `scripts/star.roc`):

- `examples/checksum/tests/star/correctness.roc`:
  - `Digest.parse` returns a `Digest` or typed error for any text without crashing; accepts any 64-digit hex string in mixed case with arbitrary ASCII whitespace and normalizes to 64 lowercase hex digits.
  - `Sums.parse` returns entries or a typed error for any byte sequence (including invalid UTF-8 and partial lines) without crashing; `Sums.parse(Sums.render(entries).to_utf8()) == Ok(entries)` for filenames containing spaces, parentheses, and a leading `*`.
  - `Verdict.evaluate`: `Matches` holds iff the expected and actual digests match; summary counts sum to file count; `diff_at` is the exact first differing nibble index (`0..63`).
- `examples/checksum/tests/star/perf.roc`: `Sums.parse` over 250 to 16,000 lines (`max_growth: Linear`), and matching 250 to 16,000 files against a 16,000-entry sum file (`max_growth: NLogN`, catching O(N^2) linear lookup), with `expect` bounds.

## Tests

- Save Report writes one header and a row per verified file with roc-parser's `CSV.encode`. Name the tested release in the app header and explain the pin. Follow Contacts' `Csv.safe_cell` before encoding every field, prefixing `=`, `+`, `-`, `@`, tab and carriage return with an apostrophe. Test the exported bytes for quoted names, embedded line breaks and formula prefixes.
- Specs: `empty` (designed empty state), `paste-match`, `paste-mismatch`, `not-a-digest`, `sums-file` (4 files against `SHA256SUMS`: 3 match, 1 tampered), `bad-sums` (corrupt/invalid UTF-8 sum file shows refusal sentence), `not-listed`, `report` (saved CSV header, quoting and formula-safe cells), `keyboard`, and `demo.scm` (recording `docs/images/checksum.gif` for root `README.md` only and `docs/images/checksum.png` via `(screenshot ...)` for `examples/checksum/README.md` and `docs/files.adoc`). At least one spec stays portable (`Spec.portable`).
- `tests/apps/files` keeps `inspect.scm` (`Repo.fixture_apps`, run by `fixtures` stage).
- Unit `expect`s with `##` doc comments in `logic/{Digest,Sums,Verdict}.roc` and `src/main.roc` (`roc test`).

## Documentation

- `examples/checksum/README.md`, new and at most 40 lines: what Checksum is for, `docs/images/checksum.png`, run/test commands, and link to `docs/files.adoc`.
- `docs/files.adoc`: new section `[#work-with-files]`, `"Work with files the user gives the app"` (how-to, `// spec: examples/checksum/tests/specs/sums-file.scm`), including code from `examples/checksum` covering `Ui.drop_zone`, `Ui.file_button`, `Engine.sha256`, `Engine.read_utf8`, and saving a report, explaining why a `File` is a handle so a 4 GiB disk image never enters page memory.
- `docs/ui.adoc` (`Ui.file_button`, `Ui.drop_zone`) and `docs/services.adoc` (`"Files"`): replace `file-inspector` links with links to `docs/files.adoc#work-with-files`.
- `docs/examples.adoc` (reference): Checksum row with purpose, keys (`Cmd-O`, `Return`), what its code teaches, and link to `docs/files.adoc`.
- `README.md`: Checksum tile (`docs/images/checksum.gif`) replaces `file-inspector`.
- Release notes: "The `file-inspector` example is replaced by Checksum, which verifies downloads. The old screen moves to `tests/apps/files`."

## Examples

This is the example, Checksum (`examples/checksum`). Its code teaches files as handles: streaming a digest, reading text, saving a report, and turning every outcome into plain words.

## Decisions

- **Use `Dict` indexing in `logic/Sums.roc` for sum-file matching**: Index parsed `SHA256SUMS` entries by filename in a `Dict` (`O(N log N)` build + lookup) instead of scanning the list per dropped file, so verifying hundreds or thousands of files never turns quadratic.
- **Key file rows by monotonic `U64` row ID rather than filename**: Two dropped files from different directories can share a filename; keying `Engine.Rows.from_list` by assigned row ID keeps both rows visible while still matching each against `SHA256SUMS` by name.

## Acceptance Criteria

- [ ] `examples/file-inspector` is moved to `tests/apps/files` with `inspect.scm` passing in `blueprint run check -- fixtures`.
- [ ] `examples/checksum/logic/{Digest,Sums,Verdict}.roc` (zero `pf.` imports) implement strict `Digest` opaque parsing, GNU/BSD UTF-8 `Sums` parsing/rendering, and `Dict`-indexed `Verdict` evaluation with `##`-documented `expect`s.
- [ ] `examples/checksum/src/main.roc` exports `grants = Grants.none`, keys file rows via `Engine.Rows.from_list` by row ID, handles corrupt/non-UTF-8/oversized sum files and handle-cap refusals with actionable text, and includes `##` doc comments.
- [ ] `examples/checksum/{macos.json,README.md,assets/icon.png}` and `tests/fixtures/` pass `Repo.example_problems` (README <= 40 lines, icon 1024x1024 PNG).
- [ ] `examples/checksum/tests/star/correctness.roc` and `perf.roc` (`Sums.parse` `Linear`, file matching `NLogN`) pass under `scripts/star.roc` and `macos.roc star`.
- [ ] Specs `empty`, `paste-match`, `paste-mismatch`, `not-a-digest`, `sums-file`, `bad-sums`, `not-listed`, `report`, `keyboard`, and `demo` pass under `blueprint run check -- examples` (at least one portable spec), refreshing `docs/images/checksum.{gif,png}`.
- [ ] `docs/files.adoc`, `docs/ui.adoc`, `docs/services.adoc`, `docs/examples.adoc`, and `README.md` are updated and pass `blueprint run check -- manual`, `blueprint run docs`, and `blueprint run check`.

## References

- GNU coreutils, `sha256sum`: https://www.gnu.org/software/coreutils/manual/html_node/sha2-utilities.html
- This repository: `examples/file-inspector/src/main.roc`, `platform/Ui.roc` (`file_button`, `drop_zone`).
