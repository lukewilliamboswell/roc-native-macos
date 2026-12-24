## Check files in worker jobs. The jobs own the rows, in a database that goes with the
## app, and the page has only the totals and the rows in sight. The statements are in
## `logic/Results.roc`.
import logic.Digest
import logic.Results
import logic.Sums
import logic.Verdict
import pf.Engine exposing [File]
import pf.Files
import pf.Sqlite
import pf.Ui
import pf.Worker

## The tasks that the page asks for. Each opens the database of the run by itself.
Checks := [].{

	Failure : [
		## Clear began another round, and nothing of this one counts.
		Over,
		NotListed(Files.ListError),
		NotKept(Str),
	]

	## What to check: files that arrived together, or everything in a folder.
	Source : [Dropped(List(File)), Chosen(Files.Folder)]

	# tag::check-files[]
	## Give every file a row, and then its digest, a few files at a time. Files are looked for
	## some thousands ahead, so that the size of most folders is known before the first
	## digest. Each report says how many bytes have been read, and also that the page may
	## look at its rows again. The answer is the names of the checksum lists at the top of
	## the folder.
	check : Worker.Task({ run : Results.Run, source : Source }, List(Str), Failure)
	check = Worker.task({
		name: "checksum/check",
		run!: |{ run, source }| {
			db = open!()?
			var $unseen = found_in!(source)
			var $has_more = Bool.True
			var $ahead = 0.U64
			var $batches = []
			var $lists = []
			var $size = 0.U64
			var $done = 0.U64
			while $has_more or !$batches.is_empty() {
				if $has_more and $ahead < 4096 {
					match Stream.next!($unseen) {
						Done => {
							$has_more = Bool.False
						}
						Skip({ rest }) => {
							$unseen = rest
						}
						One({ item, rest }) => {
							found = item ? |why| NotListed(why)
							$batches = $batches.concat(in_round!(db, run, 0, |open| add!(open, found))?)
							$ahead = $ahead + found.items.len()
							$size = $size + size_of(found.items)
							$lists = $lists.concat(found.lists)
							$unseen = rest
						}
					}
				} else {
					match $batches {
						[] => {}
						[batch, .. as others] => {
							digest!(db, run, batch, { before: $done, total: if ($has_more) Unknown else Known($size) })?
							$done = $done + size_of(batch.map(|{ item, .. }| item))
							$ahead = $ahead - batch.len()
							$batches = others
						}
					}
				}
				Worker.report_progress!({ done: $done, total: if ($has_more) Unknown else Known($size) })
			}
			match source {
				Dropped(_) => {}
				Chosen(_) => {
					in_round!(db, run, 0, |open| do!(open, [Results.walked]))?
					seek!(db, run, 0)?
				}
			}
			Ok($lists)
		},
	})

	# end::check-files[]

	## What to compare the files with.
	Expected : [Nothing, Pasted(Str), Listed(File), InFolder(Files.Folder, Str)]

	ListProblem : [Fine, Unreadable, Invalid(Sums.Error)]

	# tag::file-sums[]
	## Compare with something else, and judge every row again. The file is read 64 KiB at a
	## time, before anything changes. A list that can't be read leaves nothing to compare
	## with. No transaction takes more than some rows, so the other jobs hardly wait.
	compare : Worker.Task({ run : Results.Run, number : U64, expected : Expected }, ListProblem, Failure)
	compare = Worker.task({
		name: "checksum/compare",
		run!: |{ run, number, expected }| {
			db = open!()?
			(against, problem) = match expected {
				Nothing => ("nothing", Fine)
				Pasted(digest) => (digest, Fine)
				Listed(_) | InFolder(_, _) => match read_list!(db, run, number, expected) {
					Ok({}) => ("list", Fine)
					Err(Bad(why)) => ("nothing", why)
					Err(Stopped(why)) => return Err(why)
				}
			}
			last = in_round!(
				db,
				run,
				number,
				|open| {
					do!(open, Results.compare_with(number, against))?
					last_id!(open, Rows)
				},
			)?
			in_parts!(last, |range| in_round!(db, run, number, |open| do!(open, Results.judge(range))))?
			seek!(db, run, number)?
			while in_round!(db, run, number, |open| do_one!(open, Results.forget(number)))? > 0 {}
			Ok(problem)
		},
	})

	# end::file-sums[]

	Page : { totals : Verdict.Totals, list : Ui.ListPage(Results.Question, Verdict.Row) }

	# tag::read-rows[]
	## The rows that the list wants, with the totals of the same moment.
	look : Worker.Task({ run : Results.Run, question : Results.Question, window : Engine.Window }, Page, Failure)
	look = Worker.task({
		name: "checksum/look",
		run!: |{ run, question, window }| {
			db = open!()?
			{ sql, params } = Results.look(run, question, window)
			found = db.query!({ sql, params }) ? not_kept
			{ totals, start, rows } = Results.page(found.rows.to_list())
			total = if (question.only_problems) Verdict.problems(totals) else Verdict.files(totals) + totals.missing + totals.unseen
			Ok({ totals, list: { question, version: totals.version, total, start, rows } })
		},
	})

	# end::read-rows[]

	## Read the rows a piece at a time and append them to a file, so the report can have
	## any length. All pieces are of one moment, whatever other jobs write meanwhile.
	report : Worker.Task(Results.Run, File, [NotBuilt])
	report = Worker.task({
		name: "checksum/report",
		run!: |run| {
			db = open!() ? |_| NotBuilt
			out = Files.build!({ name: "Checksums.csv", mime: Mime("text/csv") })
			out.append!(Verdict.to_csv([Verdict.report_header]) ? |_| NotBuilt) ? |_| NotBuilt
			{ sql, params } = Results.all(run)
			var $is_empty = Bool.True
			for! piece in db.pieces({ sql, params }) {
				rows = (piece ? |_| NotBuilt).to_list().keep_oks(Results.row)
				bytes = Verdict.to_csv(rows.map(Verdict.report_line)) ? |_| NotBuilt
				out.append!(bytes) ? |_| NotBuilt
				$is_empty = Bool.False
			}
			if ($is_empty) Err(NotBuilt) else Ok(out.finish!())
		},
	})

	## Open a file of a folder again, to show it in Finder or in Quick Look.
	find : Worker.Task({ folder : Files.Folder, path : Str }, File, Files.OpenError)
	find = Worker.task({ name: "checksum/find", run!: |{ folder, path }| folder.open_file!(path) })
}

