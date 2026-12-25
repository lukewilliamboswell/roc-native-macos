import pf.Engine exposing [Elem, Signal]
import pf.Ui
import logic.Eq
import logic.Prefs
import logic.Queue
import Store
import Widgets

## Queue and EQ panels. The EQ panel also calibrates picture sync for
## the current audio output. For a new panel, return an `Elem(ctx)`,
## add the name to `Panels.names`, and build it in `Player.panel`.
Panels := [].{

	## The panels the switcher offers, the first showing none.
	names : List(Str)
	names = ["Hide Panels", "Queue", "EQ", "Editor"]

	## Keep Cancel first so Return and Escape both keep the queue.
	clear_buttons : Engine.HandlerOf(ctx, {}), Engine.HandlerOf(ctx, {}) -> List(Ui.AlertButton(ctx))
	clear_buttons = |cancel, confirm| [
		{ title: "Cancel", role: Cancel, on_press: cancel },
		{ title: "Clear", role: Destructive, on_press: confirm },
	]

	## The queue: every song, the current one marked, each with its lyrics'
	## state, a button to play it and one to remove it.
	queue : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	queue = || Engine.state(Idle, Panels.queue_panel)

	# tag::clear-alert[]
	## The question lives only while the queue is mounted. Confirm reads
	## the pending question before dismissing it in the same turn.
	queue_panel : Engine.State(ctx, Queue.ClearState) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	queue_panel = |asking| {
		held = Store.cells.playback.queue.signal()
		question = asking.signal()
		at = { question, now: Store.queue_and_player() }.Signal.map(|x| x)
		ask = Ui.button("Clear Queue", { enabled: held.map(|q| Queue.len(q) > 0), size: Small, on_press: asking.update(|state| Queue.clear_decision(state, Ask).next) })
		alert = Ui.alert(
			"Clear the queue?",
			{
				presentation: question.map(|q| if (q == Asking) Presented else Dismissed),
				detail: "You can't undo this.",
				style: Warning,
				buttons: Panels.clear_buttons(
					asking.update(|state| Queue.clear_decision(state, Cancel).next),
					Engine.handle_by(at, |current, _| if (Queue.clear_decision(current.question, Confirm).clear) Store.cleared(current.now) else [])
						.also(asking.update(|state| Queue.clear_decision(state, Confirm).next)),
				),
			},
		)
		# end::clear-alert[]
		Ui.vstack(
			{ spacing: 8, align: Fill },
			[
				Ui.hstack(
					{},
					[
						Ui.text(held.map(|q| "Queue · ${Store.counted(Queue.len(q), "song")} of ${Queue.most.to_str()}"), { style: Headline }),
						Ui.spacer(),
						Ui.file_button("Add Songs…", { on_files: Engine.handle_by(Store.queue_and_player(), |now, given| Store.received(now, given.files, given.refused)), selection: MultipleFiles, size: Small }),
						ask,
						alert,
					],
				),
				Engine.when(
					held.map(|q| Queue.len(q) == 0),
					|| Ui.text("The queue is empty. Choose Add Songs… or drop songs on the picture, with their lyric files.", { style: Callout, color: TertiaryLabel }),
					|| Ui.scroll(
						{ opening_height: 160, spacing: 2 },
						# Queue assigns a fresh id to each track, even for repeated files.
						Engine.each(
							held.map(|q| Engine.Rows.distinct(Panels.rows(q), |row| row.id.to_str())),
							|row| Panels.entry_row(row.item()),
						),
					),
				),
			],
		)
	}

	## What a queue row shows.
	Row : { id : U64, n : U64, title : Str, about : Str, current : Bool }

	rows : Queue(Store.Track) -> List(Row)
	rows = |q| {
		current = Queue.current_id(q) ?? U64.highest
		Queue.entries(q).map_with_index(|e, i| { id: e.id, n: i + 1, title: e.track.title, about: Panels.about(e.track.lyrics, e.id == current), current: e.id == current })
	}

	## The state of a song's lyrics, and in words that it is the current one.
	about : Store.LyricState, Bool -> Str
	about = |lyrics, is_current| if (is_current) "current song · ${Panels.lyrics_badge(lyrics)}" else Panels.lyrics_badge(lyrics)

	lyrics_badge : Store.LyricState -> Str
	lyrics_badge = |state|
		match state {
			NoLyrics => "no lyrics"
			Reading(_) => "reading lyrics…"
			Remembered(_) => "lyrics"
			Loaded({ words: Timed(_), .. }) => "timed lyrics"
			Loaded({ words: Plain(_), .. }) => "lyrics as text"
			Loaded({ words: NoWords, .. }) => "no words"
			Unreadable(_) => "lyrics unreadable"
		}

	# tag::queue-context-menu[]
	## The menu and the buttons run the same handlers, because nothing shows
	## that a row has a menu.
	entry_row : Signal(r, Row) -> Elem(r)
		where [r.store : () -> Engine.Reach(r, _)]
	entry_row = |item| {
		at = { row: item, now: Store.queue_and_player() }.Signal.map(|x| x)
		play = |x, _| Store.selected(x.now, x.row.id)
		remove = |x, _| Store.removed(x.now, x.row.id)
		Ui.context_menu(
			[
				Ui.menu_action({ title: "Play", icon: Symbol("play.fill"), on_run: Engine.handle_by(at, play) }),
				Ui.menu_action({ title: "Remove from Queue", icon: Symbol("minus.circle"), on_run: Engine.handle_by(at, remove) }),
			],
			Ui.hstack(
				{ padding: Axes({ horizontal: 6, vertical: 2 }) },
				[
					Ui.text(item.map(|r| if (r.current) "▶" else "${r.n.to_str()}."), { design: MonospacedDigits, color: SecondaryLabel, width: Fixed(24), align: Trailing }),
					Ui.text(item.map(|r| r.title), { squeeze: Yield, overflow: TruncateTail }),
					Ui.spacer(),
					Ui.text(item.map(|r| r.about), { style: Caption1, color: SecondaryLabel }),
					Panels.queue_button(item.map(|r| "Play ${r.title}"), Symbol("play.fill"), Engine.handle_by(at, play)),
					Panels.queue_button(item.map(|r| "Remove ${r.title}"), Symbol("minus.circle"), Engine.handle_by(at, remove)),
				],
			),
		)
	}

	## Keep the track name in the button's accessible title and tooltip.
	queue_button : Signal(ctx, Str), Ui.Icon, Engine.HandlerOf(ctx, Engine.Click) -> Elem(ctx)
	queue_button = |title, icon, on_press|
		Ui.tooltip(title, Ui.button(title, { on_press, icon, title_display: Hidden, bezel: Borderless }))
	# end::queue-context-menu[]

	## Picture sync: how much later than the sound the picture moves, for
	## the output playing, kept for that output (`Store.offset_set`), and
	## the Sync Test, a click track under a flashing preset to set it by.
	## A flash before its click wants a positive offset; one after, negative.
	sync : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	sync = || {
		now = { output: Store.cells.playback.output.signal(), offsets: Store.cells.playback.offsets.signal() }.Signal.map(|s| s)
		ms = now.map(|s| Prefs.offset_for(s.offsets, s.output.uid))
		Ui.vstack(
			{ spacing: 4, align: Fill },
			[
				Ui.hstack(
					{},
					[
						Ui.text(Store.cells.playback.output.signal().map(|o| if (o.name.is_empty()) "Picture sync" else "Picture sync · ${o.name}"), { style: Headline, overflow: TruncateTail, squeeze: Yield }),
						Ui.spacer(),
						Ui.button("Sync Test", { on_press: Engine.handle_by(Store.editing_now(), |x, _| Store.replace(x, SyncTest)), size: Small }),
					],
				),
				Widgets.labelled_slider("Offset", ms, Prefs.offset_range, Engine.handle_by(now, Store.offset_set), ms.map(|v| if (v > 0) "+${v.to_str()} ms" else "${v.to_str()} ms")),
			],
		)
	}

	## The EQ: bypass, Flat, the preamp, and the ten bands. The player
	## applies each change as the slider moves (`Store.eq_changed`).
	eq : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	eq = || {
		settings = Store.cells.playback.eq.signal()
		# tag::eq-group[]
		Ui.group_box(
			{ title: "Equalizer" },
			Ui.vstack(
				{ spacing: 8, align: Fill },
				[
					Ui.hstack(
						{},
						[
							Ui.spacer(),
							Ui.checkbox("Bypass", { checked: settings.map(|s| s.bypass), on_change: Engine.handle_by(settings, |s, on| Store.eq_changed({ ..s, bypass: on })) }),
							Ui.button("Flat", { on_press: Engine.handle_by(settings, |s, _| Store.eq_changed(Eq.flattened(s))), enabled: settings.map(|s| !Eq.is_flat(s)), size: Small }),
						],
					),
					Widgets.labelled_slider("Preamp", settings.map(|s| s.preamp), Eq.preamp_range, Engine.handle_by(settings, Store.preamp_set), settings.map(|s| Eq.label(s.preamp))),
					Widgets.section(
						Engine.const("Bands"),
						|| Ui.vstack(
							{ spacing: 4, align: Fill, width: Fill },
							Eq.centres.map_with_index(
								|hz, band| {
									gain = Store.cells.playback.eq.signal().map(|s| s.bands.get(band) ?? 0)
									Widgets.labelled_slider(Eq.centre_label(hz), gain, Eq.band_range, Engine.handle_by(Store.cells.playback.eq.signal(), |s, value| Store.band_set(s, band, value)), gain.map(Eq.label))
								},
							),
						),
					),
					Panels.sync(),
				],
			),
		)
		# end::eq-group[]
	}
}

## Check the alert's answer list before opening the queue panel.
expect {
	ignore : Engine.HandlerOf(Engine.Root, {})
	ignore = Engine.handle(|_| [])
	Ui.validate_alert_buttons(Panels.clear_buttons(ignore, ignore)).is_ok()
}
