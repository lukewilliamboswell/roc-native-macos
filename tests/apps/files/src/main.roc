app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Clipboard
import pf.Engine exposing [Elem, File, Signal]
import pf.Files
import pf.Grants
import pf.Ui
import pf.Worker
import pf.Workspace

grants = Grants.use([Grants.workers, Grants.files, Grants.clipboard, Grants.open_files, Grants.open_urls({ schemes: ["https", "mailto"] })])

## Pick files with the open panel or drop them from Finder. The list
## stores `File` handles, and a job reads what Inspect shows of them.
## Inspect shows the SHA-256 digest, preview and file URL.
## Keep Open holds each file for a second longer than the one after it.
## The first file can be dragged out, with each answer that an app can give.
## Save Copy… opens a save panel. Clear empties the list and selection.
main : Engine.Program(_)
main = Engine.program_store({}, |_boot| store.sending([keep_open, copying, opening, dropping, focus]), |_boot| view()).with_workers([look.registration(), build.registration(), begun.registration([in_parts.registration()])])

## The file whose details the app is showing.
Selected : [Nothing, Picked(File)]

## Read a file with one job for its first chunk and one for the others.
Parts : [NoFile, First(File), Others(File)]

store = Engine.store(
	Inspector,
	{
		files: Engine.cell([]),
		refused: Engine.cell(0.U64),
		second_zone: Engine.cell(Bool.False),
		selected: Engine.cell(Nothing),
		digest: Engine.cell(""),
		look: Engine.cell(no_look),
		url: Engine.cell(""),
		parts: Engine.cell(NoFile),
		in_parts: Engine.cell(""),
		save: Engine.cell(NotYet),
		opened: Engine.outbox_cell({}),
		focusing: Engine.outbox_cell({}),
		saved: Engine.cell(""),
		built: Engine.cell(0.U64),
		copies: Engine.outbox_cell({}),
		copied: Engine.cell("Nothing copied"),
		openings: Engine.outbox_cell({}),
		open_built: Engine.cell(0.U64),
		handed_over: Engine.cell("Nothing opened"),
		drop_answer: Engine.cell(Give),
		drops: Engine.outbox_cell({}),
		dropped: Engine.cell("Nothing dropped"),
	}.Engine.Cells,
)

# TODO(open-top-level)
cells : {
	files : Engine.Cell(_, List(File)),
	refused : Engine.Cell(_, U64),
	second_zone : Engine.Cell(_, Bool),
	selected : Engine.Cell(_, Selected),
	digest : Engine.Cell(_, Str),
	look : Engine.Cell(_, Look),
	url : Engine.Cell(_, Str),
	parts : Engine.Cell(_, Parts),
	in_parts : Engine.Cell(_, Str),
	save : Engine.Cell(_, [NotYet, Save(File, U64)]),
	opened : Engine.OutboxCell(_, {}),
	focusing : Engine.OutboxCell(_, {}),
	saved : Engine.Cell(_, Str),
	built : Engine.Cell(_, U64),
	copies : Engine.OutboxCell(_, Copy),
	copied : Engine.Cell(_, Str),
	openings : Engine.OutboxCell(_, Opening),
	open_built : Engine.Cell(_, U64),
	handed_over : Engine.Cell(_, Str),
	drop_answer : Engine.Cell(_, DropAnswer),
	drops : Engine.OutboxCell(_, Drop),
	dropped : Engine.Cell(_, Str),
}
cells = store.cells()

## The looks the inspector shares.
Theme : {
	caption : Ui.TextProps,
	field : Ui.TextProps,
	panel : Ui.BoxProps,
}

theme : Theme
theme = {
	caption: { style: Caption1, color: SecondaryLabel },
	field: { style: Callout, design: Monospaced, overflow: TruncateMiddle, width: Fill, squeeze: Yield },
	panel: { border: Line({ color: Separator, width: 1 }), width: Fill },
}

## Only a request's own answer names its file, so after Clear each file stays open
## until its timer fires, the last file's first.
keep_open : Engine.StoreSender(_)
keep_open = cells.opened.sent_by(
	Engine.on_post_by(
		cells.files.signal(),
		|held, _| held.map_with_index(|file, index| Engine.timer((held.len() - index).to_u32_wrap() * 1_000).map_ok(|_| file.name())),
		Engine.ignore({}),
	),
)

