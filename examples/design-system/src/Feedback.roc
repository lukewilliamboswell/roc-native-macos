import pf.Engine exposing [Elem]
import pf.Ui
import Samples

## An export that takes a while, and the ways to tell a person something or to ask.
Feedback := [].{

	Export : [Ready, Running(U64), Done]

	Sample : { export : Export, asks : [Nothing, Details, NewPage, Delete], typed : Str, pages : List(Str), said : Str }

	view : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	view = || Engine.state(
		{ export: Ready, asks: Nothing, typed: "", pages: ["Cover", "Contents", "Harbour map"], said: "" },
		|sample| Samples.page([
			Samples.group("Work that takes a while", [progress(sample)]),
			Samples.group("Ask, warn and answer", [questions(sample)]),
		]),
	)

	## The export is only a clock. It stops when another category is shown,
	## because the view that waits for it goes away.
	progress : Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	progress = |sample| {
		export = sample.signal().map(|held| held.export)
		is_running = export.map(is_under_way)
		Ui.vstack(
			{ align: Fill, width: Fill, spacing: 12 },
			[
				Engine.watch_latest(
					export,
					|now| if (is_under_way(now)) [Engine.timer(400)] else [],
					sample.on_result(|held, _, _| { ..held, export: further(held.export) }),
				),
				Ui.hstack(
					{},
					[
						Ui.button("Export Pages", { on_press: sample.update(|held| { ..held, export: Running(0) }), enabled: Samples.enabled().map2(is_running, |on, busy| on and !busy) }),
						# What runs can always be stopped, also with the samples off.
						Ui.button("Stop", { on_press: sample.update(|held| { ..held, export: Ready }), enabled: is_running }),
						Ui.progress_spinner(is_running.map(|busy| if (busy) Indeterminate else Idle), { label: "Exporting", size: Small }),
						Ui.status_text(
							export.map(
								|now| match now {
									Ready => "Ready to export"
									Running(_) => "Exporting ${steps.to_str()} pages"
									Done => "Exported ${steps.to_str()} pages"
								},
							),
							{ text: { color: SecondaryLabel } },
						),
					],
				),
				Ui.progress_bar(
					export.map(
						|now| match now {
							Ready => Idle
							Running(done) => Determinate({ completed: done, total: steps })
							Done => Determinate({ completed: steps, total: steps })
						},
					),
					{ label: "Exported pages", width: Fill },
				),
			],
		)
	}

	## A popover explains, a sheet asks for something, and an alert warns.
	questions : Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	questions = |sample| {
		now = sample.signal()
		asks = |question| sample.update(|held| { ..held, asks: question, typed: "" })
		no_page = now.map(|{ pages, .. }| pages.is_empty())
		Ui.vstack(
			{ align: Leading, spacing: 12 },
			[
				Ui.hstack(
					{},
					[
						Ui.popover(
							{
								label: "Pages of the document",
								presentation: now.map(|held| if (held.asks == Details) Presented else Dismissed),
								on_dismiss: sample.update(|held| if (held.asks == Details) { ..held, asks: Nothing } else held),
								content: || Ui.vstack({ padding: All(16), align: Leading }, [Ui.text(now.map(|{ pages, .. }| if (pages.is_empty()) "No pages" else Str.join_with(pages, "\n")), { overflow: Wrap })]),
							},
							Ui.button("Show Pages", { on_press: sample.update(|held| { ..held, asks: if (held.asks == Details) Nothing else Details }), enabled: Samples.enabled() }),
						),
						Ui.button("New Page…", { on_press: asks(NewPage), enabled: Samples.enabled() }),
						Ui.button("Delete All Pages…", { role: Destructive, on_press: asks(Delete), enabled: Samples.enabled().map2(no_page, |on, none| on and !none) }),
					],
				),
				Ui.status_text(now.map(|{ said, .. }| said), { text: { color: SecondaryLabel } }),
				new_page(sample),
				Ui.alert(
					"Delete all pages?",
					{
						presentation: now.map(|held| if (held.asks == Delete) Presented else Dismissed),
						detail: Engine.const("You can’t undo this."),
						style: Warning,
						buttons: [
							{ title: "Delete", role: Destructive, on_press: sample.update(|held| { ..held, asks: Nothing, pages: [], said: "Deleted all pages" }) },
							{ title: "Cancel", role: Cancel, on_press: asks(Nothing) },
						],
					},
				),
			],
		)
	}

	## Return in the field adds the page, as the button does. The field has the focus
	## when the sheet opens.
	new_page : Engine.State(ctx, Sample) -> Elem(ctx)
	new_page = |sample| {
		now = sample.signal()
		close = sample.update(|held| { ..held, asks: Nothing })
		Ui.sheet(
			{ label: "New Page", presentation: now.map(|held| if (held.asks == NewPage) Presented else Dismissed), on_cancel: close },
			Ui.form(
				{ on_submit: sample.update(with_page), padding: All(20), spacing: 16, align: Fill, width: Fixed(340) },
				[
					Engine.watch(Engine.const({}), |_| [Engine.command(Focus("page-title"))], Engine.ignore({})),
					Ui.text_field(now.map(|{ typed, .. }| typed), { label: "Page title", label_placement: Above, focus_name: Named("page-title"), on_input: sample.set_value(|held, typed| { ..held, typed }), width: Fill }),
					Ui.hstack(
						{ width: Fill },
						[
							Ui.spacer(),
							Ui.button("Cancel", { role: Cancel, on_press: sample.update(|held| { ..held, asks: Nothing }) }),
							Ui.submit_button("Add Page", { enabled: now.map(|{ typed, .. }| !typed.trim().is_empty()) }),
						],
					),
				],
			),
		)
	}
}

## The page that the sheet names, after the others. A blank title adds none.
with_page : Feedback.Sample -> Feedback.Sample
with_page = |held| {
	title = held.typed.trim()
	if (title.is_empty()) held else { ..held, asks: Nothing, pages: held.pages.append(title), said: "Added “${title}”" }
}

steps : U64
steps = 12

is_under_way : Feedback.Export -> Bool
is_under_way = |export| match export {
	Running(_) => Bool.True
	_ => Bool.False
}

## One page more, unless the export was stopped.
further : Feedback.Export -> Feedback.Export
further = |export| match export {
	Running(done) => if (done + 1 >= steps) Done else Running(done + 1)
	other => other
}
