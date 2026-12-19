---
title: Move about, gallery, player and visualizer to tests/apps as fixtures
area: examples
kind: refactor
size: M
depends_on: []
needs_roc_signals_release: no
touches: [examples/about, examples/gallery, examples/player, examples/visualizer, tests/apps/ (new), scripts/check_all.roc, scripts/src/Repo.roc, scripts/build.roc, scripts/bundle.roc, scripts/src/Bundle.roc, scripts/release.roc, scripts/src/Release.roc, scripts/repository-policy.roc.txt, Blueprint.roc, .gitignore, .github/workflows/ci.yml, .github/workflows/release.yml, sbom/examples.json, docs/conventions.adoc, docs/releasing.adoc, docs/examples.adoc, docs/files.adoc, docs/ui.adoc, docs/contributing.adoc, docs/architecture-media.adoc, docs/images, README.md]
---

After this, everything under `examples/` is meant to be an app, and the four examples that are test screens are fixtures the gate still builds and runs. `about` is 35 lines that switch one image between a PNG and a PDF under the words "Version 1.0" (`examples/about/src/main.roc:19-25`). `gallery` is one of each control on four tabs, with a fruit dropdown and a page that counts key presses (`examples/gallery/src/main.roc:115`, `:220-231`). `player` has an "Escape Assets" button that exists to be refused, four transport buttons and a seek slider fixed at 60 seconds (`examples/player/src/main.roc:60`, `:74`, `:78-81`). `visualizer` has five modes, four of them test screens, one a shader that fails to compile on purpose (`examples/visualizer/src/main.roc:8-20`, `:90`). The app that `player` and `visualizer` stand in for already exists: the starter plays songs, has the EQ, draws the twelve presets and edits their shaders as text (`docs/apps.adoc:82-99`).

`tests/matrix/arith` set the precedent: "An app that exists only for the checks is a fixture, not an example" (`docs/contributing.adoc:349-354`). That fixture is built by the `matrix` stage alone. These four need the ordinary build and their 32 specs run, so they get a home of their own.

## The move

`tests/apps/<name>/` is laid out as an example is, with `src/main.roc`, `assets/`, `tests/specs/` and `tests/fixtures/`. It is three levels below the root, as `examples/<name>/src/main.roc` is, so the header's `../../../platform/main.roc` does not change and each move is a `git mv` with its specs and dumps untouched.

| From | To | Specs that run |
|---|---|---|
| `examples/about` | `tests/apps/assets` | `switch` |
| `examples/gallery` | `tests/apps/builders` | `controls`, `hover`, `ranges`, `styles-text` |
| `examples/player` | `tests/apps/audio` | `asset`, `completion`, `eq`, `invalid`, `levels`, `meter-cg`, `meter-metal`, `replace`, `stall`, `timestamps`, `transport` |
| `examples/visualizer` | `tests/apps/surface` | all 16 |

Each fixture's `demo.scm` is deleted, with `docs/images/about.gif`, `gallery.gif`, `player-meter-cg.gif` and `player-meter-metal.gif`. A fixture has no README, no tile and no row in the manual.

`tests/apps/builders` is the fixture the accessibility area proposes as `tests/apps/builders`: one of each builder on a contrived screen. The gallery is that screen today, and each issue that adds a builder adds it there. Other areas have proposed `tests/audio`, `tests/surfaces`, `tests/workers-app`, `tests/apps/menus`, `tests/apps/windows` and `tests/sandbox`; under this convention they are `tests/apps/audio`, `tests/apps/surface`, `tests/apps/workers`, `tests/apps/menus`, `tests/apps/windows` and `tests/apps/sandbox`.

A feature with no honest home among the examples ships with a fixture here and no example. The roadmap's fixtures, nineteen in all: `assets`, `builders`, `audio`, `surface`, `files`, `http` and `workers` from today's examples; `menus`, `windows`, `menubar` (an app with no Dock icon, and opening at login), `grants`, `sandbox`, `sqlite`, `tcp`, `cmd` (programs, helpers and pseudo-terminals), `system` (what the machine reports: `System`, telemetry, serial ports and HID), `video`, `viz` and `packages`. Pasteboard cases go in `files`, pictures from a file or pixels in `assets`, and build variants in `builders`. Generated sound is covered in `audio`. Each is created by the first issue that needs it.

Later issues add to `tests/apps/` by the same rule: "Replace file-inspector with Checksum, an app that verifies downloads" moves `file-inspector` to `tests/apps/files`, "Replace http-fetch with Releases, a browser of a project's releases" moves `http-fetch` to `tests/apps/http`, and "Replace workers with Mandelbrot, a fractal explorer" moves `workers` to `tests/apps/workers`.

## Host work

None. The scripts and workflows change so the fixtures keep every check they have today:

- `Repo.fixture_apps` is `"tests/apps"`. `scripts/build.roc` builds each fixture as it builds an example (`scripts/build.roc:495-540`), and `.gitignore` ignores the built programs there as it does under `examples/`.
- `scripts/check_all.roc`: `fmt` and `specs` add the directory to the paths they read (`:170`, `:212`); `test` runs `roc test` on each fixture's `src/main.roc` (`:241-243`); a new `fixtures` stage after `examples` runs each fixture's specs with the same runner, `--update` and a `FIXTURES="audio"` filter as `EXAMPLES` has (`:320-331`). `Repo.stages` and the CI command line that names stages gain `fixtures` (`.github/workflows/ci.yml:175`).
- `scripts/repository-policy.roc.txt:8` gains a `Dependency` rule for `tests/apps/*/src/main.roc` naming `../../../platform/main.roc`.
- The bundle's consumer test reads its app with assets from `examples/about` (`scripts/src/Bundle.roc:161-162`, `scripts/bundle.roc:254-262`); it reads `tests/apps/assets` instead.
- The release tests every archived example against the published bundle: natively, on an Intel Mac, and cross-compiled from Linux and Windows (`docs/contributing.adoc:507-509`). So that audio, surfaces, assets and the builders keep that coverage, `release -- archive` writes a second archive, `roc-native-macos-fixtures-<version>.zip`, from `tests/apps/` with the release URL in each header, and `release -- test`, `release -- cross-run` and the cross-compile jobs build and run both. The jobs pass it between them as a workflow artifact, as they pass the candidate bundle.
- The nightly run stops covering the four. It runs the latest release's examples archive against each nightly compiler (`.github/workflows/nightly.yml:68-101`), and "Publish the examples archive as a suite the shared nightly runner accepts" (its section "Fixtures stay out of the suite") admits applications under `examples/` alone. The 32 specs that become fixtures run on the pinned compiler in the gate and at release. Music keeps audio and surface drawing under the nightly compiler, so its specs are the ones a compiler regression in those paths would fail.

## Modelling

Quint: none. No host state machine changes.

roc-star: none. A fixture has no `logic/` package and no suite. It is a test, and giving it properties of its own would be contrived.

## Tests

The `fixtures` stage is the test: the same 32 specs pass from their new directories with unchanged dumps. `Repo` gains `expect`s that the stage list contains `fixtures` and that a fixture is never listed among the examples. `Release.examples` matches `examples/<name>/src/main.roc` only (`scripts/src/Release.roc:86-90`), so the examples archive drops the four without further change. The `bundle` stage passes with `tests/apps/assets`.

## Documentation

- `docs/contributing.adoc`: "Specs" replaces its paragraph on `tests/matrix/arith` with the rule for both kinds of fixture: `tests/apps/` is built with the examples and run by the `fixtures` stage; `tests/matrix/` is built by the `matrix` stage alone. `docs/conventions.adoc`, "The check gate" gains the `fixtures` row. `docs/releasing.adoc` names the second archive and says the nightly run does not read it. Its "Audio/visual sync by hand" runs `./examples/visualizer/visualizer` (`docs/contributing.adoc:609` today); it runs the fixture.
- `docs/examples.adoc` loses four rows. `docs/files.adoc`, "Ship assets and an icon with an app" says "The `about` example shows a PNG and a PDF" (`docs/apps.adoc:413` today); it points at the starter's icon.
- `docs/ui.adoc:402` and `:690` send a reader to `examples/visualizer` and `examples/player` for shaders and a whole player. They send them to the starter's `src/Visual.roc`, `src/Editor.roc` and `src/Media.roc`, which are the code an author would copy. `docs/architecture-media.adoc`, "Audio" (`docs/architecture.adoc:1044` today) names the fixture for the Sync Test.
- `README.md`: the `about` and `gallery` tiles go.
- Release notes: "The about, gallery, player and visualizer examples are now test fixtures and are not in the examples archive. The starter is the app that plays audio and draws on a surface."

## Examples

No example improves here. The set shrinks to `counter`, `todos`, `stopwatch`, `contacts`, `http-fetch`, `file-inspector`, `workers` and `starter`; the last three before the starter are replaced by their own issues, and the rest are polished by theirs.

`player` and `visualizer` are not kept as smaller apps, an audio checker and a shader editor. The starter already has the transport, the EQ and a shader editor that compiles as the user types (`examples/starter/src/Editor.roc`, 447 lines; `docs/apps.adoc:98-99`), so two more audio apps would repeat it. What an author needs from a smaller app is the 220 lines that speak to `Audio`, which is `examples/starter/src/Media.roc`, and the manual points there. The media area reached the same view and depends on this issue.

## Open questions

- Publish the fixtures archive as a release asset, or keep it a workflow artifact? I recommend a workflow artifact. Once the nightly reads the examples archive alone, the release's own jobs are the fixtures archive's only readers, and they can take it from the workflow. A published asset would need an SBOM composition of its own, since `tests/apps/audio` ships `assets/sample.wav`, and it would put test screens beside the examples a user downloads. If it is published after all, `roc-native-macos-fixtures-<version>.zip` is the name the shared runner's selection does not match.
- Should `tests/matrix/arith` move to `tests/apps/arith`? I recommend leaving it. Only the `matrix` stage builds it, every way, and its header is one level deeper.

## References

- `docs/contributing.adoc:349-354` (the fixture rule), `scripts/src/Repo.roc:34-51` (`matrix_apps`, `matrix_fixtures`), commit `30e9387` ("Make arith a matrix fixture").
- roc-native-windows: `scripts/build.roc:38-49` (`test_apps`), `docs/apps.adoc:1304-1310` (fixtures named for contributors), `tests/todos-fixture`, `tests/workers-fixture`.
