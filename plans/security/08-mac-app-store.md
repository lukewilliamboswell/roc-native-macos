---
title: Find out what a Mac App Store submission needs from the tool and the host
area: security
kind: research
size: M
depends_on: ["Let an app opt in to the App Sandbox"]
needs_roc_signals_release: no
touches: [docs/ship.adoc, docs/security.adoc]
---

An app author who wants their app in the Mac App Store learns from the manual exactly what to do with a packaged app, and the maintainers learn what the tool must write for it. Today `package` produces a zip signed ad hoc or with a Developer ID and notarized (`cli/Package.roc:60`, `cli/Sign.roc:85-88`), which is the form for distribution outside the store. The store takes a sandboxed app, signed with a different identity, inside an installer package, and none of that exists here.

This issue is a trial submission and a written answer. It adds no feature. Its output is a section of the manual and the issues for whatever the tool lacks.

## Host work

Take one sandboxed example through a submission to App Store Connect, as far as TestFlight processing, and record each step and each refusal. What Apple's documentation says is needed, to be confirmed by doing it:

- The App Sandbox, which "Let an app opt in to the App Sandbox" provides.
- A signature from an "Apple Distribution" identity, with two more entitlements in the file: `com.apple.application-identifier` and `com.apple.developer.team-identifier`.
- A provisioning profile at `Contents/embedded.provisionprofile`.
- An installer package made with `productbuild --sign <identity> --component <app> /Applications <pkg>` and signed with a "3rd Party Mac Developer Installer" identity.
- An upload with Transporter or `altool`.
- In `Info.plist`: `LSApplicationCategoryType`, which `macos.json` already has as `category` (`cli/Meta.roc:29`), and `ITSAppUsesNonExemptEncryption`, which Apple says may be `NO` for an app that only makes HTTPS connections through URLSession.
- No `com.apple.quarantine` attribute on any file in the app.
- An icon in every size the store asks for.

Questions the trial answers:

1. Does App Store Connect accept a program whose load command records the macOS 11.0 SDK? Roc's linker writes the deployment version as the SDK version (roc-lang/roc `src/target/mod.zig:180`). Apple's published minimum-SDK rules name iOS, iPadOS, tvOS, visionOS and watchOS, and say nothing of macOS.
2. Does the store's automated check for private API pass? Every system symbol the host links is in `host/interfaces.json` with its evidence, so a refusal names an entry to review.
3. Can the installer package be written and signed from Linux or Windows? `macos.roc build` and `package` only write files and run `roc` and a signer. If `rcodesign` 0.29.0 cannot sign a flat package with an installer identity, a store build needs a Mac, and the manual says so.
4. Which App Transport Security exceptions need a written justification in review? Apple says a per-host `NSExceptionAllowsInsecureHTTPLoads` does.
5. Does the app need the hardened runtime as well as the sandbox, and does a store build keep the `RocDevelopmentVariables` rule from "Make a Developer ID app ignore the ROC_ development variables"? It should lock them, as a Developer ID build does.

No thread, entry point or system symbol is new in this issue. A feature it leads to states its own.

## Modelling

Quint. This issue adds no state machine, names no model and changes none: it is a trial and a manual section.

roc-star. This issue adds no Roc. If it leads to a store entitlements file, the `entitlements` target in `tests/star/tool/correctness.roc` gains the two identifier entitlements in the issue that writes them.

## Tests

None in the gate: a submission needs an Apple Developer account, a distribution certificate and App Store Connect, which CI does not have. The trial's commands and Apple's responses are recorded in the issue. Checks that need no account, such as the absence of the quarantine attribute in a packaged app, go into the `bundle` stage in the follow-up that needs them.

## Documentation

- `docs/ship.adoc` gains "Submit to the Mac App Store", a how-to: the steps that work with the tool's output and Apple's own tools on a Mac, each command in full, and which steps the tool does not do. A step that cannot be done at all is said plainly, with a link to its issue.
- `docs/security.adoc`, "The App Sandbox", explanation: one paragraph on what the store's review adds to the sandbox and what it does not check.
- Release notes: "The manual says how to submit a sandboxed app to the Mac App Store."

## Examples

This ships with no example and no fixture. The trial submits Releases (`examples/releases`), the sandboxed app, under a bundle identifier that belongs to the maintainer's team and is not committed. Nothing is released to the store's public listing, and Releases itself does not change.

## Open questions

- Whether the tool should build the store package itself. I recommend deciding after the trial: a `package --store` that writes the entitlements and runs `productbuild` on a Mac is small, and a package writer that works on Linux is not.
- Whether a store build is a goal before 1.0. I recommend the manual section now and the tool support only if an author asks for it.

## References

- https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac
- https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution
- https://developer.apple.com/documentation/security/app-sandbox
- https://developer.apple.com/documentation/security/complying-with-encryption-export-regulations
- https://developer.apple.com/news/upcoming-requirements/
- roc-native-windows has no store packaging; its `docs/security.adoc` ("Process isolation") leaves OS isolation to the deployer.
