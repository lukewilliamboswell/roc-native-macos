# Third-party licenses

The repository's own code is under the [UPL 1.0](LICENSE). This file lists
code it copies from elsewhere, the packages it fetches, and what its
applications link at run time.

## Media under other licences

- *Polymorphic Defunctionalization Through Lambda Set Specialization*, by
  Luke Boswell: the starter example's default song,
  `examples/starter/assets/polymorphic-defunctionalization.mp3`, and its
  timed lyrics, `polymorphic-defunctionalization.lrc`, which `roc run macos
  init` copies into every new app. Copyright © 2026 Luke Boswell; licensed
  under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), not the
  UPL. `examples/starter/assets/CREDITS.md` carries the attribution into
  each app. Lyrics and liner notes:
  <https://gist.github.com/lukewilliamboswell/be88b49154f602495f2821a01f995d1f>.

- IBM Plex Mono, Copyright © 2017 IBM Corp., under the
  [SIL Open Font License 1.1](https://openfontlicense.org/open-font-license-official-text/).
  Stopwatch ships the Medium TrueType face. The Windows fixture uses the
  Regular, Bold, Italic and Bold Italic OpenType faces. All come from
  [IBM Plex v6.4.0](https://github.com/IBM/plex/releases/tag/v6.4.0).
  Each directory carries the upstream licence and asset credits.

## Roc packages the compiler fetches

The compiler fetches these by content-addressed URL. Their source is not copied
into this repository.

- [roc-time 0.6.1](https://github.com/lukewilliamboswell/roc-time/releases/download/0.6.1/roc-time-BXJSgpnY5WHHL3ww6LnqE4M8K3uYU8p9G5bvvn2pdQAb.tar.zst), which supplies Gregorian dates.
  Copyright © 2026 Luke Boswell and subsequent authors. UPL Version 1.0.
- [roc-signals 0.10.0](https://github.com/lukewilliamboswell/roc-signals/releases/tag/0.10.0)'s
  [engine package](https://github.com/lukewilliamboswell/roc-signals/releases/download/0.10.0/engine-DEgjeYswFwzf74NtPnnwgoTVc2rToDkrsjxUhHRS5nAF.tar.zst), which the platform imports and re-exposes as `Engine`,
  and `Layout`. Copyright © 2026 Luke Boswell; UPL Version
  1.0. Its `Url` module derives from
  [basic-webserver](https://github.com/roc-lang/basic-webserver) (Copyright ©
  2023 Richard Feldman and subsequent Roc authors; UPL Version 1.0).
- The Roc service modules adapt code from [roc-native-windows](https://github.com/lukewilliamboswell/roc-native-windows/tree/403e6c8eb42fe08943a87b1fcdaf35bbf24ce5e2/platform).
  Copyright © 2026 Luke Boswell. UPL Version 1.0.
- [roc-cbor 0.6.3](https://github.com/lukewilliamboswell/roc-cbor/releases/download/0.6.3/J3xX4n61WoMZKK3tdWTnZBdKaVbi8SvXvmtC5i3qDAER.tar.zst),
  which the engine package imports. Copyright © 2026 Heorhii Bulakh and
  subsequent roc-cbor authors; UPL Version 1.0.
- [roc-parser 6.0.0-rc.5](https://github.com/lukewilliamboswell/roc-parser/releases/download/6.0.0-rc.5/822J9njyNR1vgyX1KG4ck496dBx3AnLfvn2zHXn15Ksw.tar.zst),
  which the engine package imports. Copyright © 2023 Luke Boswell and
  subsequent authors; UPL Version 1.0.
- [roc-parser 8.0.0](https://github.com/lukewilliamboswell/roc-parser/releases/tag/8.0.0),
  which Contacts and Checksum import to write CSV. Copyright © 2023 Luke
  Boswell and subsequent authors; UPL Version 1.0.
- [roc-lang/unicode 4.3.3](https://github.com/roc-lang/unicode/releases/download/4.3.3/AJfFMmhvmbgn7THAF1E1sofC3dZaVWPFmVV7GH8Bc7k7.tar.zst),
  which both releases of roc-parser import. Copyright © 2019 Richard Feldman
  and subsequent Roc authors; UPL Version 1.0.
- [basic-cli 0.28.1](https://github.com/roc-lang/basic-cli/releases/tag/0.28.1),
  the scripts' platform. Copyright © 2022 Richard Feldman and subsequent
  basic-cli authors; UPL Version 1.0. The scripts alone use it, and no
  application links it.
- [roc-lang/http 1.0.0](https://github.com/roc-lang/http/releases/tag/1.0.0),
  which basic-cli uses. Copyright © 2025 Richard Feldman and subsequent Roc
  authors; UPL Version 1.0.
- [roc-blueprint 0.16.0](https://github.com/lukewilliamboswell/roc-blueprint/releases/tag/0.16.0),
  which evaluates `Blueprint.roc`. Copyright © 2026 Luke Boswell and
  subsequent authors; UPL Version 1.0.

## Zig worker runtime

Each `libhost.a` contains the worker runtime built with
[Zig 0.17.1](https://ziglang.org/download/0.17.1/zig-0.17.1.tar.xz).
It includes [zio 0.20.1 at `c1c5371a0192`](https://github.com/lukewilliamboswell/zio/tree/c1c5371a019260a585064ac2c143aaeb080caef4),
the Zig standard library code it uses and, on Intel, an adaptation of
Zig's `lib/compiler_rt/stack_probe.zig`. The following MIT notices cover
zio and the Zig code.

Copyright (c) 2025 Lukas Lalinsky

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

---

This project includes code from the Zig standard library:

Copyright (c) Zig contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.

## macOS system libraries and generated stubs

Applications link AppKit, Foundation, CoreGraphics, CoreText, libSystem, libobjc and the
Swift runtime and overlays in `/usr/lib/swift`. macOS supplies all of them at
run time, and the repository does not copy or redistribute any of them.

`scripts/link_inputs.roc` writes the linker stubs in
`platform/targets/macos-sysroot/` from scratch. They are minimal TAPI
descriptions of install names and symbol names, taken only from the reviewed
catalog `host/interfaces.json`. The generator reads no Apple SDK header, `.tbd`
file or framework binary, and the stubs contain no Apple SDK material.

`platform/targets/arm64mac/libhost.a` and `platform/targets/x64mac/libhost.a`
contain the Swift host and the Zig worker runtime for Apple silicon and
Intel Macs. The `x64v1mac` library is a copy of the Intel one. Applications
link the Swift runtime from the system.