## What a button copies.
Copy : [Both, Picture(File), These(List(File))]

copying : Engine.StoreSender(_)
copying = cells.copies.sent_by(
	Engine.on_post(
		|copy| match copy {
			Both => [Clipboard.copy_html({ html: "<b>Tee ✓</b>", text: "Tee ✓" }).map_err(Str.inspect)]
			Picture(file) => [Clipboard.copy_png(file).map_err(Str.inspect)]
			These(files) => [Clipboard.copy_files(files).map_err(Str.inspect)]
		},
		Engine.react(
			|_, answer| [
				cells.copied.set(
					match answer {
						Ok({}) => "Copied"
						Err(why) => "Not copied: ${why}"
					},
				),
			],
		),
	),
)

## Each button copies the files of the list, or one that a job built.
copy_buttons : () -> Elem(Engine.StoreRoot(_))
copy_buttons = || {
	files = cells.files.signal()
	Ui.hstack(
		{},
		[
			Ui.button("Copy HTML", { on_press: Engine.does([cells.copies.post(Both)]), size: Small }),
			Ui.button("Copy picture", { on_press: Engine.handle_by(files, |held, _| held.first().map_ok(|file| [cells.copies.post(Picture(file))]) ?? []), size: Small }),
			Ui.button("Copy files", { on_press: Engine.handle_by(files, |held, _| [cells.copies.post(These(held))]), size: Small }),
			Ui.button("Copy a built file", { on_press: Engine.does([cells.built.update(|round| round + 1)]), size: Small }),
			Ui.text(cells.copied.signal(), theme.caption),
			Engine.watch_changes(
				cells.built.signal(),
				|_| [build.ask({})],
				Engine.react(|_, answer| [cells.copies.post(These(answer.map_ok(|file| [file]) ?? []))]),
			),
		],
	)
}

## What a button hands to another app.
Opening : [Url(Str), OpenFile(File), Show(List(File))]

opening : Engine.StoreSender(_)
opening = cells.openings.sent_by(
	Engine.on_post(
		|what| match what {
			Url(url) => [Workspace.open_url(url).map_ok(|_| "Opened").map_err(Str.inspect)]
			OpenFile(file) => [Workspace.open_file(file).map_ok(|_| "Opened").map_err(Str.inspect)]
			Show(files) => [Workspace.show_in_finder(files).map_ok(|{ missing }| "Shown, ${missing.to_str()} missing").map_err(Str.inspect)]
		},
		Engine.react(
			|_, answer| [
				cells.handed_over.set(
					match answer {
						Ok(done) => done
						Err(why) => "Not opened: ${why}"
					},
				),
			],
		),
	),
)

## Each button opens a URL, the first file of the list, or one that a job built.
open_buttons : () -> Elem(Engine.StoreRoot(_))
open_buttons = || {
	files = cells.files.signal()
	url = |title, text| Ui.button(title, { on_press: Engine.does([cells.openings.post(Url(text))]), size: Small })
	Ui.hstack(
		{},
		[
			url("Open page", "https://example.com/a?b=c#d"),
			url("Write mail", "MAILTO:ada@example.com?subject=Two%20words"),
			url("Open settings", "x-apple.systempreferences:com.apple.Localization"),
			url("Open bad URL", "https://example.com/two words"),
			Ui.button("Open file", { on_press: Engine.handle_by(files, |held, _| held.first().map_ok(|file| [cells.openings.post(OpenFile(file))]) ?? []), size: Small }),
			Ui.button("Show in Finder", { on_press: Engine.handle_by(files, |held, _| [cells.openings.post(Show(held))]), size: Small }),
			Ui.button("Open a built file", { on_press: Engine.does([cells.open_built.update(|round| round + 1)]), size: Small }),
			Ui.text(cells.handed_over.signal(), theme.caption),
			Engine.watch_changes(
				cells.open_built.signal(),
				|_| [build.ask({})],
				Engine.react(|_, answer| answer.map_ok(|file| [cells.openings.post(OpenFile(file))]) ?? []),
			),
		],
	)
}

## What the app does when somebody takes the first file.
DropAnswer : [Give, Refuse, Forget, GiveTwice]

