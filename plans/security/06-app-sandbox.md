---
title: Let an app opt in to the App Sandbox
area: security
kind: feature
size: L
depends_on: ["Add Grants and refuse services an app did not declare", "Put the file picker, drop zone and Save behind Grants.files", "Make a Developer ID app ignore the ROC_ development variables", "Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate", "Count the work of each request in the capture"]
needs_roc_signals_release: no
touches: [cli/Meta.roc, cli/Entitlements.roc, cli/Sign.roc, cli/Package.roc, cli/App.roc, cli/MacOS.roc, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, platform/Entitlements.roc, platform/GrantHost.roc, host/core/GrantTable.swift, host/app/Grants.swift, host/effects/Files.swift, host/effects/FileService.swift, host/workers/Workers.swift, host/driver/Spec.swift, host/tests/GrantsModelTests.swift, host/tests/SandboxAccessModelTests.swift, host/interfaces.json, host/PROVENANCE.md, models/grants.qnt, models/sandbox_access.qnt, tests/star/tool/, tests/star/grants/, tests/apps/sandbox, examples/releases, scripts/bundle.roc, scripts/check_all.roc, docs/grants.adoc, docs/tool.adoc, docs/services.adoc, docs/security.adoc, docs/ship.adoc, docs/conventions.adoc, docs/architecture-services.adoc, docs/architecture-build.adoc]
---

An app author adds `"sandbox"` to `macos.json`, and `macos.roc package` signs the app into the macOS App Sandbox, where the kernel enforces the same capabilities declared in `grants`. Without the network entitlement, the kernel blocks sockets regardless of dependency code or host bugs. Sandboxing also satisfies the baseline requirement for Mac App Store distribution.

Today `macos.roc package` signs only with the hardened runtime and no entitlements (`cli/Sign.roc`). Grants alone constrain what Roc code may ask the host for, not what the process itself can do.

## Proposed API

One optional field in `macos.json`:

```json
{
  "name": "Notes",
  "id": "com.example.notes",
  "sandbox": ["http", "files"]
}
```

`"sandbox"` turns on the App Sandbox and lists the grant names (the suffix after `Grants.`) as a set. `"sandbox": []` builds a sandboxed app with no extra entitlements beyond `com.apple.security.app-sandbox`. Omitting `"sandbox"` preserves today's unsandboxed build.

In `cli/Meta.roc` and `cli/Entitlements.roc` (pure Roc, keeping `macos.roc build` and `package` operational on Linux and Windows without calling macOS tools):

```roc
	## Whether `macos.json` enables the App Sandbox and which grant names it lists.
	Sandbox : [Off, On(List(Str))]

	## Entitlement key-value pairs derived from a sandbox grant list.
	Entitlements :: [].{
		from_grants : List(Str) -> Try(List(Str), [UnknownGrant(Str), UnsupportedInSandbox(Str)])

		## Render an XML entitlements property list with LF endings, no BOM,
		## and `& < > " '` XML-escaped cleanly.
		to_plist : List(Str) -> Str
	}
```

Entitlement mapping in `cli/Entitlements.roc` (copied byte-identically to `platform/Entitlements.roc` and verified by `blueprint run check -- tool`):

| Grant name | Entitlement key |
|---|---|
| (always when sandboxed) | `com.apple.security.app-sandbox` |
| `http` | `com.apple.security.network.client` |
| `files` | `com.apple.security.files.user-selected.read-write` |
| `print` | `com.apple.security.print` |
| `workers`, `audio`, `clipboard`, `open_urls`, `notifications`, `status_item` | none (allowed inside the sandboxed process) |
| `cmd`, `pty` (future) | refused (`UnsupportedInSandbox`) |

Later M5 and M6 plans add their own rows (`clipboard_read` and `login_item` with no extra entitlement; `tcp` -> `com.apple.security.network.client`; `serial` -> `com.apple.security.device.serial`, noting that Bluetooth `/dev/cu.*` serial ports also require `com.apple.security.device.bluetooth`; `hid` -> `com.apple.security.device.usb`; bookmarks -> `com.apple.security.files.bookmarks.app-scope`; and hardened-runtime camera/microphone entries when added). Duplicate names in `"sandbox"` are rejected or deduplicated cleanly in `O(N)` via `Dict`, unknown grant names fail `Meta.check` with a one-sentence `MacOS.explain` message, and `App.escape` / `Entitlements.to_plist` XML-escapes `&`, `<`, `>`, `"`, and `'`.

