import pf.App
import pf.SystemFacts
import pf.Engine exposing [File, Signal]
import pf.Format
import pf.Files
import pf.Ui
import pf.Worker
import logic.Eq
import logic.Leave
import logic.Library
import logic.Lyrics
import logic.Pairing
import logic.Prefs
import logic.Preset
import logic.Queue
import logic.SavedQueue
import logic.Scene
import Media
import "../assets/polymorphic-defunctionalization.lrc" as default_lrc : Str

## Own the queue, player, EQ, preset library, editor draft and lyrics
## settings here. Give state used by one widget to `Engine.state` (see
## `Widgets.section`). Use `.map` or `Engine.derive` for a value that
## follows other state (see `Player.drawing`).
##
## A decision returns writes, like `Store.toggled_lyrics`. Attach it with
## `Engine.handle_by` for an event or `Engine.react` for an effect reply.
## Check the result in an expect with `Store.store.after(writes).read(cell)`.
##
## `Store.send` posts playback commands, which `Media.sender` sends. Keep reusable
## widgets independent of this store by passing them values and handlers.
## https://lukewilliamboswell.github.io/roc-native-macos/get-started.html#work-on-the-starter
Store := [Music].{

	## The player opens with its controls visible until AppKit reports a change.
	initial_presentation : Ui.WindowState
	initial_presentation = Normal

	## A song in the queue: where it comes from (a file the listener gave,
	## held as long as it is queued, or the app's own asset), its title, and
	## its words.
	Track : { file : Media.Source, title : Str, lyrics : LyricState }

	## A song's words: none, a lyric file of an earlier launch that is opened
	## when the song is current, one being read, the words read from
	## one, or why one could not be read.
	LyricState : [NoLyrics, Remembered(Str), Reading(Str), Loaded({ name : Str, words : Lyrics.Words }), Unreadable({ name : Str, why : Str })]

	## A file of an earlier launch to open: the song's place in the queue, and
	## the name for a sentence about it. `turn` is the queue's generation, so
	## choosing the song again asks again.
	Wanted : [NothingWanted, Wanted({ id : U64, name : Str, turn : U64 })]

	## What the host remembers for the next launch (`Player.keeping`).
	Keeping : [Keep({ key : Str, file : File, title : Str }), Forget(Str)]

	## A lyric file waiting to be read for the queue entry `entry`.
	LyricRead : { entry : U64, file : File }

	## The preset editor: the draft (always a valid preset, the last one
	## that was), its saved baseline, and the raw JSON text and Save As name.
	Editor : {
		draft : Preset.Doc,
		saved : Try(Preset.Doc, [NewPreset]),
		text : Str,
		valid_text : Bool,
		problems : List(Preset.FieldError),
		name : Str,
	}

	## A preset file being read, or nothing to import.
	Importing : [NotImporting, ImportReading(File)]

	## An export a worker is building (`Export`): the preset's name and file
	## text, and a count so that exporting the same preset again asks again.
	Exporting : [NotExporting, Building({ name : Str, text : Str, serial : U64 })]

	# TODO(single-field-builder)
	## The store: its name, then its cells with their starting values.
	## Each cell changes independently, and a write wakes only the views
	## that read that cell, so keep separate concerns in separate cells.
	## Group the cells by feature. That also keeps writes cheap: a write takes a
	## step for each cell or group listed before its own.
	##
	## A store needs at least two cells. `roc check` rejects a record builder
	## with a single field, such as `{ a: Engine.cell(0) }.Engine.Cells`.
	store = Engine.store(
		Store.Music,
		{

			## What plays, and how it sounds. For the order of the cells, see
			## "Recover from common mistakes" in the manual.
			playback: {
				player: Engine.cell({ ..Media.stopped, generation: Queue.generation(Store.first_queue) }),

				## The commands for the player (`Store.send`, `Media.sender`).
				media: Engine.outbox_cell({}),
				queue: Engine.cell(Store.first_queue),

				## The song that `Player.remembered_song` opens, and the files to
				## remember or forget.
				wanted: Engine.cell(NothingWanted),
				keeping: Engine.outbox_cell({}),
				volume: Engine.cell(Prefs.defaults.volume),
				measured: Engine.cell({ track: 0.U64, db: -60.I64 }),
				eq: Engine.cell(Prefs.defaults.eq),

				## The audio output playing (`Media.Status.output`), and the
				## picture's sync offset kept for each output calibrated.
				output: Engine.cell({ name: "", uid: "" }),
				offsets: Engine.cell(Prefs.defaults.offsets),
			}.Engine.Cells,

			## The words over the picture.
			lyrics: {

				## Lyric files waiting to be read, read one at a time (`Words.reading`).
				reads: Engine.cell([]),

				## The lyric file that `Player.remembered_lyrics` opens.
				wanted: Engine.cell(NothingWanted),
				lyrics_on: Engine.cell(Prefs.defaults.lyrics),
				lyric_size: Engine.cell(Prefs.defaults.lyric_size),

				## Whether the overlay shows every line (Read all) or follows the song.
				reading_all: Engine.cell(Bool.False),
			}.Engine.Cells,

			## How the user writes numbers.
			region: Engine.cell(Format.en_us),

			## What the picture may do on this Mac.
			picture: {
				facts: Engine.cell(SystemFacts.usual),
				show_motion: Engine.cell(Bool.False),

				## What the surface's shaders are doing: running, drawing the simple
				## fallback, or failing to compile.
				shader_status: Engine.cell(NoShader),
			}.Engine.Cells,

			## The listener's presets, and the editor of one.
			presets: {

				## The listener's own presets; the built-ins are `Library.builtins`.
				mine: Engine.cell([]),
				chosen: Engine.cell(Prefs.defaults.preset),
				editor: Engine.cell(Store.editing(Library.default)),

				## A preset file that a worker is reading (`Editor.importing`).
				importing: Engine.cell(NotImporting),
				exporting: Engine.cell(NotExporting),

				## The file an export built, for the save panel (`Export.saving`).
				saving: Engine.outbox_cell({}),
			}.Engine.Cells,

			## The window, its panels, and leaving it.
			window: {

				## Keep the selected panel while the full-screen picture hides it.
				presented: Engine.cell(Store.initial_presentation),
				panel: Engine.cell("Hide Panels"),
				leave: Engine.cell(Leave.initial),
				exit_commands: Engine.outbox_cell({}),
				# File > Open… asks for songs in a panel, one at a time.
				adding: Engine.outbox_cell({}),
				panel_open: Engine.cell(Bool.False),

				## One line about the last thing that happened.
				notice: Engine.cell(Store.greeting(Store.first_queue)),
			}.Engine.Cells,
		}.Engine.Cells,
	)

	## The store's cells, for views and decisions to read and write.
	## Give every cell its type here. An empty list, outbox or tag leaves the
	## type open, and Roc then builds the whole store again at each reference
	## to `cells` instead of once at compile time.
	cells : {
		playback : {
			player : Engine.Cell(_, Media.Player),
			media : Engine.OutboxCell(_, Media.Command),
			queue : Engine.Cell(_, Queue(Track)),
			wanted : Engine.Cell(_, Wanted),
			keeping : Engine.OutboxCell(_, Keeping),
			volume : Engine.Cell(_, I64),
			measured : Engine.Cell(_, { track : U64, db : I64 }),
			eq : Engine.Cell(_, Eq.Settings),
			output : Engine.Cell(_, Media.Output),
			offsets : Engine.Cell(_, List(Prefs.Offset)),
		},
		lyrics : {
			reads : Engine.Cell(_, List(LyricRead)),
			wanted : Engine.Cell(_, Wanted),
			lyrics_on : Engine.Cell(_, Bool),
			lyric_size : Engine.Cell(_, Prefs.LyricSize),
			reading_all : Engine.Cell(_, Bool),
		},
		region : Engine.Cell(_, Format.Region),
		picture : {
			facts : Engine.Cell(_, SystemFacts),
			show_motion : Engine.Cell(_, Bool),
			shader_status : Engine.Cell(_, Ui.ShaderStatus),
		},
		presets : {
			mine : Engine.Cell(_, List(Preset.Doc)),
			chosen : Engine.Cell(_, Str),
			editor : Engine.Cell(_, Editor),
			importing : Engine.Cell(_, Importing),
			exporting : Engine.Cell(_, Exporting),
			saving : Engine.OutboxCell(_, File),
		},
		window : {
			presented : Engine.Cell(_, Ui.WindowState),
			panel : Engine.Cell(_, Str),
			leave : Engine.Cell(_, Leave.State),
			exit_commands : Engine.OutboxCell(_, Engine.Command),
			adding : Engine.OutboxCell(_, {}),
			panel_open : Engine.Cell(_, Bool),
			notice : Engine.Cell(_, Str),
		},
	}
	cells = Store.store.cells()

	## The local storage keys: the listener's presets, their other choices, the
	## songs of the queue and the current one. Every key the app uses is declared to the program
	## (`src/main.roc`).
	presets_key : Str
	presets_key = "presets"

	prefs_key : Str
	prefs_key = "prefs"

	songs_key : Str
	songs_key = "songs"

	current_key : Str
	current_key = "current-song"

	## The store a launch starts with: the queue, the presets and the choices saved last
	## time (`Player.saving` writes them), or none. A chosen preset that is
	## gone falls back to Scope.
	start : Engine.Boot -> Engine.Store(_, _)
	start = |boot| {
		mine = Library.from_storage(Engine.boot_storage(boot, Store.presets_key) ?? "")
		saved_prefs = Prefs.decode(Engine.boot_storage(boot, Store.prefs_key) ?? "")
		chosen = Library.find(mine, saved_prefs.preset) ?? Library.default
		queue = Store.queue_at(boot)
		Store.store
			.with_initial(Store.cells.region, boot.region)
			.with_initial(Store.cells.playback.queue, queue)
			.with_initial(Store.cells.playback.player, { ..Media.stopped, generation: Queue.generation(queue) })
			.with_initial(Store.cells.window.notice, Store.greeting(queue))
			.with_initial(Store.cells.picture.facts, SystemFacts.at_boot(boot) ?? SystemFacts.usual)
			.with_initial(Store.cells.presets.mine, mine)
			.with_initial(Store.cells.presets.chosen, chosen.id)
			.with_initial(Store.cells.presets.editor, Store.editing(chosen))
			.with_initial(Store.cells.lyrics.lyrics_on, saved_prefs.lyrics)
			.with_initial(Store.cells.lyrics.lyric_size, saved_prefs.lyric_size)
			.with_initial(Store.cells.playback.volume, saved_prefs.volume)
			.with_initial(Store.cells.playback.eq, saved_prefs.eq)
			.with_initial(Store.cells.playback.offsets, saved_prefs.offsets)
	}

	## An explicit opt-in lasts until the next motion preference change.
	changed_setting : SystemFacts.Change -> List(Engine.Write(_))
	changed_setting = |change| {
		update = Store.cells.picture.facts.update(|facts| facts.apply(change))
		match change {
			Motion(_) => [update, Store.cells.picture.show_motion.set(Bool.False)]
			_ => [update]
		}
	}

	## The song queued at launch plays from `assets/`, with lyrics compiled
	## into the app. Its CC BY 4.0 credit is in `assets/CREDITS.md`.
	##
	## To ship without it, remove this value, `default_asset` and the
	## `default_lrc` import, and their lines in `restored` and `greeting`. Set
	## `first_queue` to an empty queue. Update the expects and specs
	## that assume a bundled song. Remove the `.mp3` and `.lrc` files named
	## `assets/polymorphic-defunctionalization` and their credit.
	default : Track
	default = {
		file: Bundled(Store.default_asset),
		title: "Polymorphic Defunctionalization Through Lambda Set Specialization",
		lyrics: Loaded({ name: "polymorphic-defunctionalization.lrc", words: Lyrics.from_lrc(default_lrc) }),
	}

	## The default song's path in `assets/`.
	default_asset : Str
	default_asset = "polymorphic-defunctionalization.mp3"

	## The queue of the first launch: the default song, current.
	first_queue : Queue(Track)
	first_queue = Queue.added(Queue.empty(), [Store.default]).queue

	## The queue a launch starts with: the one saved last time, also when the
	## listener had emptied it, or else `first_queue`.
	queue_at : Engine.Boot -> Queue(Track)
	queue_at = |boot|
		match SavedQueue.decode(Engine.boot_storage(boot, Store.songs_key) ?? "") {
			Ok(last_time) => SavedQueue.queue(last_time, Engine.boot_storage(boot, Store.current_key) ?? "", Store.restored)
			Err(NothingSaved) => Store.first_queue
		}

	## A saved song as a track. Nothing is opened until the song is wanted. A
	## song that this version of the app no longer ships is gone.
	restored : SavedQueue.Song -> Try(Track, [NotShipped])
	restored = |song| {
		lyrics = match song.lyrics {
			LyricsIn(name) => Remembered(name)
			NoLyrics => NoLyrics
		}
		match song.source {
			Remembered => Ok({ file: Remembered, title: song.title, lyrics })
			Shipped(path) if path == Store.default_asset and song.lyrics == Store.lyrics_saved(Store.default.lyrics) => Ok(Store.default)
			Shipped(path) if path == Store.default_asset => Ok({ ..Store.default, lyrics })
			Shipped(path) if path == Store.sync_asset => Ok({ ..Store.sync_track, lyrics })
			Shipped(_) => Err(NotShipped)
		}
	}

	## The songs as they are saved. A song's file is only remembered by the host.
	saved_songs : Queue(Track) -> SavedQueue.Songs
	saved_songs = |queue| {
		songs: Queue.entries(queue).map(
			|{ id, track }| {
				id,
				title: track.title,
				source: match track.file {
					Bundled(path) => Shipped(path)
					_ => Remembered
				},
				lyrics: Store.lyrics_saved(track.lyrics),
			},
		),
		next: Queue.next_id(queue),
	}

	lyrics_saved : LyricState -> [NoLyrics, LyricsIn(Str)]
	lyrics_saved = |state|
		match state {
			NoLyrics => NoLyrics
			Remembered(name) => LyricsIn(name)
			Reading(name) => LyricsIn(name)
			Loaded({ name, .. }) => LyricsIn(name)
			Unreadable({ name, .. }) => LyricsIn(name)
		}

	saved_current : Queue(Track) -> Str
	saved_current = |queue|
		SavedQueue.encode_current(
			match Queue.current_id(queue) {
				Ok(id) => At(id)
				Err(_) => Nowhere
			},
		)

	## The line that a launch starts with.
	greeting : Queue(Track) -> Str
	greeting = |queue|
		match Queue.current(queue) {
			Ok({ track, .. }) if track.file != Store.default.file => "Press Play to go on with ${track.title}."
			Ok(_) => "Press Play for the default song. Choose File > Open… or drop songs here, with their .lrc or .txt lyrics."
			Err(_) => "Choose File > Open… or drop songs here, with their .lrc or .txt lyrics."
		}

	## What the player is told when the window opens: to load the song the
	## queue starts with (`Media.session`'s `opening`). One of the listener's
	## waits until they press Play.
	opening : Queue(Track) -> List(Media.Command)
	opening = |queue|
		match Queue.current(queue) {
			Ok({ track, .. }) => match Media.load(Queue.generation(queue), track.file) {
				Ok(command) => [command]
				Err(NotOpen) => []
			}
			Err(_) => []
		}

	## Open what the current song still needs from an earlier launch: the song,
	## and then its lyrics. This is the one place that asks for such a file, and
	## only when the song is to play. Choosing a song while nothing plays only
	## chooses it.
	opening_of : Queue(Track), Media.Player -> List(Engine.Write(_))
	opening_of = |queue, player| {
		turn = Queue.generation(queue)
		(song, lyrics) = match Queue.current(queue) {
			Ok({ id, track }) if player.status == Playing => match (track.file, track.lyrics) {
				(Remembered, _) => (Wanted({ id, name: track.title, turn }), NothingWanted)
				(_, Remembered(name)) => (NothingWanted, Wanted({ id, name, turn }))
				_ => (NothingWanted, NothingWanted)
			}
			_ => (NothingWanted, NothingWanted)
		}
		[Store.cells.playback.wanted.set(song), Store.cells.lyrics.wanted.set(lyrics)]
	}

	## A song of an earlier launch opened, or why it did not. The song stays in
	## the queue, because the listener can connect the disk and press Play again.
	song_opened : Now, Wanted, Try(File, Files.RememberedError) -> List(Engine.Write(_))
	song_opened = |{ queue, player }, asked, answer|
		match (asked, answer) {
			(Wanted({ id, turn, .. }), Ok(file)) if turn == player.generation => {
				opened = Queue.changed(queue, id, |t| { ..t, file: Picked(file) })
				# The listener can have moved the playhead while the file was opened.
				place = if (player.position_ms > 0) [Seek(player.position_ms)] else []
				playing = if (player.status == Playing) [Play] else []
				[
					Store.cells.playback.queue.set(opened),
					Store.cells.playback.player.set(if (player.status == Playing) player else { ..player, status: Stopped }),
				].concat(Store.opening_of(opened, player)).concat(Store.send([Load({ track: turn, file })].concat(place).concat(playing)))
			}
			(Wanted({ name, turn, .. }), Err(why)) if turn == player.generation => [
				Store.cells.playback.wanted.set(NothingWanted),
				Store.cells.playback.player.set({ ..player, status: Stopped }),
				Store.cells.window.notice.set("${name} could not be opened: ${Store.not_opened(why)}."),
			]
			_ => []
		}

	## The same for its lyrics, which are then read like new ones, unless the
	## song has got other lyrics meanwhile.
	lyrics_opened : Queue(Track), Wanted, Try(File, Files.RememberedError) -> List(Engine.Write(_))
	lyrics_opened = |queue, asked, answer|
		match asked {
			Wanted({ id, name, .. }) if Queue.entries(queue).any(|e| e.id == id and e.track.lyrics == Remembered(name)) => {
				(state, reads) = match answer {
					Ok(file) => (Reading(name), [Store.cells.lyrics.reads.update(|held| held.append({ entry: id, file }))])
					Err(why) => (Unreadable({ name, why: Store.not_opened(why) }), [])
				}
				[Store.cells.lyrics.wanted.set(NothingWanted), Store.cells.playback.queue.set(Queue.changed(queue, id, |t| { ..t, lyrics: state }))].concat(reads)
			}
			_ => []
		}

	# tag::not-opened[]
	## Why a file of an earlier launch did not open, and what to do.
	not_opened : Files.RememberedError -> Str
	not_opened = |why|
		match why {
			NoDisk(disk) => "the disk ${disk} is not connected"
			FileGone => "macOS can't find the file. If you still have it, add it again"
			Missing => "Music has no record of where the file is. Add it again"
			NotPermitted => "macOS doesn't let Music read the file. Add it again"
			TooManyHandles => "Music has too many files open. Quit Music and open it again"
			_ => "the file could not be read. Try again, or add it again"
		}
	# end::not-opened[]

	## A file that the host could not remember plays until Music quits.
	remembering : Keeping, Try({}, [NotKept(Files.RememberError), NotForgotten]) -> List(Engine.Write(_))
	remembering = |order, answer|
		match (order, answer) {
			(Keep({ title, .. }), Err(NotKept(NotSaved))) => [Store.cells.window.notice.set("${title} came without a file on your Mac. Music can use it only until you quit.")]
			(Keep({ title, .. }), Err(_)) => [Store.cells.window.notice.set("Music could not remember where ${title} is. Add it again in the next launch.")]
			_ => []
		}

	## Forget the listener's files of these songs.
	forgotten : List(Queue.Entry(Track)) -> List(Engine.Write(_))
	forgotten = |entries|
		entries.join_map(
			|{ id, track }| {
				song = match track.file {
					Bundled(_) => []
					_ => [Forget(SavedQueue.song_key(id))]
				}
				lyrics = if (track.lyrics == NoLyrics) [] else [Forget(SavedQueue.lyrics_key(id))]
				song.concat(lyrics).map(|order| Store.cells.playback.keeping.post(order))
			},
		)

	## The writes that post `commands` to the player, which gets them in order.
	send : List(Media.Command) -> List(Engine.Write(_))
	send = |commands| commands.map(|command| Store.cells.playback.media.post(command))

	# ------------------------------------------------------------ the queue

	## Files a listener dropped or picked: songs join the queue, each with the
	## lyric file of the same name if there is exactly one, and those lyric
	## files are read. A lyric file given alone goes to the current song, as
	## Add lyrics… does. The notice counts what was added and what was not.
	received : Now, List(File), U64 -> List(Engine.Write(_))
	received = |{ queue, player }, files, refused_by_host| {
		paired = Pairing.pair(files.map(|f| f.name()))
		file_at = |i| files.get(i) ?? crash "Store.received: no file ${i.to_str()}"
		if paired.songs.is_empty() {
			match (paired.unpaired, Queue.current(queue)) {
				([only], Ok(current)) => Store.attached(current.id, file_at(only))
				_ => [Store.cells.window.notice.set(Store.nothing_added(paired.unpaired.len() + paired.others, refused_by_host))]
			}
		} else {
			arriving = paired.songs.map(
				|s| {
					song = file_at(s.song)
					partner =
						match s.lyrics {
							LyricsAt(i) => Ok(file_at(i))
							NoLyrics => Err(NoLyrics)
						}
					{ track: { file: Picked(song), title: Pairing.title(song.name()), lyrics: Store.reading_state(partner) }, partner }
				},
			)
			{ queue: grown, refused } = Queue.added(queue, arriving.map(|a| a.track))
			fresh = Queue.entries(grown).drop_first(Queue.len(queue))
			reads = List.map2(fresh, arriving, |entry, a| a.partner.map_ok(|file| { entry: entry.id, file })).keep_oks(|r| r)
			keeping = List.map2(
				fresh,
				arriving,
				|{ id, track }, a| {
					song = match track.file {
						Picked(file) => [Keep({ key: SavedQueue.song_key(id), file, title: track.title })]
						_ => []
					}
					song.concat(
						match a.partner {
							Ok(file) => [Keep({ key: SavedQueue.lyrics_key(id), file, title: file.name() })]
							Err(_) => []
						},
					)
				},
			).join_map(|orders| orders)
			[
				Store.cells.playback.queue.set(grown),
				Store.cells.lyrics.reads.update(|held| held.concat(reads)),
				Store.cells.window.notice.set(Store.added_text(fresh.len(), reads.len(), refused, refused_by_host + paired.others + paired.unpaired.len())),
			].concat(keeping.map(|order| Store.cells.playback.keeping.post(order))).concat(Store.moved(queue, grown, player))
		}
	}

	## A new song's words: being read from its lyric file, or none.
	reading_state : Try(File, [NoLyrics]) -> LyricState
	reading_state = |partner|
		match partner {
			Ok(file) => Reading(file.name())
			Err(NoLyrics) => NoLyrics
		}

	## A lyric file for the queue entry `entry`, from Add lyrics… or given
	## alone: it replaces the entry's words once it is read.
	attached : U64, File -> List(Engine.Write(_))
	attached = |entry, file|
		match Pairing.kind(file.name()) {
			LyricFile => [
				Store.cells.playback.queue.update(|q| Queue.changed(q, entry, |t| { ..t, lyrics: Reading(file.name()) })),
				Store.cells.lyrics.reads.update(|held| held.drop_if(|r| r.entry == entry).append({ entry, file })),
				# If the new file can't be remembered, the old one must not come back for it.
				Store.cells.playback.keeping.post(Forget(SavedQueue.lyrics_key(entry))),
				Store.cells.playback.keeping.post(Keep({ key: SavedQueue.lyrics_key(entry), file, title: file.name() })),
				Store.cells.window.notice.set("Reading ${file.name()}…"),
			]
			_ => [Store.cells.window.notice.set("${file.name()} is not a lyric file: choose a .lrc or .txt file.")]
		}

	## Add lyrics… for the current song.
	added_lyrics : Queue(Track), List(File) -> List(Engine.Write(_))
	added_lyrics = |queue, files|
		match (Queue.current(queue), files.first()) {
			(Ok(current), Ok(file)) => Store.attached(current.id, file)
			(Ok(_), Err(_)) => [Store.cells.window.notice.set("Could not open the lyric file.")]
			_ => []
		}

	## What reading a lyric file came to. The words go to the entry they were
	## read for, which may no longer be current, or may be gone (then they
	## are dropped): words never land on another song.
	lyrics_read : LyricRead, Try(Lyrics.Words, Worker.Error(ReadError)) -> List(Engine.Write(_))
	lyrics_read = |read, answer| {
		name = read.file.name()
		state =
			match answer {
				Ok(words) => Loaded({ name, words })
				Err(why) => Unreadable({ name, why: Store.read_problem(why, Store.most_lyric_bytes) })
			}
		notice =
			match state {
				Loaded({ words: NoWords, .. }) => "${name} has no words."
				Loaded({ words: Plain(_), .. }) if name.with_ascii_lowercased().ends_with(".lrc") => "${name} has no usable timing, so its words are shown as text."
				Loaded(_) => "Read the words of ${name}."
				Unreadable({ why, .. }) => "Could not read ${name}: ${why}."
				_ => ""
			}
		[
			Store.cells.playback.queue.update(|q| Queue.changed(q, read.entry, |t| if (t.lyrics == Reading(name)) { ..t, lyrics: state } else t)),
			Store.cells.lyrics.reads.update(|held| held.drop_if(|r| r.entry == read.entry and r.file == read.file)),
			Store.cells.window.notice.set(notice),
		]
	}

	## Why a job could not read a file.
	ReadError : [Unreadable, InvalidUtf8, TooLarge]

	## Why a preset file was not imported. The editor shows the text that
	## needs work, so the job sends it back only then.
	ImportError : [CannotRead(ReadError), NeedsWork({ text : Str, problems : List(Preset.FieldError) })]

	## The largest lyric file read: 256 KiB, far more than any song's words.
	most_lyric_bytes : U64
	most_lyric_bytes = 262_144

	## The largest preset file read: 64 KiB, because a preset is small.
	most_preset_bytes : U64
	most_preset_bytes = 65_536

	## The same, for people, about a file that may have `most_bytes`.
	read_problem : Worker.Error(ReadError), U64 -> Str
	read_problem = |why, most_bytes|
		match why {
			Failed(TooLarge) => "it is larger than ${(most_bytes // 1024).to_str()} KiB"
			Failed(InvalidUtf8) => "it is not UTF-8 text"
			_ => "the file could not be read"
		}

	## The current song changed (or the queue emptied): reset the position
	## and tell the player to load the new song, its `track` the queue's new
	## generation, or to stop. A load stops at the start of the song, so a
	## player that was playing is told to play it. A song of an earlier launch
	## is opened first, and `song_opened` loads it.
	moved : Queue(Track), Queue(Track), Media.Player -> List(Engine.Write(_))
	moved = |before, after, player|
		if Queue.generation(before) == Queue.generation(after) {
			[]
		} else {
			match Queue.current(after) {
				Ok(entry) => {
					chosen = { ..player, position_ms: 0, duration_ms: 0, generation: Queue.generation(after), status: if (player.status == Playing) Playing else Stopped }
					told = match Media.load(chosen.generation, entry.track.file) {
						Ok(load) => [load].concat(if (chosen.status == Playing) [Play] else [])
						Err(NotOpen) => [Stop]
					}
					[
						Store.cells.playback.player.set(chosen),
						Store.cells.lyrics.reading_all.set(Bool.False),
					].concat(Store.opening_of(after, chosen)).concat(Store.send(told))
				}
				Err(_) => [
					Store.cells.playback.player.set({ ..Media.stopped, generation: Queue.generation(after), reset: player.reset }),
					Store.cells.playback.wanted.set(NothingWanted),
					Store.cells.lyrics.wanted.set(NothingWanted),
				].concat(Store.send([Stop]))
			}
		}

	## A queue move: the queue after it, then the load.
	queue_moved : Now, (Queue(Track) -> Queue(Track)) -> List(Engine.Write(_))
	queue_moved = |now, move| {
		after = move(now.queue)
		[Store.cells.playback.queue.set(after)].concat(Store.moved(now.queue, after, now.player))
	}

	next : Now -> List(Engine.Write(_))
	next = |now| Store.queue_moved(now, Queue.next)

	previous : Now -> List(Engine.Write(_))
	previous = |now| Store.queue_moved(now, Queue.previous)

	## Play this song of the queue, whether another plays or none does.
	selected : Now, U64 -> List(Engine.Write(_))
	selected = |now, id| Store.queue_moved({ ..now, player: { ..now.player, status: Playing } }, |q| Queue.select(q, id))

	removed : Now, U64 -> List(Engine.Write(_))
	removed = |now, id|
		[Store.cells.lyrics.reads.update(|held| held.drop_if(|r| r.entry == id))]
			.concat(Store.forgotten(Queue.entries(now.queue).keep_if(|e| e.id == id)))
			.concat(Store.queue_moved(now, |q| Queue.removed(q, id)))

	cleared : Now -> List(Engine.Write(_))
	cleared = |now| [Store.cells.lyrics.reads.set([]), Store.cells.window.notice.set("Cleared the queue.")].concat(Store.forgotten(Queue.entries(now.queue))).concat(Store.queue_moved(now, Queue.cleared))

	added_text : U64, U64, U64, U64 -> Str
	added_text = |songs, with_lyrics, refused, others| {
		lyric_part = if (with_lyrics == 0) "" else ", ${with_lyrics.to_str()} with lyrics"
		refused_part = if (refused == 0) "" else "; ${Store.counted(refused, "song")} did not fit (the queue holds ${Queue.most.to_str()})"
		other_part = if (others == 0) "" else "; ${Store.counted(others, "file")} left out"
		"Added ${Store.counted(songs, "song")}${lyric_part}${refused_part}${other_part}."
	}

	nothing_added : U64, U64 -> Str
	nothing_added = |others, refused| if (refused > 0) "No songs were added: ${Store.counted(refused, "item")} could not be opened." else if (others > 0) "No songs were added: ${Store.counted(others, "file")} are not songs, or are lyrics with no song playing." else "No songs were added."

	counted : U64, Str -> Str
	counted = |n, noun| if (n == 1) "1 ${noun}" else "${n.to_str()} ${noun}s"

	# ------------------------------------------------------------ the player

	## Play, or resume after a pause; nothing to play does nothing.
	played : Queue(Track), Media.Player -> List(Engine.Write(_))
	played = |queue, p|
		match Queue.current(queue) {
			Ok(entry) if p.status != Playing => {
				playing = { ..p, status: Playing }
				# Most songs have nothing to open.
				opening_first = match (entry.track.file, entry.track.lyrics) {
					(Remembered, _) => Store.opening_of(queue, playing)
					(_, Remembered(_)) => Store.opening_of(queue, playing)
					_ => []
				}
				told = match entry.track.file {
					Remembered => []
					_ => Store.send([if (p.status == Paused) Resume else Play])
				}
				[Store.cells.playback.player.set(playing)].concat(opening_first).concat(told)
			}
			_ => []
		}

	paused : Media.Player -> List(Engine.Write(_))
	paused = |p| if (p.status == Playing) [Store.cells.playback.player.set({ ..p, status: Paused })].concat(Store.send([Pause])) else []

	## Play or pause, as the one button does.
	play_pause : Queue(Track), Media.Player -> List(Engine.Write(_))
	play_pause = |queue, p| if (p.status == Playing) Store.paused(p) else Store.played(queue, p)

	stopped : Media.Player -> List(Engine.Write(_))
	stopped = |p| if (p.status == Stopped and p.position_ms == 0) [] else [Store.cells.playback.player.set({ ..p, status: Stopped, position_ms: 0 })].concat(Store.send([Stop]))

	## A seek to `ms`, within the song once its length is known. Pausing
	## holds the position; a seek while paused stays paused.
	seeked : Media.Player, U64 -> List(Engine.Write(_))
	seeked = |p, ms| {
		target = if (p.duration_ms > 0) ms.min(p.duration_ms) else ms
		if (p.generation == 0) [] else [Store.cells.playback.player.set({ ..p, position_ms: target })].concat(Store.send([Seek(target)]))
	}

	## A seek by `delta_ms` from where the player is, as the arrow keys do.
	nudged : Media.Player, I64 -> List(Engine.Write(_))
	nudged = |p, delta_ms| {
		target = if (delta_ms < 0) p.position_ms - p.position_ms.min((-delta_ms).to_u64_wrap()) else p.position_ms + delta_ms.to_u64_wrap()
		Store.seeked(p, target)
	}

	volume_set : I64 -> List(Engine.Write(_))
	volume_set = |value| {
		v = value.max(0).min(100)
		[Store.cells.playback.volume.set(v)].concat(Store.send([Media.volume(v)]))
	}

	## What the player and queue are, for a decision that needs both.
	Now : { queue : Queue(Track), player : Media.Player }

	## The queue and the player together, for a handler's decision.
	queue_and_player : () -> Signal(ctx, Now)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	queue_and_player = || Store.cells.playback.queue.signal().map2(Store.cells.playback.player.signal(), |queue, player| { queue, player })

	## What the player reported. Each event names its song by `track`, the
	## queue's generation it was loaded at; an event about another song
	## changes nothing, and the end of the current one moves the queue on.
	heard : Now, Media.Event -> List(Engine.Write(_))
	heard = |{ queue, player }, event|
		match event {
			Loaded({ track, duration_ms, .. }) if track == player.generation => [Store.cells.playback.player.set({ ..player, duration_ms })]
			Ended({ track }) =>
				match Queue.ended(queue, track) {
					Advanced(after) => [Store.cells.playback.queue.set(after)].concat(Store.moved(queue, after, player))
					Finished => [Store.cells.playback.player.set({ ..player, status: Stopped, position_ms: 0 }), Store.cells.window.notice.set("The queue has finished.")]
					Stale => []
				}
			Failed({ track, error }) if track == player.generation => [Store.cells.playback.player.set({ ..player, status: Stopped }), Store.cells.window.notice.set("The song could not be played: ${Store.media_problem(error)}.")]
			_ => []
		}

	media_problem : Media.Error -> Str
	media_problem = |error|
		match error {
			Unsupported(why) => "its format is not supported (${why})"
			Corrupt(why) => "the file is damaged (${why})"
			Unreadable(_) => "its file was changed or deleted after you added it. If you still have the file, add it again"
			Output(why) => "the sound output did not start (${why})"
		}

	## Where the player says playback stands. A status about another song
	## changes nothing; one about the current song moves the playhead (and
	## the lyrics with it), learns its length, and keeps the session's
	## generation for the picture's `reset`.
	followed : Now, Media.Status -> List(Engine.Write(_))
	followed = |{ queue: _, player }, status|
		if status.track != player.generation or player.generation == 0 {
			[]
		} else {
			phase =
				match status.state {
					Playing => Playing
					Paused => Paused
					Stopped => Stopped
					Ended => Stopped
					# Opening a song: what the app asked for stands until it plays.
					Idle => player.status
					Loading => player.status
				}
			[Store.cells.playback.player.set({ ..player, status: phase, position_ms: status.position_ms, duration_ms: if (status.duration_ms > 0) status.duration_ms else player.duration_ms, reset: status.generation })]
		}

	# ------------------------------------------------------------ picture sync

	## What picture sync reads: the output playing and the offsets kept.
	Sync : { output : Media.Output, offsets : List(Prefs.Offset) }

	## A status names the output playing: it is kept, and when the offset
	## the player applies is not the one kept for that output (a new
	## launch, or another output chosen in Sound settings), the kept one is
	## sent.
	output_heard : Sync, Media.Status -> List(Engine.Write(_))
	output_heard = |{ output, offsets }, status| {
		want = Prefs.offset_for(offsets, status.output.uid).to_f32()
		kept = if (status.output == output) [] else [Store.cells.playback.output.set(status.output)]
		off = status.visual_offset_ms - want
		kept.concat(if (status.output.uid.is_empty() or (off < 0.5 and off > -0.5)) [] else Store.send([VisualOffset(want)]))
	}

	## The offset slider moved: kept for the output playing, and applied.
	offset_set : Sync, I64 -> List(Engine.Write(_))
	offset_set = |{ output, offsets }, value| {
		kept = Prefs.with_offset(offsets, output.uid, value)
		[Store.cells.playback.offsets.set(kept)].concat(Store.send([VisualOffset(Prefs.offset_for(kept, output.uid).to_f32())]))
	}

	## The Sync Test: its click track joins the queue and plays, under the
	## Sync Test preset. If the queue is full, keep the song and preset.
	sync_test : Now, List(Preset.Doc) -> List(Engine.Write(_))
	sync_test = |{ queue, player }, mine| {
		{ queue: grown, refused } = Queue.added(queue, [Store.sync_track])
		if refused > 0 {
			return [Store.cells.window.notice.set("Remove a song from the full queue to start the Sync Test.")]
		}
		after = match Queue.entries(grown).last() {
			Ok(entry) => Queue.select(grown, entry.id)
			Err(_) => grown
		}
		[Store.cells.playback.queue.set(after), Store.cells.window.notice.set("Playing the Sync Test click track.")]
			.concat(Store.chose(mine, Library.sync_test.id))
			.concat(Store.moved(queue, after, { ..player, status: Playing }))
	}

	## The Sync Test's track: a click every half second (`assets/sync-test.wav`).
	sync_track : Track
	sync_track = { file: Bundled(Store.sync_asset), title: "Sync Test", lyrics: NoLyrics }

	sync_asset : Str
	sync_asset = "sync-test.wav"

	# ------------------------------------------------------------ the EQ

	eq_changed : Eq.Settings -> List(Engine.Write(_))
	eq_changed = |settings| [Store.cells.playback.eq.set(settings)].concat(Store.send(Media.equalize(settings)))

	## A band's slider.
	band_set : Eq.Settings, U64, I64 -> List(Engine.Write(_))
	band_set = |settings, band, gain| Store.eq_changed(Eq.with_band(settings, band, gain))

	preamp_set : Eq.Settings, I64 -> List(Engine.Write(_))
	preamp_set = |settings, gain| Store.eq_changed(Eq.with_preamp(settings, gain))

	# ------------------------------------------------------------ lyrics

	## Lyrics on or off. The choice belongs to the player: it lasts across
	## songs, presets and launches.
	# tag::lyrics-toggle[]
	toggled_lyrics : Bool -> List(Engine.Write(_))
	toggled_lyrics = |on| [Store.cells.lyrics.lyrics_on.set(!on), Store.cells.lyrics.reading_all.set(Bool.False)]
	# end::lyrics-toggle[]

	## What the overlay shows for the current song at the player's position:
	## nothing, the current and next lines, every line of timed words (Read
	## all), or plain words.
	Overlay : [Clear, Following(Lyrics.Shown), ReadingAll(List(Str)), Text(List(Str))]

	overlay : { queue : Queue(Track), player : Media.Player, on : Bool, all : Bool } -> Overlay
	overlay = |{ queue, player, on, all }|
		match (on, Queue.current(queue).map_ok(|e| e.track.lyrics)) {
			(Bool.True, Ok(Loaded({ words: Timed(cues), .. }))) => if (all) ReadingAll(Lyrics.all_lines(Timed(cues))) else Following(Lyrics.shown(cues, player.position_ms))
			(Bool.True, Ok(Loaded({ words: Plain(verses), .. }))) => Text(Lyrics.all_lines(Plain(verses)))
			_ => Clear
		}

	## The next time the shown line changes, for `Media.boundary`.
	boundary : { queue : Queue(Track), player : Media.Player, on : Bool } -> [None, At(U64)]
	boundary = |{ queue, player, on }|
		match (on, Queue.current(queue).map_ok(|e| e.track.lyrics)) {
			(Bool.True, Ok(Loaded({ words: Timed(cues), .. }))) =>
				match Lyrics.next_boundary(cues, player.position_ms) {
					Ok(ms) => At(ms)
					Err(NoMore) => None
				}
			_ => None
		}

	# ------------------------------------------------------------ presets

	## The editor opened on a preset: its draft, its file and its name.
	editing : Preset.Doc -> Editor
	editing = |preset| { draft: preset, saved: Ok(preset), text: Preset.encode(preset), valid_text: Bool.True, problems: [], name: preset.name }

	## JSON that fails validation is still an edit. The visualizer keeps using
	## the last valid draft, and whitespace-only changes do not mark it edited.
	unsaved : Editor -> Bool
	unsaved = |editor| Leave.unsaved(editor.draft, editor.saved, editor.name, editor.valid_text)

	## The preset the visualization shows: the editor's draft while the
	## editor is open, so every edit is seen as it is made; otherwise the
	## chosen one.
	shown : { mine : List(Preset.Doc), chosen : Str, editor : Editor, panel : Str } -> Preset.Doc
	shown = |{ mine, chosen, editor, panel }| if (panel == "Editor") editor.draft else Library.find(mine, chosen) ?? Library.default

	## Derive the scene and its accessible name from the same preset.
	drawing : { mine : List(Preset.Doc), chosen : Str, editor : Editor, panel : Str } -> { name : Str, scene : Scene.Drawing }
	drawing = |state| {
		doc = Store.shown(state)
		{ name: doc.name, scene: Scene.of(doc) }
	}

	## What the surface said its shaders are doing. A stage that does not
	## compile is named, with its line and message, in the notice; the
	## surface goes on drawing that stage's last good source.
	shader_heard : Ui.ShaderStatus -> List(Engine.Write(_))
	shader_heard = |status|
		match status {
			Failed(errors) => [Store.cells.picture.shader_status.set(status), Store.cells.window.notice.set(Store.shader_problem(errors))]
			_ => [Store.cells.picture.shader_status.set(status)]
		}

	## A shader's compile errors in a line: the first, and how many more.
	shader_problem : List(Ui.ShaderError) -> Str
	shader_problem = |errors|
		match errors {
			[] => "The shader does not compile."
			[first, .. as rest] => {
				more = if (rest.is_empty()) "" else " (and ${Store.counted(rest.len(), "more error")})"
				"The ${Store.shader_place(first)}: ${first.message}${more}. The last good shader goes on drawing."
			}
		}

	## Where a shader error is: `warp, line 3`.
	shader_place : Ui.ShaderError -> Str
	shader_place = |e| {
		stage =
			match e.stage {
				Warp => "warp"
				Composite => "composite"
			}
		if (e.line == 0) stage else "${stage}, line ${e.line.to_str()}"
	}

	## What it takes to replace the preset in the editor. The Sync Test needs
	## the queue and the player.
	Editing : { state : Leave.State, mine : List(Preset.Doc), editor : Editor, now : Now }

	editing_now : () -> Signal(ctx, Editing)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	editing_now = || { state: Store.cells.window.leave.signal(), mine: Store.cells.presets.mine.signal(), editor: Store.cells.presets.editor.signal(), now: Store.queue_and_player() }.Signal.map(|x| x)

	## Replace the preset in the editor. The preset list, New, the Sync Test and
	## an import all do it here. Unsaved edits ask first, as a close does.
	replace : Editing, Leave.Next -> List(Engine.Write(_))
	replace = |x, wanted|
		match Leave.decide(x.state, Store.unsaved(x.editor), Replace(wanted)) {
			# A full queue refuses the Sync Test, so there is nothing to ask.
			AskFirst(SyncTest) if Queue.len(x.now.queue) >= Queue.most => Store.sync_test(x.now, x.mine)
			AskFirst(asked) => [Store.cells.window.leave.set(Replacing(asked))]
			Load(chosen) => Store.replaced(x, chosen)
			_ => []
		}

	replaced : Editing, Leave.Next -> List(Engine.Write(_))
	replaced = |{ mine, editor, now, .. }, wanted|
		match wanted {
			Preset(id) => Store.chose(mine, id)
			Blank => Store.started_new
			SyncTest => Store.sync_test(now, mine)
			Import({ text, problems }) => [
				Store.cells.presets.editor.set({ ..Store.editing(editor.saved ?? Library.blank), saved: editor.saved, text, valid_text: Bool.False, problems }),
				Store.cells.window.panel.set("Editor"),
			]
		}

	## The chosen preset, and the editor follows, so it always edits what is
	## chosen.
	chose : List(Preset.Doc), Str -> List(Engine.Write(_))
	chose = |mine, id|
		match Library.find(mine, id) {
			Ok(preset) => [Store.cells.presets.chosen.set(preset.id), Store.cells.presets.editor.set(Store.editing(preset))]
			Err(_) => []
		}

	## The listener edited the preset's file. Text that is a valid preset
	## becomes the draft at once; otherwise its problems are shown, field by
	## field, and the draft stays the last valid preset.
	edited_text : Editor, Str -> List(Engine.Write(_))
	edited_text = |editor, typed|
		match Preset.decode(typed) {
			Ok(preset) => [Store.cells.presets.editor.set({ ..editor, draft: preset, text: typed, valid_text: Bool.True, problems: [] })]
			Err(found) => [Store.cells.presets.editor.set({ ..editor, text: typed, valid_text: Bool.False, problems: found })]
		}

	## A change made with the editor's controls, which keep every value in
	## range: the draft changes and its file is written afresh.
	edited : Editor, (Preset.Doc -> Preset.Doc) -> List(Engine.Write(_))
	edited = |editor, change| {
		draft = change(editor.draft)
		match Preset.problems(draft) {
			[] => [Store.cells.presets.editor.set({ ..editor, draft, text: Preset.encode(draft), valid_text: Bool.True, problems: [] })]
			found => [Store.cells.presets.editor.set({ ..editor, problems: found })]
		}
	}

	named_as : Editor, Str -> List(Engine.Write(_))
	named_as = |editor, typed| [Store.cells.presets.editor.set({ ..editor, name: typed })]

	## New: a blank preset in the editor, not yet saved.
	started_new : List(Engine.Write(_))
	started_new = [Store.cells.presets.editor.set({ ..Store.editing(Library.blank), saved: Err(NewPreset) }), Store.cells.window.panel.set("Editor"), Store.cells.window.notice.set("A new preset: add a layer, then Save As.")]

	## Save As: the draft saved under the editor's name, and chosen.
	saved : List(Preset.Doc), Editor -> List(Engine.Write(_))
	saved = |mine, editor|
		match Store.prepare_save(mine, editor, SaveAs) {
			Ok({ mine: kept, saved: preset }) => [Store.cells.presets.mine.set(kept), Store.cells.presets.chosen.set(preset.id), Store.cells.presets.editor.set(Store.editing(preset)), Store.cells.window.notice.set("Saved ${preset.name}.")]
			Err(problems) => [Store.cells.presets.editor.set({ ..editor, problems })]
		}

	prepare_save : List(Preset.Doc), Editor, [SaveAs, SaveOnClose] -> Try(Library.Saved, List(Preset.FieldError))
	prepare_save = |mine, editor, intent| {
		if !editor.valid_text {
			return Err(editor.problems)
		}
		# A built-in is read-only. Save on close can give its draft a free copy name.
		match editor.saved {
			Ok(baseline) if intent == SaveOnClose and Library.is_builtin(baseline.id) and editor.name.trim() == baseline.name =>
				return Library.duplicated(mine, { ..editor.draft, name: baseline.name })
			_ => {}
		}
		Library.saved_as(mine, editor.draft, editor.name)
	}

	## The window and the guarded quit route to the same close request.
	## When edited, record the request and let the alert decide how to leave.
	request_close : Leave.State, Editor -> List(Engine.Write(_))
	request_close = |state, editor|
		match Leave.decide(state, Store.unsaved(editor), CloseRequest) {
			Ask => [Store.cells.window.leave.set(Asking)]
			Exit => [Store.cells.window.leave.set(Closed)]
			_ => []
		}

	answer_close : Editing, Leave.Action -> List(Engine.Write(_))
	answer_close = |x, action|
		match Leave.decide(x.state, Bool.True, action) {
			Load(wanted) => [Store.cells.window.leave.set(Open)].concat(Store.replaced(x, wanted))
			Exit => [Store.cells.window.leave.set(Closed)]
			CancelQuit => Store.cancel_close()
			_ => []
		}

	cancel_close : () -> List(Engine.Write(_))
	cancel_close = || [Store.cells.window.leave.set(Open), Store.cells.window.exit_commands.post(App.cancel_quit())]

	## Persist the library and chosen preset before the window closes, or keep
	## the library and go on to what was asked for.
	## If the draft fails validation, keep its text and release the held quit.
	save_and_close : Editing, Prefs.Choices -> List(Engine.Write(_))
	save_and_close = |x, choices| {
		{ state, mine, editor, .. } = x
		decision = Leave.decide(state, Bool.True, SaveAndClose)
		if decision == Keep {
			return []
		}
		match (Store.prepare_save(mine, editor, SaveOnClose), decision) {
			(Ok({ mine: kept, saved: preset }), SaveThenLoad(wanted)) =>
				[Store.cells.window.leave.set(Open), Store.cells.presets.mine.set(kept)]
					.concat(
						match wanted {
							Preset(_) => [Store.cells.window.notice.set("Saved ${preset.name}.")]
							Blank | Import(_) => [Store.cells.presets.chosen.set(preset.id)]
							SyncTest => []
						},
					)
					.concat(Store.replaced({ ..x, mine: kept, editor: Store.editing(preset) }, wanted))
			(Ok({ mine: kept, saved: preset }), _) =>
				[
					Engine.storage_set(Local, { key: Store.presets_key, value: Library.to_storage(kept) }),
					Engine.storage_set(Local, { key: Store.prefs_key, value: Prefs.encode({ ..choices, preset: preset.id }) }),
					App.continue_quit(),
				].map(|command| Store.cells.window.exit_commands.post(command))
			(Err(problems), _) => Store.cancel_close().concat([
				Store.cells.presets.editor.set({ ..editor, problems }),
				Store.cells.window.panel.set("Editor"),
				Store.cells.window.notice.set("Correct the preset before saving."),
			])
		}
	}

	## Duplicate: a copy of the draft, saved and chosen.
	duplicated : List(Preset.Doc), Editor -> List(Engine.Write(_))
	duplicated = |mine, editor|
		match if (editor.valid_text) Library.duplicated(mine, editor.draft) else Err(editor.problems) {
			Ok({ mine: kept, saved: copy }) => [Store.cells.presets.mine.set(kept), Store.cells.presets.chosen.set(copy.id), Store.cells.presets.editor.set(Store.editing(copy)), Store.cells.window.notice.set("Saved ${copy.name}.")]
			Err(problems) => [Store.cells.presets.editor.set({ ..editor, problems }), Store.cells.window.panel.set("Editor"), Store.cells.window.notice.set("Correct the preset before duplicating.")]
		}

	## Delete: one of the listener's presets goes, and Scope is chosen.
	deleted : List(Preset.Doc), Str -> List(Engine.Write(_))
	deleted = |mine, id|
		if Library.is_builtin(id) {
			[Store.cells.window.notice.set("Built-in presets cannot be deleted.")]
		} else {
			[Store.cells.presets.mine.set(Library.removed(mine, id)), Store.cells.presets.chosen.set(Library.default.id), Store.cells.presets.editor.set(Store.editing(Library.default)), Store.cells.window.notice.set("Deleted the preset.")]
		}

	## A preset file chosen to import: it is read (`Editor.importing`).
	import_chosen : List(File) -> List(Engine.Write(_))
	import_chosen = |files|
		match files.first() {
			Ok(file) => [Store.cells.presets.importing.set(ImportReading(file)), Store.cells.window.notice.set("Importing ${file.name()}…")]
			Err(_) => [Store.cells.window.notice.set("Could not open the preset file.")]
		}

	## What importing came to: a valid preset is saved under its own name, also
	## when a question then keeps the one in the editor, and chosen; otherwise the editor shows what needs attention and the
	## preset shown stays as it was.
	imported : Editing, Str, Try(Preset.Doc, Worker.Error(ImportError)) -> List(Engine.Write(_))
	imported = |x, name, answer| {
		done = Store.cells.presets.importing.set(NotImporting)
		match answer {
			Err(Failed(NeedsWork({ text, problems }))) => [done, Store.cells.window.notice.set("${name} needs attention before it can be imported.")].concat(Store.replace(x, Import({ text, problems })))
			Err(failure) => {
				why = match failure {
					Failed(CannotRead(problem)) => Store.read_problem(Failed(problem), Store.most_preset_bytes)
					_ => "the file could not be read"
				}
				[done, Store.cells.window.notice.set("Could not import ${name}: ${why}.")]
			}
			Ok(preset) =>
				match Library.saved_as(x.mine, preset, preset.name) {
					Ok({ mine: kept, saved: added }) => [done, Store.cells.presets.mine.set(kept), Store.cells.window.notice.set("Imported ${added.name}.")].concat(Store.replace({ ..x, mine: kept }, Preset(added.id)))
					Err(_) => [done, Store.cells.window.notice.set("${name} has a built-in preset's name; rename it in the file first.")]
				}
		}
	}

	## Export…: a worker builds the draft's file (`Export`).
	export_asked : Exporting, Editor -> List(Engine.Write(_))
	export_asked = |exporting, editor| {
		serial =
			match exporting {
				Building(job) => job.serial + 1
				NotExporting => 1
			}
		[Store.cells.presets.exporting.set(Building({ name: editor.draft.name, text: Preset.encode(editor.draft), serial })), Store.cells.window.notice.set("Exporting ${editor.draft.name}…")]
	}

	## What the export worker built: the file, offered to the save panel.
	exported : Try(File, _) -> List(Engine.Write(_))
	exported = |answer|
		match answer {
			Ok(file) => [Store.cells.presets.saving.post(file), Store.cells.window.notice.set("")]
			Err(_) => [Store.cells.window.notice.set("The preset could not be exported.")]
		}

	## What came of the save panel. The user can pick another name there.
	export_saved : Try(Files.SaveResult, Files.SaveError) -> List(Engine.Write(_))
	export_saved = |answer|
		match answer {
			Ok(Saved(file)) => [Store.cells.window.notice.set("Exported ${file.name()}.")]
			Ok(Canceled) => []
			Err(DiskFull) => [Store.cells.window.notice.set("The disk is full, so the preset was not exported. Free some space and try again.")]
			Err(AccessDenied) => [Store.cells.window.notice.set("Music may not write there, so the preset was not exported. Choose another folder.")]
			Err(_) => [Store.cells.window.notice.set("The preset could not be written there. Try again or choose another folder.")]
		}

	## The listener's choices, as `Prefs` saves them.
	prefs : { lyrics : Bool, lyric_size : Prefs.LyricSize, chosen : Str, volume : I64, eq : Eq.Settings, offsets : List(Prefs.Offset) } -> Prefs.Choices
	prefs = |s| { lyrics: s.lyrics, lyric_size: s.lyric_size, preset: s.chosen, volume: s.volume, eq: s.eq, offsets: s.offsets }
}

