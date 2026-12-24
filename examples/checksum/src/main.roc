## Check downloads, or a whole folder of them, against the digests that their publisher
## supplies. This is the page. Worker jobs own the results and digest the files: see
## src/Checks.roc for the jobs, and logic/Results.roc for the statements of their database.
app [grants, main] {
	logic: "../logic/main.roc",
	pf: platform "../../../platform/main.roc",
}

import logic.Bytes
import logic.Digest
import logic.Results
import logic.Signature
import logic.Sums
import logic.Verdict
import Checks
import Signatures
import pf.App
import pf.Clipboard
import pf.Engine exposing [Elem, File, Signal]
import pf.Files
import pf.Grants
import pf.Ui
import pf.Worker
import pf.Workspace

# tag::signature-grant[]
## Workers digest the files, compare them and build the report. One runs the program of
## macOS that checks a signature, and the app can start no other. The app reads only the
## files and folders that a person drops or chooses. Without `Grants.files` it would stop
## as soon as it shows its file button. The results are in a database of its own.
grants = Grants.use([
	Grants.clipboard,
	Grants.files,
	Grants.sqlite,
	Grants.workers,
	Grants.cmd({ programs: ["/usr/sbin/spctl"] }),
])

# end::signature-grant[]

## The app registers all of its jobs below.
expect Grants.check(grants) == Ok({})

main : Engine.Program(_)
main = Engine.program_store({}, |boot| store.with_initial(cells.now, { ..beginning, page: boot.seed.to_u64_wrap() }).sending(senders()), |_| view()).with_workers([
	Checks.check.registration(),
	Checks.compare.registration(),
	Checks.look.registration(),
	Checks.report.registration(),
	Checks.find.registration(),
	Signatures.check.registration(),
])

## What the files are compared with. A fresh edit replaces the list, and a fresh list
## replaces a paste.
Input : [Typed(Str), Reading(Str), Loaded(Str), Broken(Str)]

## The current round, which Clear raises, and what its jobs compare with. A round begins
## with nothing to compare with, so that needs no job. `list` counts up
## each time that this changes.
Now : { page : U64, round : U64, list : U64, expected : [Unasked, Ask(Checks.Expected)] }

beginning : Now
beginning = { page: 0, round: 0, list: 0, expected: Unasked }

nothing_in_sight : Checks.Page
nothing_in_sight = { totals: Verdict.nothing, list: { question: { round: 0, only_problems: Bool.False }, version: 0, total: 0, start: 0, rows: [] } }

## The rows that the list wants of a round. `change` goes up when a job has changed the
## results.
Wanted : { round : U64, only_problems : Bool, window : Engine.Window, change : U64 }

## One job looks at a time. Its answer starts the next if something else is wanted by then,
## so results that change quickly never stop a look before it can answer.
Sight : { wanted : Wanted, asked : Wanted, answered : Wanted }

first_look : Wanted
first_look = { round: 0, only_problems: Bool.False, window: { start: 0, count: 16 }, change: 0 }

want : (Wanted -> Wanted) -> Engine.Write(_)
want = |change| cells.sight.update(|sight| go_on({ ..sight, wanted: change(sight.wanted) }))

go_on : Sight -> Sight
go_on = |sight| if (sight.asked == sight.answered) { ..sight, asked: sight.wanted } else sight

has_changed : Engine.Write(_)
has_changed = want(|wanted| { ..wanted, change: wanted.change + 1 })

# tag::four-at-once[]
## What is still to check. Four jobs run at once, so that a small file seldom waits behind a
## large one, and the other jobs find a place. The number tells a part from an equal one.
Checking : { waiting : List(Checks.Source), next : U64, jobs : List(Job) }

Job : [Free, Taken({ number : U64, source : Checks.Source })]

nothing_to_check : Checking
nothing_to_check = { waiting: [], next: 1, jobs: List.repeat(Free, 4) }

## Give the free places to what has waited longest.
start : Checking -> Checking
start = |{ waiting, next, jobs }| jobs.fold(
	{ waiting, next, jobs: [] },
	|held, job| match (job, held.waiting) {
		(Free, [source, .. as others]) => { waiting: others, next: held.next + 1, jobs: held.jobs.append(Taken({ number: held.next, source })) }
		_ => { ..held, jobs: held.jobs.append(job) }
	},
)

check_also : List(Checks.Source) -> Engine.Write(_)
check_also = |sources| cells.checking.update(|held| start({ ..held, waiting: held.waiting.concat(sources) }))

# end::four-at-once[]

## A digest to copy, and the name of its file.
Copy : { name : Str, digest : Str }

## A file of the folder that the person wants to see, by its path there.
Lookup : { path : Str, in_app : [Finder, QuickLook] }

## The choices of files that wait for an answer, and every answer so far.
Signed : { waiting : U64, found : List(Signatures.Signed) }

