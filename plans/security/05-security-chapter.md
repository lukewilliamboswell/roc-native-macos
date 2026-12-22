---
title: Add a security chapter that states what grants protect and what they do not
area: security
kind: docs
size: M
depends_on: ["Add Grants and refuse services an app did not declare", "Put the file picker, drop zone and Save behind Grants.files", "Make a Developer ID app ignore the ROC_ development variables", "Hold files by descriptor and raise the handle cap to 4096"]
needs_roc_signals_release: no
touches: [docs/security.adoc, docs/index.adoc, docs/grants.adoc, docs/services.adoc, docs/architecture-services.adoc, docs/extending.adoc, SECURITY.md, AGENTS.md]
---

An app author reviewing a dependency, or someone deciding whether to ship on this platform, can read in one chapter what each grant allows, what the host checks, and what is left to the author and to macOS. Today `SECURITY.md` carries only a short proof-of-concept disclaimer, security facts are scattered across `docs/ship.adoc` and `docs/architecture-services.adoc`, and `docs/security.adoc` holds only `"The App Sandbox"` added earlier by `security/06-app-sandbox.md`.

## Host work

None. This chapter documents behavior established by the grants, files, and development-variable plans it depends on.

## Modelling

Quint. Adds no state machine or model. Instead, the chapter includes a verification table linking every security claim to the Quint invariant or host test enforcing it:

- "nothing widens `grants` after launch" -> `invWriteOnce`, `invRegisterOnlyDuringSeal`, and `invReloadCannotWiden` in `models/grants.qnt`;
- "ungranted services and spec fixtures cannot bypass authority" -> `invCheckBeforeHandler` and `invNoHandleWithoutGrant` in `models/grants.qnt`;
- "ungranted optional services are omitted from shipped binaries while core spec steps remain" -> `nm -U` dead-stripping gate check in `scripts/check_all.roc`;
- "redirects are checked like initial requests" -> `invOnlyGrantedOriginsContacted` in `models/http_transfer.qnt` (once `network/03` lands, referencing `host/tests/HttpOriginTests.swift` until then).

Any claim lacking a backing invariant or test is either dropped or filed as a follow-up issue.

roc-star. The same table links the origin grammar and 64-origin cap to `grant-origins` and `grant-tables` in `tests/star/grants/correctness.roc`.

## Tests

`blueprint run docs` builds the manual with `docs/security.adoc` and verifies every `xref:` target and include. Every symbol name and numeric bound cited in the chapter is verified directly against `host/core/`, `host/app/`, `host/effects/`, and `host/workers/` at write time.

## Documentation

`docs/security.adoc` is the explanation chapter (`:form: explanation`, `:audience: author`) created under M1 #16's rule when `security/06-app-sandbox.md` (#154) first wrote `"The App Sandbox"` there, and included in `docs/index.adoc`. This plan completes the chapter with `"Trust boundaries and threat model"`, `"What each grant lets an app learn"`, and the verification table. How-tos stay in `docs/grants.adoc` ("Select grants") and API references stay in `docs/services.adoc` ("Grants"); `docs/security.adoc` links to both without duplicating them. Every bound cites the host constant that defines it:

1. A grant (`grants`) is read once via `roc_engine_grants` and registered once via `roc_engine_register_grants!` under `@MainActor`'s write-once `sealingActive` guard before the first window opens; nothing read at run time widens it.
2. Every `SERVICE_FX` / `SERVICE_CMD` passes `ServicePolicy`'s `Authority` check on `@MainActor` before any handler in `ServiceRegistry` or spec fixture runs; ungranted optional services (and their service-specific spec handlers) are dead-stripped from the Mach-O binary via lazy `libhost.a` linking, `-dead_strip`, and grant registration; user files cross only as handles (`HandleTable`) with no arbitrary open-by-path API; and hosted worker functions fail with `WrongContext` (`254`) outside a worker job.
3. Exact origin lists in `Grants.http` restrict both initial requests and redirects, paired with App Transport Security rules.
4. Trust boundaries and the threat model are split into two lists alongside a Mermaid boundary diagram covering app code + dependencies, the engine, the host `ServiceTable`, and macOS.
5. Author guidance explains keeping pure logic in platform-free packages (like `examples/starter/logic/`), committing `grants` in app source, passing `Engine.File` handles to helpers rather than widening grants, and reviewing changes to `grants` or `macos.json` as security changes.
6. A verification table maps each claim to its Quint invariant, `roc-star` target, and host test.

What grants protect against:

- Imported packages cannot reach origins outside `Grants.http`, spawn worker tasks without `Grants.workers`, or mount pickers/drop zones without `Grants.files`.
- Ungranted optional services (and their service-specific spec handlers) are dead-stripped from the linked Mach-O executable via lazy `libhost.a` linking, `-dead_strip`, and `roc_grant_register_*` registration, verified on `Grants.none` binaries by the gate's `nm -U` check.
- URLs from server responses or redirects are validated against `GrantTable.admits` just like literal URLs.
- The grant table is sealed once at launch; Developer ID bundles ignore `ROC_*` development variables (`Settings.current`), and no config file overrides `grants` at launch.
- `Grants.Grant` and `Grants.Config` are opaque (`::`), verified by `tests/apps/grants/forged/`.
- `Assets.lookup` (`host/elements/Assets.swift`) rejects names escaping `assets/`, and user files use descriptor handles rather than raw paths.
- Host bounds cap resource exhaustion: 64 origins per grant, 4,096 file handles on the page (`64` per worker instance in `host/core/HandleTable.swift`), the HTTP body and timeout caps (`host/effects/Http.swift`), the worker output cap (`host/workers/Workers.swift`), and at most 8 worker threads by default (capped at 64 via `ROC_WORKERS`). Each number is copied from its constant when the chapter is written, since other plans change some of them. A crashing worker job tears down only its own worker instance.

