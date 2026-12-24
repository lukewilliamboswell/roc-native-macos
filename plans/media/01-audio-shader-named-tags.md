---
title: Replace Bool and Some/None in Audio and Ui.Shader with named tags
area: media
kind: refactor
size: S
depends_on: []
needs_roc_signals_release: no
touches: [platform/Audio.roc, platform/Ui.roc, host/audio/Audio.swift, host/tests/AudioServiceTests.swift, docs/services.adoc, docs/ui.adoc, docs/releases/, tests/apps/audio, tests/apps/surface, examples/starter, cli/Bundle.roc]
---

A few names in `Audio` and `Ui.Shader` break the Roc style guide, and one error says the wrong thing. They change before 1.0 or never, so this lands before a release.

## Proposed API

```roc
## platform/Audio.roc
Processing : [Equalized, Bypassed]

Command : [
	...
	Process(Processing),   # was Bypass(Bool)
	...
]

Eq : { processing : Processing, preamp_db : F32, gains_db : List(F32) }   # was bypass : Bool

## `Unreadable(why)`: the file was changed or deleted after the app got it.
Error : [Unsupported(Str), Corrupt(Str), Unreadable(Str), Output(Str)]
```

```roc
## platform/Ui.roc
Stage : [NoStage, Stage(Str)]   # was [None, Some(Str)]

ShaderParam : { name : Str, value : Number }   # was (Str, Number)

ShaderProps := { warp : Stage ?? NoStage, composite : Stage ?? NoStage, params : List(ShaderParam) ?? [] }

Shader : [NoShader, Shaders(ShaderProps)]
```

`Unreadable` is new. A file that was changed or deleted after the person chose it fails as `Corrupt` today, so Music says that the file is damaged. The word is the one that `Files` uses, and Music then says to choose the file again.

`Audio` stays one session, and `AudioError` stays as it is. The `Bool` of `Ui.hover` isn't part of this.

## Host work

The host answers a changed or deleted file with a tag of its own. The bytes of every other command and answer, and the text of the shader attributes, stay as they are.

## Modelling

None.

## Tests

- The `expect`s of `platform/Audio.roc` and `platform/Ui.roc`, and the specs of the two fixture apps and of Music, in the new spelling. The bytes and texts that they expect don't change.
- A host test in which a file is deleted before `Load`, and Music's sentence for it.

## Documentation

`docs/services.adoc` ("Audio"), `docs/ui.adoc` ("Shaders") and a line in the release notes for each name.

## Performance

- **What can grow:** nothing new. The names cost no more commands, bytes or views than before.
- **Record:** nothing. The bounds that the specs have hold it.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Audio` and `Ui.Shader` have the names above, and no `Bool`, `Some` or `None` is left in them.
- [ ] A file that was changed or deleted before `Load` answers `Unreadable`.
- [ ] Music, with `cli/Bundle.roc` regenerated, the fixture apps and the manual use the new names.