Drop : { place : Files.DropPlace, made : Try(File, [NoFile]) }

dropping : Engine.StoreSender(_)
dropping = cells.drops.sent_by(
	Engine.on_post(
		|{ place, made }| [Files.finish_drop(place, made)],
		Engine.react(
			|_, answer| [
				cells.dropped.update(
					|before| "${before}, ${
						match answer {
							Ok({}) => "done"
							Err(why) => Str.inspect(why)
						}
					}",
				),
			],
		),
	),
)

## The name says which answer comes, so each has a file of its own.
drag_row : () -> Elem(Engine.StoreRoot(_))
drag_row = || {
	files = cells.files.signal()
	answer = cells.drop_answer.signal()
	Ui.hstack(
		{},
		[
			Engine.when(
				files.map(|held| !held.is_empty()),
				|| Ui.drag_source(
					{
						name: files.map2(answer, |held, how| "${Str.inspect(how)}/${held.first().map_ok(|file| file.name()) ?? ""}"),
						on_drop: Engine.handle_by(files.map2(answer, |held, how| { file: held.first().map_err(|_| NoFile), how }), dropped_on),
					},
					Ui.hstack(
						{},
						[
							Ui.text("Drag the first file", {}),
							Ui.button("Next answer", { on_press: Engine.does([cells.drop_answer.update(next_answer)]), size: Small }),
						],
					),
				),
				Ui.empty,
			),
			Ui.text(answer.map(|how| "Answer: ${Str.inspect(how)}"), theme.caption),
			Ui.text(cells.dropped.signal(), theme.caption),
		],
	)
}

next_answer : DropAnswer -> DropAnswer
next_answer = |answer| match answer {
	Give => Refuse
	Refuse => Forget
	Forget => GiveTwice
	GiveTwice => Give
}

dropped_on : { file : Try(File, [NoFile]), how : DropAnswer }, Files.DropPlace -> List(Engine.Write(_))
dropped_on = |{ file, how }, place| [cells.dropped.set("Dropped")].concat(
	match how {
		Give => [cells.drops.post({ place, made: file })]
		Refuse => [cells.drops.post({ place, made: Err(NoFile) })]
		Forget => []
		GiveTwice => [cells.drops.post({ place, made: file }), cells.drops.post({ place, made: file })]
	},
)

build : Worker.Task({}, File, [Unwritable])
build = Worker.task({
	name: "roc-native-macos.fixture/files/build",
	run!: |_| {
		out = Files.build!({ name: "built.txt" })
		out.append!("built".to_utf8()).map_err(|_| Unwritable)?
		Ok(out.finish!())
	},
})

