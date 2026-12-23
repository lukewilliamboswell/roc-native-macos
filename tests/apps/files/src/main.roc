app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine exposing [Elem, File, Signal]
import pf.Files
import pf.Grants
import pf.Ui

grants = Grants.none

## Pick files with the open panel or drop them from Finder. The list
## stores `File` handles and reads only a small range for the preview.
## Inspect shows the SHA-256 digest, preview and file URL.
## Keep Open holds each file for a second longer than the one after it.
## Save Copy… opens a save panel. Clear empties the list and selection.
main : Engine.Program(_)
main = Engine.program_store({}, |_boot| store, |_boot| view())

## The file whose details the app is showing.
Selected : [Nothing, Picked(File)]

store = Engine.store(
	Inspector,
	{
		files: Engine.cell([]),
		refused: Engine.cell(0.U64),
		selected: Engine.cell(Nothing),
		digest: Engine.cell(""),
		preview: Engine.cell(""),
		url: Engine.cell(""),
		save: Engine.cell(NotYet),
		opened: Engine.cell(Engine.outbox({})),
		saved: Engine.cell(""),
	}.Engine.Cells,
)

# TODO(open-top-level)
cells : {
	files : Engine.Cell(_, List(File)),
	refused : Engine.Cell(_, U64),
	selected : Engine.Cell(_, Selected),
	digest : Engine.Cell(_, Str),
	preview : Engine.Cell(_, Str),
	url : Engine.Cell(_, Str),
	save : Engine.Cell(_, [NotYet, Save(File, U64)]),
	opened : Engine.Cell(_, Engine.Outbox({})),
	saved : Engine.Cell(_, Str),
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
					Ui.file_button("Choose Files…", { on_files: Engine.handle(received), icon: Symbol("doc.badge.plus") }),
					Ui.button("Keep Open", { on_press: Engine.does([cells.opened.update(|box| box.post({}))]), enabled: files.map(|held| !held.is_empty()) }),
					Ui.button("Clear", { on_press: Engine.handle(|_| [cells.files.set([]), cells.selected.set(Nothing), cells.refused.set(0)]), enabled: files.map(|held| !held.is_empty()) }),
				],
			),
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
			Ui.text({ files, refused: cells.refused.signal() }.Signal.map(summary), theme.caption),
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
							detail("Starts", cells.preview.signal()),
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
					Picked(f) =>
						match f.slice({ start: 0, len: f.size().min(preview_bytes) }) {
							Ok(head) => [head.read_bytes({})]
							Err(_) => []
						}
					Nothing => []
				},
				Engine.react(
					|_, result| match result {
						Ok(bytes) => [cells.preview.set(as_text(bytes))]
						Err(e) => [cells.preview.set("unreadable (${Str.inspect(e)})")]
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
			# Only a request's own answer names its file, so after Clear each file
			# stays open until its timer fires, the last file's first.
			Engine.on_post_by(
				cells.opened.signal(),
				files,
				|held, _| held.map_with_index(|file, index| Engine.timer((held.len() - index).to_u32_wrap() * 1_000).map_ok(|_| file.name())),
				Engine.ignore({}),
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

## How many bytes the preview reads.
preview_bytes : U64
preview_bytes = 200

received : Engine.Received -> List(Engine.Write(_))
received = |{ files, refused }| [cells.files.update(|held| held.concat(files)), cells.refused.update(|n| n + refused)]

inspect : File -> List(Engine.Write(_))
inspect = |file| [cells.selected.set(Picked(file)), cells.digest.set("…"), cells.preview.set("…"), cells.url.set("…")]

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
