## Check a download against the digest its publisher supplies. A File is
## a handle to a selection, not a path. Engine.sha256 asks the host to stream
## the contents of a whole drop and returns only the digests. A worker job reads
## the publisher's list. To add another algorithm, start at digested and Digest.
## logic/main.roc pins roc-parser 8.0.0 for the tested CSV encoding.
app [grants, main] {
	logic: "../logic/main.roc",
	pf: platform "../../../platform/main.roc",
}

import logic.Digest
import logic.Sums
import logic.Verdict
import pf.Engine exposing [Elem, File, Signal, State, Table]
import pf.Files
import pf.Grants
import pf.Ui
import pf.Worker

## One worker reads the publisher's list, and one builds the file handed to
## the Save panel. Selecting files and hashing them need no worker.
grants = Grants.use([Grants.workers])

## The app registers both of its jobs below.
expect Grants.check(grants) == Ok({})

main : Engine.Program(_)
main = Engine.program_store({}, |_| store, |_| view()).with_workers([look_up.registration(), report.registration()])

## A fresh ID distinguishes two files with the same name. Completed rows
## retain only the name, size and outcome, so Clear can discard them all.
Entries : Table(U64, Verdict.Row)

## Downloads that arrived one after another. The first has the ID `first`, and
## each one after it has the next.
Drop : { first : U64, files : List(File) }

no_drop : Drop
no_drop = { first: 0, files: [] }

## A fresh edit replaces the list, and a fresh list replaces a paste. The
## page keeps the list's file, and what it says about the files on the page.
Input : [Typed(Str), Reading(File), Loaded({ file : File, index : Verdict.Index }), Broken(Str)]

## Ask a worker for the digests that a list has for these names.
Lookup : { file : File, names : List(Str) }

## What the worker looks for now. A new list or none stops its job.
Looking : [Nothing, Names(Lookup)]

Comparison : { source : Verdict.Expected, note : Str }

store = Engine.store(
	Checksum,
	{
		entries: Engine.selectable_table({ rows: Table.empty({}), selectable: |_, _| Bool.True }),
		next: Engine.cell(0.U64),
		first: Engine.cell(0.U64),
		tally: Engine.cell(Verdict.no_files),
		input: Engine.cell(Typed("")),
		refused: Engine.cell(0.U64),
		waiting: Engine.cell(no_drop),
		asking: Engine.cell([]),
		hashing: Engine.cell(Engine.outbox({})),
		looking: Engine.cell(Nothing),
		reporting: Engine.cell(Engine.outbox({})),
		saving: Engine.cell(Engine.outbox({})),
		focus: Engine.cell(Engine.outbox({})),
		message: Engine.cell(""),
	}.Engine.Cells,
)

# TODO(open-top-level)
## Handlers and views share these cells.
## Give every cell its type here. An empty list, outbox or tag leaves the
## type open, and Roc then builds the whole store again at each reference
## to `cells` instead of once at compile time.
cells : {
	entries : Engine.SelectableTable(_, U64, Verdict.Row),
	next : Engine.Cell(_, U64),
	first : Engine.Cell(_, U64),
	tally : Engine.Cell(_, Verdict.Counts),
	input : Engine.Cell(_, Input),
	refused : Engine.Cell(_, U64),
	waiting : Engine.Cell(_, Drop),
	asking : Engine.Cell(_, List(File)),
	hashing : Engine.Cell(_, Engine.Outbox(U64)),
	looking : Engine.Cell(_, Looking),
	reporting : Engine.Cell(_, Engine.Outbox(List(U8))),
	saving : Engine.Cell(_, Engine.Outbox(File)),
	focus : Engine.Cell(_, Engine.Outbox(Engine.Command)),
	message : Engine.Cell(_, Str),
}
cells = store.cells()

