import cli.Cmd
import cli.Env
import cli.OsStr
import cli.Path
import cli.Random
import cli.Stdout
import CaptureTimes
import SpecCase
import SpecFile
import SpecRun

## Exercise the real SQLite schema, queries and the tool's judge together. Each
## case starts with a clean database so one broken rule cannot hide another.
CaptureFixtures := [].{

	## `version` is the capture schema's.
	run! : Str => Try(List(Str), _)
	run! = |version| {
		swift = Path.read_utf8!(Path.utf8("host/observe/ObserveSchema.swift"))?
		schema = match swift.split_on("static let create = \"\"\"") {
			[_, body] => body.split_on("\"\"\"").first() ?? ""
			_ => return Ok(["Could not read the capture schema from ObserveSchema.swift."])
		}
		healthy = Path.read_utf8!(Path.utf8("tests/tool/capture_baseline.sql"))?.concat("INSERT INTO metadata VALUES ('schema_version','${version}');\n")
		query = Path.read_utf8!(Path.utf8("observatory/queries/checks.sql"))?
		# SQLite may reject a truncated file before the SELECT runs. Use
		# a readable in-memory database as well, to exercise checks.sql's
		# predicate independently of the shell's file-open diagnostics.
		inconsistent = Str.join_with(
			[
				schema,
				healthy,
				"PRAGMA ignore_check_constraints=ON;",
				"UPDATE ticks SET kind='not-a-tick';",
				"PRAGMA ignore_check_constraints=OFF;",
				query,
			],
			"\n",
		)
		integrity = Cmd.new("/usr/bin/sqlite3")
			.args(["-batch", "-bail", "-tabs", ":memory:"])
			.stdin(Bytes(inconsistent.to_utf8())).run!()?
		if integrity.status != Exited(0) or Str.from_utf8_lossy(integrity.stdout_bytes) != "quick_check\tIts recording fails the integrity check of SQLite.\n" {
			return Ok(["The capture query must diagnose exactly quick_check for an invalid tick."])
		}
		# Each change, and how the one sentence that fails it starts.
		cases = [
			("", ""),
			("SQLite query", ""),
			("Its recording has a row", "PRAGMA foreign_keys=OFF; UPDATE turns SET tick_id=2;"),
			("Its recording did not end, and its final state is open.", "UPDATE metadata SET value='open' WHERE key='final_state';"),
			("Its app did not shut down", "DELETE FROM metadata WHERE key='clean_shutdown';"),
			("2 of 9 nodes that the engine removed are still in memory", "UPDATE metadata SET value='2' WHERE key='nodes_kept';"),
			("Its recording does not say whether the nodes", "DELETE FROM metadata WHERE key='nodes_kept';"),
			("Its recording was made without", "UPDATE metadata SET value='drop' WHERE key='pressure';"),
			("Its recorder left no record", "DELETE FROM recorder_health;"),
			("Its recorder could not write", "UPDATE recorder_health SET writer_failed=1;"),
			("Its recorder reached the size", "UPDATE recorder_health SET output_limited=1;"),
			("Its recorder left out 1 events.", "UPDATE recorder_health SET omitted_events=1;"),
			("Its recording lost events.", "INSERT INTO gaps VALUES (1,2,'turns',1,1,1,1,0,1);"),
			("Its recording cannot be judged, because logs is missing.", "DELETE FROM measurement_status WHERE family='logs';"),
			("Its recording cannot be judged, because syncs is partial.", "UPDATE measurement_status SET status='partial' WHERE family='syncs';"),
			("Its recording cannot be judged, because sync_work is partial.", "UPDATE measurement_status SET status='partial' WHERE family='sync_work';"),
			("Its recording cannot be judged, because findings is not recorded.", "UPDATE measurement_status SET status='not_recorded' WHERE family='findings';"),
			("Its recording cannot be judged, because alloc_totals is missing.", "DELETE FROM measurement_status WHERE family='alloc_totals';"),
			("Its recording cannot be judged, because request_work is missing.", "DELETE FROM measurement_status WHERE family='request_work';"),
			("Its recording cannot be judged, because spec_rules is missing.", "DELETE FROM measurement_status WHERE family='spec_rules';"),
			("Its recording holds only a part of effects.", "UPDATE measurement_status SET status='partial' WHERE family='effects';"),
			("No turn started its app.", "UPDATE turns SET kind='event';"),
			("Its app never filled a window.", "UPDATE syncs SET is_mount=0;"),
			("Its app crashed with the message: at a b", "UPDATE logs SET kind='crashed', message='at a' || char(10) || 'b';"),
			("An `expect` in its app failed.", "UPDATE logs SET kind='expect_failed';"),
			("work at ", "INSERT INTO findings VALUES (1,1,'per-node','attr-apply',300,256);"),
			("The number of worker jobs that ended as lost-crash is 1, and the spec expects 0.", "UPDATE worker_jobs SET outcome='lost-crash';"),
			("The number of worker jobs that ended as failed is 0, and the spec expects 1.", "INSERT INTO spec_rules VALUES (1,'jobs','','failed',1,'');"),
			("The number of worker jobs that ended as failed is 1, and the spec expects 2.", "UPDATE worker_jobs SET outcome='failed'; INSERT INTO spec_rules VALUES (1,'jobs','','failed',2,'');"),
			("", "UPDATE worker_jobs SET outcome='failed'; INSERT INTO spec_rules VALUES (1,'jobs','','failed',1,'');"),
			("", "UPDATE worker_jobs SET outcome='lost-crash'; UPDATE logs SET kind='crashed',thread_id=2; INSERT INTO spec_rules VALUES (1,'jobs','','lost-crash',1,'');"),
			("Its app crashed.", "UPDATE worker_jobs SET outcome='lost-crash'; UPDATE logs SET kind='crashed'; INSERT INTO spec_rules VALUES (1,'jobs','','lost-crash',1,'');"),
			# Only findings.sql reads this table, after the other answers.
			("SQLite query \"findings\" failed", "DROP TABLE idle_work;"),
			("The spec changed after it was recorded", "UPDATE spec_rules SET measure='other' WHERE rule='digest';"),
		]
		# The judge reads the spec's file, so the recordings name a real one.
		(example, spec) = ("examples/counter", "tests/specs/increment.scm")
		parsed = match SpecRun.load!("${example}/${spec}")?.parsed {
			Ok(good) => good
			Err(problem) => return Ok([SpecFile.located("${example}/${spec}", problem)])
		}
		digest = "INSERT INTO spec_rules VALUES (0,'digest','','${SpecFile.digest(parsed)}',1,'');"
		root = Env.cwd!()?.display()
		output = "${root}/build/capture-check-${Random.seed_u64!()?.to_str()}"
		Path.create_all!(Path.utf8(output))?
		var $problems = []
		var $runs = []
		for (expected, change) in cases {
			path = "${output}/${$runs.len().to_str()}.db"
			sql = Str.join_with([schema, healthy, digest, change], "\n")
			created = Cmd.new("/usr/bin/sqlite3").args(["-batch", "-bail", OsStr.from_str(path)]).stdin(Bytes(sql.to_utf8())).run!()?
			if created.status != Exited(0) {
				return Ok(["Could not create ${path} for the capture checks (${Str.from_utf8_lossy(created.stderr_bytes).trim()})."])
			}
			# A truncated copy may fail while SQLite is still reading the
			# schema, before it can return the checks as rows.
			if expected == "SQLite query" {
				db = Path.utf8(path)
				pages = Path.read_bytes!(db)?
				Path.write_bytes!(db, pages.take_first(pages.len() // 2))?
			}
			$runs = $runs.append((expected, { example, spec, capture_path: path }))
		}
		missing = { example, spec, capture_path: "${output}/missing.db" }
		# A missing exit summary needs a diagnostic too.
		if SpecCase.check_peak!(missing.capture_path, "").is_ok() {
			$problems = $problems.append("Expected a missing peak in ${missing.capture_path}.")
		}
		# One that cannot be read must not keep the others from being judged.
		$runs = $runs.prepend(("The capture ", missing))
		for ((expected, run), { problems, .. }) in $runs.map2(CaptureTimes.judgements!($runs.map(|(_, run)| run))?, |case, said| (case, said)) {
			agrees = match problems {
				[] => expected.is_empty()
				[text] => !expected.is_empty() and text.starts_with(expected)
				_ => Bool.False
			}
			if !agrees {
				$problems = $problems.append("Expected ${Str.inspect(expected)} alone for ${run.capture_path}, got ${Str.inspect(problems)}.")
			}
		}
		if $problems.is_empty() {
			Path.delete_all!(Path.utf8(output))?
			Stdout.line!("Checked ${($runs.len() + 1).to_str()} synthetic capture cases against the host schema.")?
		}
		Ok($problems)
	}
}