## A song and its lyric file dropped together: the song is queued and
## current, its lyric file waits to be read, and the player is told to load
## the song.
expect {
	# Files are host handles, so the window's recorded cases cover dropping
	# real ones; here the pairing and its notice are checked.
	Store.added_text(2, 1, 0, 0) == "Added 2 songs, 1 with lyrics." and Store.added_text(1, 0, 3, 1) == "Added 1 song; 3 songs did not fit (the queue holds 60); 1 file left out."
}

## A full queue keeps playing the current song with its original preset.
expect {
	queue = Queue.added(Queue.empty(), List.repeat(Store.default, Queue.most)).queue
	player = { ..Media.stopped, status: Playing, generation: Queue.generation(queue), position_ms: 3_000 }
	before = Store.store.after([Store.cells.playback.queue.set(queue), Store.cells.playback.player.set(player)]).after(Store.chose([], Library.scope.id))
	after = before.after(Store.sync_test({ queue, player }, []))
	kept = after.read(Store.cells.playback.queue)
	Queue.len(kept) == Queue.most
		and Queue.current_id(kept) == Queue.current_id(queue)
		and Queue.generation(kept) == Queue.generation(queue)
		and after.read(Store.cells.playback.player) == player
		and after.read(Store.cells.presets.chosen) == Library.scope.id
		and after.posted(Store.cells.playback.media) == before.posted(Store.cells.playback.media)
		and after.read(Store.cells.window.notice) == "Remove a song from the full queue to start the Sync Test."
}