## The native text field stays mounted while values and outcomes change.
view : () -> Elem(Engine.StoreRoot(_))
view = || {
	entries = cells.entries.rows.signal()
	input = cells.input.signal()
	check = input.map(comparison)
	source = check.map(|decision| decision.source)
	tally = cells.tally.signal()
	ready = tally.map2(source, can_save)
	board = { all: entries, source }.Signal
	selection = { next: cells.next.signal(), board, counts: tally, input }.Signal
	Ui.form(
		{
			on_submit: Engine.handle_by({ board, counts: tally }.Signal, |held, _| request_report(held)),
			spacing: 12,
			align: Fill,
			padding: All(16),
			width: AtLeast(660),
		},
		[
			# tag::receive-files[]
			Ui.hstack(
				{ align: Center, spacing: 10 },
				[
					Ui.image("checkmark.seal.fill", { style: Title1, color: Accent }),
					Ui.text("Checksum", { style: Title1, weight: Semibold }),
					Ui.spacer(),
					Ui.file_button("Choose Files…", { focus_name: Named("open"), on_files: Engine.handle_by(selection, receive), icon: Symbol("doc.badge.plus") }),
				],
			),
			Ui.drop_zone(
				{ on_drop: Engine.handle_by(selection, receive), padding: All(14), width: Fill },
				Ui.vstack(
					{ align: Center, spacing: 4 },
					[
						Ui.text("Drop downloads and a SHA256SUMS file here", { style: Headline }),
						Ui.text("Or paste the publisher’s SHA-256 below to check a single download.", { style: Caption1, color: SecondaryLabel }),
					],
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
						{ label: "Expected SHA-256", placeholder: "Expected SHA-256", focus_name: Named("expected"), width: Fill, on_input: Engine.handle_by(board, |held, text| compare_with(held, Typed(text)).append(cells.message.set(""))) },
					),
				],
			),
			notice(check.map(|result| result.note)),
			notice(cells.refused.signal().map(refusal)),
			Engine.when(
				entries.map(|all| all.len() == 0),
				|| Ui.box(
					{ width: Fill, height: Fill, fill: TextBackground, border: Line({ width: 1, color: Separator }) },
					# The scroll view gives way to a message below it, so the window keeps its size.
					Ui.scroll({ opening_height: 295, padding: All(14) }, Ui.text("Choose a file to see its SHA-256 digest.", { color: SecondaryLabel })),
				),
				|| results(source),
			),
			Ui.hstack(
				{ align: Center, spacing: 10 },
				[
					Ui.text(tally.map(|counts| "${counts.matches.to_str()} of ${Verdict.files(counts).to_str()} match"), { weight: Semibold, design: MonospacedDigits }),
					Ui.progress_spinner(
						tally.map(|counts| if (counts.reading > 0) Indeterminate else Idle),
						{ label: "Computing digests", size: Small },
					),
					Ui.spacer(),
					Ui.button("Clear", { on_press: Engine.handle_by(cells.next.signal(), |next, _| clear(next)) }),
					Ui.submit_button("Save Report…", { enabled: ready, icon: Symbol("square.and.arrow.up") }),
				],
			),
			notice(cells.message.signal()),
			Ui.shortcut(
				[Ui.command_key("o"), Ui.command_key("l")],
				{
					on_key: Engine.handle(
						|key| {
							request = if (key.heard == Ui.command_key("o")) Focus("open") else SelectText("expected")
							[cells.focus.update(|box| box.post(request))]
						},
					),
				},
			),
			Engine.on_post(cells.focus.signal(), |command| [Engine.command(command)], Engine.ignore({})),
			# tag::file-hash[]
			# One request at a time, for every file that waits. The request holds
			# the files, so the page lets them go with the first answer. Clear
			# changes `first`, and the host then stops reading them.
			Engine.remount_on(
				cells.first.signal(),
				|| Engine.on_post_by(
					cells.hashing.signal(),
					cells.asking.signal(),
					|files, _| [Engine.sha256(files)],
					Engine.react_by({ board, counts: tally, waiting: cells.waiting.signal() }.Signal, digested),
				),
			),
			# end::file-hash[]
			# A list can take long to read, so the job stops when its answer is of no use.
			Engine.watch_latest(
				cells.looking.signal(),
				|looking| match looking {
					Nothing => []
					Names(lookup) => [look_up.ask(lookup)]
				},
				Engine.react_by({ board, input }.Signal, looked_up),
			),
			Engine.on_post(
				cells.reporting.signal(),
				|bytes| [report.ask(bytes)],
				Engine.react(
					|_, result| match result {
						Ok(file) => [
							cells.reporting.set(Engine.outbox({})),
							cells.saving.update(|box| box.post(file)),
							cells.message.set(""),
						]
						Err(_) => [cells.reporting.set(Engine.outbox({})), cells.message.set("Could not prepare the report, so try saving fewer files.")]
					},
				),
			),
			# tag::save-report[]
			Engine.on_post(
				cells.saving.signal(),
				|file| [Files.save_file(file, { suggested_name: file.name() })],
				# The outbox lets the report go once the panel has its answer.
				Engine.react(|_, answer| [cells.saving.set(Engine.outbox({}))].concat(report_saved(answer))),
			),
			# end::save-report[]
		],
	)
}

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

