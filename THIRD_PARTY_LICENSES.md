# Third-party licenses

The repository's own code is under the [UPL 1.0](LICENSE). This file lists
code it copies from elsewhere, the packages it fetches, and what its
applications link at run time.

## Media under other licences

- *Polymorphic Defunctionalization Through Lambda Set Specialization*, by
  Luke Boswell: the starter example's default song,
  `examples/starter/assets/polymorphic-defunctionalization.mp3`, and its
  timed lyrics, `polymorphic-defunctionalization.lrc`, which `macos.roc
  init` copies into every new app. Copyright © 2026 Luke Boswell; licensed
  under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), not the
  UPL. `examples/starter/assets/CREDITS.md` carries the attribution into
  each app. Lyrics and liner notes:
  <https://gist.github.com/lukewilliamboswell/be88b49154f602495f2821a01f995d1f>.

## Roc packages the compiler fetches

The compiler fetches these by content-addressed URL. Their source is not copied
into this repository.

- [roc-time 0.6.1](https://github.com/lukewilliamboswell/roc-time/releases/download/0.6.1/roc-time-BXJSgpnY5WHHL3ww6LnqE4M8K3uYU8p9G5bvvn2pdQAb.tar.zst), which supplies Gregorian dates.
  Copyright © 2026 Luke Boswell and subsequent authors. UPL Version 1.0.
- [roc-signals 0.8.0-rc2](https://github.com/lukewilliamboswell/roc-signals/releases/tag/0.8.0-rc2)'s
  [engine package](https://github.com/lukewilliamboswell/roc-signals/releases/download/0.8.0-rc2/engine-GKiw1oqhZ1Q3sWgo1mSinHwACzFUCU8cCZPRY7SXYSgh.tar.zst), which the platform imports and re-exposes as `Engine`,
  `Layout`, `Wire` and `Worker`. Copyright © 2026 Luke Boswell; UPL Version
  1.0. Its `Url` module derives from
  [basic-webserver](https://github.com/roc-lang/basic-webserver) (Copyright ©
  2023 Richard Feldman and subsequent Roc authors; UPL Version 1.0).
- [roc-parser 6.0.0-rc.5](https://github.com/lukewilliamboswell/roc-parser/releases/tag/6.0.0-rc.5),
  which the engine package imports. Copyright © 2023 Luke Boswell and
  subsequent authors; UPL Version 1.0.
- [basic-cli 0.28.1](https://github.com/roc-lang/basic-cli/releases/tag/0.28.1),
  the scripts' platform. Copyright © 2022 Richard Feldman and subsequent
  basic-cli authors; UPL Version 1.0. The scripts alone use it, and no
  application links it.
- [roc-lang/http 1.0.0](https://github.com/roc-lang/http/releases/tag/1.0.0),
  which basic-cli uses. Copyright © 2025 Richard Feldman and subsequent Roc
  authors; UPL Version 1.0.
- [roc-blueprint 0.15.0](https://github.com/lukewilliamboswell/roc-blueprint/releases/tag/0.15.0),
  which evaluates `Blueprint.roc`. Copyright © 2026 Luke Boswell and
  subsequent authors; UPL Version 1.0.

## macOS system libraries and generated stubs

Applications link AppKit, Foundation, CoreGraphics, libSystem, libobjc and the
Swift runtime and overlays in `/usr/lib/swift`. macOS supplies all of them at
run time, and the repository does not copy or redistribute any of them.

`scripts/link_inputs.roc` writes the linker stubs in
`platform/targets/macos-sysroot/` from scratch. They are minimal TAPI
descriptions of install names and symbol names, taken only from the reviewed
catalog `host/interfaces.json`. The generator reads no Apple SDK header, `.tbd`
file or framework binary, and the stubs contain no Apple SDK material.

`platform/targets/arm64mac/libhost.a` and `platform/targets/x64mac/libhost.a`
are this repository's Swift host, compiled with Xcode's `swiftc` for Apple
silicon and for Intel Macs (`platform/targets/x64v1mac/libhost.a` is a copy of
the Intel one). Each holds only the host's own object code, and links the
Swift runtime from the system.
