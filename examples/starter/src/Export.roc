import pf.Engine exposing [Elem, File]
import pf.Files
import pf.Worker
import logic.Library
import Store

## Build the preset's JSON file in a worker and return its `File` handle.
## The page sends the name and text, then offers the finished file to the
## save panel. Follow this path when adding a task:
##
## 1. Declare the task here and register it in `main.roc`.
## 2. Ask for a job from an effect site, as `Export.site` does.
## 3. Turn the answer into writes in `Store`, then offer the file for saving
##    and say how that went (`Export.saving`).
##
## For a task that reads a file, see `Words.read` and `Editor.load`.
## https://lukewilliamboswell.github.io/roc-native-macos/services.html#workers
Export := [].{

	## What a job is given: the preset's name and its file's text.
	Job : { name : Str, text : Str }

	## The task. Its name is namespaced and unversioned; two tasks with one
	## name are an error.
	# tag::export-task[]
	task : Worker.Task(Job, File, [TooLarge])
	task = Worker.task({ name: "app.example/export-preset", run!: Export.build! })
	# end::export-task[]

	## The job: a JSON file named for the preset, holding its text.
	build! : Job => Try(File, [TooLarge])
	build! = |{ name, text }| {
		out = Files.build!({ name: "${Library.slug(name)}.json", mime: Mime("application/json") })
		out.append!(text.to_utf8())?
		Ok(out.finish!())
	}

	## The site that asks for a job whenever Export… is pressed
	## (`Store.export_asked`), and passes the file it built on
	## (`Store.exported`). `Engine.watch_latest` cancels a job still running
	## when Export… is pressed again.
	site : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	site = ||
		Engine.watch_latest(
			Store.cells.presets.exporting.signal(),
			|exporting|
				match exporting {
					Building({ name, text, serial: _ }) => [Export.task.ask({ name, text })]
					NotExporting => []
				},
			Engine.react(|_, answer| Store.exported(answer)),
		)

	## The site that offers each exported file to the save panel, and says
	## whether it was saved. Every post is a new value, so each export saves.
	saving : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	saving = ||
		Engine.on_post(
			Store.cells.presets.saving.signal(),
			|file| [Files.save_file(file, { suggested_name: file.name() })],
			Engine.react(|_, answer| Store.export_saved(answer)),
		)
}