no_signatures : Signed
no_signatures = { waiting: 0, found: [] }

store = Engine.store(
	Checksum,
	{
		now: Engine.cell(beginning),
		page: Engine.cell(nothing_in_sight),
		sight: Engine.cell({ wanted: first_look, asked: first_look, answered: first_look }),
		input: Engine.cell(Typed("")),
		judged: Engine.cell(0.U64),
		checking: Engine.cell(nothing_to_check),
		read: Engine.cell(Bytes.nothing),
		folder: Engine.cell(NoFolder),
		refused: Engine.cell(0.U64),
		picking: Engine.outbox_cell({}),
		choosing: Engine.outbox_cell({}),
		panel_open: Engine.cell(Bool.False),
		reporting: Engine.outbox_cell({}),
		signing: Engine.outbox_cell({}),
		signatures: Engine.cell(no_signatures),
		saving: Engine.outbox_cell({}),
		finding: Engine.outbox_cell({}),
		showing: Engine.outbox_cell({}),
		previewing: Engine.cell(NotPreviewing),
		copying: Engine.outbox_cell({}),
		focus: Engine.outbox_cell({}),
		message: Engine.cell(""),
	}.Engine.Cells,
)

# TODO(open-top-level)
## Handlers and views share these cells.
## Give every cell its type here. An empty list, outbox or tag leaves the
## type open, and Roc then builds the whole store again at each reference
## to `cells` instead of once at compile time.
cells : {
	now : Engine.Cell(_, Now),

	## The totals and the rows near those in sight, from one answer.
	page : Engine.Cell(_, Checks.Page),

	sight : Engine.Cell(_, Sight),
	input : Engine.Cell(_, Input),

	## The last `list` of `now` that every row was judged by. If its job fails, the rows
	## stay a mixture, and this number stays behind.
	judged : Engine.Cell(_, U64),

	checking : Engine.Cell(_, Checking),
	read : Engine.Cell(_, Bytes.So),
	folder : Engine.Cell(_, [NoFolder, In(Files.Folder)]),
	refused : Engine.Cell(_, U64),
	picking : Engine.OutboxCell(_, {}),
	choosing : Engine.OutboxCell(_, {}),
	panel_open : Engine.Cell(_, Bool),
	reporting : Engine.OutboxCell(_, {}),
	signing : Engine.OutboxCell(_, List(File)),
	signatures : Engine.Cell(_, Signed),
	saving : Engine.OutboxCell(_, File),
	finding : Engine.OutboxCell(_, Lookup),
	showing : Engine.OutboxCell(_, File),

	## The file in Quick Look. The panel is open for as long as this holds one.
	previewing : Engine.Cell(_, [NotPreviewing, Previewing(File)]),

	copying : Engine.OutboxCell(_, Copy),
	focus : Engine.OutboxCell(_, Engine.Command),
	message : Engine.Cell(_, Str),
}
cells = store.cells()

run_of : Now -> Results.Run
run_of = |{ page, round, .. }| { page, round }