open! : () => Try(Sqlite.Db, Checks.Failure)
open! = || {
	db = Sqlite.open_temporary_db!({ name: "results" }) ? |_| NotKept("The database for the results could not be opened.")
	for sql in Results.schema {
		_ = db.execute!({ sql: sql }) ? not_kept
	}
	Ok(db)
}

not_kept : Sqlite.QueryError -> Checks.Failure
not_kept = |problem| match problem {
	Sql({ code, .. }) if code % 256 == 13 => NotKept("The disk is full. Free some space, press Clear and try again.")
	_ => NotKept("The results could not be kept. Press Clear and try again.")
}

# tag::check-round[]
## Write in the round of this job, or not at all. Clear only raises the number: the first
## job of the new round empties the tables, and a job of an earlier one that is still at
## work finds that its round is over. A job that compares gives the number of its list,
## and is over when there is a newer one.
in_round! : Sqlite.Db, Results.Run, U64, (Sqlite.Db => Try(a, Checks.Failure)) => Try(a, Checks.Failure)
in_round! = |db, run, list, body!| {
	var $tries = 6.U64
	while Bool.True {
		written = db.transaction!(
			|open| {
				enter!(open, run, list)?
				body!(open)
			},
		)
		match written {
			Ok(value) => return Ok(value)
			Err(User(why)) => return Err(why)
			# Another job has been writing for ten seconds.
			Err(Db(StillBusy(_))) if $tries > 1 => {
				$tries = $tries - 1
			}
			Err(Db(why)) => return Err(not_kept(why))
		}
	}
}

enter! : Sqlite.Db, Results.Run, U64 => Try({}, Checks.Failure)
enter! = |db, run, list| {
	held = db.query!({ sql: Results.held }) ? not_kept
	match Results.standing(held.rows.to_list(), run, list) {
		Current => Ok({})
		Later => do!(db, Results.begin(run))
		Over => Err(Over)
	}
}

# end::check-round[]

do! : Sqlite.Db, List(Results.Statement) => Try({}, Checks.Failure)
do! = |db, statements| {
	for one in statements {
		_ = do_one!(db, one)?
	}
	Ok({})
}

do_one! : Sqlite.Db, Results.Statement => Try(U64, Checks.Failure)
do_one! = |db, { sql, params }| db.execute!({ sql, params }).map_ok(|{ rows_affected, .. }| rows_affected).map_err(not_kept)

last_id! : Sqlite.Db, [Rows, Listed] => Try(U64, Checks.Failure)
last_id! = |db, table| {
	result = db.query!({ sql: Results.last_id(table) }) ? not_kept
	match result.rows.to_list() {
		[[Int(id)]] => Ok(id.to_u64_wrap())
		_ => Ok(0)
	}
}