focus : Engine.StoreSender(_)
focus = cells.focusing.sent_by(Engine.on_post(|_| [Engine.command(Focus("choose"))], Engine.ignore({})))

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	selected = cells.selected.signal()
	files = cells.files.signal()
	Ui.vstack(
		{ spacing: 14, align: Fill, padding: All(6), width: AtLeast(520) },
		[
			Ui.hstack(
				{},
				[
					Ui.text("File inspector", { style: Title2, weight: Semibold }),
					Ui.spacer(),
					Ui.file_button("Choose Files…", { focus_name: Named("choose"), on_files: Engine.handle(received), selection: MultipleFiles, icon: Symbol("doc.badge.plus") }),
					Ui.button("Keep Open", { on_press: Engine.does([cells.opened.post({})]), enabled: files.map(|held| !held.is_empty()) }),
					Ui.button("Second Zone", { on_press: Engine.handle(|_| [cells.second_zone.update(|shown| !shown)]) }),
					Ui.button("Clear", { on_press: Engine.handle(|_| [cells.files.set([]), cells.selected.set(Nothing), cells.refused.set(0)]), enabled: files.map(|held| !held.is_empty()) }),
				],
			),
			Ui.paste_files({ on_files: Engine.handle(received), pictures: Take }),
			Ui.paste_text({ on_text: Engine.handle(|pasted| [cells.copied.set(pasted.map_ok(|text| "Pasted ${text}") ?? "Nothing pasted")]) }),
			Ui.shortcut([Ui.command_key("l")], { on_key: Engine.does([cells.focusing.post({})]) }),
			Ui.drop_zone(
				{ on_drop: Engine.handle(received), padding: All(24) },
				Ui.vstack(
					{ spacing: 4, align: Center, width: Fill },
					[
						Ui.image("arrow.down.doc", { style: Title1, color: Accent }),
						Ui.text("Drop files here", { style: Headline, color: SecondaryLabel }),
						Ui.text("Choose a file to see its digest, preview, and URL.", { style: Caption1, color: TertiaryLabel }),
					],
				),
			),
			Engine.when(
				cells.second_zone.signal(),
				|| Ui.drop_zone({ on_drop: Engine.handle(received) }, Ui.text("Or here", theme.caption)),
				|| Ui.empty(),
			),
			Ui.text({ files, refused: cells.refused.signal() }.Signal.map(summary), theme.caption),
			copy_buttons(),
			open_buttons(),
			drag_row(),
			Engine.when(
				files.map(|held| held.is_empty()),
				|| Ui.empty(),
				|| Ui.box(
					{ ..theme.panel, padding: Axes({ horizontal: 10, vertical: 6 }) },
					Ui.vstack(
						{ spacing: 4, align: Fill },
						[
							# The same file can occur more than once, once in each slot.
							Engine.each(
								files.map(|held| held.map_with_index(|file, index| { file, index })).map(Engine.Rows.by_position),
								|row| {
									item = row.item()
									Ui.hstack(
										{},
										[
											Ui.image("doc", { style: Title3, color: Accent }),
											Ui.vstack(
												{ spacing: 1 },
												[
													Ui.text(item.map(|i| i.file.name()), { overflow: TruncateMiddle }),
													Ui.text(item.map(|i| "${size(i.file.size())} · ${kind(i.file)}"), theme.caption),
												],
											),
											Ui.spacer(),
											Ui.button("First chunk", { on_press: Engine.handle_by(item, |i, _| [cells.parts.set(First(i.file))]), size: Small }),
											Ui.button("Other chunks", { on_press: Engine.handle_by(item, |i, _| [cells.parts.set(Others(i.file))]), size: Small }),
											Ui.button("Inspect", { on_press: Engine.handle_by(item, |i, _| inspect(i.file)), size: Small }),
										],
									)
								},
							),
						],
					),
				),
			),
			Engine.when(
				selected.map(|s| s != Nothing),
				|| Ui.box(
					{ ..theme.panel, fill: TextBackground, radius: 12, padding: All(16) },
					Ui.vstack(
						{ spacing: 8, align: Fill },
						[
							Ui.hstack(
								{},
								[
									Ui.image("doc.text.magnifyingglass", { style: Title2, color: Accent }),
									Ui.text(
										selected.map(
											|s| match s {
												Picked(f) => f.name()
												Nothing => ""
											},
										),
										{ style: Headline, overflow: TruncateMiddle, squeeze: Yield },
									),
									Ui.spacer(),
									Ui.button("Save Copy…", { on_press: Engine.handle_by(selected, |s, _| save_copy(s)), icon: Symbol("square.and.arrow.down") }),
								],
							),
							Ui.divider(),
							detail("SHA-256", cells.digest.signal()),
							detail("Starts", cells.look.signal().map(|seen| seen.start)),
							detail("Whole", cells.look.signal().map(|seen| seen.whole)),
							detail("Chunks", cells.look.signal().map(|seen| seen.chunks)),
							detail("In a job", cells.look.signal().map(|seen| seen.digest)),
							detail("URL", cells.url.signal()),
							Engine.when(cells.saved.signal().map(Str.is_empty), || Ui.empty(), || Ui.text(cells.saved.signal(), theme.caption)),
						],
					),
				),
				|| Ui.empty(),
			),
			# Each watch belongs to the current selection. When it changes,
			# `watch_latest` cancels requests still in flight.
			Engine.watch_latest(
				selected,
				|s| match s {
					Picked(f) => [Engine.sha256([f])]
					Nothing => []
				},
				Engine.react(
					|_, result| match result {
						Ok([{ digest: Ok(bytes), .. }]) => [cells.digest.set(hex(bytes))]
						Ok([{ digest: Err(e), .. }]) => [cells.digest.set("unavailable (${Str.inspect(e)})")]
						_ => [cells.digest.set("refused")]
					},
				),
			),
			Engine.watch_latest(
				selected,
				|s| match s {
					Picked(f) => [look.ask(f)]
					Nothing => []
				},
				Engine.react(
					|_, result| match result {
						Ok(seen) => [cells.look.set(seen)]
						Err(e) => [cells.look.set({ ..no_look, start: "no answer (${Str.inspect(e)})" })]
					},
				),
			),
			Engine.watch_latest(
				selected,
				|s| match s {
					Picked(f) => [f.object_url()]
					Nothing => []
				},
				Engine.react(
					|_, result| match result {
						Ok(url) => [cells.url.set(url)]
						Err(e) => [cells.url.set("none (${Str.inspect(e)})")]
					},
				),
			),
			Engine.when(cells.in_parts.signal().map(Str.is_empty), || Ui.empty(), || Ui.text(cells.in_parts.signal(), theme.caption)),
			Engine.watch_latest(
				cells.parts.signal(),
				|parts| match parts {
					First(f) => [in_parts.ask({ init: Value(f), input: Bool.False })]
					Others(f) => [in_parts.ask({ init: Value(f), input: Bool.True })]
					NoFile => []
				},
				Engine.react(|_, result| [cells.in_parts.set(result ?? "no answer")]),
			),
			# A serial makes each press distinct, even for the same file.
			# The cell retains the file from the most recent save request.
			Engine.watch_changes(
				cells.save.signal(),
				|s| match s {
					Save(f, _) => [Files.save_file(f, { suggested_name: "Copy of ${f.name()}" })]
					NotYet => []
				},
				Engine.react(
					|_, result| match result {
						Ok(Saved(f)) => [cells.saved.set("Saved ${f.name()}, ${size(f.size())}.")]
						Ok(Canceled) => [cells.saved.set("Not saved.")]
						Err(why) => [cells.saved.set("Not saved: ${Str.inspect(why)}.")]
					},
				),
			),
		],
	)
}