## The native text field stays mounted while values and outcomes change.
view : () -> Elem(Engine.StoreRoot(_))
view = || {
	input = cells.input.signal()
	totals = cells.page.signal().map(|{ totals: held, .. }| held)
	now = cells.now.signal()
	is_checking = is_checking_now()
	is_judged = now.map2(cells.judged.signal(), |{ list, expected, .. }, judged| expected == Unasked or list == judged)
	only_problems = cells.sight.signal().map(|{ wanted, .. }| wanted.only_problems)
	status = { totals, input, is_checking, is_judged }.Signal
	compared_with = { now, input }.Signal
	Ui.form(
		{
			on_submit: Engine.handle_by(status, |given, _| request_report(given)),
			spacing: 12,
			align: Fill,
			padding: All(16),
			width: AtLeast(660),
		},
		[
			# tag::open-command[]
			Ui.menu_bar(
				{
					file: [
						Ui.menu_action({
							title: "Open…",
							on_run: Engine.handle(|_| pick(cells.picking.post({}))),
							key: Key(Ui.command_key("o")),
							# A second press asks for no second panel.
							enabled: cells.panel_open.signal().map(|is_open| !is_open),
						}),
						Ui.menu_action({
							title: "Open Folder…",
							on_run: Engine.handle(|_| pick(cells.choosing.post({}))),
							key: Key(Ui.command_key("o").with_shift()),
							enabled: cells.panel_open.signal().map(|is_open| !is_open),
						}),
					],
				},
				[],
			),
			# end::open-command[]
			# tag::receive-files[]
			Ui.hstack(
				{ align: Center, spacing: 10 },
				[
					Ui.image("checkmark.seal.fill", { style: Title1, color: Accent }),
					Ui.text("Checksum", { style: Title1, weight: Semibold }),
					Ui.spacer(),
					Ui.file_button("Check Signature…", { on_files: Engine.handle(ask_signatures), selection: MultipleFiles, icon: Symbol("signature") }),
					Ui.button("Choose Folder…", { on_press: Engine.handle(|_| pick(cells.choosing.post({}))), icon: Symbol("folder.badge.plus") }),
					# Any file can have a digest, so this one has no `filters`.
					Ui.file_button("Choose Files…", { on_files: Engine.handle_by(compared_with, receive), selection: MultipleFiles, icon: Symbol("doc.badge.plus") }),
				],
			),
			Ui.drop_zone(
				{ on_drop: Engine.handle_by(compared_with, receive), folders: Take, padding: All(14), width: Fill },
				Ui.vstack(
					{ align: Center, spacing: 4 },
					[
						Ui.text("Drop downloads, a folder or a SHA256SUMS file here", { style: Headline }),
						Ui.text("Or paste the publisher’s SHA-256 below to check a single download.", { style: Caption1, color: SecondaryLabel }),
					],
				),
			),
			# Command-V takes files that were copied in Finder, also while Expected has the
			# focus. A copied digest still goes into the field.
			Ui.paste_files({ on_files: Engine.handle_by(compared_with, receive), folders: Take }),
			# Files that a person opens with the app come here too, also those that start it.
			Engine.watch(
				Engine.const({}),
				|_| [App.events()],
				Engine.react_by(
					compared_with,
					|given, _, asked| match asked {
						Ok(FilesOpened(received)) => receive(given, received)
						_ => []
					},
				),
			),
			# end::receive-files[]
			Ui.hstack(
				{ align: Center, spacing: 12 },
				[
					Ui.text("Expected", { weight: Medium }),
					Ui.text_field(
						input.map(
							|value| match value {
								Typed(text) => text
								_ => ""
							},
						),
						{ label: "Expected SHA-256", placeholder: "Expected SHA-256", focus_name: Named("expected"), width: Fill, on_input: Engine.handle(|text| type_digest(text)) },
					),
				],
			),
			notice(input.map(note)),
			notice(cells.refused.signal().map(refusal)),
			notice(totals.map(|{ left_out, .. }| omission(left_out))),
			Ui.checkbox("Only problems", { checked: only_problems, on_change: Engine.handle(|is_on| [want(|wanted| { ..wanted, only_problems: is_on })]) }),
			Engine.when(
				cells.page.signal().map(|{ list, .. }| list.rows.is_empty()),
				|| Ui.box(
					{ width: Fill, height: Fill, fill: TextBackground, border: Line({ width: 1, color: Separator }) },
					# The scroll view gives way to a message below it, so the window keeps its size.
					Ui.scroll({ opening_height: 270, padding: All(14) }, Ui.text(status.map2(only_problems, no_rows), { color: SecondaryLabel })),
				),
				results,
			),
			Ui.hstack(
				{ align: Center, spacing: 10 },
				[
					Ui.text(totals.map2(is_checking, Verdict.summary), { weight: Semibold, design: MonospacedDigits }),
					how_far(is_checking),
					# VoiceOver reads this when it changes.
					Ui.status_text(
						cells.signatures.signal().map(|{ waiting, found }| if (waiting > 0) "Checking signatures…" else Signature.summary(found.map(|one| one.answer))),
						{},
					),
					Ui.spacer(),
					Ui.button("Clear", { on_press: Engine.handle(|_| clear) }),
					Ui.submit_button("Save Report…", { enabled: status.map(can_save), icon: Symbol("square.and.arrow.up") }),
				],
			),
			Signatures.answers(cells.signatures.signal().map(|held| held.found)),
			# VoiceOver reads this too when it changes.
			Ui.status_text(cells.message.signal(), { text: { width: Fill, style: Caption1, overflow: Wrap } }),
			Ui.shortcut(
				[Ui.command_key("l")],
				{ on_key: Engine.handle(|_| [cells.focus.post(SelectText("expected"))]) },
			),
			# A list can take long to read, so the job stops when another takes its place.
			Engine.watch_latest(
				now,
				|given| match given.expected {
					Unasked => []
					Ask(expected) => [Checks.compare.ask({ run: run_of(given), number: given.list, expected })]
				},
				Engine.react_by(input, compared),
			),
			# tag::look-for-rows[]
			Engine.watch(
				{ page: now.map(|{ page, .. }| page), asked: cells.sight.signal().map(|{ asked, .. }| asked) }.Signal,
				|{ page, asked: { round, only_problems: only, window, change } }| if (change == 0) [] else [Checks.look.ask({ run: { page, round }, question: { round, only_problems: only }, window })],
				Engine.react_by(
					now,
					|{ round, .. }, { asked, .. }, answer| [cells.sight.update(|sight| go_on({ ..sight, answered: asked }))].concat(
						match answer {
							Ok(page) => if (asked.round == round) [cells.page.set(page)] else []
							Err(_) => [cells.message.set("The results could not be read, so the rows may be old. Press Clear and try again.")]
						},
					),
				),
			),
			# end::look-for-rows[]
			# tag::quick-look[]
			# The request is open while the panel is, so the cell decides about the panel.
			# Another file takes the place of the first, and the panel stays.
			Engine.watch_latest(
				cells.previewing.signal(),
				|wanted| match wanted {
					Previewing(file) => [Files.quick_look(file)]
					NotPreviewing => []
				},
				Engine.react(
					|wanted, answer| [cells.previewing.set(NotPreviewing)].concat(
						match (answer, wanted) {
							(Err(_), Previewing(file)) => [cells.message.set("${file.name()} could not be shown in Quick Look.")]
							_ => []
						},
					),
				),
			),
			# end::quick-look[]
		].concat([0, 1, 2, 3].map(check_place)),
	)
}