Because `macos.roc build` is pure cross-OS Roc and cannot evaluate `grants` inside `main.roc`, `"sandbox"` is written as data in `macos.json` and cross-checked at both `macos.roc test` time and `.app` launch.

## Host work

### The tool

`cli/Entitlements.roc` renders `.macos/<name>.entitlements` (XML property list with LF endings, no comments, no BOM). `cli/Package.roc` and `cli/Sign.roc` pass `--entitlements <file>` to `codesign` and `--entitlements-xml-file <file>` to `rcodesign` (0.29.0 as installed by `cli/Ci.roc`) for both Developer ID and ad hoc signatures, on macOS, Linux, and Windows:

- A sandboxed app with no signing tool on `PATH` fails packaging in one sentence instead of shipping unsealed/unsandboxed.
- `macos.roc run` (macOS only) signs the built `.app` ad hoc with `.macos/<name>.entitlements` before launch so authors test what ships.
- `macos.roc test` and `macos.roc dev` run unsandboxed because specs pass fixture paths directly (`host/driver/Spec.swift`).
- `cli/SpecRun.roc` (copied byte-identically to `scripts/src/SpecRun.roc`) reads the sealed grant names printed by the test host on line 1 and compares them as sets against `macos.json`'s `sandbox` list, failing in one sentence on mismatch.

Verify on macOS during implementation that `rcodesign` ad hoc signing activates `com.apple.security.app-sandbox`.

### The host

`Security.framework` joins `host/interfaces.json` and `host/PROVENANCE.md` with `SecTaskCreateFromSelf` and `SecTaskCopyValueForEntitlement` (Apple Developer Documentation evidence). `Foundation` adds `NSTemporaryDirectory` if absent from the catalog.

On `@MainActor` during `Grants.seal` (`host/app/Grants.swift`):

1. Read `SecTaskCreateFromSelf` and query `com.apple.security.app-sandbox` plus entitlement keys embedded in the sealed grant table by `platform/GrantHost.roc` (keeping one source of truth in `Entitlements.roc` / `platform/Entitlements.roc`).
2. If sandboxed, verify every sealed grant has its required entitlements and no unsupported grant (`cmd`, `pty`) is present; otherwise stop via `fatal`:
   `Grants.http needs the entitlement com.apple.security.network.client, which this sandboxed app was signed without; add "http" to sandbox in macos.json`.
3. Runtime requests without their grant continue to be rejected at `ServiceTable` with `NotGranted` (`253`) or `.stop`, while kernel sandbox denials remain an independent second line of defense.

Service behavior under the App Sandbox:

- For storage, `UserDefaults.standard` (`host/app/Boot.swift`) moves into `~/Library/Containers/<bundle-id>/Data/Library/Preferences`.
- For files and security-scoped access, every security-scoped `FileEntry` (and `Folder`, shared by its children) retains a refcounted `final class ScopedAccess: @unchecked Sendable` holding the exact resolved security-scoped `let url: URL` instance for its full lifetime, backed by a `Synchronization.Mutex`-guarded weak canonical-URL deduplication table (`[String: WeakScopedAccess]`, checking object identity before removing the entry on `deinit`). Releasing security-scoped access immediately after `open()` is never valid even when `pread(fd)` on an open descriptor still succeeds, because path-based sandbox operations (`Files.replace_file`, `Folder` child opens and writes, `Files.bookmark`, `Audio.load`, `Files.quick_look`, `Files.drag_out`) fail with `EPERM` once security-scoped access stops. Only when the last owner (`HandleTable`, `FileService`, `Workers`, `AudioService`, or `Host.retire()` / `reload()`) drops its reference does `ScopedAccess.deinit` release access: if `Thread.isMainThread`, it calls `url.stopAccessingSecurityScopedResource()` synchronously (before the current turn ends); otherwise (when a worker or `Files.queue` drops the last reference), it hops via `MainActorHop.post` to call `url.stopAccessingSecurityScopedResource()` once on `@MainActor`. Verify dropped files (`DropZoneKind`) are writable as well as picked files.
- For the capture, each start and each stop counts once, as `access-start` and `access-stop`, in the request that caused it or in `idle_work`. A run that ends with every file let go has as many of one as of the other.
- For saving, temporary save files (`save_file`, `replace_file`) in a sandboxed process stage inside `NSItemReplacementDirectory` (`URLForDirectory(.itemReplacementDirectory, in: .userDomainMask, appropriateFor: destURL, create: true)`) rather than beside the destination.
- For temp files, worker builders (`host/workers/Workers.swift`) fall back to `NSTemporaryDirectory()` instead of `/tmp/` when `TMPDIR` is unset.
- For network requests, `URLSession` uses `com.apple.security.network.client` with container-local caches and cookies.

## Modelling

Quint.

`models/sandbox_access.qnt` models security-scoped access against holders (`pageHandle`, `jobCopy`, `audioHold`) and pending off-thread releases with actions `chooseFile`, `sendToJob`, `jobRead`, `jobEndPosted`, `jobEndDelivered`, `audioHold`, `audioRelease`, `pageRead`, `releaseHandle`, `reload`, `giveUpPosted` (when a worker or `Files.queue` drops the last reference and posts to `@MainActor` via `MainActorHop.post`), and `giveUpAccess` (on `@MainActor`, synchronously on main-thread last-release or when a pending `giveUpPosted` release drains):

- Invariants: `invNoReadAfterGiveUp`, `invGivenUpOnce`, `invNoLeak` (once no holder remains and pending `giveUpPosted` releases drain on `@MainActor`, access has been given up), `invGiveUpOnMainThread`.
- Witnesses: `jobOutlivesPageHandleTest`, `audioKeepsFileAcrossReleaseTest`, `reloadGivesEverythingUpTest`.
- `host/tests/SandboxAccessModelTests.swift` replays traces against `ScopedAccess` (`final class ScopedAccess: @unchecked Sendable` with a `Synchronization.Mutex`-guarded `[String: WeakScopedAccess]` identity-checked deduplication table, holding the exact resolved security-scoped `URL`, stopping synchronously on `Thread.isMainThread` and via `MainActorHop.post` off-main) with a counting stand-in. Capture validation records `jobRead`, `jobEndPosted`, and off-main `giveUpPosted` on the worker thread or `Files.queue` and `@MainActor` actions (including `giveUpAccess`) on the main thread (`Observe.transition`), using captures from `tests/apps/workers`, Music, and `tests/apps/sandbox`.

`models/grants.qnt` gains constants `sandboxed` and `heldEntitlements`, a `refuse` branch in `seal`, invariant `invGrantHasEntitlement`, and witness `sandboxedWithoutNetworkEntitlementStopsTest` (replayed in `host/tests/GrantsModelTests.swift`).

roc-star. `tests/star/tool/correctness.roc` adds target `entitlements`:

- Every generated valid grant list yields `com.apple.security.app-sandbox` plus the exact union of required keys, deduplicated and byte-identical regardless of input order.
- Unknown grant names fail with `UnknownGrant`; `cmd` and `pty` fail with `UnsupportedInSandbox`.
- `platform/Entitlements.roc` matches `cli/Entitlements.roc` identically across all inputs.

`tests/star/grants/correctness.roc` (`grant-tables`) checks that sealed grant bytes carry the matching entitlement strings.

## Tests