## One labelled line of the detail panel.
detail : Str, Signal(ctx, Str) -> Elem(ctx)
detail = |label, value|
	Ui.hstack(
		{ align: FirstBaseline },
		[
			Ui.text(Engine.const(label), { ..theme.caption, align: Trailing, width: Fixed(64) }),
			Ui.text(value, theme.field),
		],
	)

## What each way to read a file answers, for people.
Look : { start : Str, whole : Str, chunks : Str, digest : Str }

no_look : Look
no_look = { start: "", whole: "", chunks: "", digest: "" }

## Read the start of a file, all of it as text if it is short, all of it
## in chunks, and its SHA-256 digest.
look : Worker.Task(File, Look, Worker.Never)
look = Worker.task({
	name: "roc-native-macos.fixture/files/look",
	run!: |file| {
		start = match file.read!({ start: 0, len: file.size().min(200) }) {
			Ok(bytes) => as_text(bytes)
			Err(e) => "unreadable (${Str.inspect(e)})"
		}
		whole = match file.contents_utf8!({ max_bytes: 21 }) {
			Ok(text) => "${text.count_utf8_bytes().to_str()} bytes of text"
			Err(e) => Str.inspect(e)
		}
		chunks = described(count_chunks!(file.chunks(), no_chunks))
		digest = match file.sha256!() {
			Ok(bytes) => hex(bytes)
			Err(Unreadable) => "Unreadable"
		}
		Ok({ start, whole, chunks, digest })
	},
})

Chunks : Stream(Try(List(U8), [Unreadable]))

## The chunks that came, and how they ended.
Counted : { count : U64, bytes : U64, ended : Str }

no_chunks : Counted
no_chunks = { count: 0, bytes: 0, ended: "complete" }

count_chunks! : Chunks, Counted => Counted
count_chunks! = |chunks, before| {
	var $counted = before
	for! chunk in chunks {
		$counted = counted($counted, chunk)
	}
	$counted
}

counted : Counted, Try(List(U8), [Unreadable]) -> Counted
counted = |before, chunk| match chunk {
	Ok(bytes) => { ..before, count: before.count + 1, bytes: before.bytes + bytes.len() }
	Err(e) => { ..before, ended: Str.inspect(e) }
}

described : Counted -> Str
described = |{ count, bytes, ended }| "${count.to_str()} with ${bytes.to_str()} bytes, ${ended}"