# tag::digest-bar[]
## One bar for all that is being checked. A short check ends with its first report, so it
## has only the spinner.
how_far : Signal(Engine.StoreRoot(_), Bool) -> Elem(Engine.StoreRoot(_))
how_far = |is_checking| {
	sizes = cells.checking.signal().map(
		|{ waiting, jobs, .. }| {
			waiting: waiting.fold(Known(0), |sum, source| Bytes.plus(sum, size_of(source))),
			jobs: jobs.map(
				|job| match job {
					Taken({ source, .. }) => size_of(source)
					Free => Known(0)
				},
			),
		},
	)
	read = cells.read.signal().map2(sizes, Bytes.all)
	Engine.when(
		read.map(Bytes.is_under_way),
		|| Ui.hstack(
			{ align: Center, spacing: 8 },
			[
				Ui.progress_bar(read.map(Bytes.bar), { label: "Computing digests", width: Fixed(120) }),
				Ui.text(read.map(|now| Bytes.text(now, size)), { style: Caption1, color: SecondaryLabel, design: MonospacedDigits }),
			],
		),
		|| Ui.progress_spinner(is_checking.map(|is_on| if (is_on) Indeterminate else Idle), { label: "Computing digests", size: Small }),
	)
}

# end::digest-bar[]

size_of : Checks.Source -> Bytes.Size
size_of = |source| match source {
	Dropped(files) => Known(files.fold(0, |sum, file| sum + file.size()))
	Chosen(_) => Unknown
}

## A job runs, or the page has yet to see what the last one did.
is_checking_now : () -> Signal(Engine.StoreRoot(_), Bool)
is_checking_now = || cells.checking.signal().map2(cells.sight.signal(), |{ jobs, .. }, { wanted, answered, .. }| jobs.any(|job| job != Free) or wanted.change != answered.change)

# tag::check-place[]
## One of the four jobs. Clear empties its place, which stops it.
check_place : U64 -> Elem(Engine.StoreRoot(_))
check_place = |place| Engine.watch_latest(
	{ run: cells.now.signal().map(run_of), job: cells.checking.signal().map(|{ jobs, .. }| jobs.get(place) ?? Free) }.Signal,
	|{ run, job }| match job {
		Taken({ source, .. }) => [Checks.check.ask({ run, source })]
		Free => []
	},
	Engine.react_by({ input: cells.input.signal(), checking: cells.checking.signal() }.Signal, |given, asked, answer| checked(given, place, asked, answer))
		.with_progress({ every_ms: 100 }, Engine.react_progress(|_, { done, total, .. }| [cells.read.update(|read| Bytes.heard(read, place, { done, total })), has_changed])),
)

# end::check-place[]