## Do something for all ids up to the last, 1,024 at a time.
in_parts! : U64, (Results.Ids => Try({}, Checks.Failure)) => Try({}, Checks.Failure)
in_parts! = |last, part!| {
	var $after = 0.U64
	while $after < last {
		part!({ after: $after, last: $after + 1024 })?
		$after = $after + 1024
	}
	Ok({})
}

## Look in the folder for what the list names.
seek! : Sqlite.Db, Results.Run, U64 => Try({}, Checks.Failure)
seek! = |db, run, list| in_parts!(last_id!(db, Listed)?, |range| in_round!(db, run, list, |open| do!(open, Results.seek(range))))

## A file to check. One of a folder is opened when its turn comes, because an app can
## hold only so many files open.
Item : { name : Str, size : U64, place : [Given(File), In(Files.Folder)] }

## What a job found together. A link is listed and not followed. `lists` are the checksum lists at the top of the folder,
## `unopened` the folders that can't be read, and `left_out` counts what has no digest.
Found : { items : List(Item), links : List(Str), lists : List(Str), unopened : List(Str), left_out : U64 }

Batch : List({ id : U64, item : Item })

found_in! : Checks.Source => Stream(Try(Found, Files.ListError))
found_in! = |source| match source {
	Dropped(files) => {
		items = files.map(|file| { name: file.name(), size: file.size(), place: Given(file) })
		Stream.custom(Bool.False, Ok(1), |is_done| if (is_done) Err(NoMore) else Ok((Ok({ ..nothing_found, items }), Bool.True)))
	}
	Chosen(folder) => walked(folder)
}

add! : Sqlite.Db, Found => Try(List(Batch), Checks.Failure)
add! = |db, { items, links, lists, unopened, left_out }| {
	after = last_id!(db, Rows)?
	files = items.map(
		|{ name, size, place }| [
			match place {
				Given(_) => Int(0)
				In(_) => Int(1)
			},
			Text(name),
			Results.whole(size),
			Null,
		],
	)
	rows = files.concat(links.map(|name| [Int(1), Text(name), Int(0), Text(is_link)]))
	_ = db.execute_each!({ sql: Results.add, rows: rows.map_with_index(|cells, index| [Results.whole(after + 1 + index)].concat(cells)).iter() }) ? not_kept
	_ = db.execute_each!({ sql: Results.set_aside(List), rows: lists.map(|name| [Text(name)]).iter() }) ? not_kept
	_ = db.execute_each!({ sql: Results.set_aside(Unopened), rows: unopened.map(|path| [Text("${path}/")]).iter() }) ? not_kept
	do!(db, [Results.count({ after, last: after + rows.len() }), Results.leave_out(left_out + unopened.len())])?
	Ok(batches(items.map_with_index(|item, index| { id: after + 1 + index, item })))
}

is_link : Str
is_link = "A link, so choose the file that it leads to"

## A few files at a time, so that the page hears of many small ones together and of a
## large one by itself.
batches : Batch -> List(Batch)
batches = |waiting| {
	var $all = []
	var $batch = []
	var $bytes = 0.U64
	for one in waiting {
		$batch = $batch.append(one)
		$bytes = $bytes + one.item.size
		if $batch.len() == 64 or $bytes >= 16_777_216 {
			$all = $all.append($batch)
			$batch = []
			$bytes = 0
		}
	}
	if ($batch.is_empty()) $all else $all.append($batch)
}

size_of : List(Item) -> U64
size_of = |items| items.fold(0, |sum, item| sum + item.size)

digest! : Sqlite.Db, Results.Run, Batch, { before : U64, total : [Known(U64), Unknown] } => Try({}, Checks.Failure)
digest! = |db, run, batch, { before, total }| {
	var $cells = []
	var $done = before
	for { id, item } in batch {
		(digest, problem) = match digest_of!(item, { before: $done, total }) {
			Ok(text) => (Text(text), Null)
			Err(why) => (Null, Text(why))
		}
		$cells = $cells.append([Results.whole(id), digest, problem])
		$done = $done + item.size
	}
	settled = $cells
	first = batch.first() ?? crash "A batch has files."
	last = batch.last() ?? crash "A batch has files."
	in_round!(
		db,
		run,
		0,
		|open| {
			_ = open.execute_each!({ sql: Results.settle, rows: settled.iter() }) ? not_kept
			do!(open, Results.judge({ after: first.id - 1, last: last.id }))
		},
	)
}

