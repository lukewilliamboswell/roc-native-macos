## Keep the tasks in a database of the app's own. The page sends the changes,
## `logic/Todos.roc` has the statements, and only these jobs touch the disk.
import logic.Reminders
import logic.Todos
import pf.Sqlite
import pf.Worker

## The jobs that use the database.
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

	# tag::reminder-job[]
	## Compare the notifications that macOS holds with the reminders of the saved tasks.
	plan : Worker.Task(Reminders.Question, Reminders.Plan, Str)
	plan = Worker.task({
		name: "todos/reminders",
		on_quit: Finish,
		run!: |question| {
			db = open!({})?
			find! = |{ sql, params }| {
				var $rows = []
				for! found in db.rows({ sql, params }) {
					$rows = $rows.append(found ? words)
				}
				Ok($rows)
			}
			# On a full disk these can be missing. The search then takes longer.
			for statement in Reminders.schema {
				_ = db.execute!({ sql: statement })
			}
			kept = Reminders.read_last(find!(Reminders.last_kept) ?? []) ? unreadable
			told = match question.told {
				Known(last) => last
				Unknown => kept
			}
			next = find!(Reminders.next_tasks(question))?
			shown = find!(Reminders.shown_tasks(question))?
			missed = find!(Reminders.missed_tasks(question, told))?
			made = Reminders.plan(question, { next, shown, missed }, told) ? unreadable
			# What macOS is asked to post counts only once it has it (`keep`).
			safe = if (Reminders.posts(made)) made.before else made.last
			if safe != kept {
				{ sql, params } = Reminders.keep_last(safe)
				_ = db.execute!({ sql, params })
			}
			Ok(made)
		},
	})

	## Keep how far the user has been told, once macOS has made the changes.
	keep : Worker.Task(Reminders.Made, {}, Str)
	keep = Worker.task({
		name: "todos/keep-reminders",
		on_quit: Finish,
		run!: |made| open!({})?.transaction!(
			|db| {
				for { sql, params } in Reminders.keep_made(made) {
					_ = db.execute!({ sql, params })?
				}
				Ok({})
			},
		).map_err(
			|problem| match problem {
				Db(error) | User(error) => words(error)
			},
		),
	})
	# end::reminder-job[]
}

open! : {} => Try(Sqlite.Db, Str)
open! = |{}| {
	db = Sqlite.open_app_db!({ name: "todos" }) ? |_| "The tasks can't be opened."
	for statement in Todos.schema {
		_ = db.execute!({ sql: statement }) ? words
	}
	Ok(db)
}

unreadable : [NotATask] -> Str
unreadable = |_| "A reminder can't be read."

words : Sqlite.QueryError -> Str
words = |problem| match problem {
	Sql({ code, .. }) if code % 256 == 13 => "The disk is full."
	_ => "The tasks can't be read or written."
}