## The worker keeps the stream between the two jobs, so a spec can change the
## file after one chunk of it has been read.
begun : Worker.Preparation(File, { first : Counted, others : Chunks }, Worker.Never)
begun = Worker.preparation({
	name: "roc-native-macos.fixture/files/begun",
	prepare!: |file| Ok(
		match file.chunks().next!() {
			One({ item, rest }) => { first: counted(no_chunks, item), others: rest }
			Skip({ rest }) => { first: no_chunks, others: rest }
			Done => { first: no_chunks, others: file.chunks() }
		},
	),
})

in_parts = begun.task({
	name: "roc-native-macos.fixture/files/in-parts",
	run!: |{ first, others }, goes_on| Ok(described(if (goes_on) count_chunks!(others, first) else first)),
})

received : Engine.Received -> List(Engine.Write(_))
received = |{ files, refused, .. }| [cells.files.update(|held| held.concat(files)), cells.refused.update(|n| n + refused)]

inspect : File -> List(Engine.Write(_))
inspect = |file| [cells.selected.set(Picked(file)), cells.digest.set("…"), cells.look.set({ start: "…", whole: "…", chunks: "…", digest: "…" }), cells.url.set("…")]

save_copy : Selected -> List(Engine.Write(_))
save_copy = |s|
	match s {
		Picked(f) =>
			[
				cells.save.update(
					|prev| match prev {
						Save(_, n) => Save(f, n + 1)
						NotYet => Save(f, 1)
					},
				),
			]
		Nothing => []
	}

summary : { files : List(File), refused : U64 } -> Str
summary = |{ files, refused }| {
	held = match files.len() {
		0 => "No files yet"
		1 => "1 file"
		n => "${n.to_str()} files"
	}
	if (refused == 0) held else "${held} (${refused.to_str()} refused)"
}

## A file's type as the host guessed it.
kind : File -> Str
kind = |f| if (f.mime().is_empty()) "unknown type" else f.mime()

## A byte count for people: bytes, KB or MB (1000s, as the Finder counts).
size : U64 -> Str
size = |bytes|
	if bytes < 1000 {
		"${bytes.to_str()} bytes"
	} else if bytes < 1_000_000 {
		"${(bytes // 1000).to_str()}.${((bytes % 1000) // 100).to_str()} KB"
	} else {
		"${(bytes // 1_000_000).to_str()}.${((bytes % 1_000_000) // 100_000).to_str()} MB"
	}

## Lowercase hexadecimal.
hex : List(U8) -> Str
hex = |bytes| {
	digits = "0123456789abcdef".to_utf8()
	var $out = []
	for b in bytes {
		$out = $out.append(digits.get((b // 16).to_u64()) ?? '?').append(digits.get((b % 16).to_u64()) ?? '?')
	}
	Str.from_utf8($out) ?? ""
}

## Show trimmed UTF-8 text, allowing up to three trailing bytes to be
## discarded in case the preview ends mid-character. Show "binary" for a
## NUL byte or when no attempted prefix decodes.
as_text : List(U8) -> Str
as_text = |bytes| {
	if bytes.contains(0) {
		return "binary"
	}
	var $drop = 0.U64
	while $drop < 4 and $drop <= bytes.len() {
		match Str.from_utf8(bytes.take_first(bytes.len() - $drop)) {
			Ok(text) => return text.trim()
			Err(_) => {}
		}
		$drop = $drop + 1
	}
	"binary"
}

## Encode each byte as two lowercase hex digits.
expect hex([0, 15, 16, 255]) == "000f10ff"

## Trim trailing whitespace from the preview.
expect as_text("hello\n".to_utf8()) == "hello"

## A NUL byte marks the preview as binary.
expect as_text([104, 105, 0]) == "binary"

## Keep the readable prefix when the preview ends inside a character.
expect as_text([104, 105, 0xE2, 0x82]) == "hi"

## Show binary when no tested prefix is valid UTF-8.
expect as_text([0xFF, 0xFE, 0xFD, 0xFC, 0xFB]) == "binary"

## Report file sizes in decimal units.
expect [size(12), size(1_256), size(3_400_000)] == ["12 bytes", "1.2 KB", "3.4 MB"]
