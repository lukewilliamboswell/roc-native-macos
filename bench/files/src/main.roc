app [grants, main] { pf: platform "../../../platform/main.roc" }

import pf.Engine exposing [Elem, File]
import pf.Grants
import pf.Ui

grants = Grants.none

## The files benchmark: the page holds as many files as a spec gives it, and
## shows only how many. So the cost of a step is the cost of the handles.
main : Engine.Program(_)
main = Engine.program_store({}, |_| store, |_| view())

store = Engine.store(Holder, { held: Engine.cell({ count: 0, files: Nothing }), refused: Engine.cell(0.U64), read: Engine.cell(NoFile), bytes: Engine.cell("Nothing read") }.Engine.Cells)

# TODO(open-top-level)
cells : {
	held : Engine.Cell(_, Held),
	refused : Engine.Cell(_, U64),
	read : Engine.Cell(_, [NoFile, ReadIt(File)]),
	bytes : Engine.Cell(_, Str),
}
cells = store.cells()

view : () -> Elem(Engine.StoreRoot(_))
view = || Ui.vstack(
	{ spacing: 8 },
	[
		Ui.file_button("Hold files…", { on_files: Engine.handle(received) }),
		Ui.button("Read one", { on_press: Engine.handle_by(cells.held.signal(), |files, _| [cells.read.set(last_of(files))]) }),
		Ui.text(cells.bytes.signal(), {}),
		Engine.watch_changes(
			cells.read.signal(),
			|wanted| match wanted {
				ReadIt(file) => [file.read_bytes({})]
				NoFile => []
			},
			Engine.react(
				|_, result| match result {
					Ok(bytes) => [cells.bytes.set("${bytes.len().to_str()} bytes")]
					Err(_) => [cells.bytes.set("Unreadable")]
				},
			),
		),
		Ui.button("Release one", { on_press: Engine.handle(|_| [cells.held.update(without_last)]) }),
		Ui.button("Release all", { on_press: Engine.handle(|_| [cells.held.set({ count: 0, files: Nothing })]) }),
		Ui.text(cells.held.signal().map(|held| "${held.count.to_str()} held"), {}),
		Ui.text(cells.refused.signal().map(|count| "${count.to_str()} refused"), {}),
	],
)

## Holding or releasing one more file costs the same however many are held. A
## list would be copied, and a slice of one keeps the file that it left out.
Held : { count : U64, files : Stack }

Stack := [Nothing, Last({ file : File, rest : Stack })]

last_of : Held -> [NoFile, ReadIt(File)]
last_of = |{ files, .. }| match files {
	Last({ file, .. }) => ReadIt(file)
	Nothing => NoFile
}

without_last : Held -> Held
without_last = |{ count, files }| match files {
	Last({ rest, .. }) => { count: count - 1, files: rest }
	Nothing => { count, files }
}

with_files : Held, List(File) -> Held
with_files = |held, files| files.fold(held, |{ count, files: rest }, file| { count: count + 1, files: Last({ file, rest }) })

received : Engine.Received -> List(Engine.Write(_))
received = |{ files, refused }| [cells.held.update(|held| with_files(held, files)), cells.refused.set(refused)]