## Lyrics start off; the toggle turns them on and back to following.
expect {
	after = Store.store.after(Store.toggled_lyrics(Bool.False))
	after.read(Store.cells.lyrics.lyrics_on) and !after.read(Store.cells.lyrics.reading_all)
}

## Before a song is loaded, play and seek do nothing.
expect Store.played(Queue.empty(), Media.stopped).is_empty() and Store.seeked(Media.stopped, 5_000).is_empty()

## A seek is clamped to a known length, and a nudge stops at the start.
expect {
	p = { ..Media.stopped, status: Paused, generation: 1, position_ms: 3_000, duration_ms: 20_000 }
	Store.store.after(Store.seeked(p, 90_000)).read(Store.cells.playback.player) == { ..p, position_ms: 20_000 }
		and Store.store.after(Store.nudged(p, -5_000)).read(Store.cells.playback.player) == { ..p, position_ms: 0 }
		and Store.store.after(Store.nudged(p, 5_000)).read(Store.cells.playback.player).status == Paused
}

## A status about an older song is ignored; one about the current song
## moves the playhead, learns the length and keeps the session's
## generation; an end of an older song is stale.
expect {
	p = { ..Media.stopped, status: Playing, generation: 2 }
	state = { queue: Queue.empty(), player: p }
	Store.followed(state, Media.status_at({ ..p, generation: 1 }, 9_000)).is_empty()
		and Store.store.after(Store.followed(state, { ..Media.status_at(p, 9_000), duration_ms: 22_000, generation: 7 })).read(Store.cells.playback.player) == { ..p, position_ms: 9_000, duration_ms: 22_000, reset: 7 }
		and Store.heard(state, Ended({ track: 1 })).is_empty()
		and Store.store.after(Store.heard(state, Loaded({ track: 2, duration_ms: 22_000, frames: 88_000, sample_rate: 4_000, channels: 1 }))).read(Store.cells.playback.player).duration_ms == 22_000
}

