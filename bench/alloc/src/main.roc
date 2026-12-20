app [grants, main] { pf: platform "../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui
import pf.Worker

grants = Grants.use([Grants.workers])

main : Engine.Program
main = Engine.program_boot(
	{ storage_keys: ["alloc-iterations"] },
	|boot| {
		iterations = U64.from_str(Engine.boot_storage(boot, "alloc-iterations") ?? "") ?? 4000
		questions = (0.U64).until(8).fold([], |jobs, shard| jobs.append({ init: shard, input: iterations }))
		Worker.gather(
			churn,
			Engine.const(questions),
			|gathered|
				Ui.text(
					gathered.map(
						|result| match result.all.answered() {
							Ok(checksums) => "Completed ${checksums.len().to_str()} shards (checksum ${checksums.fold(0, U64.plus).to_str()})"
							Err(_) => "Allocating"
						},
					),
					{},
				),
		)
	},
).with_workers([cache.registration([churn.registration()])])

## Each worker keeps a private 256 KiB lookup table. Distinct shard keys
## keep the prepared tables on separate workers, ready for more jobs.
cache : Worker.Preparation(U64, List(U64), Worker.Never)
cache = Worker.preparation({
	name: "bench/alloc/cache",
	prepare!: |shard| Ok((0.U64).until(32768).fold(List.with_capacity(32768), |table, i| table.append(i + shard))),
})

churn : Worker.PreparedTask(U64, List(U64), U64, U64, Worker.Never)
churn = cache.task({ name: "bench/alloc/churn", run!: |table, iterations| Ok(work(table, iterations)) })

## Each iteration uses the table to size and fill short-lived scratch
## storage. The answer depends on the scratch data from every iteration.
work : List(U64), U64 -> U64
work = |table, iterations| (0.U64).until(iterations).fold(
	0,
	|sum, i| {
		entry = table.get(i % table.len()) ?? 0
		width = 4 + entry % 16
		scratch = List.repeat(entry, width).append(i)
		sum + (scratch.get(entry % (width + 1)) ?? 0)
	},
)
