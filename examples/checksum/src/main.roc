## Check a download against the digest its publisher supplies. A File is
## a handle to a selection, not a path. File.sha256 asks the host to stream
## its contents and returns only the digest. The page reads text only for
## a bounded sum list. To add another algorithm, start at hash and Digest.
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

## The report worker builds the file handed to the Save panel. Selecting
## files, hashing them and reading the publisher's list need no worker.
grants = Grants.use([Grants.workers])

## A report is the only job registered by the app.
expect Grants.check(grants) == Ok({})

## Check every file the page can hold at once, and one report. A request past
## `max_inflight` is refused.
main : Engine.Program(_)
main = Engine.program_store({ max_inflight: 4_097 }, |_| store, |_| view()).with_workers([report.registration()])

## A fresh ID distinguishes two files with the same name. Completed rows
## retain only the name, size and outcome, so Clear can discard them all.
Entries : Table(U64, Verdict.Row)

Job : { id : U64, file : File }

## A fresh edit replaces the list, and a fresh list replaces a paste.
Input : [Typed(Str), Reading(File), Loaded({ name : Str, index : Dict(Str, Digest) }), Broken(Str)]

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
		hashing: Engine.cell(Engine.outbox({})),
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
	hashing : Engine.Cell(_, Engine.Outbox(List(Job))),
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
	selection = { next: cells.next.signal(), board }.Signal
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
			Engine.on_post(cells.hashing.signal(), |jobs| jobs.map(hash), Engine.react_by({ first: cells.first.signal(), source }.Signal, |held, _, result| hash_done(held, result))),
			Engine.watch_latest(input, read_list, Engine.react_by(board, |held, _, result| compare_with(held, list_done(result)))),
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
compare_with : Board, Input -> List(Engine.Write(_))
compare_with = |{ all, source }, input| {
	changed = comparison(input).source
	counted = if (changed == source) [] else [cells.tally.set(all.fold(Verdict.no_files, |counts, _, row| Verdict.count(counts, row, changed)))]
	[cells.input.set(input)].concat(counted)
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
	NotInList => "?"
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
receive : { next : U64, board : Board }, Engine.Received -> List(Engine.Write(_))
receive = |{ next, board }, { files, refused }| {
	lists = files.keep_if(|file| is_list(file.name()))
	jobs = files.drop_if(|file| is_list(file.name())).map_with_index(|file, offset| { id: next + offset, file })
	take_list(board, lists).concat(take_downloads(next, jobs)).concat([cells.refused.set(refused), cells.message.set("")])
}

## A drop of a list alone leaves the files as they are.
take_downloads : U64, List(Job) -> List(Engine.Write(_))
take_downloads = |next, jobs| if (jobs.is_empty()) [] else [
	cells.tally.update(|counts| { ..counts, reading: counts.reading + jobs.len() }),
	cells.entries.rows.update(|held| added(held, jobs)),
	cells.next.set(next + jobs.len()),
	cells.hashing.update(|box| box.post(jobs)),
]

## A new list takes the place of the old one before it is read.
take_list : Board, List(File) -> List(Engine.Write(_))
take_list = |board, lists| match lists {
	[] => []
	[file] => compare_with(board, if (file.size() > limit) Broken(too_large) else Reading(file))
	_ => compare_with(board, Broken("Choose one checksum list at a time."))
}

## Insert each file, so that the list keeps the rows it has already drawn. A
## new table in the cell would make it start again.
added : Entries, List(Job) -> Entries
added = |held, jobs| jobs.fold(held, |all, { id, file }| all.insert(id, { name: file.name(), size: file.size(), outcome: Pending }))

## Release pending list reads. The next ID becomes the first one that counts,
## so a late digest of a file that was cleared changes nothing.
clear : U64 -> List(Engine.Write(_))
clear = |next| [cells.entries.rows.set(Table.empty({})), cells.first.set(next), cells.tally.set(Verdict.no_files), cells.input.set(Typed("")), cells.refused.set(0), cells.message.set(""), cells.hashing.set(Engine.outbox({})), cells.reporting.set(Engine.outbox({})), cells.saving.set(Engine.outbox({}))]

refusal : U64 -> Str
refusal = |count| match count {
	0 => ""
	1 => "Could not open one item. Add files, not folders, and at most 4,096 files at once."
	_ => "Could not open ${count.to_str()} items. Add files, not folders, and at most 4,096 files at once."
}

## Keep the ID and the name on both paths. The host can finish the files in
## any order.
# tag::file-hash[]
HashFailure : { id : U64, name : Str, problem : Engine.FileError }

hash : Job -> Engine.Ask({ id : U64, name : Str, bytes : List(U8) }, HashFailure)
hash = |{ id, file }| {
	name = file.name()
	file.sha256().map_ok(|bytes| { id, name, bytes }).map_err(|problem| { id, name, problem })
}

# end::file-hash[]

hash_done : { first : U64, source : Verdict.Expected }, Try({ id : U64, name : Str, bytes : List(U8) }, HashFailure) -> List(Engine.Write(_))
hash_done = |{ first, source }, answer| {
	failure = ReadError("Could not be read")
	(id, name, result) = match answer {
		Ok({ id: key, name: file, bytes }) => (key, file, Digest.from_bytes(bytes).map_ok(|digest| Hashed(digest)) ?? failure)
		Err({ id: key, name: file, problem: TooLarge }) => (key, file, ExceedsLimit)
		# The host reads the file that was chosen, even when it has moved. It
		# refuses one that changed, because the digest would describe neither
		# version. Choosing the file again takes it as it is now.
		Err({ id: key, name: file, problem: Unreadable }) => (key, file, ReadError("Changed or unreadable"))
		Err({ id: key, name: file, .. }) => (key, file, failure)
	}
	# on_post has already issued the entire batch. Release the state's
	# last copy of the handles even when no further files are dropped.
	released = [cells.hashing.set(Engine.outbox({}))]
	if id < first {
		return released
	}
	released.concat([
		cells.entries.rows.update(|rows| completed(rows, id, result)),
		cells.tally.update(|counts| Verdict.settled(counts, { name, size: 0, outcome: result }, source)),
	])
}

## Apply an answer by ID, never by filename or current screen position.
## An answer for a file that Clear removed changes nothing.
# TODO(generic-record-write)
completed : Entries, U64, Verdict.FileOutcome -> Entries
completed = |entries, id, outcome| entries.update(id, |row| { ..row, outcome })

## The host bounds the actual read too, even if a file changed since selection.
# tag::file-sums[]
limit : U64
limit = 268_435_456

read_list : Input -> List(Engine.Ask({ name : Str, text : Str }, Engine.FileError))
read_list = |input| match input {
	Reading(file) => {
		name = file.name()
		[file.read_utf8({ max_bytes: limit }).map_ok(|text| { name, text })]
	}
	_ => []
}

# end::file-sums[]

too_large = "The checksum list exceeds the file size limit, so choose a smaller one."

## Invalid data changes only the expectation. Previously computed digests
## remain usable with a corrected list or a new pasted value.
list_done : Try({ name : Str, text : Str }, Engine.FileError) -> Input
list_done = |answer| match answer {
	Err(TooLarge) => Broken(too_large)
	Err(InvalidUtf8) => Broken("The checksum list is not UTF-8, so choose a text file.")
	Err(_) => Broken("The checksum list could not be read, so choose it again.")
	Ok({ name, text }) => match Sums.parse(text.to_utf8()) {
		Err(InvalidUtf8) => Broken("The checksum list is not UTF-8, so choose a text file.")
		Err(EmptyList) => Broken("The checksum list is empty, so choose a list containing SHA-256 digests.")
		Err(MalformedLine({ line, reason })) => Broken("Check line ${line.to_str()} of ${name} (${reason}).")
		Ok(entries) => match Sums.checked_index(entries) {
			Err(ConflictingName(file)) => Broken("The list has different digests for ${file}, so choose a list with unique names.")
			Ok(index) => Loaded({ name, index })
		}
	}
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
	Loaded({ name, index }) => { source: Listed(index), note: "Comparing file names with ${name}." }
	Broken(note) => { source: NoDigest, note }
}

## Return and the Save button share this guard, including while a list loads.
can_save : Verdict.Counts, Verdict.Expected -> Bool
can_save = |tally, source| source != NoDigest and Verdict.files(tally) > 0 and tally.reading == 0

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
	one = Table.from_list([{ key: 5.U64, row }]) ?? Table.empty({})
	after = completed(both, 5, failed)
	after.get(4) == Ok(row) and after.get(5) == Ok({ ..row, outcome: failed }) and completed(one, 4, failed).to_list() == one.to_list()
}

## A failed list cannot keep a previous expectation alive.
expect {
	comparison(list_done(Err(TooLarge))).note == too_large and comparison(list_done(Err(InvalidUtf8))).source == NoDigest and
		comparison(list_done(Ok({ name: "x.sha256", text: "\nbad" }))).note.contains("line 2")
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
