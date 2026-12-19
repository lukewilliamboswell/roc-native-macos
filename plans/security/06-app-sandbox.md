---
title: Let an app opt in to the App Sandbox
area: security
kind: feature
size: L
depends_on: ["Add Grants and refuse services an app did not declare", "Put the file picker, drop zone and Save behind Grants.files", "Make a Developer ID app ignore the ROC_ development variables", "Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [cli/Meta.roc, cli/Entitlements.roc, cli/Sign.roc, cli/Package.roc, cli/App.roc, cli/MacOS.roc, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, platform/Entitlements.roc, platform/GrantHost.roc, host/Grants.swift, host/Files.swift, host/Workers.swift, host/Spec.swift, host/tests/GrantsModelTests.swift, host/tests/SandboxAccessModelTests.swift, host/interfaces.json, models/grants.qnt, models/sandbox_access.qnt, tests/star/tool/, tests/star/grants/, tests/apps/sandbox, examples/releases, scripts/bundle.roc, scripts/check_all.roc, docs/grants.adoc, docs/tool.adoc, docs/architecture-services.adoc, docs/ship.adoc, docs/ui.adoc, docs/security.adoc, docs/architecture-build.adoc]
---

An app author adds one field to `macos.json` and `package` signs the app into the App Sandbox, where the kernel enforces what `grants` declares: an app without the network entitlement cannot open a socket, whatever a dependency or a bug in the host tries. The sandbox is also the first requirement of the Mac App Store.

Today no app can be sandboxed. `package` signs with the hardened runtime and no entitlements (`cli/Sign.roc:85-88`), and both the tool and the manual say the app is not sandboxed (`cli/Sign.roc:14-16`, `docs/apps.adoc:1203-1205`). Grants alone bound what Roc code can ask the host for. They do not bound the process.

## Proposed API

One optional field in `macos.json`:

```json
{
  "name": "Notes",
  "id": "com.example.notes",
  "sandbox": ["http", "files"]
}
```

`sandbox` turns the App Sandbox on and names, by the word after `Grants.`, every grant the app lists, so the two lists are compared as sets. `"sandbox": []` is a sandboxed app with no further entitlement. Without the field the app is signed as it is today.

The tool maps each name to entitlements:

| Name | Entitlement |
| --- | --- |
| (always) | `com.apple.security.app-sandbox` |
| `http` | `com.apple.security.network.client` |
| `files` | `com.apple.security.files.user-selected.read-write` |
| `workers`, `audio` | none |

A grant added later brings its row. Expected ones are `tcp` (`com.apple.security.network.client`), `print` (`com.apple.security.print`), `serial` (`com.apple.security.device.serial`), `hid` (`com.apple.security.device.usb`) and bookmarks (`com.apple.security.files.bookmarks.app-scope`). `cmd` and `pty` get a refusal in place of a row at first. Apple's entitlement reference says a child process inherits only the static rights in its parent's entitlements, so a program the app starts could reach little; whether that is still useful belongs to the issue that adds `Cmd`.

The same file carries the hardened runtime's resource entitlements, which a Developer ID app needs whether or not it is sandboxed: `com.apple.security.device.audio-input` for a microphone, `com.apple.security.device.camera` for a camera. No grant needs one yet. The grant that does adds its row, and `package --sign` then writes an entitlements file for an unsandboxed app too.

The names are written a second time because the tool cannot read `grants`. `macos.roc build` only writes files and runs `roc`, `roc` has no command that prints a value an app exports, and a Linux machine cannot run the macOS program to ask it. So `macos.json` states the names as data, and two checks below keep it equal to `grants`.

Windows leaves OS isolation to the deployer (`roc-native-windows/docs/security.adoc`, "Process isolation"). Here the tool can offer it, because the tool already signs the app and the sandbox is a property of the signature.

## Host work

### The tool

`cli/Entitlements.roc` is new and pure: the table above, and the entitlements file as text, an XML property list with LF line endings, no comments and no byte-order mark, as `codesign` requires. `package` writes it to `.macos/<name>.entitlements` and passes it to the signer: `--entitlements FILE` for `codesign`, `--entitlements-xml-file FILE` for `rcodesign` 0.29.0, the version `ci` installs (`cli/Ci.roc:110`). Both flags apply to an ad hoc signature too, so the file is written and passed the same way on Linux and Windows. Whether macOS applies the sandbox to an app that `rcodesign` signed ad hoc is checked on a Mac as part of this work.

Three rules follow.

- A sandboxed app with no signing tool on PATH is a failure with one sentence. Today that case ships the app unsealed (`cli/Sign.roc:60`), which here would ship it without its sandbox.
- `roc macos.roc run`, which only a Mac can do, seals the built app ad hoc with the entitlements before it starts it, so the author runs what ships.
- `test` and `dev` run the bare program unsandboxed. A spec hands the app fixture files by path (`host/Spec.swift:272`), which the sandbox refuses.

### The host

The host learns whether it is sandboxed, and which entitlements it holds, from `SecTaskCreateFromSelf` and `SecTaskCopyValueForEntitlement`, once, on the main thread, after the grants are sealed. Both are in `Security.framework`, which joins `host/interfaces.json` with the two functions, in a reviewed edit whose evidence is each function's page in Apple's documentation.

In a sandboxed process the host then checks every sealed grant against the entitlements it needs, in `Grants.seal` and so before the service table serves anything, and stops with one sentence when one is missing: `Grants.http needs the entitlement com.apple.security.network.client, which this sandboxed app was signed without; add "http" to sandbox in macos.json`. A grant that cannot work in a sandbox stops the same way. The table of entitlements has one home: `cli/Entitlements.roc`, with a byte-identical copy in `platform/` that the gate compares, as it compares `scripts/src/Spec.roc` with `cli/Spec.roc`. `GrantHost` puts each grant's entitlement names in the sealed table, so the host holds no table of its own, and the check is a pure function of the table and a set of names that a unit test calls.

What changes for each service the host has today:

- Storage. `UserDefaults.standard` (`host/Boot.swift:51-53`) moves into the app's container under `~/Library/Containers`. An app that turns the sandbox on after people use it starts with empty local storage. The host does not migrate it.
- Files. The open panel, a drop and the save panel extend the sandbox to what the person chose, and that access holds until the app gives it up. The host keeps only a path today (`host/Files.swift:30-41`) and never gives access up, which Apple's documentation says leaks kernel resources until the app can extend its sandbox no further. `FileEntry` gains a shared access object holding the URL, as it shares `TempFile` for a built file, and the last entry to go calls `stopAccessingSecurityScopedResource` on the main thread. A job's copy of the entry and the audio session's hold keep the file readable until they finish. The access object is made for every chosen file in every run. Outside a sandbox its two `NSURL` calls do nothing, so the same code and the same transitions run under a spec. "Hold files by descriptor and raise the handle cap to 4096" asks whether a descriptor opened while access is active stays readable after access is given up. This work measures that on a Mac. If it does, the access object lives only as long as the open call.
- Saving. The save panel grants the chosen file and not the directory around it, so a temporary file cannot sit beside the destination. A save writes its temporary file in the directory the system gives for replacing that item, or in the container.
- Temporary files. A worker's builder writes under `TMPDIR`, or `/tmp/` when that is unset (`host/Workers.swift:276`). `/tmp` is outside the container, so the fallback becomes `NSTemporaryDirectory()`, one Foundation symbol that joins the catalog with its page in Apple's documentation as evidence.
- Network. URLSession works with `com.apple.security.network.client`, and its cache and cookies move into the container.
- Workers, audio output, drawing surfaces and packaged assets are unchanged. Workers are threads of the one process, and assets are inside the bundle.

Opening a file by path, running other programs, and reading another app's settings do not work in a sandbox, and nothing here tries to make them.

### The two checks that keep `macos.json` equal to `grants`

At launch, in a sandboxed app, the check above.

In `roc macos.roc test`, which runs on a Mac before a release workflow packages on Linux (`docs/ship.adoc`, "Let GitHub release it"): the host prints its sealed grant names as the first line of a spec run, and `cli/SpecRun.roc` compares them with `sandbox` when `macos.json` has it. A difference fails the run with one sentence that names the grant and the file to change.

## Modelling

Quint, one new model and one extended.

`models/sandbox_access.qnt` is new and covers one state machine: a chosen file's access against the things that hold it. Its state is, for each file, whether access is `Active` or `GivenUp`, and its holders: the page's handle, a job's copy, and the audio session. Its actions carry the host's names: `chooseFile`, `sendToJob`, `jobRead`, `jobEndPosted`, `jobEndDelivered`, `audioHold`, `audioRelease`, `pageRead`, `releaseHandle`, `reload` and `giveUpAccess`. `step` calls each directly. Its invariants:

- `invNoReadAfterGiveUp`: no holder reads a file whose access was given up.
- `invGivenUpOnce`: access to a file is given up at most once.
- `invNoLeak`: a file with no holder has its access given up before the next turn ends.
- `invGiveUpOnMainThread`: only the main thread gives access up.

Witness runs: `jobOutlivesPageHandleTest`, `audioKeepsFileAcrossReleaseTest`, `reloadGivesEverythingUpTest`. `host/tests/SandboxAccessModelTests.swift` replays the model's traces against the access object with a counting stand-in for the two `NSURL` calls, restates each witness run as a case of the same name, and runs a seeded walk.

A job reads its copy on a worker's thread, so the model is also validated from real runs:

- The host records each transition through `Observe.transition`, with the file's index and the job's index as integers. `jobRead` and `jobEndPosted` are recorded on the worker's thread. Every other action is recorded on the main thread.
- A job's end is the one crossing, and it is two actions: the worker records `jobEndPosted` and then hops, and the main thread records `jobEndDelivered` when the hop runs and only then drops the job's hold.
- No thread here must never wait. The audio session takes and drops its hold on the main thread, and the render callback does not touch the access object, so nothing is handed off through a ring.
- The model takes the number of files and of jobs as constants and defines `restore`, from a snapshot of each file's access and holders, and `matches`.
- The captures come from the specs of `tests/apps/workers`, which send a file to a job; from Music's specs, where the audio session holds a song across the page's release; and from the packaged, sandboxed run of `tests/apps/sandbox` in the `bundle` stage, whose capture is written inside the app's container.

If the descriptor measurement shows access can end at open, the model shrinks to `chooseFile`, `open` and `giveUpAccess`, all on the main thread, and becomes replay only.

`models/grants.qnt` gains two constants, whether the process is sandboxed and the set of entitlements it holds, and one more way for `seal` to end in `refuse`. One invariant is new, `invGrantHasEntitlement`: in a sandboxed process no kind passes `dispatch` unless its feature's entitlement is held. One witness is new, `sandboxedWithoutNetworkEntitlementStopsTest`, with its case in `host/tests/GrantsModelTests.swift`. That model stays replay only: every transition is on the main thread.

roc-star. `tests/star/tool/correctness.roc` gains a target, `entitlements`, over generated lists of grant names. Its properties:

- the file always holds `com.apple.security.app-sandbox`, and each entitlement key once;
- the keys are exactly the union of the listed names' rows, read back from the file's text;
- the file is byte-identical for any order of the names and for a name listed twice, so two builds of one app sign the same bytes;
- a name outside the table is refused with a sentence, and `cmd` and `pty` are refused with their own;
- `platform/Entitlements.roc` answers the same rows as `cli/Entitlements.roc` for every name.

The `grant-tables` target in `tests/star/grants/correctness.roc` gains one property: the entitlement names in a sealed table are those rows. The input is at most one name per grant, so no workload is added to a `perf.roc`.

## Tests

`expect`s in `cli/Entitlements.roc` pin the exact file for `["http", "files"]`. `expect`s in `cli/Sign.roc` cover the four signing command lines with the entitlements file, and in `cli/Meta.roc` the new field.

`tests/apps/sandbox` is a fixture: one app with `Grants.http` and `Grants.files`, and a `macos.json` with both names. The gate's `bundle` stage packages it ad hoc with `codesign`, checks the signature's entitlements with `codesign -d --entitlements -`, and runs the packaged program under a spec with a new expectation `(expect-sandboxed)`: a storage write survives a `(reload)`, and a stubbed HTTP request is answered, so nothing leaves the Mac. A second `macos.json` for the same app leaves `http` out, and its run must stop with the launch sentence. "Make a Developer ID app ignore the ROC_ development variables" keeps an ad hoc package drivable by a spec and recordable with `ROC_HOST_OBSERVE`, which this relies on.

## Documentation

- `docs/grants.adoc` gains "Run in the App Sandbox", a how-to written on Releases: add `sandbox` to `macos.json`, package, read the entitlements back with `codesign -d --entitlements -`, find the saved repositories in the container, and what each of the two sentences an author can meet asks them to change. It says `test` runs unsandboxed while `run` and `package` do not, and links to the explanation for why.
- `docs/tool.adoc`, "`macos.json`", reference: the `sandbox` field.
- `docs/ui.adoc`, "Grants", reference: an entitlement column, and which grants a sandboxed app cannot have.
- `docs/security.adoc` gains "The App Sandbox", explanation: what the kernel enforces that a grant cannot, that local storage starts empty in the container, what a person can still hand the app, and what does not work (a path, another program).
- `docs/architecture-services.adoc`, "Files", explanation: the access rule replaces "A non-sandboxed app needs no security-scoped bookmark" (`docs/architecture.adoc:854`), with a Mermaid diagram of a file's holders and the job's end crossing from the worker's thread to the main thread. `docs/architecture-build.adoc`, "Linker inputs" lists `Security.framework`.
- `docs/ship.adoc`, "Distribute it with a Developer ID", stops saying the app is never sandboxed, as does the comment in `cli/Sign.roc`.
- Release notes: "`sandbox` in `macos.json` signs an app into the App Sandbox."

## Examples

Releases (`examples/releases`) is the first sandboxed app. It needs the network and local storage and nothing else, so its `macos.json` says `"sandbox": ["http"]`. `macos.json` holds no comments, so the comment that teaches this sits above `grants` in `src/main.roc`: it says `macos.json` names the same grants again, why the tool cannot read them from the source, and that `roc macos.roc test` fails when the two differ. `examples/releases/README.md` adds one sentence under "What the app may do", that the packaged app runs in the App Sandbox, and links to "Run in the App Sandbox".

Music (`examples/starter`) stays unsandboxed. It is what `init` writes, and a new app should not start with a second list to keep in step.

The contrived cases live in the fixture `tests/apps/sandbox`: a missing entitlement at launch, storage inside the container, and a file read in a job under the sandbox.

## Open questions

- Names in `macos.json`, or entitlements derived on a Mac and committed. I recommend the names. Deriving needs a Mac to regenerate a file, and the names are short enough to write twice with two checks behind them.
- Whether Music is sandboxed too. I recommend not. A new app that `init` writes should not start with a second list to keep in step, and Releases shows the sandbox on an app that needs one entitlement.
- Reading entitlements with `SecTask`, or trusting `macos.json` and letting a missing entitlement surface as a failed request. I recommend `SecTask`. A missing entitlement otherwise looks like a network fault, and two functions are a small catalog edit.

## References

- roc-native-windows: `docs/security.adoc` ("Process isolation"), `docs/architecture.adoc` ("Enforce the boundary in the host").
- `roc-native-windows/models/file_capabilities.qnt`, as precedent for modelling handles against their owners.
- https://developer.apple.com/documentation/security/app-sandbox
- https://developer.apple.com/documentation/xcode/configuring-the-macos-app-sandbox
- https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox
- https://developer.apple.com/documentation/foundation/nsurl/startaccessingsecurityscopedresource()
- https://developer.apple.com/documentation/security/sectaskcreatefromself(_:)
- https://developer.apple.com/documentation/security/sectaskcopyvalueforentitlement(_:_:_:)
- https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac (the entitlements file's format, `codesign --entitlements`)
- https://developer.apple.com/library/archive/documentation/Miscellaneous/Reference/EntitlementKeyReference/Chapters/EnablingAppSandbox.html (`device.serial`, bookmark scopes, inheritance by a child process)
- https://docs.rs/crate/apple-codesign/0.29.0/source/tests/cmd/sign.trycmd (`rcodesign sign --entitlements-xml-file`)
