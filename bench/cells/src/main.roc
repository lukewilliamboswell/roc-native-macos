app [grants, main] { pf: platform "../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

## One store of 64 cells in one record, to show what a write costs by where its
## cell stands (README.adoc). `Write` writes the last of as many cells as the
## boot storage says, and `Write the first` the first of all.
main : Engine.Program(_)
main = Engine.program_store({ storage_keys: [size_key] }, |_| store, |boot| view(U64.from_str(Engine.boot_storage(boot, size_key) ?? "") ?? 64))

grants = Grants.none

size_key = "cells-count"

## Eight cells before those of `rest`, in one record with them. The record
## builder nests to the right as this does, so the store is the same as that of
## one record with a field for each cell.
before = |rest| {
	a: Engine.cell(0.U64),
	b: Engine.cell(0.U64),
	c: Engine.cell(0.U64),
	d: Engine.cell(0.U64),
	e: Engine.cell(0.U64),
	f: Engine.cell(0.U64),
	g: Engine.cell(0.U64),
	h: Engine.cell(0.U64),
	rest,
}.Engine.Cells.map(|x| [x.a, x.b, x.c, x.d, x.e, x.f, x.g, x.h].concat(x.rest))

last_eight = {
	a: Engine.cell(0.U64),
	b: Engine.cell(0.U64),
	c: Engine.cell(0.U64),
	d: Engine.cell(0.U64),
	e: Engine.cell(0.U64),
	f: Engine.cell(0.U64),
	g: Engine.cell(0.U64),
	h: Engine.cell(0.U64),
}.Engine.Cells.map(|x| [x.a, x.b, x.c, x.d, x.e, x.f, x.g, x.h])

store = Engine.store(Bench, before(before(before(before(before(before(before(last_eight))))))))

# TODO(open-top-level)
cells : List(Engine.Cell(_, U64))
cells = store.cells()

view : U64 -> Engine.Elem(Engine.StoreRoot(_))
view = |count| {
	first = cells.first() ?? crash "The store has 64 cells"
	last = cells.get(count - 1) ?? crash "The store has only 64 cells"
	Ui.vstack(
		{ padding: All(16), align: Leading },
		[
			Ui.button("Write", { on_press: Engine.does([last.update(|n| n + 1)]) }),
			Ui.button("Write the first", { on_press: Engine.does([first.update(|n| n + 1)]) }),
			Ui.text(last.signal().map2(first.signal(), |a, b| "Written ${a.to_str()} and ${b.to_str()} times"), {}),
		],
	)
}
