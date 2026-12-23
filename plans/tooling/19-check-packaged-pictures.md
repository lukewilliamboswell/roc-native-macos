---
title: Name a damaged picture when an app is built
area: tooling
kind: feature
size: S
depends_on: []
needs_roc_signals_release: no
touches: [cli/Picture.roc (new), cli/App.roc, cli/Command.roc, docs/files.adoc, docs/tool.adoc]
---

Once this lands, `macos.roc build` reads each picture in `assets/` whole and stops at one that is damaged. The author learns the file and what is wrong with it before the app reaches anyone.

Today a truncated or changed picture can go unnoticed. The host ends an app with an error when a picture can't be read at all. But for a PNG that is cut short or has a changed byte, ImageIO can return a picture with a part missing and report no error. The app then shows it.

## Proposed API

No new command and no option. Every command that builds the app checks the pictures.

```
$ roc run macos build
assets/map.png is damaged: its data ends before the picture does. Export it again.
```

## The check

A module `cli/Picture.roc` takes the bytes of a file and answers `Ok`, or the reason in a value. It is pure Roc, so an author on Linux or Windows gets the same answer. The content of the file decides the format, and its name doesn't. Any other file passes, because an app ships other files too and AppKit reads more formats than these. But a file whose name ends as one of these formats does, and whose content is none of them, is an error: its start is damaged or its name is wrong.

| Format | What the check reads | What it can't tell |
|---|---|---|
| PNG | The signature, each chunk's length and CRC-32, the header first, some image data and the end chunk last | Whether the program that wrote it compressed the right pixels |
| JPEG | The start marker, the length of each segment, a frame with a size, a scan and the end marker | A changed byte in the compressed data, because JPEG has no checksum |
| GIF | The header, each block's length and the trailer | A changed byte in the compressed data |
| TIFF | The byte order, each directory, and that each strip or tile lies inside the file | A changed byte in the data |
| PDF | The header, and the end marker with the place of its index inside the file | A changed byte in a page |
| HEIC | The brand, the length of each box, and that each item lies inside the file | A changed byte in the compressed data |

The manual has this table, so that nobody takes a passed check of a JPEG for more than it is.

The check runs before Roc compiles, so the author does not wait for a build that then fails. All damaged files are named in one run, one sentence each. roc-zip has no public CRC-32, so the few lines for one stand beside the check.

## Host work

None. A picture that the host can't decode stays an error at the moment it is shown, because a file can change after the build.

## Modelling

Quint: none. There is no state.

roc-star: a property for each format. A valid small file passes, and the same file cut at any length fails. For PNG, a file with any one byte changed fails too.

## Tests

- `expect`s in `cli/Picture.roc` for each format: a valid file, one cut short, one with a wrong length, and for PNG a changed byte in each kind of chunk.
- `expect`s in `cli/Command.roc` for the sentence of each reason.
- The gate's `tool` stage builds an app with a damaged PNG, and sees the sentence and no app.

## Documentation

- `docs/files.adoc`, "Ship assets and an icon with an app": what `build` checks, with the table above.
- `docs/tool.adoc`, "Commands": that a build stops at a damaged picture.
- A line in the release notes.

## Examples

None. The pictures of the examples pass.

## Performance

- **What can grow:** the bytes of the pictures in `assets/`. The check reads each file once and visits each byte of a PNG once. For the other formats it goes from one length to the next.
- **Record:** nothing with the observatory, because no app code changes. A roc-star performance suite checks PNGs of three sizes.
- **Expected cost:** steps in proportion to the bytes, and no copy of the image data. The time is small beside the compile that follows.
- **Look for:** a list built for each chunk, and a table of the checksum built for each file.
- **Queries:** none.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance criteria

- [ ] `build` names each PNG that is cut short or has a changed byte, and builds nothing.
- [ ] `build` names a JPEG, GIF, TIFF, PDF or HEIC file whose form is broken.
- [ ] The manual says for each format what the check can't tell.
- [ ] The check runs on Linux and Windows.
- [ ] The performance suite shows that the steps grow no faster than the bytes, as "Performance" asks.
