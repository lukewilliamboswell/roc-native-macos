app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine exposing [Elem, Signal]
import pf.Files
import pf.Grants
import pf.Ui
import pf.Worker

grants = Grants.use([Grants.workers, Grants.files])

## Choose or drop a folder, list it, and try a path in it. The last text of the window is
## the latest answer. A folder that a job opened takes the place of the one before.
main : Engine.Program(_)
main = Engine.program_store({}, |_boot| store.sending([choosing]), |_boot| view()).with_workers([list.registration(), open.registration(), hold.registration()])

## What the user asked for last. The serial makes each press distinct.
Asked : [Idle, Listing(U64, Files.Folder, Bool), Opening(U64, Order), Holding(U64, Files.Folder)]

Order : { folder : Files.Folder, path : Str, wanted : [AFile, AFolder] }

store = Engine.store(
	Folders,
	{
		path: Engine.cell(""),
		folder: Engine.cell(Nothing),
		asked: Engine.cell(Idle),
		serial: Engine.cell(0.U64),
		choices: Engine.outbox_cell({}),
		lines: Engine.cell([]),
		answer: Engine.cell("Nothing asked"),
	}.Engine.Cells,
)

# TODO(open-top-level)
cells : {
	path : Engine.Cell(_, Str),
	folder : Engine.Cell(_, [Nothing, Held(Files.Folder)]),
	asked : Engine.Cell(_, Asked),
	serial : Engine.Cell(_, U64),
	choices : Engine.OutboxCell(_, {}),
	lines : Engine.Cell(_, List(Str)),
	answer : Engine.Cell(_, Str),
}
cells = store.cells()

# tag::pick-folder[]
choosing : Engine.StoreSender(_)
choosing = cells.choices.sent_by(
	Engine.on_post(
		|{}| [Files.pick_folder()],
		Engine.react(
			|_, answer| match answer {
				Ok(PickedFolder(folder)) => [cells.folder.set(Held(folder)), cells.answer.set("Chose ${folder.name()}")]
				Ok(Canceled) => [cells.answer.set("Canceled")]
				Err(why) => [cells.answer.set("No folder: ${Str.inspect(why)}")]
			},
		),
	),
)

# end::pick-folder[]

# tag::list-folder[]
## Each update has the lines of one piece.
list : Worker.StreamTask({ folder : Files.Folder, all : Bool }, List(Str), Files.ListError)
list = Worker.stream({
	name: "roc-native-macos.tests/folders/list",
	run!: |{ folder, all }| Ok(folder.entries({ hidden: if (all) List else Skip }).map(|piece| piece.map_ok(lines_of))),
})

lines_of : Files.Entries -> List(Str)
lines_of = |{ list: entries, unreadable, hidden }| entries.map(line_of).append("${hidden.to_str()} hidden, ${unreadable.to_str()} unreadable")

# end::list-folder[]

line_of : Files.Entry -> Str
line_of = |{ name, kind, is_hidden }| {
	what = match kind {
		File({ size }) => "file of ${size.to_str()}"
		Folder => "folder"
		Link => "link"
		Other => "other"
	}
	"${name}: ${what}${if (is_hidden) ", hidden" else ""}"
}

# tag::open-in-folder[]
## A file's text comes back, or the folder itself.
open : Worker.Task(Order, [Text(Str), Inside(Files.Folder)], [Unopened(Files.OpenError), Unread])
open = Worker.task({
	name: "roc-native-macos.tests/folders/open",
	run!: |{ folder, path, wanted }| match wanted {
		AFile => {
			file = folder.open_file!(path) ? |why| Unopened(why)
			text = file.contents_utf8!({}) ? |_| Unread
			Ok(Text("${file.name()}, ${file.mime()}: ${text.trim()}"))
		}
		AFolder => Ok(Inside(folder.open_folder!(path) ? |why| Unopened(why)))
	},
})

# end::open-in-folder[]

