# tag::app-header[]
app [grants, main] {
	logic: "../logic/main.roc",
	pf: platform "../../../platform/main.roc",
}
# end::app-header[]

import pf.SystemFacts
import pf.Engine
import pf.Grants
import Editor
import Export
import Player
import Store
import Words

## Music needs playback, workers to read lyrics and to read and export presets,
## and the songs, lyrics and presets that the listener gives it.
grants = Grants.use([Grants.audio, Grants.workers, Grants.files])

expect Grants.check(grants) == Ok({})

## Music is a starter app with playback, lyrics and reactive visuals.
## Press Play to hear the bundled song, or drop in a song and its lyric
## file. Command-L shows the lyrics over the visualizer.
##
## Start here when adapting the starter:
##
## - Compose the window in `Player.roc` and put shared state and decisions
##   in `Store.roc`. Use `Panels.roc` for the queue and EQ, `Editor.roc`
##   for preset controls and `Widgets.roc` for reusable controls.
## - Send playback commands through `Media.roc`, draw through `Visual.roc`
##   and read and display lyric files in `Words.roc`. See `Export.roc`
##   for a worker that builds a file, `Words.read` for one that reads a
##   file, and `Build.roc` for build settings.
## - Keep pure logic in `logic/`, whose modules `main.roc` exposes.
##   `Queue.roc` orders tracks, `SavedQueue.roc` keeps them for the next
##   launch, `Pairing.roc` matches files, and `Lyrics.roc` parses and selects lyric lines. `Eq.roc` models the
##   equalizer and `Prefs.roc` saves listener choices. `Preset.roc`
##   defines documents written by `JsonValue.roc` and drawn by `Scene.roc`.
##   `Library.roc` collects the built-ins, with shaded presets in `Gallery.roc`.
## - Update the affected behaviours in `tests/specs/`. Add fixtures in
##   `tests/fixtures/` and put new properties in `tests/star/correctness.roc`.
## - Set build-time defaults in `config/release/`. The app icon lives in `assets/`.
##
## From the app created by `init`, use `roc run macos dev` to iterate,
## `roc run macos test` to run expects and specs, and `roc run macos run`
## to try the assembled app. Run `roc run macos star` for the logic suites.
## https://lukewilliamboswell.github.io/roc-native-macos/get-started.html#work-on-the-starter
main : Engine.Program(_)
main =
	# Initialize the settings in Store.start and keep them up to date in Player.
	Engine.program_store(
		{ storage_keys: [Store.presets_key, Store.prefs_key, Store.songs_key, Store.current_key], media: SystemFacts.queries },
		|boot| Store.start(boot).sending(Player.senders()),
		|boot| Player.view(Store.opening(Store.queue_at(boot))),
	)
		.with_workers([Export.task.registration(), Words.read.registration(), Editor.load.registration()])
