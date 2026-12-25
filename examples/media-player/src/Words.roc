import pf.Engine exposing [Elem, File, Signal]
import pf.Ui
import pf.SystemFacts
import pf.Worker
import logic.Lyrics
import logic.Prefs
import Media
import Store
import Visual

## Choose how to show the lyrics and read a lyric file for its queue
## entry. `Store.overlay` picks the cue from the playback position and
## `Media.boundary` schedules the next cue independently of the frame
## clock. Read all lets the listener scroll the verses or timed lines.
## Change the overlay here, or see `logic/Lyrics.roc` to change the parser.
Words := [].{

	## The overlay, for `Visual.view` to place over the picture.
	overlay : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	overlay = || {
		cells = Store.cells
		state = { queue: cells.playback.queue.signal(), player: cells.playback.player.signal(), on: cells.lyrics.lyrics_on.signal(), all: cells.lyrics.reading_all.signal() }.Signal.map(Store.overlay)
		size = cells.lyrics.lyric_size.signal()
		Engine.derive(
			state,
			|shown|
				Engine.switch(
					shown.map(Words.mode),
					["clear", "following", "reading"],
					|kind| Ui.vstack(
						{ spacing: 6, align: Fill },
						match kind {
							# The cue timer has work only while following timed lyrics.
							"following" => [
								Words.following(shown, size.lift()),
								Media.boundary({
									player: cells.playback.player.signal(),
									at: { queue: cells.playback.queue.signal(), player: cells.playback.player.signal(), on: cells.lyrics.lyrics_on.signal() }.Signal.map(Store.boundary),
									reading: Store.queue_and_player(),
									followed: Store.followed,
								}),
							]
							"reading" => [Words.reading_all(shown, size.lift())]
							_ => [Ui.empty()]
						},
					),
				),
		)
	}

	mode : Store.Overlay -> Str
	mode = |o|
		match o {
			Clear => "clear"
			Following(_) => "following"
			ReadingAll(_) => "reading"
			Text(_) => "reading"
		}

	## Use system colours as a pair. Light artwork text can disappear
	## on a light window background.
	solid : SystemFacts -> Bool
	solid = |facts| facts.contrast == Increased or facts.transparency == Reduced

	backing : () -> Signal(ctx, Ui.BoxProps)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	backing = ||
		Store.cells.picture.facts.signal().map(
			|facts| { fill: if (Words.solid(facts)) WindowBackground else Solid(Visual.backing), padding: Axes({ horizontal: 14, vertical: 10 }), width: Fill },
		)

	## The current line, large, and the next one beneath, on their backing.
	## Before the first line and in an empty cue, nothing shows.
	following : Signal(ctx, Store.Overlay), Signal(ctx, Prefs.LyricSize) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	following = |shown, size|
		Engine.when(
			shown.map(|o| Words.now(o).is_empty()),
			|| Ui.hstack({}, [Ui.spacer(), Words.toggle_button("Read all")]),
			|| Ui.box_s(
				Words.backing(),
				Ui.vstack(
					{ spacing: 4, align: Fill },
					[
						Ui.text_s(shown.map(|o| Str.join_with(Words.now(o), "\n")), size.map2(Store.cells.picture.facts.signal(), |s, facts| { size: Fixed(Prefs.points(s)), weight: Semibold, color: if (Words.solid(facts)) Label else Visual.light, overflow: Wrap, align: Center, width: Fill })),
						Ui.text_s(shown.map(|o| Str.join_with(Words.coming(o), "\n")), size.map2(Store.cells.picture.facts.signal(), |s, facts| { size: Fixed(Prefs.points(s) * 2 // 3), color: if (Words.solid(facts)) Label else Visual.dim, overflow: WrapUpTo(2), align: Center, width: Fill })),
						Ui.hstack({}, [Ui.spacer(), Words.toggle_button("Read all")]),
					],
				),
			),
		)

	## Every line, to read at the listener's own pace.
	reading_all : Signal(ctx, Store.Overlay), Signal(ctx, Prefs.LyricSize) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	reading_all = |shown, size|
		Ui.box_s(
			Words.backing(),
			Ui.vstack(
				{ spacing: 6, align: Fill },
				[
					Ui.scroll(
						{ opening_height: 140, height: Between({ min: 80, max: 220 }) },
						Ui.text_s(
							shown.map(
								|o|
									match o {
										ReadingAll(lines) => Str.join_with(lines, "\n")
										Text(lines) => Str.join_with(lines, "\n")
										_ => ""
									},
							),
							size.map2(Store.cells.picture.facts.signal(), |s, facts| { size: Fixed(Prefs.points(s) * 3 // 4), color: if (Words.solid(facts)) Label else Visual.light, overflow: Wrap, width: Fill }),
						),
					),
					Engine.when(
						shown.map(Words.is_timed),
						|| Ui.hstack({}, [Ui.spacer(), Words.toggle_button("Follow")]),
						|| Ui.empty(),
					),
				],
			),
		)

	## Read all, or Follow, which returns to the current line.
	toggle_button : Str -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	toggle_button = |title|
		Ui.button(Engine.const(title), { on_press: Engine.handle_by(Store.cells.lyrics.reading_all.signal(), |all, _| [Store.cells.lyrics.reading_all.set(!all)]), size: Small })

	now : Store.Overlay -> List(Str)
	now = |o|
		match o {
			Following({ now: lines, .. }) => lines
			_ => []
		}

	coming : Store.Overlay -> List(Str)
	coming = |o|
		match o {
			Following({ next: lines, .. }) => lines
			_ => []
		}

	## Whether the words shown in full are timed (and so can be followed).
	is_timed : Store.Overlay -> Bool
	is_timed = |o|
		match o {
			ReadingAll(_) => Bool.True
			_ => Bool.False
		}

	## Read a lyric file and find its lines and times on a worker. The page
	## gets only the words that it shows.
	read : Worker.Task(File, Lyrics.Words, Store.ReadError)
	read = Worker.task({
		name: "app.example/read-lyrics",
		run!: |file| {
			text = file.contents_utf8!({ max_bytes: Store.most_lyric_bytes })?
			Ok(Lyrics.from_file(file.name(), text))
		},
	})

	## The site that reads lyric files, one at a time. The handle is
	## released once the read is done and the file leaves `reads`. Removing
	## the song cancels its read.
	reading : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	reading = ||
		Engine.watch_latest(
			Store.cells.lyrics.reads.signal().map(|held| held.first().map_err(|_| Nothing)),
			|head|
				match head {
					Ok(next) => [Words.read.ask(next.file)]
					Err(_) => []
				},
			Engine.react(
				|head, answer|
					match head {
						Ok(next) => Store.lyrics_read(next, answer)
						Err(_) => []
					},
			),
		)
}