## The list draws only the files near those in sight, so a drop of
## thousands mounts no more views than a drop of ten. The table keeps which
## result the user has clicked, or moved to with the arrow keys.
results : Signal(ctx, Verdict.Expected) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
results = |source| Ui.table_list(
	{ label: "Results", opening_height: 295, width: Fill, height: Fill },
	SelectOne({ table: cells.entries }),
	{ query: Engine.const({}), plan: by_arrival, initial_rows: 16 },
	|_, entry| Ui.table_row({}, [result_card(entry.signal().map2(source.lift().lift_row(), |row, expected| { row, state: Verdict.evaluate(row, expected) }))]),
)

## Every file is shown. IDs count up, so they keep the order of arrival.
by_arrival : {} -> Engine.QueryPlan(U64, Verdict.Row, U64)
by_arrival = |_| { keep: |_, _| Bool.True, sort: |_, _| 0 }

## A row and its verdict, computed only while the row is drawn.
Shown : { row : Verdict.Row, state : Verdict.MatchState }

## The files, and what they are compared with now.
Board : { all : Entries, source : Verdict.Expected }

## Compare the files with something else. This is the one place that counts
## them all. A file that arrives or finishes changes the count by one, so a
## batch of thousands costs no more for each file than a batch of ten.
## Nothing is looked for in the list it replaces.
compare_with : Board, Input -> List(Engine.Write(_))
compare_with = |{ all, source }, input| {
	changed = comparison(input).source
	counted = if (changed == source) [] else [cells.tally.set(all.fold(Verdict.no_files, |counts, _, row| Verdict.count(counts, row, changed)))]
	[cells.input.set(input), cells.looking.set(Nothing)].concat(counted)
}

## Name and size identify the file. A symbol accompanies each verdict.
## The two lines of a mismatch mark the exact differing hex digits.
result_card : Signal(ctx, Shown) -> Elem(ctx)
result_card = |item| Ui.vstack(
	{ align: Fill, spacing: 5, width: Fill },
	[
		Ui.hstack(
			{ align: Center, spacing: 8 },
			[
				Ui.image("doc", { color: SecondaryLabel }),
				Ui.text(item.map(|i| i.row.name), { style: Headline, overflow: TruncateMiddle, width: Fill }),
				Ui.text(item.map(|i| size(i.row.size)), { style: Caption1, color: SecondaryLabel }),
				Ui.text(item.map(symbol), { weight: Bold }),
				Ui.text(item.map(|i| Verdict.label(i.row.outcome, i.state)), { weight: Medium }),
			],
		),
		Ui.text(item.map(digest_lines), { design: Monospaced, style: Caption1, width: Fill, overflow: Wrap }),
		Ui.divider(),
	],
)

symbol : Shown -> Str
symbol = |item| match item.state {
	Matches => "✓"
	Mismatch(_) => "≠"
	NotInList | Unclear => "?"
	Unreadable(_) => "!"
	WaitingForExpected => if (item.row.outcome == Pending) "…" else "—"
}

digest_lines : Shown -> Str
digest_lines = |item| match item.state {
	Mismatch({ actual, expected, diff_at }) => "Received  ${marked(actual, diff_at)}\nExpected  ${marked(expected, diff_at)}"
	_ => match item.row.outcome {
		Hashed(digest) => digest.to_str()
		Pending => "Computing SHA-256…"
		ExceedsLimit => "Choose a smaller file within the app’s size limit."
		ReadError(_) => "Choose the file again to retry."
	}
}

## The index is in ASCII hex digits, so slicing at it preserves UTF-8.
marked : Digest, U64 -> Str
marked = |digest, index| {
	bytes = digest.to_str().to_utf8()
	before = Str.from_utf8(bytes.take_first(index)) ?? ""
	here = Str.from_utf8(bytes.sublist({ start: index, len: 1 })) ?? ""
	after = Str.from_utf8(bytes.drop_first(index + 1)) ?? ""
	"${before}[${here}]${after}"
}

## Use the same decimal scale as Finder.
size : U64 -> Str
size = |bytes| {
	if bytes < 1_000 {
		return if (bytes == 1) "1 byte" else "${bytes.to_str()} bytes"
	}
	(unit, suffix) = if (bytes < 1_000_000) (1_000, "KB") else if (bytes < 1_000_000_000) (1_000_000, "MB") else (1_000_000_000, "GB")
	"${(bytes // unit).to_str()}.${((bytes % unit) // (unit // 10)).to_str()} ${suffix}"
}

