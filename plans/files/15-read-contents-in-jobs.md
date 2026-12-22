---
title: Read a file's contents in jobs only
area: files
kind: fix
size: M
depends_on: ["Hold files by descriptor and raise the handle cap to 4096", "Keep a `File` between launches"]
needs_roc_signals_release: no
touches: [platform/FileInternal.roc, platform/HostEffects.roc, platform/Engine.roc, platform/Ui.roc, host/effects/FileService.swift, host/tests/, examples/starter, examples/checksum, examples/releases, examples/contacts, tests/apps/files, tests/apps/workers, bench/app, cli/Bundle.roc, docs/services.adoc, docs/files.adoc, docs/first-app.adoc, docs/architecture-services.adoc, docs/wire-numbers.adoc]
---

No page holds the bytes of a file it only wanted to look at. Today `read_bytes` and `read_utf8` bring up to 256 MiB to the page in one answer. The page's heap takes a copy, UTF-8 is checked there, and the app parses the text there too, all on the main thread. A job can already read, decode and parse the same file and answer with what the window shows. So the page's two forms go, and there is one way to read contents.

## Proposed API

Removed: `File.read_bytes`, `File.read_utf8`, and their names in `Engine` and `HostEffects`. `sha256` and `object_url` stay, because their answers are short whatever the file's size.

Changed, in a job:

```roc
## The most a whole read takes into the job. A larger file answers
## `TooLarge` before anything is read. Read it with `chunks`.
ReadProps := { max_bytes : U64 ?? 8_388_608 }

contents! : File, ReadProps => Try(List(U8), [Unreadable, TooLarge])
contents_utf8! : File, ReadProps => Try(Str, [Unreadable, InvalidUtf8, TooLarge])
```

No other form is added. A file is an ordinary input of a task:

```roc
words : Worker.Task(File, List(Line), [Unreadable, InvalidUtf8, TooLarge])
words = Worker.task({
	name: "example.org/words",
	run!: |file| {
		text = file.contents_utf8!({ max_bytes: 262_144 })?
		Ok(Words.parse(text))
	},
})
```

The page asks and gets lines. A short form for the page, such as a request that answers text up to 64 KiB, was the other choice. It would save three lines, and its next use would be to parse the text where it arrived. The default of 8 MiB is the one that a small HTTP answer has. A file with more is data to stream: `chunks` gives an `Iter` of its bytes, and `read!` reads one range, such as the first 200 bytes for a preview.

## Host work

Request kind 11 and answer tags 16 and 17 go, with `FileService.read`, and `docs/wire-numbers.adoc` lists them as free. `ROC_MAX_FILE_BYTES` stays, because it also bounds the other file services. `contents!` compares the length that the host holds with `max_bytes` before it allocates. The read itself is the hosted read that jobs use today, with its version check.

## Callers

| Where | Today | After |
|---|---|---|
| Music, `src/Words.roc` | reads lyrics on the page and parses them there | a job answers the parsed lines |
| Music, `src/Editor.roc` | reads a preset and parses it there | a job answers the preset or its first error |
| Checksum | reads a list of up to 256 MiB, and looks up names in it | the page keeps the list's `File`. A job reads it with `chunks` and answers the digests for the names shown. Files added later ask again for their names alone |
| Releases, the jobs that read a page of answers | `contents_utf8!()` | the same call with a `max_bytes` that fits the page they asked for, because it can pass 8 MiB |
| Contacts import | `contents!()` | its reading in chunks, or an explicit `max_bytes` until that has landed |
| `tests/apps/files` | reads the start of a file on the page | a job calls `read!` |
| `files` in `bench/app`, one whole read | `read_bytes` | a job, with the same bytes read |

"Send only what changed when a person types" builds on this, because its long texts and the starter's presets start as files that a job reads.

## Modelling

Quint: none is added. The request's cancel and delivery rules are the worker pool's.

roc-star: `tests/star/files/correctness.roc` drops the two answers' codecs. A workload for `contents_utf8!` over simulated files is not useful, because the read is the host's.

## Tests

- `tests/apps/files`: a job reads a file of exactly `max_bytes`. One byte more answers `TooLarge`, and the capture shows no `file-read-bytes` for it.
- A text file that is not UTF-8 answers `InvalidUtf8` from the job, and a file changed since it was chosen answers `Unreadable`.
- Checksum's specs keep what they assert. A new one adds a file after the list and gets its verdict.
- Music's lyrics and preset import specs keep what they assert, with `(await-work)`.
- The compiler refuses `file.read_utf8`, so nothing else can be left behind.

## Documentation

- `docs/services.adoc`, "Files" and "Workers" (reference): the two reads, `TooLarge` and the default.
- `docs/files.adoc` (how-to): "Read a file you were given", one task with a file as its input.
- `docs/first-app.adoc`: the sentence that lists what acts on a `File`.
- `docs/architecture-services.adoc` and `docs/wire-numbers.adoc`: kind 11 and tags 16 and 17 go.
- Release notes: "Read a file's contents in a job. `read_bytes` and `read_utf8` are gone, and `contents!` takes a `max_bytes`."

## Examples

Music and Checksum, as the table says. `cli/Bundle.roc` is regenerated for Music.

## Performance

- **What can grow:** the size of a file, the files read at once, and what a person sees of them. The page's part must depend on what it shows and never on the file.
- **Record:** the specs of Music, Checksum and `tests/apps/files`, and a scenario in `bench/app` that reads a file of three sizes in a job and answers its first line.
- **Expected cost:** one request and one answer turn for each read. The page's allocations and the answer's bytes are the same at all three sizes, and `file-read-bytes` is the file's length once. Checksum's answer grows with the names shown. A file added to it reads the list again, once in a job.
- **Look for:** a job that answers the whole text, a `File` read once for each name, a whole read where `chunks` would hold one chunk, and `max_bytes` raised to hide a large read.
- **Queries:** `workers`, `effects`, `turns` and `allocations`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `read_bytes`, `read_utf8`, kind 11 and tags 16 and 17 are gone from the platform, the host and the manual.
- [ ] `contents!` and `contents_utf8!` take `max_bytes` and answer `TooLarge` before they read.
- [ ] Every caller in the table reads in a job, and its page receives only what it shows.
- [ ] The tests above and `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
