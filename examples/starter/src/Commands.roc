import pf.Engine exposing [Elem]
import pf.Files
import pf.Ui
import logic.Queue
import Store

# TODO(omitted-signals)
## The player's menu commands follow the same queue and player as the controls.
Commands := [].{
	# tag::music-menu[]
	## Put playback commands in their own menu, Open… in File and Show Lyrics in View.
	menu_bar : () -> Elem(Engine.StoreRoot(_))
	menu_bar = || {
		queue = Store.cells.playback.queue.signal()
		now = Store.queue_and_player()
		Ui.menu_bar(
			{
				file: [
					Ui.menu_action({
						title: "Open…",
						on_run: Engine.does([Store.cells.window.panel_open.set(Bool.True), Store.cells.window.adding.post({})]),
						key: Key(Ui.command_key("o")),
						# A second press asks for no second panel.
						enabled: Store.cells.window.panel_open.signal().map(|is_open| !is_open),
					}),
				],
				view: [
					Ui.menu_toggle(
						"Show Lyrics",
						{
							checked: Store.cells.lyrics.lyrics_on.signal(),
							enabled: Engine.const(Bool.True),
							on_toggle: Engine.handle(|checked| Store.toggled_lyrics(!checked)),
							key: Key(Ui.command_key("l")),
						},
					),
				],
			},
			[
				Ui.menu(
					"Playback",
					[
						Ui.menu_action({
							title: Store.cells.playback.player.signal().map(|player| if (player.status == Playing) "Pause" else "Play"),
							on_run: Engine.handle_by(now, |current, _| Store.play_pause(current.queue, current.player)),
							enabled: queue.map(|current| Queue.len(current) > 0),
							icon: Symbol("playpause.fill"),
						}),
						Ui.menu_action({
							title: "Stop",
							enabled: Engine.const(Bool.True),
							on_run: Engine.handle_by(Store.cells.playback.player.signal(), |player, _| Store.stopped(player)),
							icon: Symbol("stop.fill"),
						}),
						Ui.menu_separator(),
						Ui.menu_action({
							title: "Previous",
							on_run: Engine.handle_by(now, |current, _| Store.previous(current)),
							enabled: queue.map(Queue.can_previous),
							icon: Symbol("backward.fill"),
						}),
						Ui.menu_action({
							title: "Next",
							on_run: Engine.handle_by(now, |current, _| Store.next(current)),
							enabled: queue.map(Queue.can_next),
							icon: Symbol("forward.fill"),
						}),
					],
				),
			],
		)
	}
	# end::music-menu[]

	## The panel of File > Open…. Its songs and lyrics go where dropped ones do.
	adding : () -> Engine.StoreSender(_)
	adding = || Store.cells.window.adding.sent_by(
		Engine.on_post(
			|_| [Files.pick_files({ selection: MultipleFiles })],
			Engine.react_by(
				Store.queue_and_player(),
				|now, _, answer| [Store.cells.window.panel_open.set(Bool.False)].concat(
					match answer {
						Ok(PickedFiles(received)) => Store.received(now, received.files, received.refused)
						Ok(Canceled) => []
						Err(_) => [Store.cells.window.notice.set("The panel could not open. Drop the songs on the picture instead.")]
					},
				),
			),
		),
	)
}
