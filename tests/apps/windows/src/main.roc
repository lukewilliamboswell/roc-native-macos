app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine exposing [Elem, Signal]
import pf.Grants
import pf.Ui

grants = Grants.none

main : Engine.Program(_)
main = Engine.program_store({}, |_boot| store, |_boot| view())

store = Engine.store(
	Windows,
	{
		adding: Engine.cell(Dismissed),
		reviewing: Engine.cell(Dismissed),
		saved: Engine.cell("None"),
		last_action: Engine.cell("No result"),
		timer_done: Engine.cell(Bool.False),
		focus_requests: Engine.cell(Engine.outbox({})),
	}.Engine.Cells,
)

cells = store.cells()

view : () -> Elem(Engine.StoreRoot(_))
view = ||
	Ui.vstack(
		{ align: Fill },
		[
			Ui.button(
				"New Contact…",
				{
					enabled: Engine.const(Bool.True),
					on_press: Engine.handle(
						|_| [
							cells.adding.set(Presented),
							cells.timer_done.set(Bool.False),
							cells.focus_requests.update(|outbox| outbox.post(Focus("new-name"))),
						],
					),
				},
			),
			Ui.text("Contact: ${cells.saved.signal()}", {}),
			Ui.text(cells.last_action.signal(), {}),
			Ui.shortcut([Ui.command("k")], { on_key: Engine.handle(|_| [cells.last_action.set("Owner shortcut")]) }),
			Engine.on_post(cells.focus_requests.signal(), |request| [Engine.command(request)], Engine.ignore({})),
			Engine.watch_latest(
				cells.adding.signal(),
				|presentation| if (presentation == Presented) [Engine.timer(50)] else [],
				Engine.react(|_, result| if (result.is_ok()) [cells.timer_done.set(Bool.True), cells.last_action.set("Timer completed")] else []),
			),
			Ui.dock_tile({
				badge: Engine.const(NoBadge),
				progress: { adding: cells.adding.signal(), done: cells.timer_done.signal() }.Signal.map(
					|{ adding, done }| {
						if adding == Dismissed {
							Idle
						} else if done {
							Determinate({ completed: 1, total: 1 })
						} else {
							Indeterminate
						}
					},
				),
			}),
			contact_sheet(),
			Ui.sheet(
				{
					presentation: cells.reviewing.signal(),
					on_cancel: Engine.handle(|_| [cells.reviewing.set(Dismissed)]),
					label: "Review",
				},
				Ui.vstack(
					{ width: Fixed(150) },
					[
						Ui.text("Review ready", {}),
						Ui.button("Queue Review", { enabled: Engine.const(Bool.True), on_press: Engine.handle(|_| []) }),
					],
				),
			),
		],
	)

# tag::contact-sheet[]
contact_sheet : () -> Elem(Engine.StoreRoot(_))
contact_sheet = ||
	Ui.sheet(
		{
			presentation: cells.adding.signal(),
			label: "New Contact",
			on_cancel: Engine.handle(|_| [cells.adding.set(Dismissed), cells.last_action.set("Cancel handler")]),
		},
		Engine.state(
			"",
			|draft| Ui.form(
				{
					align: Fill,
					padding: All(16),
					width: Fixed(240),
					on_submit: Engine.handle_by(draft.signal(), |name, _| [cells.saved.set(name), cells.adding.set(Dismissed)]),
				},
				[
					Ui.text_field(
						draft.signal(),
						{
							placeholder: "Name",
							focus_name: Named("new-name"),
							enabled: Engine.const(Bool.True),
							on_input: draft.set_value(|_, name| name),
						},
					),
					Ui.button("Cancel", { enabled: Engine.const(Bool.True), role: Cancel, on_press: Engine.handle(|_| [cells.adding.set(Dismissed), cells.last_action.set("Cancel button")]) }),
					Ui.submit_button("Add", { enabled: Engine.const(Bool.True) }),
					Ui.button("Queue Review", { enabled: Engine.const(Bool.True), on_press: Engine.handle(|_| [cells.reviewing.set(Presented)]) }),
					Ui.shortcut([Ui.command("k")], { on_key: Engine.handle(|_| [cells.last_action.set("Sheet shortcut")]) }),
				],
			),
		),
	)
# end::contact-sheet[]

## This fixture ships all four faces. The font word keeps the requested
## traits separate from the font family and the asset's path.
expect {
	font = Ui.PackagedFontProps.{ asset: "fonts/IBMPlexMono-BoldItalic.otf", family: "IBM Plex Mono", face: BoldItalic }
	word = "bold-italic\nfonts/IBMPlexMono-BoldItalic.otf\nIBM Plex Mono"
	Ui.encode_packaged_font(font) == Ok(word) and Ui.decode_packaged_font(word) == Ok(font)
}