- `expect`s in `cli/Entitlements.roc`, `cli/Sign.roc` (all 4 signers with `--entitlements` / `--entitlements-xml-file`), and `cli/Meta.roc`.
- `tests/apps/sandbox`: fixture app with `Grants.http` and `Grants.files` and `"sandbox": ["http", "files"]`. The `bundle` stage packages it ad hoc, checks `codesign -d --entitlements -`, and drives it with `(expect-sandboxed)` verifying container storage across `(reload)` and stubbed HTTP. The stage also records it: the packaged app writes its capture inside its container, where the sandbox lets it write, and the stage reads the file from there. A spec picks two files from one folder and bounds `access-start` at one for each distinct URL. A second manifest omitting `"http"` must stop at launch with the expected sentence.
- `host/tests/GrantsModelTests.swift` and `host/tests/SandboxAccessModelTests.swift` pass in plain, ASan, and TSan builds.

## Documentation

- `docs/grants.adoc` ("Run in the App Sandbox", how-to): add `sandbox` to `macos.json`, package, inspect entitlements with `codesign -d --entitlements -`, locate container files, explain `test` (unsandboxed) vs `run`/`package` (sandboxed), and document mismatch diagnostics.
- `docs/tool.adoc` ("`macos.json`", reference): document `sandbox`.
- `docs/services.adoc` ("Grants", reference): add an entitlements column and list unsupported grants.
- `docs/security.adoc` ("The App Sandbox", explanation): because `security/06` (#154) lands before `security/05` (#164), this change creates `docs/security.adoc` per M1 #16's rule (`:form: explanation`, `:audience: author`, opening summary) with `"The App Sandbox"` explaining kernel isolation, container storage reset, user-selected file bounds, and unsupported operations (without depending on `security/05`). `blueprint run check -- manual --update` includes it in `docs/index.adoc`.
- `docs/architecture-services.adoc` ("Files", explanation): document security-scoped access lifecycle with a Mermaid diagram; `docs/architecture-build.adoc` ("Linker inputs"): document `Security.framework` (`SecTaskCreateFromSelf`, `SecTaskCopyValueForEntitlement`) and `NSTemporaryDirectory`.
- `docs/ship.adoc` ("Distribute it with a Developer ID") and `cli/Sign.roc`: remove "not sandboxed" statements.
- `docs/conventions.adoc` ("The models"): register `models/sandbox_access.qnt`.
- Release notes: "`sandbox` in `macos.json` signs an app into the App Sandbox."

## Examples

Releases (`examples/releases`) adopts `"sandbox": ["http"]` in `macos.json` with comments above `grants` in `src/main.roc` explaining the cross-check against `macos.roc test`, and adds a sentence in `examples/releases/README.md` linking to `docs/grants.adoc`. Music (`examples/starter`) stays unsandboxed so `macos.roc init` stays minimal.

## Decisions

- **Declare sandbox grant names in `macos.json`**: List grant suffixes under `"sandbox"` in `macos.json` instead of generating entitlements on macOS and committing a separate file; `macos.roc build` stays pure cross-OS Roc and two checks (`macos.roc test` and launch `SecTask`) keep the lists synchronized.
- **Keep Music unsandboxed**: Keep `examples/starter` unsandboxed and demonstrate the App Sandbox on Releases (`examples/releases`), which needs `http` only.
- **Check entitlements at launch with `SecTask`**: Query `SecTaskCreateFromSelf` / `SecTaskCopyValueForEntitlement` before opening any window instead of letting missing entitlements surface later as opaque network or file faults.
- **Retain `ScopedAccess` for the full lifetime of `FileEntry` and `Folder`**: Implement `final class ScopedAccess: @unchecked Sendable` with a `Synchronization.Mutex`-guarded `[String: WeakScopedAccess]` canonical-URL deduplication table (checking object identity before removing on `deinit`) holding the exact resolved security-scoped `URL` (shared by folder children). Call `url.stopAccessingSecurityScopedResource()` synchronously in `deinit` if `Thread.isMainThread`, or hop via `MainActorHop.post` to `@MainActor` if the final reference drops on a worker or `Files.queue`. This keeps `HeldDescriptor.deinit` `@MainActor`-free while preserving `invGiveUpOnMainThread` and ensuring path-based sandbox operations (`Files.replace_file`, `Folder` child opens/writes, `Files.bookmark`, `Audio.load`, `Files.quick_look`, `Files.drag_out`) never fail with `EPERM`.

## Performance

- **What can grow:** security-scoped files held (to 4,096), children that share a folder's access, and reads in flight. Releasing one holder must not depend on how many there are, and a shared access starts and stops once.
- **Record:** `tests/apps/sandbox`, packaged and signed, with its capture in the app's container. `macos.roc test` runs outside the sandbox, so its captures show nothing here. Add a scenario in `bench/app` that picks 16, 256 and 4,096 files, reads one and releases them all, and record it packaged both ways.
- **Expected cost:** the same turns, commands and Roc allocations sandboxed as not. One entitlement read at launch. One table entry for each distinct URL, one hop only when the last holder drops off the main thread, and none while idle. `access-start` and `access-stop` equal the distinct URLs, and reading one file starts none.
- **Look for:** a main actor hop for every handle or read rather than the last one, entitlements queried for each request, and a mutex taken for each chunk read.
- **Queries:** `compare`, `effects`, `slow_ticks`, `resources` and `allocations`. The first two show `access-start` and `access-stop`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `cli/Entitlements.roc` (byte-identical to `platform/Entitlements.roc`), `cli/Meta.roc`, `cli/Sign.roc`, and `cli/Package.roc` generate XML-escaped `.entitlements` plists cross-OS (`macos.roc build`/`package` on Linux/Windows/macOS) and pass them to `codesign`/`rcodesign` (failing in one sentence if no signer exists for a sandboxed app).
- [ ] `cli/SpecRun.roc` (byte-identical to `scripts/src/SpecRun.roc`) verifies `sandbox` names match sealed `grants` during `macos.roc test`.
- [ ] `host/app/Grants.swift` checks `SecTaskCreateFromSelf` / `SecTaskCopyValueForEntitlement` at launch via `fatal`, while runtime service checks keep `NotGranted` (`253`) / `.stop`, container temp/storage paths work cleanly, and `ScopedAccess` (`final class ScopedAccess: @unchecked Sendable` with a `Synchronization.Mutex`-guarded `[String: WeakScopedAccess]` identity-checked dedup table) retains the exact resolved security-scoped `URL` (shared by folder children) for the full lifetime of `FileEntry`/`Folder`, calling `url.stopAccessingSecurityScopedResource()` synchronously when `Thread.isMainThread` and via `MainActorHop.post` onto `@MainActor` when dropped off-main.
- [ ] `host/interfaces.json` and `host/PROVENANCE.md` add `Security.framework` (`SecTaskCreateFromSelf`, `SecTaskCopyValueForEntitlement`) and `NSTemporaryDirectory` with Apple documentation provenance.
- [ ] `models/grants.qnt`, `models/sandbox_access.qnt` (splitting off-thread release into `giveUpPosted` -> `giveUpAccess`, preserving `invGiveUpOnMainThread`, and holding `invNoLeak` once pending `giveUpPosted` releases drain on `@MainActor`), `host/tests/{GrantsModelTests,SandboxAccessModelTests}.swift`, capture validation, and `tests/star/{tool,grants}/correctness.roc` pass.
- [ ] `tests/apps/sandbox` (including `(expect-sandboxed)` and missing-entitlement launch failure in `bundle`), `examples/releases`, `blueprint run check`, and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- roc-native-windows: `docs/security.adoc` ("Process isolation"), `docs/architecture.adoc` ("Enforce the boundary in the host").
- `roc-native-windows/models/file_capabilities.qnt` (precedent for modeling handles against owners).
- https://developer.apple.com/documentation/security/app-sandbox
- https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox
- https://developer.apple.com/documentation/security/sectaskcreatefromself(_:)
- https://developer.apple.com/documentation/security/sectaskcopyvalueforentitlement(_:_:_:)
- https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac
- https://docs.rs/crate/apple-codesign/0.29.0/source/tests/cmd/sign.trycmd (`rcodesign sign --entitlements-xml-file`)