## What sends each outbox, for as long as the app runs.
senders : () -> List(Engine.StoreSender(_))
senders = || [
	cells.focus.sent_by(Engine.on_post(|command| [Engine.command(command)], Engine.ignore({}))),
	# tag::pick-files[]
	# The store sends this, so the answer comes whatever the window shows by then.
	# After Cancel everything is as it was.
	cells.picking.sent_by(
		Engine.on_post(
			|_| [Files.pick_files({ selection: MultipleFiles })],
			Engine.react_by(
				{ now: cells.now.signal(), input: cells.input.signal() }.Signal,
				|given, _, answer| [cells.panel_open.set(Bool.False)].concat(
					match answer {
						Ok(PickedFiles(received)) => receive(given, received)
						Ok(Canceled) => []
						Err(_) => [cells.message.set("The panel could not open. Drop the files on the window instead.")]
					},
				),
			),
		),
	),
	# end::pick-files[]
	# tag::pick-folder[]
	cells.choosing.sent_by(
		Engine.on_post(
			|_| [Files.pick_folder()],
			Engine.react_by(
				{ now: cells.now.signal(), input: cells.input.signal() }.Signal,
				|given, _, answer| [cells.panel_open.set(Bool.False)].concat(
					match answer {
						Ok(PickedFolder(folder)) => take_folder(given, folder, { list: NoList, more: [], refused: 0 })
						Ok(Canceled) => []
						Err(_) => [cells.message.set("The folder could not be opened. Choose it again.")]
					},
				),
			),
		),
	),
	# end::pick-folder[]
	# Each choice of files has a job, and its answers come when it ends. Clear
	# changes `round`, which stops every job and the program that it runs.
	# tag::stop-signatures[]
	cells.signing.sent_by(
		Engine.on_post(
			|files| [Signatures.check.ask(files)],
			Engine.react(
				|_, answer| match answer {
					Ok(found) => [cells.signatures.update(|held| { waiting: held.waiting - 1, found: held.found.concat(found) })]
					Err(_) => [
						cells.signatures.update(|held| { ..held, waiting: held.waiting - 1 }),
						cells.message.set("Could not check the signatures. Choose fewer files at once."),
					]
				},
			),
		).restarted_by(cells.now.signal().map(|{ round, .. }| round)),
	),
	# end::stop-signatures[]
	cells.reporting.sent_by(
		Engine.on_post_by(
			cells.now.signal(),
			|now, _| [Checks.report.ask(run_of(now))],
			Engine.react(
				|_, result| match result {
					Ok(file) => [cells.saving.post(file), cells.message.set("")]
					Err(_) => [cells.message.set("Could not prepare the report. Free some space on the disk and try again.")]
				},
			),
		).restarted_by(cells.now.signal().map(|{ round, .. }| round)),
	),
	# tag::save-report[]
	cells.saving.sent_by(
		Engine.on_post(
			|file| [Files.save_file(file, { suggested_name: file.name() })],
			Engine.react(|_, answer| report_saved(answer)),
		),
	),
	# end::save-report[]
	# tag::show-in-finder[]
	# The page has no file for a row of a folder, so a job opens it once more.
	cells.finding.sent_by(
		Engine.on_post_by(
			cells.folder.signal(),
			|held, { path, .. }| match held {
				In(folder) => [Checks.find.ask({ folder, path })]
				NoFolder => []
			},
			Engine.react(
				|{ path, in_app }, answer| match (answer, in_app) {
					(Ok(file), Finder) => [cells.showing.post(file)]
					(Ok(file), QuickLook) => [cells.previewing.set(Previewing(file))]
					(Err(_), _) => [cells.message.set("${path} is no longer there, or can’t be opened.")]
				},
			),
		).restarted_by(cells.now.signal().map(|{ round, .. }| round)),
	),
	cells.showing.sent_by(
		Engine.on_post(
			|file| [Workspace.show_in_finder([file])],
			Engine.react(|file, answer| if (answer.is_ok()) [] else [cells.message.set("${file.name()} could not be shown in Finder.")]),
		),
	),
	# end::show-in-finder[]
	# tag::copy-digest[]
	cells.copying.sent_by(
		Engine.on_post(
			|{ digest, .. }| [Clipboard.copy_text(digest)],
			Engine.react(
				|{ name, .. }, answer| match answer {
					Ok({}) => [cells.message.set("Copied the SHA-256 of ${name}.")]
					Err(_) => [cells.message.set("The SHA-256 of ${name} could not be copied. Try again.")]
				},
			),
		),
	),
	# end::copy-digest[]
]

## Say whether the report was saved, and what to do if it was not. The user
## who cancels knows that, so the app stays quiet.
# tag::report-saved[]
report_saved : Try(Files.SaveResult, Files.SaveError) -> List(Engine.Write(_))
report_saved = |answer| match answer {
	Ok(Saved(file)) => [cells.message.set("Saved ${file.name()}.")]
	Ok(Canceled) => []
	Err(DiskFull) => [cells.message.set("The disk is full, so the report was not saved. Free some space and try again.")]
	Err(AccessDenied) => [cells.message.set("Checksum may not write there, so the report was not saved. Choose another folder.")]
	Err(_) => [cells.message.set("The report could not be written there. Try again or choose another folder.")]
}

# end::report-saved[]

## Expose messages as readable text, without relying on a colour.
notice : Signal(ctx, Str) -> Elem(ctx)
notice = |value| Engine.when(value.map(Str.is_empty), || Ui.empty(), || Ui.text(value, { width: Fill, style: Caption1, overflow: Wrap }))

## The jobs have the rows, and the page only those near the ones in sight. So a folder of
## thousands mounts no more views than a drop of ten.
results : () -> Elem(Engine.StoreRoot(_))
results = || Ui.paged_list(
	{
		label: "Results",
		filter: cells.page.signal().map(|{ list, .. }| if (list.question.only_problems) "problems" else ""),
		opening_height: 270,
		width: Fill,
		height: Fill,
	},
	{
		page: cells.page.signal().map2(is_checking_now(), |{ list, .. }, is_checking| { ..list, rows: list.rows.map(|row| Verdict.seen(row, is_checking)) }),
		key: |row| "${if (row.verdict == Missing or row.verdict == Unseen) "lacking " else ""}${row.id.to_str()}",
		on_window: Engine.handle(|window| [want(|wanted| { ..wanted, window })]),
	},
	|row| Ui.table_row({}, [result_card(row.item())]),
)

