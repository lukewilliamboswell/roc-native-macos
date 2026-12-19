# tag::app-header[]
app [grants, main] {
	logic: "../logic/main.roc",
	pf: platform "../../../platform/main.roc",
}
# end::app-header[]

import pf.Engine
import pf.Grants
import Export
import Player
import Store

grants = Grants.use([Grants.audio, Grants.workers])

## Music is a starter app with playback, lyrics and reactive visuals.
## Press Play to hear the bundled song, or drop in a song and its lyric
## file. Command-L shows the lyrics over the visualizer.
##
## Start here when adapting the starter:
##
## - Compose the window in `Player.roc` and put shared state and decisions
##   in `Store.roc`. Give reusable controls their inputs in `Widgets.roc`.
## - Keep rules such as parsing and validation in `logic/`, where the app
##   and the roc-star suites can share them.
## - Send playback commands through `Media.roc` and draw through
##   `Visual.roc`. See `Export.roc` for a worker that builds a file.
## - Update the affected behaviours in `tests/specs/`. Add fixtures in
##   `tests/fixtures/` and put new properties in `tests/star/correctness.roc`.
## - Set build-time defaults in `config/release/`. The app icon lives in `assets/`.
##
## From the app created by `init`, use `roc run macos dev` to iterate,
## `roc run macos test` to run expects and specs, and `roc run macos run`
## to try the assembled app.
## https://lukewilliamboswell.github.io/roc-native-macos/get-started.html#work-on-the-starter
main : Engine.Program(_)
main =
	Engine.program_store({ storage_keys: [Store.presets_key, Store.prefs_key] }, Store.start, |_boot| Player.view())
		.with_workers([Export.task.registration()])
