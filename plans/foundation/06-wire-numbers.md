---
title: Record the platform's wire numbers in one chapter of the manual
area: foundation
kind: docs
size: S
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Give the host's handle table a kind for each resource"]
needs_roc_signals_release: no
touches: [docs/wire-numbers.adoc, docs/architecture-services.adoc, docs/index.adoc, docs/extending.adoc, docs/architecture.adoc, docs/conventions.adoc]
---

A contributor who adds a capability can look up which service kind, answer tag, handle kind and hosted-function prefix are free, and records the ones they take. Today the numbers are literals spread over the host: effect kinds in `host/effects/Effects.swift`, answer tags where each answer is built (`host/effects/Effects.swift`, `host/effects/Http.swift`, `host/effects/Files.swift`, `host/workers/Workers.swift`), the handle kind in `host/core/HandleTable.swift`, and expected declaration sections in `host/core/Declarations.swift` / `host/app/Boot.swift`. Once the platform owns its services, every new capability takes numbers from these spaces, and concurrent issues would collide without one registry.

## Host work

The Swift host does not change. The work is the reference chapter `docs/wire-numbers.adoc`, modelled on the Windows platform's allocations chapter (`roc-native-windows/docs/allocations.adoc`), with `docs/wire-numbers.adoc` matching the 37-chapter manual map (`foundation/11-organise-the-manual.md`).

`docs/wire-numbers.adoc` opens with three contributor rules: check the table before taking a number, record the number in the same pull request, and keep a retired number's meaning (never reassigning retired IDs). It holds six reference tables:

| Table | What it records | Initial contents & reserved roadmap ranges |
|---|---|---|
| Hosted function names | The prefix each subsystem's hosted functions carry | Active: `roc_engine_*` (platform root entry points), `roc_task_*` (`append`, `append_file`, `finish`, `mint`, `open`, `read`, `size` at `platform/main.roc:40-46`). Reserved for Milestone 6 worker families: `roc_wait_`, `roc_job_`, `roc_stream_` (`workers/03, 04, 06`), `roc_cmd_`, `roc_pty_`, `roc_tcp_`, `roc_sqlite_`, `roc_audio_`, `roc_audio_decode_`, `roc_device_`, `roc_system_`, `roc_surface_`. |
| Service kinds (`U16`) | Request (`SERVICE_FX`) and command (`SERVICE_CMD`) kinds | Active requests: `1` HTTP, `2` local storage get, `3` timer, `4` interval, `8` worker job, `11` file read, `13` file digest, `14` file URL, `17` session storage get. Active commands: `102` local storage set, `103` local storage remove, `104` session storage set, `105` session storage remove, `106` window title, `107` file save. Audio (`340..343`: command, events, status, analysis, matching Windows). Reserved for `Environment` (`accessibility/11`, defined in `roc-signals` Appendix B): `16` (`Environment.media_changes`), `22` (`Environment.snapshot`). Retired never-reused: `5, 6, 7, 20` (browser-only) and `9, 10` (ports). Reserved roadmap ranges: `12, 15` (HTTP file bodies), `19, 64` (`Clipboard`, `desktop/02`), `184` (`Worker.stream`, `workers/06`), `200..207` (`Files` / `Bookmarks`: `200` `trash_file`, `201` `replace_file`, `202` `drag_out`, `203` `quick_look`, `204` `open_asset`, `205..207` file bookmarks), `208..299` (remaining desktop/windows/printing/menus, including `216..219` print, `231..233` (`App.cancel_quit`, `App.quit`, `App.quit_now`), `234..237` login item, and `241` `Canvas.copy_picture`, `pure-roc/18`), `300..302` (telemetry), `320..321` (serial, HID), `344..346` (`Audio` outputs/decode/raster, `media/02, 05, 15`), `347` (`Video.view`, `media/11`), `350..355` (`System`, `workers/07`), `356..399` (remaining workers/network). |
| Service answer tags (`U16`) | Envelope `tag` of each answer frame (`terminal` 0 or 1) | Active: `1` HTTP response, `2` HTTP failure, `3` storage found, `4` storage missing, `5` timer/interval tick, `7` HTTP timeout, `10` worker answer with handles, `11` worker fault, `13` file failure, `16` file read bytes, `17` file read text, `18` file SHA-256 digest, `19` file URL, `26` HTTP progress. Reserved: `21` (HTTP file body), `22, 31` (`Environment` snapshot and media changes, `accessibility/11`), `23` (`open_asset`, `files/13`), `24` (`trash_file`, `files/06`), `27..28` (`replace_file`, `files/08`), `29..30` (`drag_out`, `files/11`), `32..33` (`quick_look`, `files/12`), `34..39` (file/folder bookmarks, `security/07` and `files/07`), `192` (`Worker.stream` update, `workers/06`), `240..244, 248..250, 256..261, 265..266, 268..272, 274..276` (`desktop/` services), `253` (`NotGranted`), `254` (`WrongContext`). |
| Handle kind numbers (`U8`) | Bits 16..23 of a 64-bit `HandleTable` token | Active: `1` file / file builder (`HandleTable`), `2` test-only kind (`HandleTableModelTests`). Reserved Windows-aligned kinds: `24` TCP connection, `80` audio stream, `81` audio decoder, `82` HID device, `83` Cmd/Pty process, `84` SQLite database, `85` serial port (`media/13`), `86` raster image (`media/05`). |
| Fault classes (`U8`) | Fault byte of a `WorkLost` (`11`) answer | `1` `Contract`, `2` `ResourceLimit`, `3` `OutOfMemory`, `4` `AppCrash`, `5` `ExpectFailed`, `6` `Unavailable`, `7` `Executor`, `8` `Internal`. |
| Boot and declaration sections (`U8`) | Section tags owned by the engine vs platform | Declarations: `2` local keys, `6` media queries, `10` zone days, `11` session keys, `13`/`14` engine-owned mount root & startup profile; reserved `12` (declared env vars), `16` (launch files); retired `5` (ports). Boot: `1..4`, `6..11`, `13`, `14`, reserved `12`. |

