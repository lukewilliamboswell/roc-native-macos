---
title: Open a packaged asset as a `File`
area: files
kind: feature
size: S
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Files.roc, host/Files.swift, host/Assets.swift, host/Effects.swift, host/tests, tests/star/files, docs/ui.adoc, docs/architecture-services.adoc, examples/starter, cli/Bundle.roc (regenerated), tests/apps/assets, docs/files.adoc]
---

An app can open a file it ships in `assets/` as a `File` and then do with it whatever it does with a file the user picked: read it, hash it, send it to a worker job, save a copy. That is how an app ships data too large or too binary to compile in, such as a reference database, a word list or sample documents. Today a packaged file can only be shown as an image (`Ui.asset_image`, `platform/Ui.roc:666-671`) or played (`Audio`'s `LoadAsset`, `platform/Audio.roc:34-37`), and other data is compiled into the program with `import "…" as` (`docs/apps.adoc:430-434`), which puts every byte of it in the page's memory.

## Proposed API

Added to `Files`:

```roc
	## `InvalidName` is a name that is empty or has an empty, `.` or `..`
	## segment. `NotFound` is a name with no file in the app's assets.
	AssetError : [InvalidName, NotFound, TooManyHandles, Unavailable, Refused]

	## Open a file the app ships in its `assets/` directory, named as
	## `Ui.asset_image` names an image: `"words.txt"`, `"data/catalogue.db"`.
	open_asset : Str -> Engine.Ask(Engine.File, AssetError)
```

```roc
Engine.watch_latest(
	cells.catalogue_name.signal(),
	|name| [Files.open_asset(name)],
	Engine.react(|_, answer| match answer {
		Ok(file) => [cells.catalogue.set(Ready(file))]
		Err(_) => [cells.catalogue.set(Missing)]
	}),
)
```

Windows has `Files.open_asset` too. Two things differ. Windows names an asset by an alias declared in `assets.json`; here the name is the file's path inside `assets/`, as the image and audio forms already take it. And Windows requires `Grants.files`, because it opens assets through its open-by-path service; here no grant is needed, since `Grants.files` is about the user's files and an app may always read what it ships.

## Host work

The request is a service kind in the files range whose body is the name. On the main thread the host resolves it with `Assets.lookup` (`host/Assets.swift`), which already refuses a name that leaves the assets directory, makes the file's entry as it does for a picked file, and mints a handle. The answer is sent one main-queue task later, as a storage read's is, so a cancel in the same batch still wins.

- A name `Assets.lookup` refuses is `InvalidName`; Roc applies the same rule before sending, so the host's check only ever catches a request Roc did not build.
- A missing file or a directory is `NotFound`. A missing image is a fatal error today because a view has no way to report it; a request has.
- With no free handle the answer is `TooManyHandles`.

The file is an ordinary entry with a lasting place, so a job can read it and `Sqlite.open_readonly_file!` can open it. It is read-only: its entry is marked as an asset, and `Files.replace_file` on it answers `NotReplaceable`.

`macos.roc build` already copies `assets/` into the bundle (`cli/App.roc:111`), so the tool does not change. No symbol is new. A sandboxed app reads its own bundle without an entitlement.

## Modelling

Quint. This issue adds no state machine: the request is answered from one main-thread step that mints one handle, which `models/handle_table.qnt` covers.

roc-star. The `files` family gains:

- `tests/star/files/correctness.roc`, target `asset-names`. `open_asset` refuses a name as `InvalidName` exactly when it is empty or one of its `/`-separated segments is empty, `.` or `..`, and sends every other name unchanged. The suite's saved examples are also the table the host's unit test runs against `Assets.lookup`, so the two rules cannot drift. The answer's decoder is total.
- `tests/star/files/perf.roc`, workload `asset name`: the check is `Linear` in the name's bytes.

## Tests

Specs open real files from an app's `assets/`; nothing is simulated. Music's launch spec shows the default song queued from its packaged file. The cases with no task are specs of the fixture `tests/apps/assets`: a name in a subdirectory, a missing name (`NotFound`), and `"../src/main.roc"` (`InvalidName`).

## Documentation

`docs/files.adoc`, "Work with files and folders", is the how-to chapter.

- `docs/ui.adoc`, "Effects", the Files entry (reference): `Files.open_asset`, the name rule, each error, and that an asset is read-only.
- `docs/files.adoc`, "Ship data with an app" (how-to): when to compile a file in with `import` (small text the page needs at once) and when to ship it in `assets/` and open it (large or binary data, and anything a worker job reads), with Music's default song as the worked case. `docs/files.adoc`, "Ship assets and an icon with an app", links to it.
- `docs/architecture-services.adoc`, "Files" (explanation): assets as a fourth source of handles, after the panel, the drop and a job's answer.
- Release notes: "`Files.open_asset` opens a file shipped in `assets/` as a `File`."

## Examples

Music (`examples/starter`). Its default song ships as a sound file in `assets/` and is opened with `Files.open_asset` at launch. The song then enters the queue as a `File`, by the path a dropped song takes, and the queue's separate case for a packaged song (`Bundled`, `examples/starter/src/Media.roc:68`) goes.

That is what the code teaches: the app's own song and the listener's enter by one path, so that path is exercised on every launch. The comment at the site says when compiling a file in is still the better choice, as the default song's lyrics are. `cli/Bundle.roc` is regenerated.

## References

- Windows: `platform/Files.roc` (`open_asset`), `docs/apps.adoc` ("Open packaged assets", "Declare packaged assets").
- `host/Assets.swift` (`lookup`, the directories searched), `docs/apps.adoc:430-434`.
