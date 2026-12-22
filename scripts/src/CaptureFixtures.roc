import cli.Cmd
import cli.OsStr
import cli.Path
import cli.Random
import cli.Stdout
import CaptureRun
import SpecCase
import TestCost

## Exercise the real SQLite schema, query and judge together. Each run
## starts with a clean database so one broken rule cannot hide another.
CaptureFixtures := [].{
	run! : () => Try(List(Str), _)
	run! = || {
		swift = Path.read_utf8!(Path.utf8("host/observe/ObserveSchema.swift"))?
		schema = match swift.split_on("static let create = \"\"\"") {
			[_, body] => body.split_on("\"\"\"").first() ?? ""
			_ => return Ok(["Could not read the capture schema from ObserveSchema.swift."])
		}
		healthy = Path.read_utf8!(Path.utf8("tests/tool/capture_baseline.sql"))?
		query = Path.read_utf8!(Path.utf8("observatory/queries/gate.sql"))?
		# SQLite may reject a truncated file before the SELECT runs. Use
		# a readable in-memory database as well, to exercise gate.sql's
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
		if integrity.status != Exited(0) or Str.from_utf8_lossy(integrity.stdout_bytes) != "quick_check\tintegrity check failed\n" {
			return Ok(["The capture query must diagnose exactly quick_check for an invalid tick."])
		}
		judge = CaptureRun.query!()?
		cases = [
			("", ""),
			("cost", "UPDATE metadata SET value='2100000000' WHERE key='process_cpu_ns';"),
			("cost", "UPDATE threads SET exited_ns=5100000000 WHERE role='ui';"),
			("quick_check", ""),
			("foreign_key_check", "PRAGMA foreign_keys=OFF; UPDATE turns SET tick_id=2;"),
			("final_state", "UPDATE metadata SET value='open' WHERE key='final_state';"),
			("clean_shutdown", "DELETE FROM metadata WHERE key='clean_shutdown';"),
			("pressure", "UPDATE metadata SET value='drop' WHERE key='pressure';"),
			("recorder_health", "DELETE FROM recorder_health;"),
			("recorder_health", "UPDATE recorder_health SET writer_failed=1;"),
			("recorder_health", "UPDATE recorder_health SET output_limited=1;"),
			("recorder_health", "UPDATE recorder_health SET omitted_events=1;"),
			("gaps", "INSERT INTO gaps VALUES (1,2,'turns',1,1,1,1,0,1);"),
			("family", "DELETE FROM measurement_status WHERE family='logs';"),
			("family", "UPDATE measurement_status SET status='partial' WHERE family='syncs';"),
			("family", "UPDATE measurement_status SET status='partial' WHERE family='sync_work';"),
			("family", "DELETE FROM measurement_status WHERE family='alloc_totals';"),
			("partial", "UPDATE measurement_status SET status='partial' WHERE family='effects';"),
			("mount_turn", "UPDATE turns SET kind='event';"),
			("mount_sync", "UPDATE syncs SET is_mount=0;"),
			("logs", "UPDATE logs SET kind='crashed';"),
			("logs", "UPDATE logs SET kind='expect_failed';"),
			("per-node", "UPDATE findings SET kind='per-node';"),
			("worker", "UPDATE worker_jobs SET outcome='lost-crash';"),
			("worker", "INSERT INTO spec_rules VALUES (1,'jobs','','failed',1,'');"),
			("worker", "UPDATE worker_jobs SET outcome='failed'; INSERT INTO spec_rules VALUES (1,'jobs','','failed',2,'');"),
			("", "UPDATE worker_jobs SET outcome='failed'; INSERT INTO spec_rules VALUES (1,'jobs','','failed',1,'');"),
			("family", "DELETE FROM measurement_status WHERE family='spec_rules';"),
			("", "UPDATE worker_jobs SET outcome='lost-crash'; UPDATE logs SET kind='crashed',thread_id=2; INSERT INTO spec_rules VALUES (1,'jobs','','lost-crash',1,'');"),
			("logs", "UPDATE worker_jobs SET outcome='lost-crash'; UPDATE logs SET kind='crashed'; INSERT INTO spec_rules VALUES (1,'jobs','','lost-crash',1,'');"),
		]
		output = "build/capture-check-${Random.seed_u64!()?.to_str()}"
		Path.create_all!(Path.utf8(output))?
		var $problems = []
		var $number = 0.U64
		for (rule, change) in cases {
			$number = $number + 1
			path = "${output}/${$number.to_str()}.db"
			sql = Str.join_with([schema, healthy, change], "\n")
			created = Cmd.new("/usr/bin/sqlite3").args(["-batch", "-bail", OsStr.from_str(path)]).stdin(Bytes(sql.to_utf8())).run!()?
			if created.status != Exited(0) {
				return Ok(["Could not create ${path} for the capture checks (${Str.from_utf8_lossy(created.stderr_bytes).trim()})."])
			}
			# A truncated copy may fail while SQLite is still reading the
			# schema, before it can return the checks as rows.
			if rule == "quick_check" {
				db = Path.utf8(path)
				pages = Path.read_bytes!(db)?
				Path.write_bytes!(db, pages.take_first(pages.len() // 2))?
			}
			meta = { example: "control", spec: "fixture", capture_path: path }
			if rule == "final_state" {
				# A missing exit summary must not interrupt the sweep. Both a
				# missing file and the incomplete recording need diagnostics.
				incomplete = { example: output, spec: "app.scm", capture_path: path }
				missing = { ..incomplete, capture_path: "${output}/missing.db" }
				for run in [missing, incomplete] {
					if SpecCase.check_peak!(run.capture_path, "").is_ok() {
						$problems = $problems.append("Expected a missing peak in ${run.capture_path}.")
					}
				}
				sweep = CaptureRun.check!([missing, incomplete], Limited(TestCost.spec))?
				match sweep.problems {
					[first, second] if first.contains("empty or missing database") and second.contains("failed the final_state check") => {}
					_ => {
						$problems = $problems.append("Expected both recording diagnostics, got ${Str.inspect(sweep.problems)}.")
					}
				}
			}
			judged = match CaptureRun.check_one!(meta, judge, Limited(TestCost.spec)) {
				Err(message) => [message]
				Ok(report) => report.problems
			}
			expected = match judged {
				[] => rule.is_empty()
				[message] if rule == "cost" => message.starts_with("control/fixture used ") and message.contains(", and the limit is ")
				[message] => !rule.is_empty() and message.starts_with("control/fixture failed the ${rule} check (") and message.ends_with(" in ${path}.")
				_ => Bool.False
			}
			if !expected {
				$problems = $problems.append("Expected ${Str.inspect(rule)} alone for ${path}, got ${Str.inspect(judged)}.")
			}
		}
		if $problems.is_empty() {
			Path.delete_all!(Path.utf8(output))?
			Stdout.line!("Checked ${($number + 1).to_str()} synthetic capture cases against the host schema.")?
		}
		Ok($problems)
	}
}
