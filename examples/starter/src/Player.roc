import pf.SystemFacts
import pf.Engine exposing [Elem, Signal]
import pf.Files
import pf.Ui
import logic.Library
import logic.Prefs
import logic.Presentation
import logic.Queue
import logic.SavedQueue
import logic.Scene
import Build
import Commands
import Editor
import Export
import Media
import Panels
import Store
import Visual
import Words

## Compose the window from the store, controls, panels and effect sites.
## The visualizer stays visible while the listener opens the Queue, EQ or
## Editor panel. See `Panels.roc` when adding one.
##
## Pass signals to the controls that follow shared state. A change to
## a cell updates the dependent views and can rebuild a dependent branch.
## https://lukewilliamboswell.github.io/roc-native-macos/get-started.html#work-on-the-starter
Player := [].{

	## AppKit reports the presentation. A large window can still be a normal one.
	## The whole window, which `src/main.roc` mounts.
	# tag::preset-close-window[]
	view : List(Media.Command) -> Elem(Engine.StoreRoot(_))
	view = |opening| {
		state = Store.cells.window.leave.signal()
		editor = Store.cells.presets.editor.signal()
		unsaved = editor.map(Store.unsaved)
		Engine.when(
			state.map(|s| s != Closed),
			|| Ui.window(
				{
					edited: unsaved,
					on_state_change: Handle(Engine.handle(|state_now| [Store.cells.window.presented.set(state_now)])),
					close: Handle(Engine.handle_by({ state, editor }.Signal.map(|x| x), |x, _| Store.request_close(x.state, x.editor))),
				},
				Player.page(unsaved, opening),
			),
			|| Ui.empty(),
		)
	}
	# end::preset-close-window[]

	page : Signal(Engine.StoreRoot(_), Bool), List(Media.Command) -> Elem(Engine.StoreRoot(_))
	page = |unsaved, opening| {
		now = Store.editing_now()
		# tag::full-screen-controls[]
		controls : Signal(Engine.StoreRoot(_), Bool)
		controls = Store.cells.window.presented.signal().map(Presentation.show_controls)
		Ui.vstack_s(
			controls.map(
				|show| if (show)
					Ui.VStackProps.{ spacing: 12, align: Fill, width: AtLeast(720), height: Fill, padding: Axes({ horizontal: 4, vertical: 4 }) }
				else Ui.VStackProps.{ spacing: 0, align: Fill, width: Fill, height: Fill },
			),
			[
				Commands.menu_bar(),
				Engine.when(controls, Player.title_bar, || Ui.empty()),
				Engine.when(controls, Player.visualizer, || Player.picture(Bool.True)),
				Engine.when(controls, Player.transport, || Ui.empty()),
				# end::full-screen-controls[]
				Engine.when(controls, || Ui.segmented(Store.cells.window.panel.signal(), { label: "Player panel", choices: Engine.const(Ui.choices(Panels.names)), on_change: Engine.handle(|name| [Store.cells.window.panel.set(name)]) }), || Ui.empty()),
				Engine.when(controls, || Engine.switch(Store.cells.window.panel.signal(), Panels.names, Player.panel), || Ui.empty()),
				Engine.when(controls, || Ui.status_text(Store.cells.window.notice.signal(), { text: { style: Callout, color: SecondaryLabel, overflow: Wrap, width: Fill } }), || Ui.empty()),
				Engine.watch(
					Engine.const({}),
					|_| SystemFacts.changes(),
					Engine.react(
						|_, result| match result {
							Ok(change) => Store.changed_setting(change)
							Err(Refused) => []
						},
					),
				),
				# Play has the keyboard first, and not the list above it.
				Engine.watch(Engine.const({}), |_| [Engine.command(Focus("play"))], Engine.ignore({})),
				Words.reading(),
				Player.remembered_song(),
				Player.remembered_lyrics(),
				Editor.importing(now),
				Editor.leave_alert(Player.prefs_signal(), now),
				# Use the same unsaved signal for the dot and the app-wide quit guard.
				Engine.guard_leave(unsaved),
				Export.site(),
				Media.measuring({ player: Store.cells.playback.player.signal(), heard: |reading| [Store.cells.playback.measured.set(reading)] }),
				Media.output({ reading: { output: Store.cells.playback.output.signal(), offsets: Store.cells.playback.offsets.signal() }.Signal.map(|s| s), heard: Store.output_heard }),
			]
				.concat(Player.timing_readout(Build.frame_timing))
				.concat(Player.shortcuts(now))
				.concat(Player.saving())
				.concat(
					Media.session({
						opening,
						reading: Store.queue_and_player(),
						heard: Store.heard,
						followed: Store.followed,
					}),
				),
		)
	}

	## Keep the visual mounted while the system settings or open panel change.
	visualizer : () -> Elem(Engine.StoreRoot(_))
	visualizer = || Ui.hstack_s(
		# With no panel below it, the visual takes the rest of the window.
		Store.cells.window.panel.signal().map(
			|name| Ui.HStackProps.{ spacing: 12, align: Top, height: if (name == "Hide Panels") Fill else Auto },
		),
		[Player.picture(Bool.False), Player.presets()],
	)

	## Playback, shortcuts and the listener's choices stay active in both layouts.
	picture : Bool -> Elem(Engine.StoreRoot(_))
	picture = |full| {
		pacing = Store.cells.picture.facts.signal().map2(
			Store.cells.picture.show_motion.signal(),
			|facts, show| if (facts.motion == Reduced and !show) OnDemand else Display,
		)
		Ui.drop_zone(
			{
				on_drop: Engine.handle_by(Store.queue_and_player(), |now, received| Store.received(now, received.files, received.refused)),
				padding: if (full) Zero else All(2),
				height: Fill,
			},
			Visual.view(
				Engine.derive(
					Player.drawing(),
					|scene| Visual.picture(
						scene,
						Store.queue_and_player().map(Player.playing_details),
						Store.cells.playback.player.signal().map(|p| p.reset),
						pacing.lift(),
						Engine.handle(Store.shader_heard),
					),
				),
				Words.overlay(),
				FillAtLeast(Visual.height),
			),
		)
	}

	## The build can include a readout of the visualizer's frame pacing.
	timing_readout : [Off, On] -> List(Elem(ctx))
	timing_readout = |timing|
		match timing {
			On => [Ui.text("Visualizer frame timing: display refresh", { style: Caption1 })]
			Off => []
		}

	## The panel the switcher names, built only while it is open.
	panel : Str -> Elem(Engine.StoreRoot(_))
	panel = |name|
		match name {
			"Queue" => Player.scrolled(Panels.queue())
			"EQ" => Player.scrolled(Panels.eq())
			"Editor" => Player.scrolled(Editor.view())
			_ => Ui.empty()
		}

	## A panel in a scroll area of its own, so a tall one (the editor, with
	## its sources and params) scrolls within the window on a small screen
	## rather than make the window taller than the screen.
	scrolled : Elem(Engine.StoreRoot(_)) -> Elem(Engine.StoreRoot(_))
	scrolled = |content| Ui.scroll({ opening_height: 360, height: AtLeast(160), spacing: 0 }, Ui.vstack({ align: Fill, width: Fill }, [content]))

	## The scene the visualization draws: the editor's draft while it is
	## open, the chosen preset otherwise. `Engine.derive` computes it once per
	## change of what it reads.
	drawing : () -> Signal(ctx, { name : Str, scene : Scene.Drawing })
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	drawing = || { mine: Store.cells.presets.mine.signal(), chosen: Store.cells.presets.chosen.signal(), editor: Store.cells.presets.editor.signal(), panel: Store.cells.window.panel.signal() }.Signal.map(Store.drawing)

	## Describe playback without changing the picture or its trail.
	playing_details : Store.Now -> [NoDetails, Details(Str)]
	playing_details = |now|
		match (now.player.status, Queue.current(now.queue)) {
			(Playing, Ok(entry)) => Details("Playing ${entry.track.title}")
			_ => NoDetails
		}

	## The title, the current song, the Lyrics toggle and its size, and Add
	## lyrics… for the current song, with why its lyrics could not be read.
	title_bar : () -> Elem(Engine.StoreRoot(_))
	title_bar = || {
		queue = Store.cells.playback.queue.signal()
		current = queue.map(|q| Queue.current(q).map_ok(|e| e.track))
		on = Store.cells.lyrics.lyrics_on.signal()
		Ui.hstack(
			{ spacing: 10 },
			[
				## `assets/icon.png` is also the app's icon.
				Ui.asset_image("icon.png", { description: Decorative, width: Fixed(30) }),
				Ui.text("Music", { style: Title2, weight: Bold }),
				Ui.text(current.map(|t| t.map_ok(|track| track.title) ?? "Nothing playing"), { style: Title3, color: SecondaryLabel, squeeze: Yield, overflow: TruncateTail }),
				Ui.spacer(),
				Engine.when(
					current.map(|t| t.is_ok()),
					|| Ui.hstack(
						{ spacing: 6 },
						[
							Ui.text(Store.cells.playback.queue.signal().map(Player.lyrics_problem), { style: Caption1, color: Red, squeeze: Yield, overflow: TruncateTail }),
							# tag::lyrics-button[]
							# "txt" takes other text files too, so the job still says what is wrong with one.
							Ui.file_button("Add lyrics…", { on_files: Engine.handle_by(Store.cells.playback.queue.signal(), |q, received| Store.added_lyrics(q, received.files)), filters: ["lrc", "txt"], size: Small }),
							# end::lyrics-button[]
						],
					),
					|| Ui.empty(),
				),
				Engine.when(
					on,
					|| Ui.hstack(
						{ spacing: 2 },
						[
							Ui.tooltip(
								"Make lyrics smaller",
								Ui.button("Smaller Lyrics", { on_press: Engine.handle(|_| [Store.cells.lyrics.lyric_size.update(Prefs.smaller)]), icon: Symbol("textformat.size.smaller"), title_display: Hidden, bezel: Borderless }),
							),
							Ui.tooltip(
								"Make lyrics larger",
								Ui.button("Larger Lyrics", { on_press: Engine.handle(|_| [Store.cells.lyrics.lyric_size.update(Prefs.larger)]), icon: Symbol("textformat.size.larger"), title_display: Hidden, bezel: Borderless }),
							),
						],
					),
					|| Ui.empty(),
				),
				Ui.checkbox("Lyrics", { checked: on, on_change: Engine.handle(|checked| Store.toggled_lyrics(!checked)) }),
			],
		)
	}

	## Why the current song's lyric file could not be read, or nothing.
	lyrics_problem : Queue(Store.Track) -> Str
	lyrics_problem = |q|
		match Queue.current(q).map_ok(|e| e.track.lyrics) {
			Ok(Unreadable({ name, why })) => "${name}: ${why}"
			_ => ""
		}

	## The preset list beside the picture: every preset by name, the chosen
	## one selected, then New, Duplicate and Edit (Save As is in the editor).
	presets : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	presets = || {
		chosen = Store.cells.presets.chosen.signal()
		mine = Store.cells.presets.mine.signal()
		now = Store.editing_now()
		# A new preset has no row yet, so none is selected.
		selected = chosen.map2(
			Store.cells.presets.editor.signal(),
			|id, editor| match editor.saved {
				Err(NewPreset) => ""
				Ok(_) => id
			},
		)
		items = mine.map2(selected, |saved, id| Library.all(saved).map(|p| { id: p.id, name: p.name, on: p.id == id }))
		Ui.vstack(
			{ spacing: 8, align: Fill, width: Fixed(190) },
			[
				Ui.hstack(
					{},
					[
						Ui.text("Presets", { style: Headline }),
						Ui.spacer(),

						## Shaders need the Metal renderer; elsewhere a preset draws its
						## layers alone, and says so.
						Engine.when(
							Store.cells.picture.shader_status.signal().map(|s| s == Fallback),
							|| Ui.text("Simple visuals", { style: Caption1, color: SecondaryLabel }),
							|| Ui.empty(),
						),
					],
				),
				Ui.text(
					mine.map2(chosen, |saved, id| Library.find(saved, id).map_ok(|p| "Using ${p.name}") ?? ""),
					{ style: Caption1, color: SecondaryLabel, overflow: TruncateTail, width: Fill },
				),
				Ui.list(
					{ label: "Presets", style: Plain, opening_height: 190, height: Fixed(190), width: Fill },
					# Keep the first preset if imported library data repeats an id.
					Engine.each(
						items.map(|all| Engine.Rows.distinct(all, |row| row.id)),
						|row| {
							item = row.item()
							Ui.row(
								{ selected: item.map(|i| if (i.on) Selected else Unselected), on_select: Engine.handle_by(item.map2(now.lift_row(), |i, x| (i.id, x)), |(id, x), _| Store.replace(x, Preset(id))) },
								[Ui.text(item.map(|i| i.name), { overflow: TruncateTail, squeeze: Yield, width: Fill })],
							)
						},
					),
				),
				Ui.hstack(
					{ spacing: 4 },
					[
						Ui.button("New", { on_press: Engine.handle_by(now, |x, _| Store.replace(x, Blank)), size: Small }),
						Ui.button("Duplicate", { on_press: Engine.handle_by({ mine: Store.cells.presets.mine.signal(), editor: Store.cells.presets.editor.signal() }.Signal.map(|x| x), |x, _| Store.duplicated(x.mine, x.editor)), size: Small }),
						Ui.button("Edit", { on_press: Engine.does([Store.cells.window.panel.set("Editor")]), size: Small }),
					],
				),
				Engine.when(
					Store.cells.picture.facts.signal().map(|facts| facts.motion == Reduced),
					|| Ui.button(
						Store.cells.picture.show_motion.signal().map(|show| if (show) "Hide motion" else "Show motion"),
						{ on_press: Engine.handle(|_| [Store.cells.picture.show_motion.update(|show| !show)]), size: Small },
					),
					|| Ui.empty(),
				),
			],
		)
	}

	## The transport: the time, the seek slider, Previous, Play or Pause,
	## Stop and Next, and the volume.
	transport : () -> Elem(Engine.StoreRoot(_))
	transport = || {
		player = Store.cells.playback.player.signal()
		queue = Store.cells.playback.queue.signal()
		both = Store.queue_and_player()
		Ui.box(
			{ fill: ControlBackground, radius: 12, padding: Axes({ horizontal: 12, vertical: 10 }), border: Line({ color: Separator, width: 1 }) },
			Ui.hstack(
				{ spacing: 8 },
				[
					Ui.text(player.map(Player.times), { weight: Medium, design: MonospacedDigits, width: Fixed(110) }),
					# tag::position-slider[]
					# The range is the length of the song. A drag that began in one song
					# must not seek in the next, so the slider says which one it is about.
					Ui.slider(
						player.map(|p| p.position_ms.to_i64_wrap()),
						{
							label: "Position",
							range: player.map(|p| { min: 0, max: p.duration_ms.to_i64_wrap() }),
							value_of: player.map(|p| p.generation.to_str()),
							spoken: player.map(|p| Player.spoken_time(p.position_ms)),
							on_input: Engine.handle_by(player, |p, ms| Store.seeked(p, ms.to_u64_wrap())),
							enabled: player.map(|p| p.duration_ms > 0),
							width: Fill,
						},
					),
					# end::position-slider[]
					Ui.tooltip(
						"Play previous track",
						Ui.button("Previous", { on_press: Engine.handle_by(Store.queue_and_player(), |now, _| Store.previous(now)), icon: Symbol("backward.fill"), title_display: Hidden, bezel: Borderless }),
					),
					Ui.button(player.map(|p| if (p.status == Playing) "Pause" else "Play"), { on_press: Engine.handle_by(both, |now, _| Store.play_pause(now.queue, now.player)), icon: Symbol("playpause.fill"), enabled: queue.map(|q| Queue.len(q) > 0), focus_name: Named("play") }),
					Ui.tooltip(
						"Stop playback",
						Ui.button("Stop", { on_press: Engine.handle_by(player, |p, _| Store.stopped(p)), icon: Symbol("stop.fill"), title_display: Hidden, bezel: Borderless }),
					),
					Ui.tooltip(
						"Play next track",
						Ui.button("Next", { on_press: Engine.handle_by(Store.queue_and_player(), |now, _| Store.next(now)), icon: Symbol("forward.fill"), title_display: Hidden, bezel: Borderless }),
					),
					Ui.image("speaker.wave.2.fill", { color: SecondaryLabel }),
					Ui.slider(Store.cells.playback.volume.signal(), { label: "Volume", range: Engine.const({ min: 0, max: 100 }), on_input: Engine.handle(Store.volume_set), width: Fixed(90) }),
					Player.meter(),
				],
			),
		)
	}

	## The signal's level beside the output volume control.
	meter : () -> Elem(Engine.StoreRoot(_))
	meter = || {
		reading = Store.cells.playback.measured.signal().map2(Store.cells.playback.player.signal(), |sample, player|
			if (player.status == Playing and sample.track == player.generation) sample.db else -60)

		# tag::audio-level[]
		Ui.level_indicator(
			reading,
			{
				label: "Signal level in decibels",
				range: Engine.const({ min: -60, max: 0 }),
				# RMS decibels relative to full scale. Warn near full scale
				# and mark the last 3 dB as critical.
				warning: Engine.const(From(-12)),
				critical: Engine.const(From(-3)),
				width: Fixed(58),
			},
		)
		# end::audio-level[]
	}

	## Elapsed time and length, `0:07 / 3:12`; a length not known yet is
	## `–:––`.
	times : Media.Player -> Str
	times = |p| "${Player.clock(p.position_ms)} / ${if (p.duration_ms == 0) "–:––" else Player.clock(p.duration_ms)}"

	## The time as VoiceOver says it.
	spoken_time : U64 -> Str
	spoken_time = |ms| {
		seconds = ms // 1000
		part = |n, noun| if (n == 0) [] else [Store.counted(n, noun)]
		parts = part(seconds // 60, "minute").concat(part(seconds % 60, "second"))
		if (parts.is_empty()) "0 seconds" else Str.join_with(parts, " ")
	}

	clock : U64 -> Str
	clock = |ms| {
		seconds = ms // 1000
		s = seconds % 60
		"${(seconds // 60).to_str()}:${if (s < 10) "0" else ""}${s.to_str()}"
	}

	## Command-T starts the picture sync test.
	## Space plays or pauses when the focused control leaves it available.
	## Left and Right skip five seconds or move a focused slider or caret.
	## These keys have no menu item, so the player uses shortcuts.
	## Put a menu command's key equivalent on the menu item itself.
	shortcuts : Signal(Engine.StoreRoot(_), Store.Editing) -> List(Elem(Engine.StoreRoot(_)))
	shortcuts = |now| {
		[
			Ui.shortcut([Ui.command_key("t")], { on_key: Engine.handle_by(now, Player.first_press(|x| Store.replace(x, SyncTest))) }),
			Ui.shortcut([Ui.plain_key(" "), Ui.plain_key("ArrowLeft"), Ui.plain_key("ArrowRight")], { on_key: Engine.handle_by(Store.queue_and_player(), Player.playback_key) }),
		]
	}

	## Toggles and Sync Test run on the first key-down of a press.
	first_press : (a -> List(Engine.Write(st))) -> (a, Engine.Key -> List(Engine.Write(st)))
	first_press = |action| |value, key| if (key.repeat) [] else action(value)

	## Holding either arrow keeps seeking.
	playback_key : Store.Now, Engine.Key -> List(Engine.Write(_))
	playback_key = |now, key|
		if key.heard == Ui.plain_key(" ") {
			Player.first_press(|x| Store.play_pause(x.queue, x.player))(now, key)
		} else if key.heard == Ui.plain_key("ArrowLeft") {
			Store.nudged(now.player, -5_000)
		} else {
			Store.nudged(now.player, 5_000)
		}

	## The sites that save the listener's presets and choices whenever they
	## change, read back at the next launch (`Store.start`).
	## `Engine.watch_changes` never cancels a save it asked for.
	saving : () -> List(Elem(Engine.StoreRoot(_)))
	saving = ||
		[
			Engine.watch_changes(
				Store.cells.presets.mine.signal().map(Library.to_storage),
				|text| [Engine.command(Engine.storage_set(Local, { key: Store.presets_key, value: text }))],
				Engine.ignore({}),
			),
			Engine.watch_changes(
				Player.prefs_signal().map(Prefs.encode),
				|text| [Engine.command(Engine.storage_set(Local, { key: Store.prefs_key, value: text }))],
				Engine.ignore({}),
			),
			Engine.watch_changes(
				Store.cells.playback.queue.signal().map(Store.saved_songs),
				|songs| [Engine.command(Engine.storage_set(Local, { key: Store.songs_key, value: SavedQueue.encode(songs) }))],
				Engine.ignore({}),
			),
			Engine.watch_changes(
				Store.cells.playback.queue.signal().map(Store.saved_current),
				|text| [Engine.command(Engine.storage_set(Local, { key: Store.current_key, value: text }))],
				Engine.ignore({}),
			),
		]

	# tag::remembered-song[]
	## The song that is wanted, if it is one of an earlier launch. macOS can
	## ask the listener about its folder, so a launch opens none by itself.
	remembered_song : () -> Elem(Engine.StoreRoot(_))
	remembered_song = ||
		Engine.watch_latest(
			Store.cells.playback.wanted.signal(),
			|wanted| match wanted {
				Wanted({ id, .. }) => [Files.remembered(SavedQueue.song_key(id))]
				NothingWanted => []
			},
			Engine.react_by(Store.queue_and_player(), Store.song_opened),
		)
	# end::remembered-song[]

	## The lyrics of the current song, if they are of an earlier launch.
	remembered_lyrics : () -> Elem(Engine.StoreRoot(_))
	remembered_lyrics = ||
		Engine.watch_latest(
			Store.cells.lyrics.wanted.signal(),
			|wanted| match wanted {
				Wanted({ id, .. }) => [Files.remembered(SavedQueue.lyrics_key(id))]
				NothingWanted => []
			},
			Engine.react_by(Store.cells.playback.queue.signal(), Store.lyrics_opened),
		)

	# tag::remember-files[]
	## Remember the listener's files for the next launch, and forget those that
	## leave the queue, in the order in which they came and went.
	keeping : () -> Engine.Sender(_, Store.Keeping)
	keeping = ||
		Engine.on_post(
			|order| match order {
				Keep({ key, file, .. }) => [Files.remember(key, file).map_err(|why| NotKept(why))]
				Forget(key) => [Files.forget(key).map_err(|_| NotForgotten)]
			},
			Engine.react(Store.remembering),
		)
	# end::remember-files[]

	## What sends each outbox of the store, for as long as the app runs.
	senders : () -> List(Engine.StoreSender(_))
	senders = || [
		Store.cells.playback.media.sent_by(Media.sender()),
		Store.cells.playback.keeping.sent_by(Player.keeping()),
		Export.saving(),
		Commands.adding(),
		Store.cells.window.exit_commands.sent_by(Engine.on_post(|command| [Engine.command(command)], Engine.ignore({}))),
	]

	prefs_signal : () -> Signal(Engine.StoreRoot(_), Prefs.Choices)
	prefs_signal = || { lyrics: Store.cells.lyrics.lyrics_on.signal(), lyric_size: Store.cells.lyrics.lyric_size.signal(), chosen: Store.cells.presets.chosen.signal(), volume: Store.cells.playback.volume.signal(), eq: Store.cells.playback.eq.signal(), offsets: Store.cells.playback.offsets.signal() }.Signal.map(Store.prefs)
}

## Format elapsed time and show a placeholder for unknown duration.
expect Player.clock(0) == "0:00" and Player.clock(72_400) == "1:12" and Player.times({ ..Media.stopped, position_ms: 7_000 }) == "0:07 / –:––"

## VoiceOver hears no part that is zero, and one of a part is not a plural.
expect [400, 1_000, 60_000, 83_000].map(Player.spoken_time) == ["0 seconds", "1 second", "1 minute", "1 minute 23 seconds"]

## Held toggles and Sync Test do nothing. Held arrows still seek.
expect {
	player = { ..Media.stopped, status: Playing, generation: 1, position_ms: 6_000, duration_ms: 22_000 }
	now = { queue: Store.first_queue, player }
	space : Engine.Key
	space = { key: " ", code: "Space", ctrl: Bool.False, alt: Bool.False, shift: Bool.False, meta: Bool.False, repeat: Bool.False, composing: Bool.False, heard: Ui.plain_key(" ") }
	sync = { ..space, key: "t", code: "KeyT", meta: Bool.True, repeat: Bool.True, heard: Ui.command_key("t") }
	left = { ..space, key: "ArrowLeft", code: "ArrowLeft", repeat: Bool.True, heard: Ui.plain_key("ArrowLeft") }
	right = { ..left, key: "ArrowRight", code: "ArrowRight", heard: Ui.plain_key("ArrowRight") }
	Store.store.after(Player.playback_key(now, space)).read(Store.cells.playback.player).status == Paused
		and Player.playback_key(now, { ..space, repeat: Bool.True }).is_empty()
		and Player.first_press(|state| Store.sync_test(state, []))(now, sync).is_empty()
		and Store.store.after(Player.playback_key(now, left)).read(Store.cells.playback.player).position_ms == 1_000
		and Store.store.after(Player.playback_key(now, right)).read(Store.cells.playback.player).position_ms == 11_000
}