## Match a list by the final component the picker supplies. A list is
## input for matching and is never counted as a download.
is_list : Str -> Bool
is_list = |name| {
	lower = name.with_ascii_lowercased()
	lower == "sha256sums" or lower.ends_with(".sha256") or lower.ends_with(".sha256sum")
}

## Assign each accepted download an identity before the requests start.
## Only one publisher list can set the current expectations at a time.
receive : { next : U64, board : Board, counts : Verdict.Counts, input : Input }, Engine.Received -> List(Engine.Write(_))
receive = |{ next, board, counts, input }, { files, refused }| {
	lists = files.keep_if(|file| is_list(file.name()))
	downloads = files.drop_if(|file| is_list(file.name()))
	# A new list is asked about every file, and the current one about names
	# that it has not been asked about.
	asked = match lists {
		[file] => ask_list(file, board.all.to_list().map(|entry| entry.row.name).concat(names_of(downloads)))
		[] => match input {
			Reading(file) => ask_more(file, names_of(downloads))
			Loaded({ file, index }) => ask_more(file, names_of(downloads).drop_if(|name| index.contains(name)))
			_ => []
		}
		_ => []
	}
	take_list(board, lists).concat(asked).concat(take_downloads(counts, { first: next, files: downloads })).concat([cells.refused.set(refused), cells.message.set("")])
}

names_of : List(File) -> List(Str)
names_of = |files| files.map(|file| file.name())

## A drop of a list alone leaves the files as they are. A drop that comes while
## the host reads an earlier one waits with those before it. A program may have
## only so many requests at once, and nothing that the user dropped is refused.
take_downloads : Verdict.Counts, Drop -> List(Engine.Write(_))
take_downloads = |counts, drop| if (drop.files.is_empty()) [] else [
	cells.tally.update(|held| { ..held, reading: held.reading + drop.files.len() }),
	cells.entries.rows.update(|held| added(held, drop)),
	cells.next.set(drop.first + drop.files.len()),
].concat(if (counts.reading == 0) ask_for(drop) else [cells.waiting.update(|before| joined(before, drop))])

## The post names the files by their first ID, because the request keeps it.
ask_for : Drop -> List(Engine.Write(_))
ask_for = |{ first, files }| [cells.asking.set(files), cells.hashing.update(|box| box.post(first))]

## IDs count up, so the files of two drops have IDs in one run.
joined : Drop, Drop -> Drop
joined = |before, drop| if (before.files.is_empty()) drop else { ..before, files: before.files.concat(drop.files) }

## A new list takes the place of the old one before it is read.
take_list : Board, List(File) -> List(Engine.Write(_))
take_list = |board, lists| match lists {
	[] => []
	[file] => compare_with(board, Reading(file))
	_ => compare_with(board, Broken("Choose one checksum list at a time."))
}

## Many files can share a name, and the worker needs it once. A job that is
## still at work starts again with the new names as well.
ask_list : File, List(Str) -> List(Engine.Write(_))
ask_list = |file, names| [
	cells.looking.update(
		|looking| {
			before = match looking {
				Names({ names: held, .. }) => held
				Nothing => []
			}
			Names({ file, names: Set.from_list(before.concat(names)).to_list() })
		},
	),
]

ask_more : File, List(Str) -> List(Engine.Write(_))
ask_more = |file, names| if (names.is_empty()) [] else ask_list(file, names)

## Add every file in one write. The list keeps the rows it has already drawn,
## and a new table in the cell would make it start again.
added : Entries, Drop -> Entries
added = |held, { first, files }| held.apply(files.map_with_index(|file, index| Put(first + index, { name: file.name(), size: file.size(), outcome: Pending })))

## Release the pending reads, and stop looking for names in the list. The next ID
## becomes the first one, and the digests asked for under the old one end with it.
clear : U64 -> List(Engine.Write(_))
clear = |next| [cells.entries.rows.set(Table.empty({})), cells.first.set(next), cells.tally.set(Verdict.no_files), cells.input.set(Typed("")), cells.refused.set(0), cells.message.set(""), cells.looking.set(Nothing), cells.waiting.set(no_drop), cells.asking.set([]), cells.hashing.set(Engine.outbox({})), cells.reporting.set(Engine.outbox({})), cells.saving.set(Engine.outbox({}))]