## EQ sliders scale to tenths of a dB and post every gain, the preamp and
## bypass to the player.
expect {
	after = Store.store.after(Store.band_set(Eq.flat, 2, -45))
	after.read(Store.cells.playback.eq).bands.get(2) == Ok(-45) and after.posted(Store.cells.playback.media) == Media.equalize(Eq.with_band(Eq.flat, 2, -45))
}

## Ember Tunnel, edited as text from blank and saved: chosen, and kept in
## the listener's presets; choosing Scope then Ember Tunnel restores it.
expect {
	after_text = Store.store.after(Store.started_new).after(Store.edited_text(Store.editing(Library.blank), Preset.encode({ ..Library.ember_tunnel, id: Library.blank.id, name: Library.blank.name })))
	editor = { ..after_text.read(Store.cells.presets.editor), name: "Ember Tunnel" }
	saved = after_text.after(Store.saved([], editor))
	mine = saved.read(Store.cells.presets.mine)
	round_trip = saved.after(Store.chose(mine, Library.scope.id)).after(Store.chose(mine, Library.ember_tunnel.id))
	mine == [Library.ember_tunnel]
		and saved.read(Store.cells.presets.chosen) == "user.ember-tunnel"
		and round_trip.read(Store.cells.presets.editor).draft == Library.ember_tunnel
		and Store.shown({ mine, chosen: round_trip.read(Store.cells.presets.chosen), editor: round_trip.read(Store.cells.presets.editor), panel: "Hide Panels" }) == Library.ember_tunnel
}

