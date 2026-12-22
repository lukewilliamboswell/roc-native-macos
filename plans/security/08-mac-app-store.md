---
title: Find out what a Mac App Store submission needs from the tool and the host
area: security
kind: research
size: M
depends_on: ["Let an app opt in to the App Sandbox"]
needs_roc_signals_release: no
touches: [docs/ship.adoc, docs/security.adoc]
---

An app author preparing for Mac App Store distribution learns from the manual every step required beyond `macos.roc package`, and the maintainers learn which gaps require follow-up issues in the tool or host. Today `macos.roc package` writes a zip signed ad hoc or with Developer ID (`cli/Package.roc`, `cli/Sign.roc`) for direct distribution outside the store, whereas the Mac App Store requires a sandboxed app signed with an Apple Distribution identity inside a signed installer package.

This issue is a trial submission and documentation update; it adds no runtime code or CLI flags directly.

## Host work

Take one sandboxed app (`examples/releases`) through an App Store Connect submission up to TestFlight processing under a private team bundle ID, recording every step and any Apple refusal.

Explicit security and build invariants verified during the trial:

- `Info.plist` (`cli/App.roc`) and `.entitlements` (`cli/Entitlements.roc`) remain pure Roc XML-escaped generators that run on Linux, Windows, and macOS (`macos.roc build` / `package`), while store-only Apple tooling (`productbuild`, Transporter, `altool`) is documented as macOS-only unless `rcodesign` supports installer signing.
- Store builds require `com.apple.security.app-sandbox` (`sandbox` in `macos.json`), retain `Settings.current` lockout of `ROC_*` development variables (`RocDevelopmentVariables` absent, per `security/03-ignore-development-variables.md`), and keep `ServiceTable` `Authority` checks (`NotGranted` `253` and `.stop`) active in the host.
- Store packaging also requires Apple Distribution signing with `com.apple.application-identifier` and `com.apple.developer.team-identifier` plus `Contents/embedded.provisionprofile`, an installer package built with `productbuild --sign <identity> --component <app> /Applications <pkg>` and signed with a "3rd Party Mac Developer Installer" identity, upload via Transporter or `altool`, `LSApplicationCategoryType` (`category` in `cli/Meta.roc`) and `ITSAppUsesNonExemptEncryption` (`NO` for apps using only standard HTTPS via `URLSession`), zero `com.apple.quarantine` extended attributes on bundle files, and all required store icon sizes.

**Prerequisite before submission: update `LC_BUILD_VERSION.sdk`.** Roc's linker (`src/target/mod.zig`) currently stamps `LC_BUILD_VERSION.sdk = 11.0`, which triggers a guaranteed `ITMS-90725` App Store Connect rejection because Apple requires binaries submitted to the store to record a current minimum macOS SDK version. Before running the trial submission, resolve this prerequisite via either an upstream `roc-lang/roc` change passing `-platform_version macos <minos> <sdk>` (setting `sdk` to the pinned Xcode SDK while keeping `minos` at the deployment target) or a post-link Mach-O `LC_BUILD_VERSION.sdk` version stamp step applied before signing (verified with `otool -l` or `vtool -show-build`).

Four remaining concrete questions to settle and record in the issue and follow-up issues:

1. Does Apple's automated private-API check pass cleanly with all symbols in `host/interfaces.json`? (Any flagged symbol triggers a reviewed catalog/host follow-up.)
2. Can `rcodesign` 0.29.0 sign a flat installer `.pkg` on Linux/Windows, or does store packaging require macOS `productbuild`?
3. Do any App Transport Security `NSExceptionAllowsInsecureHTTPLoads` entries require written review justification?
4. Does a store submission require hardened runtime alongside App Sandbox, and does `Settings.current` confirm `ROC_*` development variables stay disabled?

Any tool gaps uncovered (such as `--store` packaging, `ITSAppUsesNonExemptEncryption`, store identifier entitlements in `tests/star/tool/correctness.roc`, or a `bundle` stage check for `com.apple.quarantine`) become dedicated follow-up issues.

## Modelling

Quint. None: this is a trial submission and documentation plan.

