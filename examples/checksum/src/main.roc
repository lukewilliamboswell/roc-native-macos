## Check a download against the digest its publisher supplies. A File is
## a handle to a selection, not a path. File.sha256 asks the host to stream
## its contents and returns only the digest. The page reads text only for
## a bounded sum list. To add another algorithm, start at hash and Digest.
## logic/main.roc pins roc-parser 6.0.0-rc.5 for the tested CSV encoding.
app [grants, main] {
	logic: "../logic/main.roc",
	pf: platform "../../../platform/main.roc",
}

import logic.Digest
import logic.Sums
import logic.Verdict
import pf.Engine exposing [Elem, File, Signal]
import pf.Files
import pf.Grants
import pf.Ui
import pf.Worker

## The report worker builds the file handed to the Save panel. Selecting
## files, hashing them and reading the publisher's list need no worker.
grants = Grants.use([Grants.workers])

## A report is the only job registered by the app.
expect Grants.check(grants) == Ok({})

## Allow a whole selection of up to 64 handles to be checked at once.
main : Engine.Program(_)
main = Engine.program_store({ max_inflight: 65 }, |_| store, |_| view()).with_workers([report.registration()])

## A fresh ID distinguishes two files with the same name. Completed rows
## retain only the name, size and outcome, so Clear can discard them all.
Entry : { id : U64, row : Verdict.Row }

Job : { id : U64, file : File }

## A fresh edit replaces the list, and a fresh list replaces a paste.
Input : [Typed(Str), Reading(File), Loaded({ name : Str, index : Dict(Str, Digest) }), Broken(Str)]

Comparison : { source : Verdict.Expected, note : Str }

store = Engine.store(
	Checksum,
	{
		entries: Engine.cell([]),
		next: Engine.cell(0.U64),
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
	entries : Engine.Cell(_, List(Entry)),
	next : Engine.Cell(_, U64),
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
	entries = cells.entries.signal()
	input = cells.input.signal()
	check = input.map(comparison)
	source = check.map(|decision| decision.source)
	rows = entries.map(|items| items.map(|item| item.row))
	snapshot = rows.map2(source, |all, current| { all, current })
	ready = snapshot.map(|value| can_save(value.all, value.current))
	next = cells.next.signal()
	results = entries.map2(source, shown_rows)
	summary = results.map(summary_text)
	Ui.form(
		{
			on_submit: Engine.handle_by(snapshot, |value, _| request_report(value.all, value.current)),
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
					Ui.file_button("Choose Files…", { focus_name: Named("open"), on_files: Engine.handle_by(next, receive), icon: Symbol("doc.badge.plus") }),
				],
			),
			Ui.drop_zone(
				{ on_drop: Engine.handle_by(next, receive), padding: All(14), width: Fill },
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
						{ label: "Expected SHA-256", placeholder: "Expected SHA-256", focus_name: Named("expected"), width: Fill, on_input: Engine.handle(|text| [cells.input.set(Typed(text)), cells.message.set("")]) },
					),
				],
			),
			notice(check.map(|result| result.note)),
			notice(cells.refused.signal().map(refusal)),
			Ui.box(
				{ width: Fill, height: Fill, radius: 10, fill: TextBackground, border: Line({ width: 1, color: Separator }) },
				Ui.scroll(
					{ opening_height: 295, padding: All(14), spacing: 10 },
					Engine.when(
						entries.map(List.is_empty),
						|| Ui.text("Choose a file to see its SHA-256 digest.", { color: SecondaryLabel }),
						|| Engine.each(results.map(|items| Engine.Rows.from_list(items, |item| item.id.to_str()) ?? crash "Download identifiers must be unique."), |row| result_card(row.item())),
					),
				),
			),
			Ui.hstack(
				{ align: Center, spacing: 10 },
				[
					Ui.text(summary, { weight: Semibold, design: MonospacedDigits }),
					Ui.progress_spinner(
						rows.map(|all| if (all.any(|row| row.outcome == Pending)) Indeterminate else Idle),
						{ label: "Computing digests", size: Small },
					),
					Ui.spacer(),
					Ui.button("Clear", { on_press: Engine.handle(|_| clear()) }),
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
			Engine.on_post(cells.hashing.signal(), |jobs| jobs.map(hash), Engine.react(|_, result| hash_done(result))),
			Engine.watch_latest(input, read_list, Engine.react(|_, result| [cells.input.set(list_done(result))])),
			Engine.on_post(
				cells.reporting.signal(),
				|bytes| [report.ask(bytes)],
				Engine.react(
					|_, result| match result {
						Ok(file) => [
							cells.reporting.set(Engine.outbox({})),
							cells.saving.update(|box| box.post(file)),
							cells.message.set("Prepared Checksums.csv."),
						]
						Err(_) => [cells.reporting.set(Engine.outbox({})), cells.message.set("Could not prepare the report, so try saving fewer files.")]
					},
				),
			),
			# tag::save-report[]
			Engine.on_post(
				cells.saving.signal(),
				|file| [Engine.command(File.save(file, {})), Engine.again({})],
				# Drop the outbox's reference once the command has been issued.
				Engine.react(|_, _| [cells.saving.set(Engine.outbox({}))]),
			),
			# end::save-report[]
		],
	)
}

## Expose messages as readable text, without relying on a colour.
notice : Signal(ctx, Str) -> Elem(ctx)
notice = |value| Engine.when(value.map(Str.is_empty), || Ui.empty(), || Ui.text(value, { width: Fill, style: Caption1, overflow: Wrap }))

## Keep one view per ID and compute a decision from the same index for each row.
Shown : { id : U64, row : Verdict.Row, state : Verdict.MatchState }