## A preset file with a field out of range keeps the last valid draft and
## says which field needs attention.
expect {
	editor = Store.editing(Library.scope)
	broken = Preset.encode({ ..Library.scope, layers: Library.scope.layers.map(|l| { ..l, size: 1200 }) })
	after = Store.store.after(Store.edited_text(editor, broken)).read(Store.cells.presets.editor)
	after.draft == Library.scope and after.text == broken and after.problems == [{ field: "layers[0].size", problem: "must be between 0 and 1000" }]
}

## A quit asks about the preset in the editor.
asking : Store.Editor -> Store.Editing
asking = |editor| { state: Asking, mine: [], editor, now: { queue: Store.first_queue, player: Media.stopped } }

## Duplicate keeps the text that isn't a preset yet.
expect {
	typed = "{\"version\": 2}"
	editor = Store.store.after(Store.edited_text(Store.editing(Library.scope), typed)).read(Store.cells.presets.editor)
	after = Store.store.after(Store.duplicated([], editor))
	after.read(Store.cells.presets.editor) == editor and after.read(Store.cells.presets.mine) == []
}

## Save on close posts the edited preset and selected ID before requesting exit.
expect {
	preset = { ..Library.ember_tunnel, id: "user.aurora", name: "Aurora" }
	editor = { ..Store.editing(Library.ember_tunnel), name: "Aurora" }
	after = Store.store.after(Store.save_and_close(asking(editor), Prefs.defaults))
	after.posted(Store.cells.window.exit_commands) == [
		Engine.storage_set(Local, { key: Store.presets_key, value: Library.to_storage([preset]) }),
		Engine.storage_set(Local, { key: Store.prefs_key, value: Prefs.encode({ ..Prefs.defaults, preset: preset.id }) }),
		App.continue_quit(),
	]
}