refusal : U64 -> Str
refusal = |count| match count {
	0 => ""
	1 => "Could not open one item. Add files, not folders, and at most 4,096 files at once."
	_ => "Could not open ${count.to_str()} items. Add files, not folders, and at most 4,096 files at once."
}

## What is known when an answer comes.
Checking : { board : Board, counts : Verdict.Counts, waiting : Drop }

## Take the results that are ready, in one write for the rows and one for the
## count. The host can finish the files in any order. The last answer asks for
## the files that arrived meanwhile.
digested : Checking, U64, Try(List(Engine.Digested), [Refused]) -> List(Engine.Write(_))
digested = |{ board: { all, source }, counts, waiting }, first, answer| {
	asked = counts.reading - waiting.files.len()
	ready = match answer {
		Ok(answered) => answered.map(|{ index, digest }| { id: first + index, outcome: outcome_of(digest) })
		Err(Refused) => (0.U64).until(asked).map(|index| { id: first + index, outcome: outcome_of(Err(Refused)) }).collect()
	}
	rows = with_outcomes(all, ready)
	[
		cells.entries.rows.update(|held| held.apply(rows.map(|{ id, row }| Put(id, row)))),
		cells.tally.set(rows.fold(counts, |sum, { row, .. }| Verdict.settled(sum, row, source))),
	].concat(
		if (ready.len() == asked and !waiting.files.is_empty()) ask_for(waiting).append(cells.waiting.set(no_drop)) else [cells.asking.set([])],
	)
}

## The host reads the file that was chosen, even when it has moved. It refuses
## one that changed, because the digest would describe neither version. Choosing
## the file again takes it as it is now.
outcome_of : Try(List(U8), Engine.FileError) -> Verdict.FileOutcome
outcome_of = |answer| match answer {
	Ok(bytes) => Digest.from_bytes(bytes).map_ok(|digest| Hashed(digest)) ?? ReadError("Could not be read")
	Err(TooLarge) => ExceedsLimit
	Err(Unreadable) => ReadError("Changed or unreadable")
	Err(_) => ReadError("Could not be read")
}

## The rows with their results, found by ID and never by filename or current
## screen position.
with_outcomes : Entries, List({ id : U64, outcome : Verdict.FileOutcome }) -> List({ id : U64, row : Verdict.Row })
with_outcomes = |entries, ready| ready.keep_oks(|{ id, outcome }| entries.get(id).map_ok(|row| { id, row: { ..row, outcome } }))

## What a list says about the names, by their positions. A list of records
## would be slower to send.
Found : { at : List(U64), digests : List(Digest), ambiguous : List(U64) }

ListError : [Unreadable, Invalid(Sums.Error)]

## Read the list in a job, 64 KiB at a time. It can be of any size, because
## the job keeps only the digests it was asked for.
# tag::file-sums[]
look_up : Worker.Task(Lookup, Found, ListError)
look_up = Worker.task({
	name: "checksum/look-up",
	run!: |{ file, names }| {
		var $search = Sums.Search.of(names)
		for! chunk in file.chunks() {
			bytes = chunk.map_err(|_| Unreadable)?
			$search = $search.read(bytes).map_err(|problem| Invalid(problem))?
		}
		{ digests, ambiguous } = $search.finish().map_err(|problem| Invalid(problem))?
		Ok({ at: digests.map(|(at, _)| at), digests: digests.map(|(_, digest)| digest), ambiguous })
	},
})

# end::file-sums[]

## The digests of the files on the page have come. A job for another list was
## stopped, so they are those of the current one.
looked_up : { board : Board, input : Input }, Looking, Try(Found, Worker.Error(ListError)) -> List(Engine.Write(_))
looked_up = |{ board, input }, looking, answer| match looking {
	Nothing => []
	Names({ file, names }) => {
		known = match input {
			Loaded({ index, .. }) => index
			_ => Dict.with_capacity(names.len())
		}
		read = match answer {
			Ok({ at, digests, ambiguous }) => Loaded({ file, index: Verdict.learn(known, names, { digests: List.map2(at, digests, |position, digest| (position, digest)), ambiguous }) })
			Err(problem) => Broken(list_problem(file.name(), problem))
		}
		compare_with(board, read)
	}
}

## Invalid data changes only the expectation. Previously computed digests
## remain usable with a corrected list or a new pasted value.
list_problem : Str, Worker.Error(ListError) -> Str
list_problem = |name, problem| match problem {
	Failed(Invalid(InvalidUtf8)) => "The checksum list is not UTF-8, so choose a text file."
	Failed(Invalid(EmptyList)) => "The checksum list is empty, so choose a list containing SHA-256 digests."
	Failed(Invalid(MalformedLine({ line, reason }))) => "Check line ${line.to_str()} of ${name} (${reason})."
	_ => "The checksum list could not be read, so choose it again."
}