What still depends on the author and macOS:

- Every package compiled into the app shares the app's declared `grants`.
- Without the App Sandbox (`security/06-app-sandbox.md`), the process runs with the user's full privileges; with it, the kernel enforces the signed entitlements.
- Shipped binaries intentionally retain the core behaviour spec driver (`SpecSteps`, "test what you fly") so `macos.roc test` tests the exact release executable; service-specific spec handlers are dead-stripped alongside ungranted services, and Developer ID bundles ignore `ROC_SPEC` and other `ROC_*` development variables.
- Until upstream `roc-lang/roc` adds `-dead_strip_dylibs` in `src/cli/linker.zig` (`discoverAndLinkFrameworks`), `otool -L` still lists the sysroot framework `.tbd` stubs (Apple frameworks live in the OS dyld shared cache, so unused `LC_LOAD_DYLIB` entries add negligible binary size, though dropping them upstream will also skip unused dyld init work).
- Compiled literals are readable in the binary, local storage is a plain `UserDefaults` plist (`host/app/Boot.swift`), and `Include` credentials use the shared cookie store (`host/effects/Http.swift`).
- `URLSession` validates certificates against the system trust store without custom pinning.
- Ad hoc signed apps carry no identity (triggering Gatekeeper prompts), and `macos.roc dev` / `Reload` exist only in bare development binaries (`host/app/App.swift`).

Supporting updates:

- `SECURITY.md`: keep the private reporting channel and disclaimer, adding one link to `docs/security.adoc`.
- `AGENTS.md`: list `docs/security.adoc` under "Where things go", keep `docs/services.adoc` and `docs/security.adoc` synced with `platform/Grants.roc`, and state the `ServiceTable` `Authority` + spec-boundary invariant.
- `docs/extending.adoc` ("Review a feature's authority", how-to): checklist for new services (grant, thread of each check, untrusted inputs, resource bounds, Quint invariant).
- `docs/grants.adoc` and `docs/services.adoc` ("Grants"): link to `docs/security.adoc` without repeating rationale.
- Release notes: "The manual has a Security chapter."

## Examples

None. The chapter cites code readers can inspect directly in `examples/releases` (`Grants.http`), `examples/checksum` (`Grants.files`), and `examples/starter/logic/` (platform-free pure Roc logic).

## Decisions

- **Document dead-stripping and retained components accurately without waiting on upstream `-dead_strip_dylibs`**: State plainly in `docs/security.adoc` (alongside `security/06-app-sandbox.md`'s `"The App Sandbox"` section) that ungranted optional services are dead-stripped from the Mach-O binary (verified by the gate's `nm -U` check), that the core spec driver stays linked by design ("test what you fly"), and that `otool -L` still lists sysroot framework `.tbd` load commands until upstream `roc-lang/roc` passes `-dead_strip_dylibs`.

## Performance

- **What can grow:** nothing in an app. This change is to the manual and repository notes, and runs no code in an app.
- **Record:** no captures. The pull request says so in place of recordings.
- **Expected cost:** no change to any app's turns, allocations or binary. A smoke run gains only the checking of the new chapter and its links.
- **Look for:** a claim in the chapter that costs a new check or build step where an existing test already proves it.
- **Queries:** none. The check gate's times for the manual stage show what the chapter adds.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `docs/security.adoc` (`:form: explanation`, `:audience: author`) completes the chapter with `"Trust boundaries and threat model"` (accurately documenting Mach-O dead-stripping of ungranted services, retained core spec driver, and upstream `-dead_strip_dylibs` status for `otool -L`), `"What each grant lets an app learn"`, accurate post-M1/M2/M3 symbol names and bounds (`4,096` page / `64` worker handles, `64` origins, HTTP and worker output, `8..64` workers), Mermaid boundary diagram, and the invariant/suite/`nm -U` verification table.
- [ ] `SECURITY.md`, `AGENTS.md`, `docs/index.adoc`, `docs/grants.adoc`, `docs/services.adoc`, and `docs/extending.adoc` ("Review a feature's authority") link cleanly with zero broken `xref:` targets or stale `docs/apps.adoc`/`docs/ui.adoc` Grant references.
- [ ] `blueprint run check` and `blueprint run docs` pass cleanly.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- roc-native-windows: `docs/security.adoc` ("Trust boundaries and threat model"), `docs/architecture.adoc` ("Authority at the application boundary", "Security of each feature"), `docs/contributing.adoc` ("Review each feature's security model"), `models/README.md`.
- roc-lang/roc: `src/cli/main.zig` (`.lazy_platform_archives = true`), `src/cli/fast_dev_link.zig`, and `src/cli/linker.zig` (`-dead_strip`, `discoverAndLinkFrameworks`).
- https://developer.apple.com/documentation/security/hardened-runtime
- https://developer.apple.com/documentation/security/app-sandbox