## Why the list has no rows.
no_rows : Status, Bool -> Str
no_rows = |{ totals, is_checking, is_judged, .. }, only_problems| {
	is_empty = Verdict.files(totals) + totals.missing + totals.unseen == 0
	if is_empty {
		if (is_checking) "Reading the files…" else "No files to show. Choose files or a folder to see their SHA-256 digests."
	} else if (only_problems and is_judged and !is_checking and totals.reading == 0) "No problems." else "No problems so far."
}

## Name and size identify the file. A symbol accompanies each verdict.
## The two lines of a mismatch mark the exact differing hex digits.
result_card : Signal(ctx, Verdict.Row) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
result_card = |item| Ui.vstack(
	{ align: Fill, spacing: 5, width: Fill },
	[
		Ui.hstack(
			{ align: Center, spacing: 8 },
			[
				Ui.image("doc", { color: SecondaryLabel }),
				Ui.text(item.map(|i| i.name), { style: Headline, overflow: TruncateMiddle, width: Fill }),
				Ui.text(item.map(|i| if (i.verdict == Missing or i.verdict == Unseen) "" else size(i.size)), { style: Caption1, color: SecondaryLabel }),
				Ui.text(item.map(|i| Verdict.symbol(i.verdict)), { weight: Bold }),
				Ui.text(item.map(|i| Verdict.label(i.verdict)), { weight: Medium }),
			],
		),
		Ui.hstack(
			{ align: Center, spacing: 8 },
			[
				Ui.text(item.map(Verdict.digest_lines), { design: Monospaced, style: Caption1, width: Fill, overflow: Wrap }),
				icon_button(
					"Copy this digest",
					"doc.on.doc",
					item.map(|i| "Copy SHA-256 of ${i.name}"),
					item.map(|i| !i.digest.is_empty()),
					Engine.handle_by(item, |i, _| [cells.copying.post({ name: i.name, digest: i.digest })]),
				),
				Engine.when(
					item.map(
						|i| match i.verdict {
							# A link, or a file that can't be opened.
							Failed(_) => Bool.False
							_ => i.is_in_folder
						},
					),
					|| row_menu(item),
					Ui.empty,
				),
			],
		),
		Ui.divider(),
	],
)

## What else a person can do with a file of the folder.
row_menu : Signal(ctx, Verdict.Row) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
row_menu = |item| {
	open = |in_app| Engine.handle_by(item, |i, _| [cells.finding.post({ path: i.name, in_app })])
	Ui.menu_button(
		item.map(|i| "Actions for ${i.name}"),
		{
			items: [
				Ui.menu_action({ title: "Quick Look", on_run: open(QuickLook) }),
				Ui.menu_action({ title: "Show in Finder", on_run: open(Finder) }),
			],
			icon: Symbol("ellipsis.circle"),
			title_display: Hidden,
			bezel: Borderless,
			size: Small,
		},
	)
}

## A small button in a row. VoiceOver reads its title, which names the file.
icon_button : Str, Str, Signal(ctx, Str), Signal(ctx, Bool), Engine.HandlerOf(ctx, Engine.Click) -> Elem(ctx)
icon_button = |help, symbol, title, enabled, on_press| Ui.tooltip(
	Engine.const(help),
	Ui.button(title, { enabled, on_press, icon: Symbol(symbol), title_display: Hidden, bezel: Borderless, size: Small }),
)

