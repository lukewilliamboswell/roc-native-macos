app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Clipboard
import pf.Engine exposing [Elem, File]
import pf.Files
import pf.Grants
import pf.Ui
import pf.Worker

grants = Grants.use([Grants.workers, Grants.files, Grants.clipboard])

## Store a chosen file under a key, open it and remove it, remember one, open it again and forget it, or open a file of `assets/` by
## its path there, from the page or from a worker job. The last line of the window is the latest answer.
main : Engine.Program(_)
main = Engine.program_store({}, |_boot| store, |_boot| view()).with_workers([job.registration(), copies.registration()])

## What the user asked for last. The serial makes each press distinct.
Asked : [Idle, Store(U64, Str, File), Open(U64, Str), Remove(U64, Str), OpenAsset(U64, Str), Remember(U64, Str, File), Reopen(U64, Str), Forget(U64, Str), Copy(U64, File), InJob(U64, Order)]

Order := [StoreIt(Str, File), OpenIt(Str), OpenAssetIn(Str), RemoveIt(Str)].{
	encoder_for : _
	parser_for : _
	is_eq : _
}

## Copy each file it is sent so many times. Answer with every copy, or with
## the last alone, so that the others are dropped as the job goes.
Copies : { files : List(File), times : U64, keep : [Every, Last] }

copies : Worker.Task(Copies, List(File), [Full])
copies = Worker.task({ name: "roc-native-macos.tests/stored-files/copies", run!: copy! })

copy! : Copies => Try(List(File), [Full])
copy! = |{ files, times, keep }| {
	var $made = []
	for file in files {
		for _ in (0.U64).until(times) {
			out = Files.build!({ name: "Copy of ${file.name()}", start_from: From(file) })
			out.append!("copied\n".to_utf8()) ? |_| Full
			made = out.finish!()
			$made = match keep {
				Every => $made.append(made)
				Last => [made]
			}
		}
	}
	Ok($made)
}

store = Engine.store(
	Stored,
	{
		key: Engine.cell("note.txt"),
		held: Engine.cell(Nothing),
		asked: Engine.cell(Idle),
		serial: Engine.cell(0.U64),
		answer: Engine.cell("Nothing asked"),
		made: Engine.cell([]),
		copy: Engine.cell(NoCopies),
	}.Engine.Cells,
)

# TODO(open-top-level)
cells : {
	key : Engine.Cell(_, Str),
	held : Engine.Cell(_, [Nothing, Held(File)]),
	asked : Engine.Cell(_, Asked),
	serial : Engine.Cell(_, U64),
	answer : Engine.Cell(_, Str),
	made : Engine.Cell(_, List(File)),
	copy : Engine.Cell(_, [NoCopies, Copy(Copies)]),
}
cells = store.cells()

## The same three operations in a worker. A quit lets the job finish.
job : Worker.Task(Order, Str, Worker.Never)
job = Worker.task({ name: "roc-native-macos.tests/stored-files", run!: run!, on_quit: Finish })

run! : Order => Try(Str, Worker.Never)
run! = |order| Ok(
	match order {
		StoreIt(key, file) => match Files.store!(key, file) {
			Ok({}) => "Job stored"
			Err(error) => "Job: ${Str.inspect(error)}"
		}
		OpenIt(key) => match Files.stored!(key) {
			Ok(file) => contents!(file)
			Err(error) => "Job: ${Str.inspect(error)}"
		}
		OpenAssetIn(name) => match Files.asset!(name) {
			Ok(file) => contents!(file)
			Err(error) => "Job: ${Str.inspect(error)}"
		}
		RemoveIt(key) => match Files.remove!(key) {
			Ok({}) => "Job removed"
			Err(error) => "Job: ${Str.inspect(error)}"
		}
	},
)

