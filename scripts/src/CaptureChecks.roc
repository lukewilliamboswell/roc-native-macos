import cli.Cmd
import cli.Env
import cli.OsStr
import cli.Path
import cli.Random
import Repo
import SpecRun
import Validate

CaptureChecks := [].{
	run! : [Gate, Full] => Try({}, Str)
	run! = |mode| {
		root = Env.cwd!().map_ok(Path.display) ? |_| "Could not find the checkout directory."
		nonce = Random.seed_u64!() ? |_| "Could not choose a capture test directory."
		dir = "${root}/${Validate.output_dir}/run-${nonce.to_str()}"
		Validate.create_dir!(dir)?
		plain = "${dir}/plain.db"
		thread = "${dir}/tsan.db"
		CaptureChecks.threaded!("none", plain)?
		CaptureChecks.threaded!("thread", thread)?
		var $paths = [plain, thread]
		for (app_dir, name) in [
			("examples/starter", "plain"),
			("examples/http-fetch", "denied"),
			("examples/http-fetch", "after-denial"),
			("examples/file-inspector", "inspect"),
			("examples/workers", "file"),
			("examples/workers", "crash"),
			("tests/apps/workers", "internal"),
		] {
			paths = app_dir.split_on("/")
			app_name = paths.last() ?? ""
			path = "${dir}/${paths.first() ?? ""}-${app_name}-${name}.db"
			CaptureChecks.spec!(root, app_dir, app_name, name, path)?
			if app_dir == "examples/http-fetch" {
				CaptureChecks.denial!(path, dir, name)?
			}
			$paths = $paths.append(path)
		}
		if mode == Full {
			for (bench, size) in [("grid", "64"), ("rows", "2000")] {
				recordings = CaptureChecks.bench!(dir, bench, size)?
				$paths = $paths.concat(recordings)
			}
		}
		cap = if (mode == Gate) Capped(2000) else Uncapped
		Validate.run!({ ..Validate.defaults, paths: $paths }, cap)?
		CaptureChecks.corruptions!(dir, plain)?
		CaptureChecks.worker_corruption!(dir, "${dir}/examples-workers-file.db")?
		Path.delete_all!(Path.utf8(dir)).map_err(|_| "Could not remove successful capture checks from ${dir}.")
	}

	threaded! : Str, Str => Try({}, Str)
	threaded! = |sanitizer, path| {
		result = Cmd.new("roc-stable")
			.args(["scripts/host_tests.roc", "--", "--sanitize", OsStr.from_str(sanitizer), "--filter", "threadedCapture"])
			.env("ROC_HANDLE_TABLE_TEST_CAPTURE", OsStr.from_str(path))
			.inherit_stdio().run!() ? |_| "Could not run the ${sanitizer} threaded capture case."
		match result.status {
			Exited(0) => Ok({})
			_ => Err("The ${sanitizer} threaded capture case failed with ${Str.inspect(result.status)}.")
		}
	}

	spec! : Str, Str, Str, Str, Str => Try({}, Str)
	spec! = |root, app_dir, name, spec_name, path| {
		dir = "${root}/${app_dir}"
		spec = "tests/specs/${spec_name}.scm"
		program = "${dir}/${Repo.app_binary(name)}"
		if !(Path.exists!(Path.utf8(program)) ?? Bool.False) {
			return Err("Build ${app_dir} before collecting its model capture.")
		}
		run = SpecRun.run!({ program, dir, spec, update: Bool.False, bounds: Judged, metrics: Bool.False, failure_shot: NoFailureShot, args: [], env: [("ROC_HOST_OBSERVE", "lossless,to=${path}")] }) ? |_| "Could not collect a capture from ${app_dir}/${spec}."
		match run.outcome {
			Passed => Ok({})
			Failed(problems) => Err("${app_dir}/${spec} failed during capture collection.\n${Str.join_with(problems, "\n")}")
			_ => Err("${app_dir}/${spec} did not judge the captured run.")
		}
	}

	bench! : Str, Str, Str => Try(List(Str), Str)
	bench! = |dir, bench, size| {
		out = "${dir}/${bench}"
		Validate.create_dir!(out)?
		result = Cmd.new("bash").args(["bench/${bench}/run.sh", size].map(OsStr.from_str))
			.env("ROC_HOST_OBSERVE", OsStr.from_str("lossless,to=${out}/"))
			.inherit_stdio().run!() ? |_| "Could not start the ${bench} lossless benchmark."
		if result.status != Exited(0) {
			return Err("The ${bench} lossless benchmark failed with ${Str.inspect(result.status)}.")
		}
		files = Path.list!(Path.utf8(out)) ? |_| "Could not list ${out}."
		captures = files.map(Path.display).keep_if(|path| path.ends_with(".db"))
		if captures.is_empty() {
			Err("The ${bench} benchmark wrote no database in ${out}.")
		} else {
			Ok(captures)
		}
	}

	denial! : Str, Str, Str => Try({}, Str)
	denial! = |path, dir, name| {
		model = "model='service_requests' AND kind='step'"
		sequence = Validate.sqlite!(path, "SELECT group_concat(action, ' ') FROM (SELECT action FROM transitions WHERE ${model} ORDER BY seq);")?
		if sequence.drop_suffix("\n") != "deny denialDelivered turn" {
			return Err("The ${name} capture did not record exactly one complete denial.")
		}
		if name == "denied" {
			wrong = "${dir}/wrong-denial.db"
			CaptureChecks.change!(path, wrong, "UPDATE transitions SET args=substr(args,1,length(args)-3)||'252' WHERE ${model} AND action='denialDelivered';")?
			CaptureChecks.refused!(wrong, ["denialDelivered failed at seq", "QNT513"])?
		}
		Ok({})
	}

	corruptions! : Str, Str => Try({}, Str)
	corruptions! = |dir, source| {
		page = "model='handle_table' AND instance LIKE 'page-%'"
		route = Validate.sqlite!(source, "SELECT seq, turn_id FROM transitions WHERE ${page} AND action='route' ORDER BY seq LIMIT 1;")?
		(seq, turn) = match route.drop_suffix("\n").split_on("\t") {
			[s, t] if U64.from_str(s).is_ok() and U64.from_str(t).is_ok() => (s, t)
			_ => return Err("The plain fixture did not record a page route and its turn.")
		}
		route_path = "${dir}/bad-route.db"
		CaptureChecks.change!(source, route_path, "UPDATE transitions SET args='2 1 1' WHERE seq=${seq};")?
		CaptureChecks.refused!(route_path, ["route failed at seq ${seq},", "turn_id ${turn}.", "QNT513"])?
		CaptureChecks.concurrent!(source, route_path, seq)?

		snap = Validate.sqlite!(source, "SELECT seq FROM transitions WHERE ${page} AND kind='snapshot' ORDER BY seq LIMIT 1 OFFSET 1;")?
		snap_seq = U64.from_str(snap.drop_suffix("\n")) ? |_| "The plain fixture did not close a page window."
		snap_path = "${dir}/bad-snapshot.db"
		CaptureChecks.change!(source, snap_path, "UPDATE transitions SET args=substr(args,1,2)||'999'||substr(args,2+instr(substr(args,3),' ')) WHERE seq=${snap_seq.to_str()};")?
		CaptureChecks.refused!(snap_path, ["snapshot failed at seq ${snap_seq.to_str()},", "Expect condition does not hold true"])?

		gap = "INSERT INTO gaps(seq_start,seq_end,family,dropped,id,thread_id,lost) VALUES"
		partial = "${dir}/partial.db"
		CaptureChecks.change!(source, partial, "UPDATE measurement_status SET status='partial', dropped=1 WHERE family='transitions'; ${gap}(40,40,'transitions',1,40,0,1);")?
		CaptureChecks.refused!(partial, ["The transitions family is partial with 1 lost record."])?
		for end in [40.U64, 120.U64] {
			contradiction = "${dir}/contradictory-gap-${end.to_str()}.db"
			CaptureChecks.change!(source, contradiction, "UPDATE metadata SET value='100' WHERE key='stopped_seq'; ${gap}(40,${end.to_str()},'transitions',1,40,0,1);")?
			CaptureChecks.refused!(contradiction, ["Transition gaps give a loss count of 1 but measurement_status reports 0."])?
		}

		shutdown = "${dir}/shutdown.db"
		CaptureChecks.change!(
			source,
			shutdown,
			Str.join_with(
				[
					"UPDATE measurement_status SET status='partial', dropped=1 WHERE family='transitions';",
					"INSERT INTO gaps(seq_start,seq_end,family,dropped,id,thread_id,lost)",
					"SELECT stop+1,stop+1,'transitions',1,stop+1,0,1 FROM (SELECT CAST(value AS INTEGER) AS stop FROM metadata WHERE key='stopped_seq');",
					"INSERT INTO transitions(seq,thread_id,at_ns,turn_id,kind,model,instance,action,args)",
					"SELECT (SELECT max(seq_end)+1 FROM gaps),thread_id,at_ns,turn_id,'step',model,instance,'unknown','malformed' FROM transitions LIMIT 1;",
				],
				" ",
			),
		)?
		Validate.run!({ ..Validate.defaults, paths: [shutdown] }, Uncapped)?

		crash_capture = "${dir}/crash.db"
		CaptureChecks.change!(
			source,
			crash_capture,
			Str.join_with(
				[
					"UPDATE metadata SET value='app_crashed' WHERE key='final_state';",
					"UPDATE measurement_status SET status='partial' WHERE family='transitions';",
					"DELETE FROM transitions WHERE seq=(SELECT max(seq) FROM transitions WHERE ${page} AND kind='snapshot');",
					"UPDATE transitions SET args='broken' WHERE seq=(SELECT max(seq) FROM transitions WHERE ${page});",
					"UPDATE transitions SET action='unknown' WHERE seq=(SELECT max(seq) FROM transitions WHERE ${page} AND action='releaseUnsent');",
				],
				" ",
			),
		)?
		CaptureChecks.refused!(crash_capture, ["The app crashed.", "--truncated"])?
		Validate.run!({ ..Validate.defaults, paths: [crash_capture], truncated: Bool.True }, Uncapped)?
		crash_bad = "${dir}/crash-bad-window.db"
		CaptureChecks.change!(crash_capture, crash_bad, "UPDATE transitions SET args='broken' WHERE seq=${seq};")?
		match Validate.read_windows!(crash_bad, Bool.True) {
			Err(message) if message.contains("Transition seq ${seq} has malformed arguments") => Ok({})
			_ => Err("Truncated validation failed to detect a malformed row inside a complete window.")
		}
	}

	concurrent! : Str, Str, Str => Try({}, Str)
	concurrent! = |good, bad, seq| {
		result = Cmd.new("python3")
			.args(["tests/models/concurrent_capture.py", OsStr.from_str(good), OsStr.from_str(bad), OsStr.from_str(seq)])
			.inherit_stdio().run!() ? |_| "Could not exercise concurrent capture validation."
		if result.status == Exited(0) {
			Ok({})
		} else {
			Err("Concurrent capture validation returned ${Str.inspect(result.status)}.")
		}
	}

	worker_corruption! : Str, Str => Try({}, Str)
	worker_corruption! = |dir, source| {
		route = Validate.sqlite!(source, "SELECT t.seq, t.turn_id, t.instance, h.name FROM transitions t JOIN threads h ON h.id=t.thread_id WHERE h.role='worker' AND t.turn_id>0 AND t.model='handle_table' AND t.action='route' ORDER BY t.seq LIMIT 1;")?
		(seq, job, instance, name) = match route.drop_suffix("\n").split_on("\t") {
			[s, j, i, n] if U64.from_str(s).is_ok() and U64.from_str(j).is_ok() => (s, j, i, n)
			_ => return Err("The workers spec did not record a handle retirement with its worker job id.")
		}
		bad = "${dir}/bad-worker-route.db"
		CaptureChecks.change!(source, bad, "UPDATE transitions SET args='63 1 1' WHERE seq=${seq};")?
		CaptureChecks.refused!(
			bad,
			[
				"handle_table/${instance} route failed at seq ${seq},",
				"turn_id ${job}.",
				"Thread ${name} (worker).",
				"Worker job ${job} details are unavailable in this capture.",
				"QNT513",
			],
		)
	}

	change! : Str, Str, Str => Try({}, Str)
	change! = |source, dest, sql| {
		Path.copy!(Path.utf8(source), Path.utf8(dest)) ? |_| "Could not copy ${source} to ${dest}."
		_ = Validate.sql!(dest, sql, [])?
		Ok({})
	}

	refused! : Str, List(Str) => Try({}, Str)
	refused! = |path, diagnostics| match Validate.run!({ ..Validate.defaults, paths: [path] }, Uncapped) {
		Ok({}) => Err("Corrupted capture ${path} passed validation.")
		Err(message) if diagnostics.all(|expected| message.contains(expected)) => {
			Validate.note!(message.split_on("\n").first() ?? message)
		}
		Err(message) => Err("Corrupted capture ${path} failed at the wrong step.\n${message}")
	}
}
