app [grants, main] { pf: platform "../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

## One list in an order of its own, with as many rows as the boot storage says, of
## which three move, and then many leave and come back. Its rows can be dragged (README.adoc).
main : Engine.Program(_)
main = Engine.program_store(
	{ storage_keys: [size_key, picked_key] },
	|boot| store.with_initial(cells.steps.rows, steps(size_of(boot))),
	|boot| view(size_of(boot), number(boot, picked_key)),
)

grants = Grants.none

size_key = "ordered-size"

size_of = |boot| number(boot, size_key)

## How many rows "Pick many" selects, for a drag of them all.
picked_key = "ordered-picked"

number = |boot, key| U64.from_str(Engine.boot_storage(boot, key) ?? "") ?? 1000

store = Engine.store(
	Bench,
	{
		steps: Engine.selectable_ordered_table({ rows: Engine.OrderedTable.empty({}), selectable: |_, _| Bool.True }),
		evens: Engine.cell(Bool.False),
	}.Engine.Cells,
)

# TODO(open-top-level)
cells : { steps : Engine.SelectableOrderedTable(_, U64, U64), evens : Engine.Cell(_, Bool) }
cells = store.cells()

steps : U64 -> Engine.OrderedTable(U64, U64)
steps = |size| Engine.OrderedTable.from_list((0.U64).until(size).fold(List.with_capacity(size), |rows, key| rows.append({ key, row: 0 }))) ?? Engine.OrderedTable.empty({})

## Remove one row in 32 in one turn, as "Clear Completed" does. A write that went over the
## whole table, or over the writes before it, would cost the square of the size.
many_gone : U64 -> List([Put(U64, U64, [First, Last, Before(U64), After(U64)]), Move(U64, [First, Last, Before(U64), After(U64)]), Remove(U64)])
many_gone = |size| (0.U64).until(size // 32).fold(List.with_capacity(size // 32), |writes, at| writes.append(Remove(32 * at + 1)))

## Put those rows back where they were, as its Undo does.
many_back : U64 -> List([Put(U64, U64, [First, Last, Before(U64), After(U64)]), Move(U64, [First, Last, Before(U64), After(U64)]), Remove(U64)])
many_back = |size| (0.U64).until(size // 32).fold(List.with_capacity(size // 32), |writes, at| writes.append(Put(32 * at + 1, 0, After(32 * at))))

## A move in sight, one out of sight, and one from the top to the end, which the list then
## shows.
view : U64, U64 -> Engine.Elem(Engine.StoreRoot(_))
view = |size, picked| {
	middle = size // 2
	Ui.vstack(
		{ padding: All(16), spacing: 4, align: Fill, width: Fixed(520) },
		[
			Ui.hstack(
				{ spacing: 6 },
				[
					command("Filter", [cells.evens.update(Bool.not)]),
					command("Move in sight", [cells.steps.rows.update(|rows| rows.move(6, First))]),
					command("Move out of sight", [cells.steps.rows.update(|rows| rows.move(middle, After(middle + 10)))]),
					command("Move to the end", [cells.steps.rows.update(|rows| rows.move(2, Last)), cells.steps.selection.show(2)]),
					command("Remove many", [cells.steps.rows.update(|rows| rows.apply(many_gone(size)))]),
					command("Pick many", [cells.steps.selection.select((0.U64).until(picked).collect())]),
					command("Put many back", [cells.steps.rows.update(|rows| rows.apply(many_back(size)))]),
				],
			),
			Ui.ordered_list(
				{ label: "Bench steps", opening_height: 420 },
				SelectMany({ table: cells.steps, on_move: Handled(Engine.handle(|{ keys, place }| [cells.steps.rows.update(|rows| rows.apply(keys.map(|key| Move(key, place))))])) }),
				{ query: cells.evens.signal(), keep: |evens| |key, _| !evens or key % 2 == 0 },
				|key, step| Ui.table_row({}, [Ui.editable_text(key.map2(step.signal(), |k, changes| if (changes == 0) "Item ${k.to_str()}" else "Item ${k.to_str()} changed ${changes.to_str()}"), { on_commit: Engine.handle(|_| []) })]),
			),
		],
	)
}

command : Str, List(_) -> Engine.Elem(Engine.StoreRoot(_))
command = |caption, writes| Ui.button(Engine.const(caption), { on_press: Engine.does(writes), size: Small })