Where a subsystem exists on both macOS and Windows, ranges match Windows (`roc-native-windows/docs/allocations.adoc`), so ported Roc modules keep their wire constants untouched. Unallocated numbers outside the roadmap reservations stay marked `Free`.

## Modelling

Quint: none. This issue adds no host state machine; it documents the wire numbers the host already uses.

roc-star: no suite. The chapter is prose and tables, and `manual` stage checks link integrity.

## Tests

No spec changes. `blueprint run check -- manual` and `blueprint run docs` (`docs.yml`) build and validate `docs/wire-numbers.adoc` and all `xref:` links, so a malformed AsciiDoc table or broken section link fails there.

## Documentation

- `docs/wire-numbers.adoc`, "Wire numbers" (reference, contributor): the six tables above and the three allocation rules. `docs/index.adoc` includes it via `blueprint run check -- manual --update` (and its opening paragraph links it alongside the other contributor chapters if listed there).
- `docs/extending.adoc`, "Add a service" (how-to): add a step sending contributors to `docs/wire-numbers.adoc` before choosing a kind, tag, handle kind, or hosted prefix.
- `docs/architecture.adoc`, "Effects and threads", and `docs/architecture-services.adoc`, "Files" (explanation): remove inline numeric lists and link to `docs/wire-numbers.adoc`.
- `docs/conventions.adoc`, "Add to the manual": verify `docs/wire-numbers.adoc` has content so the `manual` stage validates it.
- Release notes: none (internal contributor reference).

## Examples

No home among the nine apps and no fixture. No app exposes wire numbers.

## Decisions

- **Verify table-to-code sync by PR review until service handlers are centralized**: Keep agreement between `docs/wire-numbers.adoc` and host/Roc code as a pull-request review check here; mechanical checking in `ServiceTableTests.swift` / `Manual.roc` waits until `host-refactor/15` moves all service state and constants into per-handler files.
- **Reserve ranges only for roadmap capabilities**: Pre-allocate Windows-matching ranges only for subsystems named in this roadmap and keep everything else `Free`, avoiding dead gaps in the number space.

## Acceptance Criteria

- [ ] `docs/wire-numbers.adoc` exists with all six tables (hosted function prefixes, `U16` service kinds, `U16` answer tags, `U8` handle kinds, `U8` fault classes, `U8` boot/declaration sections) matching `platform/main.roc`, `foundation/05-engine-0-10-0.md`, `host/effects/`, `host/core/HandleTable.swift`, `host/workers/Workers.swift`, and Windows-aligned roadmap reservations.
- [ ] `docs/extending.adoc`, `docs/architecture.adoc`, `docs/architecture-services.adoc`, and `docs/index.adoc` link to `docs/wire-numbers.adoc` without stale `docs/allocations.adoc` references or inline duplicated tables.
- [ ] `blueprint run check -- manual` and `blueprint run docs` pass with zero broken tables or `xref:` targets.

## References

- `roc-native-windows/docs/allocations.adoc` (Windows precedent: "Hosted function names", "Handle kind numbers", "Result and fault code bytes", "Service answer tags", "Service kinds", "Boot and declaration sections")
- `roc-native-windows/docs/index.adoc:28`, `roc-native-windows/docs/contributing.adoc:939`
- roc-signals `design.md` at tag `0.10.0`, Appendix B (engine-owned numbers)