## Resolve the active source once per edit, outside the row builder.
comparison : Input -> Comparison
comparison = |value| match value {
	Typed(text) => {
		if text.is_empty() {
			return { source: NoDigest, note: "" }
		}
		match Digest.from_str(text) {
			Ok(digest) => { source: Pasted(digest), note: "" }
			Err(WrongLength({ actual, .. })) => { source: NoDigest, note: "A SHA-256 digest needs 64 hex digits and this has ${actual.to_str()}." }
			Err(InvalidHex({ char, .. })) => { source: NoDigest, note: "Replace ‘${char}’ with a hex digit (0–9 or a–f)." }
		}
	}
	Reading(file) => { source: NoDigest, note: "Reading ${file.name()}…" }
	Loaded({ file, index }) => { source: Listed(index), note: "Comparing file names with ${file.name()}." }
	Broken(note) => { source: NoDigest, note }
}

## Return and the Save button share this guard, including while a worker
## looks for the names of new files in the list.
can_save : Verdict.Counts, Verdict.Expected -> Bool
can_save = |tally, source| source != NoDigest and Verdict.files(tally) > 0 and tally.reading == 0 and tally.waiting == 0

## Pass a snapshot to the worker. A subsequent edit cannot change it.
request_report : { board : Board, counts : Verdict.Counts } -> List(Engine.Write(_))
request_report = |{ board: { all, source }, counts }| {
	if !can_save(counts, source) {
		return []
	}
	rows = all.to_list().sort_with(|a, b| a.key.order_relative_to(b.key)).map(|entry| entry.row)
	match Verdict.format_report(rows, source) {
		Ok(bytes) => [cells.reporting.update(|box| box.post(bytes)), cells.message.set("Preparing Checksums.csv…")]
		Err(_) => [cells.message.set("Could not encode the report as CSV.")]
	}
}

## The worker turns encoded CSV into a File without opening a path.
report : Worker.Task(List(U8), File, [TooLarge])
report = Worker.task({
	name: "checksum/report",
	run!: build_report!,
	# The report is a line for each file. A job that needs more than this has a
	# mistake, and is lost before the Mac starts to swap.
	memory_limit: Mib(256),
})

build_report! : List(U8) => Try(File, [TooLarge])
build_report! = |bytes| {
	out = Files.build!({ name: "Checksums.csv", mime: Mime("text/csv") })
	out.append!(bytes)?
	Ok(out.finish!())
}

## Retrying the same large file cannot bring it under the host limit.
expect {
	row = { name: "Archive.zip", size: 268435457, outcome: ExceedsLimit }
	state = Verdict.evaluate(row, NoDigest)
	state == Unreadable("File too large") and digest_lines({ row, state }).contains("smaller file")
}

## Two different downloads may arrive with the very same filename.
expect {
	row = { name: "Archive.zip", size: 568, outcome: Pending }
	failed = ReadError("Could not be read")
	both = Table.from_list([{ key: 4.U64, row }, { key: 5, row }]) ?? Table.empty({})
	with_outcomes(both, [{ id: 5, outcome: failed }, { id: 6, outcome: failed }]) == [{ id: 5, row: { ..row, outcome: failed } }]
}

## A failed list cannot keep a previous expectation alive.
expect {
	comparison(Broken(list_problem("x.sha256", Failed(Invalid(InvalidUtf8))))).source == NoDigest and
		list_problem("x.sha256", Failed(Invalid(MalformedLine({ line: 2, reason: "expected 64 hex digits" })))).contains("line 2")
}

## Finder sizes, common list names and a useful refusal message.
expect [1, 999, 1000, 1_500_000, 4_294_967_296].map(size) == ["1 byte", "999 bytes", "1.0 KB", "1.5 MB", "4.2 GB"]
expect ["SHA256SUMS", "App.sha256", "App.SHA256SUM"].all(is_list) and !is_list("App.sha256.zip")
expect refusal(0).is_empty() and refusal(2).contains("2 items") and refusal(2).contains("4,096 files")

## The visual marker can point at the first or last digit.
expect {
	digest = Digest.from_str(Str.repeat("a", 64))?
	marked(digest, 0).starts_with("[a]") and marked(digest, 63).ends_with("[a]")
}