roc-star. None directly (any store entitlements extension to `tests/star/tool/correctness.roc` lands in its own follow-up issue).

## Tests

No gate test can submit to App Store Connect because CI has no Apple Developer account or distribution certificate. Every command run during the trial and Apple's exact responses are recorded in the issue; local checks that need no account (such as verifying zero `com.apple.quarantine` xattrs in `bundle`) are filed as follow-up checks.

## Documentation

- `docs/ship.adoc` ("Submit to the Mac App Store", how-to): full step-by-step commands combining `macos.roc` output with Apple's tools on macOS, including verifying/updating `LC_BUILD_VERSION.sdk` (avoiding `ITMS-90725`), noting explicitly which steps must run on macOS, and linking follow-up issues for missing tool automation.
- `docs/security.adoc` ("The App Sandbox", explanation): one paragraph stating what App Store review validates on top of the App Sandbox (private API, entitlements, encryption declaration) and what it does not guarantee.
- Release notes: "The manual says how to submit a sandboxed app to the Mac App Store."

## Examples

None committed. The trial submits `examples/releases` under a temporary private bundle ID without publishing to the store or modifying `examples/releases` source.

## Decisions

- **Treat updating `LC_BUILD_VERSION.sdk` as a concrete prerequisite before App Store submission**: Because Roc's current `LC_BUILD_VERSION.sdk = 11.0` triggers a guaranteed `ITMS-90725` rejection on App Store Connect, require either an upstream `roc-lang/roc` `-platform_version macos <minos> <sdk>` fix or a post-link Mach-O SDK version stamp before signing rather than treating SDK 11.0 acceptance as an open trial question.
- **Defer `package --store` automation until after the trial**: Record the exact manual macOS submission steps first and file a scoped follow-up only after measuring which steps `rcodesign` vs `productbuild` require.
- **Ship documentation before 1.0**: Provide the complete Mac App Store submission guide now and defer automated `.pkg` generation until requested by app authors.

## Performance

- **What can grow:** nothing new in an app. This is a trial submission and documentation, apart from the version stamp applied before signing.
- **Record:** run the Releases specs on the stamped binary and `compare` with an unstamped one, since a newer recorded SDK can change how AppKit behaves. There is no new bench.
- **Expected cost:** the same turns, views, layout passes and allocations before and after the stamp. The stamp is one pass over the binary at package time and adds nothing to `run`, `test` or a smoke run.
- **Look for:** new layout or view work that the newer SDK turns on, and any stamp step that runs on every build.
- **Queries:** `compare`, `syncs`, `turns` and `resources`. The pull request says that the manual changes run no code.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] Prerequisite `LC_BUILD_VERSION.sdk` update (via upstream `roc-lang/roc` `-platform_version macos <minos> <sdk>` or a post-link Mach-O SDK version stamp applied before signing and verified with `otool -l` / `vtool -show-build`) is in place so the binary clears App Store Connect's `ITMS-90725` minimum SDK check.
- [ ] Trial submission of sandboxed `examples/releases` reaches TestFlight processing (or records every Apple refusal) with concrete answers to all four remaining trial questions (private API scan against `host/interfaces.json`, `rcodesign` vs `productbuild`, ATS justification, and hardened runtime / `RocDevelopmentVariables` lockout).
- [ ] Follow-up issues are filed for every discovered tool/host gap (`LC_BUILD_VERSION.sdk` upstream/tool integration if stamped post-link, `ITSAppUsesNonExemptEncryption`, store entitlements, `com.apple.quarantine` check in `bundle`, and optional `--store` flag).
- [ ] `docs/ship.adoc` ("Submit to the Mac App Store") and `docs/security.adoc` ("The App Sandbox") document the complete workflow, macOS-only vs cross-OS boundaries, and threat boundaries; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac
- https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution
- https://developer.apple.com/documentation/security/app-sandbox
- https://developer.apple.com/documentation/security/complying-with-encryption-export-regulations
- https://developer.apple.com/news/upcoming-requirements/
- roc-native-windows: `docs/security.adoc` ("Process isolation") has no store packaging counterpart.
