## Keep the tasks in a database of the app's own. The page sends the changes,
## `logic/Todos.roc` has the statements, and only these jobs touch the disk.
import logic.Todos
import pf.Sqlite
import pf.Worker

## The two jobs that use the database.
Shelf := [].{

	# tag::todo-jobs[]
	## Read the tasks in the user's order, when the app starts.
	load : Worker.Task({}, Sqlite.Rows, Str)
	load = Worker.task({
		name: "todos/load",
		# A quit waits, for the tasks that were added before this one's answer.
		on_quit: Finish,
		run!: |{}| {
			var $rows = []
			for! piece in open!({})?.pieces({ sql: Todos.every_task }) {
				$rows = $rows.concat((piece ? words).to_list())
			}
			Ok(Sqlite.Rows.from_list($rows))
		},
	})

	## Make the changes in one transaction, so that all of them are kept or none.
	## A quit waits for this job, and for the changes that waited for it.
	save : Worker.Task(List(Todos.Save), {}, Str)
	save = Worker.task({
		name: "todos/save",
		on_quit: Finish,
		run!: |saves| open!({})?.transaction!(
			|db| {
				for change in saves {
					for { sql, rows } in Todos.to_batches(change) {
						_ = db.execute_each!({ sql, rows: rows.iter() })?
					}
				}
				Ok({})
			},
		).map_err(
			|problem| match problem {
				Db(error) | User(error) => words(error)
			},
		),
	})
	# end::todo-jobs[]
}

open! : {} => Try(Sqlite.Db, Str)
open! = |{}| {
	db = Sqlite.open_app_db!({ name: "todos" }) ? |_| "The tasks can't be opened."
	for statement in Todos.schema {
		_ = db.execute!({ sql: statement }) ? words
	}
	Ok(db)
}

words : Sqlite.QueryError -> Str
words = |problem| match problem {
	Sql({ code, .. }) if code % 256 == 13 => "The disk is full."
	_ => "The tasks can't be read or written."
}