shown_rows : List(Entry), Verdict.Expected -> List(Shown)
shown_rows = |rows, source| rows.map(|entry| { id: entry.id, row: entry.row, state: Verdict.evaluate(entry.row, source) })

## A compact status is still meaningful with the colours turned off.
summary_text : List(Shown) -> Str
summary_text = |rows| {
	counts = Verdict.summary(rows.map(|item| item.state))
	"${counts.matches.to_str()} of ${rows.len().to_str()} match"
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
receive : U64, Engine.Received -> List(Engine.Write(_))
receive = |next, { files, refused }| {
	lists = files.keep_if(|file| is_list(file.name()))
	jobs = files.drop_if(|file| is_list(file.name())).map_with_index(|file, offset| { id: next + offset, file })
	entries = jobs.map(|job| { id: job.id, row: { name: job.file.name(), size: job.file.size(), outcome: Pending } })
	writes = [
		cells.entries.update(|old| old.concat(entries)),
		cells.next.set(next + jobs.len()),
		cells.hashing.update(|box| box.post(jobs)),
		cells.refused.set(refused),
		cells.message.set(""),
	]
	match lists {
		[] => writes
		[file] => writes.append(cells.input.set(if (file.size() > limit) Broken(too_large) else Reading(file)))
		_ => writes.append(cells.input.set(Broken("Choose one checksum list at a time.")))
	}
}

## Release pending list reads. A late hash can only update its original
## ID, so clearing never reuses that ID for a different download.
clear : () -> List(Engine.Write(_))
clear = || [cells.entries.set([]), cells.input.set(Typed("")), cells.refused.set(0), cells.message.set(""), cells.hashing.set(Engine.outbox({})), cells.reporting.set(Engine.outbox({})), cells.saving.set(Engine.outbox({}))]

refusal : U64 -> Str
refusal = |count| match count {
	0 => ""
	1 => "Could not open one file because at most 64 files can be held at once."
	_ => "Could not open ${count.to_str()} files because at most 64 files can be held at once."
}

## Keep the ID on both paths. The host can finish the files in any order.
# tag::file-hash[]
HashFailure : { id : U64, problem : Engine.FileError }

hash : Job -> Engine.Ask({ id : U64, bytes : List(U8) }, HashFailure)
hash = |{ id, file }| file.sha256().map_ok(|bytes| { id, bytes }).map_err(|problem| { id, problem })

# end::file-hash[]

hash_done : Try({ id : U64, bytes : List(U8) }, HashFailure) -> List(Engine.Write(_))
hash_done = |answer| {
	failure = ReadError("Could not be read")
	(id, result) = match answer {
		Ok({ id: key, bytes }) => (key, Digest.from_bytes(bytes).map_ok(|digest| Hashed(digest)) ?? failure)
		Err({ id: key, problem: TooLarge }) => (key, ExceedsLimit)
		Err({ id: key, .. }) => (key, failure)
	}
	[
		cells.entries.update(|rows| completed(rows, id, result)),
		# on_post has already issued the entire batch. Release the state's
		# last copy of the handles even when no further files are dropped.
		cells.hashing.set(Engine.outbox({})),
	]
}

## Apply an answer by ID, never by filename or current screen position.
completed : List(Entry), U64, Verdict.FileOutcome -> List(Entry)
completed = |rows, id, result|
	rows.map(|entry| if (entry.id == id) { ..entry, row: { ..entry.row, outcome: result } } else entry)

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
can_save : List(Verdict.Row), Verdict.Expected -> Bool
can_save = |rows, source| source != NoDigest and !rows.is_empty() and rows.all(|row| row.outcome != Pending)

## Pass a snapshot to the worker. A subsequent edit cannot change it.
request_report : List(Verdict.Row), Verdict.Expected -> List(Engine.Write(_))
request_report = |rows, source| {
	if !can_save(rows, source) {
		return []
	}
	match Verdict.format_report(rows, source) {
		Ok(bytes) => [cells.reporting.update(|box| box.post(bytes)), cells.message.set("Preparing Checksums.csv…")]
		Err(_) => [cells.message.set("Could not encode the report as CSV.")]
	}
}

## The worker turns encoded CSV into a File without opening a path.
report : Worker.Task(List(U8), File, [TooLarge])
report = Worker.task({ name: "checksum/report", run!: build_report! })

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
	state == Unreadable("File too large") and digest_lines({ id: 3, row, state }).contains("smaller file")
}

## Two different downloads may arrive with the very same filename.
expect {
	row = { name: "Archive.zip", size: 568, outcome: Pending }
	one = { id: 4, row }
	two = { id: 5, row }
	failed = ReadError("Could not be read")
	completed([one, two], 5, failed) == [one, { id: 5, row: { ..row, outcome: failed } }] and completed([two], 4, failed) == [two]
}

## A failed list cannot keep a previous expectation alive.
expect {
	comparison(list_done(Err(TooLarge))).note == too_large and comparison(list_done(Err(InvalidUtf8))).source == NoDigest and
		comparison(list_done(Ok({ name: "x.sha256", text: "\nbad" }))).note.contains("line 2")
}

## Finder sizes, common list names and a useful refusal message.
expect [1, 999, 1000, 1_500_000, 4_294_967_296].map(size) == ["1 byte", "999 bytes", "1.0 KB", "1.5 MB", "4.2 GB"]
expect ["SHA256SUMS", "App.sha256", "App.SHA256SUM"].all(is_list) and !is_list("App.sha256.zip")
expect refusal(0).is_empty() and refusal(2).contains("2 files") and refusal(2).contains("64 files")

## The visual marker can point at the first or last digit.
expect {
	digest = Digest.from_str(Str.repeat("a", 64))?
	marked(digest, 0).starts_with("[a]") and marked(digest, 63).ends_with("[a]")
}
