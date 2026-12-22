---
title: Open a packaged asset as a `File`
area: files
kind: feature
size: S
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Hold files by descriptor and raise the handle cap to 4096", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Files.roc, platform/FileInternal.roc, host/effects/Files.swift, host/effects/FileService.swift, host/elements/Assets.swift, host/effects/Effects.swift, host/core/HandleTable.swift, host/core/Requests.swift, host/tests/AssetLookupTests.swift, tests/star/files/, examples/starter, cli/Bundle.roc, tests/apps/assets, docs/services.adoc, docs/files.adoc, docs/architecture-services.adoc, docs/wire-numbers.adoc, docs/search-config.tsv]
---

An app can open a file it ships in `assets/` as an `Engine.File` and then do with it whatever it does with a file the user picked: read it, hash it, send it to a worker job, or save a copy. That is how an app ships data too large or too binary to compile in, such as a reference database, a word list, or sample audio. Today a packaged file can only be shown as an image (`Ui.asset_image` in `platform/Ui.roc`) or played (`Audio.LoadAsset` in `platform/Audio.roc`), while other data is compiled into the executable with `import "…" as`, putting every byte in the page's memory.

## Proposed API

Added to `platform/Files.roc` (backed by `platform/FileInternal.roc`):

```roc
	## `InvalidName` is a name that is empty, exceeds 1024 UTF-8 bytes,
	## contains NUL or `\`, starts or ends with `/`, or has an empty,
	## `.`, or `..` segment. `NotFound` is a name with no regular file in
	## the app's `assets/` directory.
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

Windows has `Files.open_asset` too, with two differences: Windows names an asset by an alias declared in `assets.json`, whereas here the name is the relative path inside `assets/` just as `Ui.asset_image` and `Audio` take it; and Windows requires `Grants.files`, whereas here no grant is needed (`Authority.free`) because an app may always read the assets it ships.

## Host work

The request uses `SERVICE_FX` `204` (`open_asset`), recorded in `docs/wire-numbers.adoc`, with `Authority.free` in `ServiceTable` (`host/effects/Effects.swift`). Its request body encodes `name:str`, and its final answer envelope (`terminal = 1`) carries:

- on success: dedicated asset-file tag `23` (avoiding collision with `file URL` `19`), `nhandles = 1`, and `body = size:u64 name:str mime:str`;
- on error: tag `13` (`FileFailed`) with `u8` reason code (`1` `InvalidName`, `2` `NotFound`, `3` `TooManyHandles`, `4` `Unavailable`, `5` `Refused`).

Before sending the request, Roc validates `name` with one pure predicate (`is_valid_asset_name`): non-empty, at most `1024` UTF-8 bytes, no NUL (`\0`) or backslash (`\`), no leading or trailing `/`, and no `/`-separated segment equal to `""`, `"."`, or `".."`. Invalid names fail immediately in Roc as `InvalidName` without calling the host.

On `@MainActor`, `FileService` handles the request (`host/effects/FileService.swift`):

1. Re-validates `name` with the same rule through `Assets.lookup(name)` (`host/elements/Assets.swift`), returning `InvalidName` if malformed (only reachable if bypassed on the wire).
2. Resolves the path inside `Assets.directory`; opens the descriptor with `open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)` and checks `fstat(fd, &info)` for `S_ISREG` (`0o100000`), returning `NotFound` if missing, a directory, a symlink, or a special file.
3. Builds a `FileEntry` marked read-only (`isAsset = true`) and mints a handle in `Host.pageHandles` (`HandleKind.file`), returning `TooManyHandles` if the 4,096-slot table is full (closing the descriptor cleanly on failure).
4. Posts the answer one main-actor task later via `Host.post` / `Requests` so a `CANCEL` in the same batch still wins (`invNoAnswerAfterCancel`, and if cancelled before delivery, retires/releases the minted handle slot immediately).

The opened `FileEntry` works anywhere a picked `File` works (`Files.chunks`, `Sha256`, `Worker` jobs, `Sqlite.open_readonly_file!`), while `isAsset = true` ensures `Files.replace_file` returns `NotReplaceable` and `Files.bookmark` returns `NotWholeFile`.

`cli/App.roc` already copies `assets/` into `.app/Contents/Resources/assets/` and `.macos/assets/`, so the build tool does not change. No new symbol joins `host/interfaces.json`. A sandboxed app reads its own bundle resources without an entitlement.

## Modelling

Quint. None: the request runs synchronously on `@MainActor` in one turn to mint a single file handle, which `models/handle_table.qnt` (`FileHandleModel`) and `models/service_requests.qnt` (`Requests`) already cover.

roc-star. The `files` family gains:

- `tests/star/files/correctness.roc`, target `asset-names`: for arbitrary strings, `open_asset` refuses `name` as `InvalidName` iff `name` is empty, `> 1024` UTF-8 bytes, contains `\0` or `\`, starts/ends with `/`, or has an empty, `.`, or `..` segment, and sends every other name unchanged. Exported test vectors from this suite double as the table `host/tests/AssetLookupTests.swift` runs against `Assets.lookup` so the Roc and Swift checks cannot drift. The answer decoder is total across arbitrary byte payloads.
- `tests/star/files/perf.roc`, workload `asset name`: name validation declares `max_growth: Linear` across 16 to 1,024-byte names.

## Tests

Specs open real files from an app's `assets/` directory:

- Music's launch spec queues the default song from its packaged asset file.
- `tests/apps/assets` adds specs covering a nested asset (`"data/note.txt"`), a missing name (`NotFound`), a symlink inside `assets/` (`NotFound` via `O_NOFOLLOW`), and `"../src/main.roc"` / `""` (`InvalidName`).
- `host/tests/AssetLookupTests.swift` verifies the shared name vector table, `O_NOFOLLOW` rejection, and `TooManyHandles` descriptor cleanup.

## Documentation

- `docs/services.adoc` ("Files", reference): document `Files.open_asset`, `AssetError`, the asset-name grammar, and that packaged assets are read-only and grant-free.
- `docs/files.adoc` ("Ship data with an app", how-to): explain when to compile text in with `import` versus shipping binary/large data or worker inputs in `assets/` and opening them with `Files.open_asset`, using Music's default song as the worked example, linked from "Ship assets and an icon with an app".
- `docs/architecture-services.adoc` ("Files", explanation): list packaged assets as a fourth source of `File` handles alongside panels, drops, and worker outputs.
- `docs/wire-numbers.adoc`: record `SERVICE_FX` `204` (`open_asset`) and move answer tag `23` from reserved to active.
- `docs/search-config.tsv`: add `open_asset` and `AssetError`.
- Release notes: "`Files.open_asset` opens a file shipped in `assets/` as an `Engine.File`."

## Examples

Music (`examples/starter`) ships its default song in `assets/` and opens it with `Files.open_asset` at launch. The song enters the queue through the same `Engine.File` path as a dropped song, removing the separate `Bundled` branch from `examples/starter/src/Media.roc`. Comments explain why audio uses `open_asset` while small lyrics text stays compiled in with `import`. `cli/Bundle.roc` is regenerated via `blueprint run check -- tool --update`.

## Performance

- **What can grow:** the asset's bytes, the assets opened and the handles held. Opening an asset must not depend on its size or on how many files `assets/` holds.
- **Record:** Music's launch spec and `tests/apps/assets`. Add a scenario in `bench/app` that opens a 64 KiB, a 4 MiB and a 64 MiB asset. The `asset name` workload in `tests/star/files/perf.roc` checks linear validation.
- **Expected cost:** one request and one answer turn, one `open` and one `fstat`, and no bytes of the file read. Command bytes, allocations and footprint are equal at all three sizes. An app that reads nothing does no more work.
- **Look for:** the file read to find its size or type, the asset opened again on each page update, and Music holding both the old compiled-in copy and the opened one.
- **Queries:** `turns`, `effects`, `allocations` and `resources`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Files.open_asset` and `AssetError` enforce the 1..1,024-byte relative-name rules in Roc (`platform/Files.roc` / `platform/FileInternal.roc`) before sending over `SERVICE_FX` `204`, with total decoding for success tag `23` and error tag `13`.
- [ ] `FileService` and `Assets.lookup` (`host/elements/Assets.swift`, `host/effects/FileService.swift`) open assets with `O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC` and `fstat` `S_ISREG`, mark entries `isAsset = true`, mint via `pageHandles` (`Authority.free`), and clean up handles/FDs if cancelled before `@MainActor` delivery.
- [ ] `docs/wire-numbers.adoc` records `SERVICE_FX` `204` and active tag `23`; `tests/star/files/{correctness,perf}.roc` pass `asset-names` and `max_growth: Linear`; `host/tests/AssetLookupTests.swift` passes against shared vectors.
- [ ] `examples/starter` (with `cli/Bundle.roc` regenerated) and `tests/apps/assets` specs pass; `blueprint run check` and `blueprint run docs` (`docs/services.adoc`, `docs/files.adoc`, `docs/architecture-services.adoc`) pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `platform/Files.roc` (`open_asset`), `docs/files.adoc` ("Open packaged assets", "Declare packaged assets").
- `host/elements/Assets.swift` (`lookup`, searched directories).