## Use the same decimal scale as Finder.
size : U64 -> Str
size = |bytes| {
	if bytes < 1_000 {
		return if (bytes == 1) "1 byte" else "${bytes.to_str()} bytes"
	}
	# A size that rounds up to 1000.0 KB is 1.0 MB.
	(unit, suffix) = if (bytes < 999_950) (1_000, "KB") else if (bytes < 999_950_000) (1_000_000, "MB") else (1_000_000_000, "GB")
	tenths = (bytes + unit // 20) // (unit // 10)
	"${(tenths // 10).to_str()}.${(tenths % 10).to_str()} ${suffix}"
}

## Only one panel opens at a time.
pick : Engine.Write(_) -> List(Engine.Write(_))
pick = |panel| [cells.panel_open.set(Bool.True), panel]

## What the page compares with at the time.
Given : { now : Now, input : Input }

## The lists among the files are for comparing, and the others for checking. A job can
## take 64 files. A folder in a drop is checked as one that was chosen, with the files
## and the list that came beside it.
receive : Given, Engine.Received -> List(Engine.Write(_))
receive = |given, { files, folders, refused }| {
	lists = files.keep_if(|file| Sums.is_list(file.name()))
	var $rest = files.drop_if(|file| Sums.is_list(file.name()))
	var $parts = []
	while !$rest.is_empty() {
		$parts = $parts.append($rest.take_first(64))
		$rest = $rest.drop_first(64)
	}
	more = $parts.map(|part| Dropped(part))
	list = match lists {
		[] => NoList
		[file] => Compare(Reading(file.name()), Listed(file))
		_ => Compare(Broken("Choose one checksum list at a time."), Nothing)
	}
	match folders {
		[folder] => take_folder(given, folder, { list, more, refused })
		_ => {
			expected = match list {
				NoList => []
				Compare(input, digests) => compare_with(input, digests)
			}
			expected.concat([
				check_also(more),
				cells.refused.set(refused),
				cells.message.set(if (folders.is_empty()) "" else "Check one folder at a time."),
			])
		}
	}
}

## A folder begins a new round, as Clear does. What the person gave to compare with stays,
## and a list that was found in the folder before goes with it. `list` came with the folder
## and counts for more.
take_folder : Given, Files.Folder, { list : [NoList, Compare(Input, Checks.Expected)], more : List(Checks.Source), refused : U64 } -> List(Engine.Write(_))
take_folder = |{ now, input }, folder, { list, more, refused }| {
	begin = |expected| new_round({ expected, folder: In(folder), refused })
	kept = match (list, now.expected, input) {
		(Compare(new, digests), _, _) => begin(Ask(digests)).append(cells.input.set(new))
		(_, Ask(Listed(_)), _) | (_, Ask(Pasted(_)), _) => begin(now.expected)
		(_, _, Typed(_)) => begin(Unasked)
		_ => begin(Unasked).append(cells.input.set(Typed("")))
	}
	kept.append(check_also([Chosen(folder)].concat(more)))
}

## Compare the files with something else. The job that does it judges every row again.
compare_with : Input, Checks.Expected -> List(Engine.Write(_))
compare_with = |input, expected| [
	cells.input.set(input),
	cells.now.update(|now| if (now.expected == Ask(expected) or (now.expected == Unasked and expected == Nothing)) now else { ..now, list: now.list + 1, expected: Ask(expected) }),
]

type_digest : Str -> List(Engine.Write(_))
type_digest = |text| compare_with(
	Typed(text),
	match Digest.from_str(text) {
		Ok(digest) => Pasted(digest.to_str())
		Err(_) => Nothing
	},
).append(cells.message.set(""))

clear : List(Engine.Write(_))
clear = new_round({ expected: Ask(Nothing), folder: NoFolder, refused: 0 }).append(cells.input.set(Typed("")))

## The jobs of the round before stop, and what they still write is not in this one.
new_round : { expected : [Unasked, Ask(Checks.Expected)], folder : [NoFolder, In(Files.Folder)], refused : U64 } -> List(Engine.Write(_))
new_round = |{ expected, folder, refused }| [
	cells.now.update(|now| { ..now, round: now.round + 1, list: now.list + 1, expected }),
	cells.page.set(nothing_in_sight),
	want(|wanted| { ..first_look, round: wanted.round + 1, only_problems: wanted.only_problems, change: wanted.change + 1 }),
	cells.checking.update(|{ next, .. }| { ..nothing_to_check, next }),
	cells.read.set(Bytes.nothing),
	cells.folder.set(folder),
	cells.previewing.set(NotPreviewing),
	cells.refused.set(refused),
	cells.message.set(""),
	cells.signatures.set(no_signatures),
]

refusal : U64 -> Str
refusal = |count| match count {
	0 => ""
	1 => "One item did not arrive or could not be opened. Add at most 4,096 files at once. Drop a folder here, or use Choose Folder."
	_ => "${count.to_str()} items did not arrive or could not be opened. Add at most 4,096 files at once. Drop a folder here, or use Choose Folder."
}

omission : U64 -> Str
omission = |count| match count {
	0 => ""
	1 => "One item in the folder can’t be read, so it is not listed here."
	_ => "${count.to_str()} items in the folder can’t be read, so they are not listed here."
}

## A job has ended. Files that it left say so, because no job is there to check them.
## The next bar begins when nothing is left to check.
checked : { input : Input, checking : Checking }, U64, { run : Results.Run, job : Job }, Try(List(Str), Worker.Error(Checks.Failure)) -> List(Engine.Write(_))
checked = |{ input, checking }, place, { job, .. }, answer| [
	cells.checking.update(|held| start({ ..held, jobs: held.jobs.map(|other| if (other == job) Free else other) })),
	has_changed,
	match job {
		Taken({ source, .. }) if !checking.waiting.is_empty() or checking.jobs.any(|other| other != Free and other != job) => cells.read.update(|read| Bytes.leave(read, place, size_of(source)))
		_ => cells.read.set(Bytes.nothing)
	},
].concat(
	match (job, answer) {
		(Taken({ source: Chosen(folder), .. }), Ok(lists)) => take_lists(input, folder, lists)
		(Taken({ source, .. }), Err(problem)) => [cells.message.set(check_problem(source, problem))]
		_ => []
	},
)

## Compare a folder with the list at its top, unless the person gave something else to
## compare with, which counts for more, also a list that is of no use.
take_lists : Input, Files.Folder, List(Str) -> List(Engine.Write(_))
take_lists = |input, folder, lists| match input {
	Typed("") => match lists {
		[] => compare_with(Broken("${folder.name()} has no checksum list at its top. Drop the list, or paste a digest."), Nothing)
		[name] => compare_with(Reading(name), InFolder(folder, name))
		_ => compare_with(Broken("This folder has ${lists.len().to_str()} checksum lists. Drop the one to compare with."), Nothing)
	}
	_ => []
}

check_problem : Checks.Source, Worker.Error(Checks.Failure) -> Str
check_problem = |source, problem| match (problem, source) {
	(Failed(NotKept(text)), _) => text
	(Failed(NotListed(NotPermitted)), Chosen(folder)) => "macOS doesn’t let Checksum read ${folder.name()}. Allow it under Files & Folders in System Settings, and choose the folder again."
	(Failed(NotListed(NotListable)), Chosen(folder)) => "The disk with ${folder.name()} can’t list its files here, so copy the folder to this Mac and choose the copy."
	(Failed(NotListed(_)), Chosen(folder)) => "${folder.name()} could not be read to its end, so this is not all of it. Press Clear and choose it again."
	_ => "The files could not be checked. Press Clear and try again."
}

## The list was read, or the digest taken, and every row judged again.
compared : Input, Now, Try(Checks.ListProblem, Worker.Error(Checks.Failure)) -> List(Engine.Write(_))
compared = |input, { list, .. }, answer| match answer {
	Ok(problem) => [cells.judged.set(list), has_changed].concat(
		match (input, problem) {
			(Reading(name), Fine) => [cells.input.set(Loaded(name))]
			(Reading(name), _) => [cells.input.set(Broken(list_problem(name, problem)))]
			_ => []
		},
	)
	Err(Failed(NotKept(text))) => [cells.input.set(Broken(text)), has_changed]
	Err(_) => [cells.input.set(Broken("The files could not be compared. Press Clear and try again.")), has_changed]
}

list_problem : Str, Checks.ListProblem -> Str
list_problem = |name, problem| match problem {
	Invalid(InvalidUtf8) => "The checksum list is not UTF-8, so choose a text file."
	Invalid(EmptyList) => "The checksum list is empty, so choose a list containing SHA-256 digests."
	Invalid(MalformedLine({ line, reason })) => "Check line ${line.to_str()} of ${name} (${reason})."
	Unreadable | Fine => "The checksum list could not be read, so choose it again."
}

## What the window says about what it compares with.
note : Input -> Str
note = |input| match input {
	Typed(text) => match Digest.from_str(text) {
		_ if text.is_empty() => ""
		Ok(_) => ""
		Err(WrongLength({ actual, .. })) => "A SHA-256 digest needs 64 hex digits and this has ${actual.to_str()}."
		Err(InvalidHex({ char, .. })) => "Replace ‘${char}’ with a hex digit (0–9 or a–f)."
	}
	Reading(name) => "Reading ${name}…"
	Loaded(name) => "Comparing file names with ${name}."
	Broken(text) => text
}

Status : { totals : Verdict.Totals, input : Input, is_checking : Bool, is_judged : Bool }

## Return and the Save button share this guard. A check that isn't finished has no report.
can_save : Status -> Bool
can_save = |{ totals, input, is_checking, is_judged }| {
	is_reading = match input {
		Reading(_) => Bool.True
		_ => Bool.False
	}
	Verdict.files(totals) > 0 and totals.reading == 0 and totals.waiting == 0 and is_judged and !is_checking and !is_reading
}

request_report : Status -> List(Engine.Write(_))
request_report = |status| if (can_save(status)) [
	cells.reporting.post({}),
	cells.message.set("Preparing Checksums.csv…"),
] else []

## A signature needs no digest to compare with, so these files get no row.
ask_signatures : Engine.Received -> List(Engine.Write(_))
ask_signatures = |{ files, refused, .. }| [
	cells.refused.set(refused),
	cells.message.set(""),
].concat(if (files.is_empty()) [] else [cells.signing.post(files), cells.signatures.update(|held| { ..held, waiting: held.waiting + 1 })])

## Finder sizes and a useful refusal message.
expect [1, 999, 1000, 999_949, 999_950, 1_567_890, 4_294_967_296].map(size) == ["1 byte", "999 bytes", "1.0 KB", "999.9 KB", "1.0 MB", "1.6 MB", "4.3 GB"]
expect refusal(0).is_empty() and refusal(2).contains("2 items") and refusal(2).contains("4,096 files")