## A failed save keeps the bad text and sends only Cancel Quit.
expect {
	broken = "{\"version\": 2}"
	editor = Store.store.after(Store.edited_text(Store.editing(Library.scope), broken)).read(Store.cells.presets.editor)
	after = Store.store.after(Store.save_and_close(asking(editor), Prefs.defaults))
	Store.unsaved(editor)
		and after.read(Store.cells.presets.editor) == editor
		and after.read(Store.cells.window.leave) == Open
		and after.posted(Store.cells.window.exit_commands) == [App.cancel_quit()]
}

## Both Save As and Save on Quit keep a valid draft with an invalid save name.
expect {
	editor = { ..Store.editing(Library.ember_tunnel), name: Str.repeat("é", 21) }
	kept = { ..editor, problems: [{ field: "name", problem: "is longer than 40 UTF-8 bytes" }] }
	save_as = Store.store.after(Store.saved([], editor))
	quit = Store.store.after(Store.save_and_close(asking(editor), Prefs.defaults))
	save_as.read(Store.cells.presets.mine) == []
		and save_as.read(Store.cells.presets.editor) == kept
		and quit.read(Store.cells.window.leave) == Open
		and quit.read(Store.cells.presets.editor) == kept
		and quit.posted(Store.cells.window.exit_commands) == [App.cancel_quit()]
}