# tag::file-hash[]
## The host reads the file that was chosen, even when it has moved. It refuses one that
## changed, because the digest would describe neither version. It says how far it has come
## with a large one.
digest_of! : Item, { before : U64, total : [Known(U64), Unknown] } => Try(Str, Str)
digest_of! = |{ name, place, .. }, job| {
	file = match place {
		Given(held) => held
		In(folder) => folder.open_file!(name) ? unopened_file
	}
	bytes = file.sha256_with_progress!(job) ? |_| "Changed or unreadable"
	digest = Digest.from_bytes(bytes) ? |_| "Could not be read"
	Ok(digest.to_str())
}

# end::file-hash[]

unopened_file : Files.OpenError -> Str
unopened_file = |why| match why {
	NotFound => "Gone since the folder was read"
	NotPermitted => "Not permitted"
	IsLink => is_link
	_ => "Could not be opened"
}

# tag::read-folder[]
## A folder that is being read. The folders that are yet to be read wait as paths, because
## an app can hold only so many open.
Walk : { unread : List(Str), reading : [NoFolder, Inside(Str, Stream(Try(Files.Entries, Files.ListError)))] }

## What is in a folder and in every folder in it, a piece at a time.
walked : Files.Folder -> Stream(Try(Found, Files.ListError))
walked = |folder| Stream.custom({ unread: [""], reading: NoFolder }, Err(Unknown), |walk| step!(folder, walk))

step! : Files.Folder, Walk => Try((Try(Found, Files.ListError), Walk), [NoMore])
step! = |folder, { unread, reading }| match reading {
	NoFolder => match unread {
		[] => Err(NoMore)
		[.. as others, path] => match if (path.is_empty()) Ok(folder) else folder.open_folder!(path) {
			# Publishers list hidden files too.
			Ok(inside) => step!(folder, { unread: others, reading: Inside(path, inside.entries({ hidden: List })) })
			# A folder that can't be opened doesn't stop the others.
			Err(_) => Ok((Ok({ ..nothing_found, unopened: [path] }), { unread: others, reading: NoFolder }))
		}
	}
	Inside(path, entries) => match Stream.next!(entries) {
		Done => step!(folder, { unread, reading: NoFolder })
		Skip({ rest }) => step!(folder, { unread, reading: Inside(path, rest) })
		One({ item: Ok(piece), rest }) => {
			folders = piece.list.keep_if(|entry| entry.kind == Folder).map(|entry| join(path, entry.name))
			Ok((Ok(sorted(folder, path, piece)), { unread: unread.concat(folders), reading: Inside(path, rest) }))
		}
		One({ item: Err(why), .. }) => Ok((if (path.is_empty()) Err(why) else Ok({ ..nothing_found, unopened: [path] }), { unread, reading: NoFolder }))
	}
}

# end::read-folder[]

nothing_found : Found
nothing_found = { items: [], links: [], lists: [], unopened: [], left_out: 0 }

join : Str, Str -> Str
join = |path, name| if (path.is_empty()) name else "${path}/${name}"

## A list at the top is for comparing. A device or a socket has no digest.
sorted : Files.Folder, Str, Files.Entries -> Found
sorted = |folder, path, { list, unreadable, .. }| list.fold(
	{ ..nothing_found, left_out: unreadable },
	|held, { name, kind, .. }| match kind {
		File(_) if path.is_empty() and Sums.is_list(name) => { ..held, lists: held.lists.append(name) }
		File({ size }) => { ..held, items: held.items.append({ name: join(path, name), size, place: In(folder) }) }
		Link => { ..held, links: held.links.append(join(path, name)) }
		Other => { ..held, left_out: held.left_out + 1 }
		Folder => held
	},
)

## Put the lines of a list in the database, under its number. Nothing is compared with
## them yet.
read_list! : Sqlite.Db, Results.Run, U64, Checks.Expected => Try({}, [Bad(Checks.ListProblem), Stopped(Checks.Failure)])
read_list! = |db, run, number, expected| {
	file = match expected {
		Listed(held) => held
		InFolder(folder, name) => folder.open_file!(name) ? |_| Bad(Unreadable)
		_ => return Err(Bad(Unreadable))
	}
	keep! = |found| {
		cells = found.map(|{ path, base, digest }| [Results.whole(number), Text(path), Text(base), Text(digest.to_str())])
		in_round!(db, run, number, |open| open.execute_each!({ sql: Results.list, rows: cells.iter() }).map_ok(|_| {}).map_err(not_kept)).map_err(|why| Stopped(why))
	}
	var $reader = Sums.Reader.start
	for! chunk in file.chunks() {
		bytes = chunk ? |_| Bad(Unreadable)
		(found, reader) = $reader.read(bytes) ? |why| Bad(Invalid(why))
		keep!(found)?
		$reader = reader
	}
	keep!($reader.finish() ? |why| Bad(Invalid(why)))
}