contents! : File => Str
contents! = |file| "Job opened ${file.name()} (${file.mime()}): ${file.contents_utf8!({}) ?? "unreadable"}"

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	asked = cells.asked.signal()
	form = { key: cells.key.signal(), held: cells.held.signal(), serial: cells.serial.signal() }.Engine.Signal
	button = |label, make| Ui.button(
		label,
		{
			on_press: Engine.handle_by(
				form,
				|{ key, held, serial }, _| [cells.serial.set(serial + 1), cells.asked.set(make(serial, key, held))],
			),
		},
	)
	Ui.vstack(
		{ spacing: 10, align: Fill, width: AtLeast(480) },
		[
			Ui.text_field(cells.key.signal(), { label: "Key", on_input: Engine.handle(|text| [cells.key.set(text)]) }),
			Ui.file_button("Choose File…", { on_files: Engine.handle(|{ files, .. }| [cells.held.set(first_held(files))]) }),
			Ui.hstack(
				{},
				[
					button("Store", |n, key, held| with_file(held, |file| Store(n, key, file))),
					button("Open", |n, key, _| Open(n, key)),
					button("Remove", |n, key, _| Remove(n, key)),
				],
			),
			Ui.hstack(
				{},
				[
					button("Store in job", |n, key, held| with_file(held, |file| InJob(n, StoreIt(key, file)))),
					button("Open in job", |n, key, _| InJob(n, OpenIt(key))),
					button("Remove in job", |n, key, _| InJob(n, RemoveIt(key))),
				],
			),
			Ui.hstack(
				{},
				[
					button("Remember", |n, key, held| with_file(held, |file| Remember(n, key, file))),
					button("Reopen", |n, key, _| Reopen(n, key)),
					button("Forget", |n, key, _| Forget(n, key)),
				],
			),
			Ui.hstack(
				{},
				[
					button("Open asset", |n, key, _| OpenAsset(n, key)),
					button("Open asset in job", |n, key, _| InJob(n, OpenAssetIn(key))),
					button("Copy", |n, _, held| with_file(held, |file| Copy(n, file))),
				],
			),
			Ui.hstack(
				{},
				[
					copy_button("64 copies", 64, Every),
					copy_button("65 copies", 65, Every),
					copy_button("Last of 300", 300, Last),
					Ui.button(
						"Copy the copies",
						{ on_press: Engine.handle_by(cells.made.signal(), |files, _| [cells.copy.set(Copy({ files, times: 1, keep: Every }))]) },
					),
				],
			),
			Ui.text(cells.answer.signal(), {}),
			Engine.watch_changes(
				cells.copy.signal(),
				|wanted| match wanted {
					Copy(order) => [copies.ask(order)]
					NoCopies => []
				},
				Engine.react(
					|_, result| match result {
						Ok(made) => [cells.answer.set("${made.len().to_str()} copied, the last ${size_of_last(made)} bytes"), cells.made.set(made)]
						Err(error) => [cells.answer.set(Str.inspect(error))]
					},
				),
			),
			Engine.watch_changes(
				asked,
				|a| match a {
					Store(_, key, file) => [Files.store(key, file)]
					_ => []
				},
				Engine.react(|_, result| [cells.answer.set(shown(result, |{}| "Stored"))]),
			),
			Engine.watch_changes(
				asked,
				|a| match a {
					Open(_, key) => [Files.stored(key)]
					_ => []
				},
				Engine.react(|_, result| [cells.answer.set(shown(result, |file| "Opened ${file.name()} (${file.mime()}), ${file.size().to_str()} bytes")), cells.held.set(if_held(result))]),
			),
			Engine.watch_changes(
				asked,
				|a| match a {
					OpenAsset(_, name) => [Files.asset(name)]
					_ => []
				},
				Engine.react(|_, result| [cells.answer.set(shown(result, |file| "Opened ${file.name()} (${file.mime()}), ${file.size().to_str()} bytes")), cells.held.set(if_held(result))]),
			),
			Engine.watch_changes(
				asked,
				|a| match a {
					Remember(_, key, file) => [Files.remember(key, file)]
					_ => []
				},
				Engine.react(|_, result| [cells.answer.set(shown(result, |{}| "Remembered"))]),
			),
			Engine.watch_changes(
				asked,
				|a| match a {
					Reopen(_, key) => [Files.remembered(key)]
					_ => []
				},
				Engine.react(|_, result| [cells.answer.set(shown(result, |file| "Opened ${file.name()} (${file.mime()}), ${file.size().to_str()} bytes")), cells.held.set(if_held(result))]),
			),
			Engine.watch_changes(
				asked,
				|a| match a {
					Forget(_, key) => [Files.forget(key)]
					_ => []
				},
				Engine.react(|_, result| [cells.answer.set(shown(result, |{}| "Forgotten"))]),
			),
			Engine.watch_changes(
				asked,
				|a| match a {
					Copy(_, file) => [Clipboard.copy_files([file])]
					_ => []
				},
				Engine.react(|_, result| [cells.answer.set(shown(result, |_| "Copied"))]),
			),
			Engine.watch_changes(
				asked,
				|a| match a {
					Remove(_, key) => [Files.remove(key)]
					_ => []
				},
				Engine.react(|_, result| [cells.answer.set(shown(result, |{}| "Removed"))]),
			),
			Engine.watch_changes(
				asked,
				|a| match a {
					InJob(_, order) => [job.ask(order)]
					_ => []
				},
				Engine.react(
					|_, result| match result {
						Ok(text) => [cells.answer.set(text)]
						Err(_) => [cells.answer.set("The job was lost")]
					},
				),
			),
		],
	)
}

## Ask a worker job for copies of the chosen file.
copy_button : Str, U64, [Every, Last] -> Elem(Engine.StoreRoot(_))
copy_button = |label, times, keep| Ui.button(
	Engine.const(label),
	{
		on_press: Engine.handle_by(
			cells.held.signal(),
			|held, _| match held {
				Held(file) => [cells.copy.set(Copy({ files: [file], times, keep }))]
				Nothing => []
			},
		),
	},
)

size_of_last : List(File) -> Str
size_of_last = |files| match files.last() {
	Ok(file) => file.size().to_str()
	Err(_) => "0"
}

with_file = |held, make| match held {
	Held(file) => make(file)
	Nothing => Idle
}

shown = |result, show| match result {
	Ok(value) => show(value)
	Err(error) => Str.inspect(error)
}

first_held = |files| if_held(files.first())

if_held = |result| match result {
	Ok(file) => Held(file)
	Err(_) => Nothing
}