## A built-in cannot be deleted, nor its name taken.
expect {
	Store.store.after(Store.deleted([], Library.scope.id)).read(Store.cells.window.notice) == "Built-in presets cannot be deleted."
		and Store.store.after(Store.saved([], { ..Store.editing(Library.blank), name: "Scope" })).read(Store.cells.presets.editor).problems.len() == 1
}

## A launch starts with the default song queued and current, its timed
## lyrics read, and the player told to load it from the assets.
expect {
	cues =
		match Store.default.lyrics {
			Loaded({ words: Timed(found), .. }) => found
			_ => []
		}
	Queue.len(Store.first_queue) == 1
		and Queue.current(Store.first_queue).map_ok(|e| e.track.title) == Ok(Store.default.title)
		and cues.len() == 45
		and Lyrics.shown(cues, 6_000).now == ["The Roc on the kick has a crack in its beak."]
		and Store.opening(Store.first_queue) == [LoadAsset({ track: 1, path: "polymorphic-defunctionalization.mp3" })]
}

## A status from another output sends the offset kept for it; one that
## already applies it sends nothing.
expect {
	speakers = { name: "MacBook Air Speakers", uid: "BuiltIn" }
	status = { ..Media.status_at(Media.stopped, 0), output: speakers }
	offsets = [{ output: "BuiltIn", ms: 20 }]
	heard = Store.store.after(Store.output_heard({ output: { name: "", uid: "" }, offsets }, status))
	again = Store.output_heard({ output: speakers, offsets }, { ..status, visual_offset_ms: 20 })
	heard.read(Store.cells.playback.output) == speakers and heard.posted(Store.cells.playback.media) == [VisualOffset(20)] and again.len() == 0
}