## Open the folder's `sub` until the app may hold no more. Then let them go, and open it
## once more.
hold : Worker.Task(Files.Folder, Str, Worker.Never)
hold = Worker.task({
	name: "roc-native-macos.tests/folders/hold",
	run!: |folder| {
		var $held = []
		while True {
			match folder.open_folder!("sub") {
				Ok(inside) => {
					$held = $held.append(inside)
				}
				Err(why) => {
					count = $held.len()
					$held = []
					after = match folder.open_folder!("sub") {
						Ok(_) => "opened again"
						Err(still) => Str.inspect(still)
					}
					return Ok("${count.to_str()} held, then ${Str.inspect(why)}, then ${after}")
				}
			}
		}
	},
})

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	asked = cells.asked.signal()
	Ui.vstack(
		{ spacing: 10, align: Fill, padding: All(12), width: AtLeast(420) },
		[
			Ui.button("Choose Folder…", { on_press: Engine.does([cells.choices.post({})]) }),
			# tag::drop-folders[]
			Ui.drop_zone({ on_drop: Engine.handle(given), folders: Take }, Ui.text("Drop files or folders", {})),
			Ui.paste_files({ on_files: Engine.handle(given), folders: Take }),
			# end::drop-folders[]
			Ui.drop_zone({ on_drop: Engine.handle(given) }, Ui.text("Drop files", {})),
			Ui.text_field(cells.path.signal(), { label: "Path", on_input: Engine.handle(|text| [cells.path.set(text)]) }),
			Ui.hstack(
				{},
				[
					button("List", |n, folder, _| Listing(n, folder, False)),
					button("List All", |n, folder, _| Listing(n, folder, True)),
					button("Open File", |n, folder, path| Opening(n, { folder, path, wanted: AFile })),
					button("Open Folder", |n, folder, path| Opening(n, { folder, path, wanted: AFolder })),
					button("Hold", |n, folder, _| Holding(n, folder)),
				],
			),
			Engine.each(cells.lines.signal().map(Engine.Rows.by_position), |row| Ui.text(row.item(), {})),
			Ui.text(cells.answer.signal(), {}),
			Engine.watch_latest(
				asked,
				|now| match now {
					Listing(_, folder, all) => [list.ask({ folder, all })]
					_ => []
				},
				Engine.react(
					|_, frame| match frame {
						Ok(Updates(pieces)) => [cells.lines.update(|lines| pieces.fold(lines, |all, piece| all.concat(piece)))]
						Ok(Ended) => [cells.answer.set("Listed")]
						Err(why) => [cells.answer.set("Not listed: ${Str.inspect(why)}")]
					},
				),
			),
			Engine.watch_latest(
				asked,
				|now| match now {
					Opening(_, order) => [open.ask(order)]
					_ => []
				},
				Engine.react(
					|_, answer| match answer {
						Ok(Text(text)) => [cells.answer.set(text)]
						Ok(Inside(folder)) => [cells.folder.set(Held(folder)), cells.answer.set("Now in ${Str.inspect(folder)}")]
						Err(Failed(Unopened(why))) => [cells.answer.set("Not opened: ${Str.inspect(why)}")]
						Err(why) => [cells.answer.set("Lost: ${Str.inspect(why)}")]
					},
				),
			),
			Engine.watch_latest(
				asked,
				|now| match now {
					Holding(_, folder) => [hold.ask(folder)]
					_ => []
				},
				Engine.react(|_, answer| [cells.answer.set(answer ?? "Lost")]),
			),
		],
	)
}

# tag::given-folders[]
## The first folder is the one to list, and the answer names all that came.
given : Engine.Received -> List(Engine.Write(_))
given = |{ files, folders, refused }| {
	names = files.map(|file| file.name()).concat(folders.map(|folder| "${folder.name()}/"))
	held = folders.first().map_ok(|folder| [cells.folder.set(Held(folder))]) ?? []
	held.append(cells.answer.set("Got ${if (names.is_empty()) "nothing" else Str.join_with(names, ", ")}, ${refused.to_str()} refused"))
}

# end::given-folders[]

button : Str, (U64, Files.Folder, Str -> Asked) -> Elem(Engine.StoreRoot(_))
button = |title, order| Ui.button(
	Engine.const(title),
	{
		on_press: Engine.handle_by(
			{ folder: cells.folder.signal(), path: cells.path.signal(), serial: cells.serial.signal() }.Signal,
			|{ folder, path, serial }, _| match folder {
				Held(held) => [cells.lines.set([]), cells.serial.set(serial + 1), cells.asked.set(order(serial + 1, held, path))]
				Nothing => []
			},
		),
	},
)