## A song of an earlier launch is opened when the listener presses Play, and
## not before. The player loads it only then.
expect {
	saved = { songs: [{ id: 4, title: "Mine", source: Remembered, lyrics: LyricsIn("Mine.lrc") }], next: 5 }
	queue = SavedQueue.queue(saved, "4", Store.restored)
	player = { ..Media.stopped, generation: Queue.generation(queue) }
	pressed = Store.store.after(Store.played(queue, player))
	missing = pressed.after(Store.song_opened({ queue, player: pressed.read(Store.cells.playback.player) }, pressed.read(Store.cells.playback.wanted), Err(NoDisk("Songs"))))
	Store.opening(queue).is_empty()
		and Store.greeting(queue) == "Press Play to go on with Mine."
		and Store.saved_songs(queue) == saved
		and pressed.read(Store.cells.playback.player).status == Playing
		and pressed.read(Store.cells.playback.wanted) == Wanted({ id: 4, name: "Mine", turn: 1 })
		and pressed.read(Store.cells.lyrics.wanted) == NothingWanted
		and pressed.posted(Store.cells.playback.media).is_empty()
		and missing.read(Store.cells.playback.player).status == Stopped
		and missing.read(Store.cells.playback.wanted) == NothingWanted
		and missing.read(Store.cells.window.notice) == "Mine could not be opened: the disk Songs is not connected."
}

## A song that leaves the queue is forgotten with its lyrics. A shipped one has no file to forget.
expect {
	queue = SavedQueue.queue({ songs: [{ id: 4, title: "Mine", source: Remembered, lyrics: LyricsIn("Mine.lrc") }], next: 5 }, "4", Store.restored)
	Store.store.after(Store.cleared({ queue, player: Media.stopped })).posted(Store.cells.playback.keeping) == [Forget("song-4"), Forget("lyrics-4")]
		and Store.store.after(Store.cleared({ queue: Store.first_queue, player: Media.stopped })).posted(Store.cells.playback.keeping) == [Forget("lyrics-0")]
}

## The shipped songs come back as they were, and with the lyrics that the listener gave them.
expect {
	mine = Queue.changed(Store.first_queue, 0, |t| { ..t, lyrics: Reading("Mine.lrc") })
	again = |queue| SavedQueue.queue(Store.saved_songs(queue), Store.saved_current(queue), Store.restored)
	again(Store.first_queue) == Store.first_queue
		and Queue.current(again(mine)).map_ok(|e| e.track.lyrics) == Ok(Remembered("Mine.lrc"))
}

## The shipped song with the listener's own lyrics plays at once and opens only those.
expect {
	song = { id: 0, title: "Shipped", source: Shipped(Store.default_asset), lyrics: LyricsIn("Mine.lrc") }
	queue = SavedQueue.queue({ songs: [song], next: 1 }, "0", Store.restored)
	pressed = Store.store.after(Store.played(queue, { ..Media.stopped, generation: 1 }))
	pressed.read(Store.cells.lyrics.wanted) == Wanted({ id: 0, name: "Mine.lrc", turn: 1 })
		and pressed.read(Store.cells.playback.wanted) == NothingWanted
		and pressed.posted(Store.cells.playback.media) == [Play]
}

## Choosing a song while nothing plays opens no file, whichever way it is chosen.
expect {
	songs = [4, 5].map(|id| { id, title: id.to_str(), source: Remembered, lyrics: LyricsIn("words.lrc") })
	queue = SavedQueue.queue({ songs, next: 6 }, "4", Store.restored)
	now = { queue, player: { ..Media.stopped, generation: 1 } }
	asked = |writes| {
		after = Store.store.after(writes)
		(after.read(Store.cells.playback.wanted), after.read(Store.cells.lyrics.wanted))
	}
	asked(Store.next(now)) == (NothingWanted, NothingWanted)
		and asked(Store.removed(now, 4)) == (NothingWanted, NothingWanted)
		and asked(Store.next({ ..now, player: { ..now.player, status: Playing } })) == (Wanted({ id: 5, name: "5", turn: 2 }), NothingWanted)
}
