import cli.Cmd
import cli.Env
import cli.OsStr
import cli.Path
import cli.Random
import SmokeBuild
import SpecCase
import Repo
import SpecRun
import TcpServer
import Validate

CaptureChecks := [].{
	run! : [Gate, Full], List(Str) => Try({}, Str)
	run! = |mode, recorded| {
		root = Env.cwd!().map_ok(Path.display) ? |_| "Could not find the checkout directory."
		nonce = Random.seed_u64!() ? |_| "Could not choose a capture test directory."
		dir = "${root}/${Validate.output_dir}/run-${nonce.to_str()}"
		Validate.create_dir!(dir)?
		plain = "${dir}/plain.db"
		thread = "${dir}/tsan.db"
		effects = "${dir}/threaded-effects.db"
		thread_effects = "${dir}/tsan-effects.db"
		frames = "${dir}/threaded-frames.db"
		thread_frames = "${dir}/tsan-frames.db"
		CaptureChecks.threaded!("none", plain, effects, frames)?
		CaptureChecks.threaded!("thread", thread, thread_effects, thread_frames)?
		effect_rows_sql = Path.read_utf8!(Path.utf8("tests/models/effect_rows.sql")) ? |_| "Could not read the effect row check."
		CaptureChecks.check_rows!(effects, effect_rows_sql)?
		CaptureChecks.check_rows!(thread_effects, effect_rows_sql)?
		frame_rows_sql = Path.read_utf8!(Path.utf8("tests/models/frame_rows.sql")) ? |_| "Could not read the frame row check."
		CaptureChecks.check_rows!(frames, frame_rows_sql)?
		CaptureChecks.check_rows!(thread_frames, frame_rows_sql)?
		var $paths = [plain, thread, effects, thread_effects, frames, thread_frames]
		var $worker_file = ""
		var $stream_file = ""
		var $line_file = ""
		required_specs = [
			("examples/media-player", "plain"),
			("examples/media-player", "shaders"),
			("tests/apps/surface", "bands-metal"),
			("tests/apps/http", "denied"),
			("tests/apps/http", "after-denial"),
			("tests/apps/http", "answer"),
			("tests/apps/http", "closed-port"),
			("tests/apps/http", "timeout-cancel"),
			("tests/apps/http", "progress"),
			("tests/apps/files", "inspect"),
			("tests/apps/workers", "file"),
			("tests/apps/workers", "crash"),
			("tests/apps/workers", "cancel"),
			("tests/apps/workers", "quit"),
			("tests/apps/worker-resources", "internal"),
			("tests/apps/worker-waits", "naps"),
			("tests/apps/streams", "count"),
			("tests/apps/tcp", "greeting"),
			("tests/apps/tcp", "pieces"),
			("tests/apps/tcp", "lines"),
			("tests/apps/tcp", "many-lines"),
			("tests/apps/tcp", "long-line"),
			("tests/apps/tcp", "cut"),
			("tests/apps/tcp", "unended"),
			("tests/apps/tcp", "tls"),
			("tests/apps/tcp", "stop"),
		]
		# Build each app that has a recording to make.
		wanted = required_specs.keep_if(|(app_dir, name)| !recorded.contains(SpecCase.metadata(root, app_dir, "tests/specs/${name}.scm").capture_path)).map(|(app_dir, _)| app_dir)
		benches = if (mode == Full) ["bench/app"] else []
		missing = Set.from_list(wanted.concat(benches)).to_list()
		if !missing.is_empty() {
			problems = SmokeBuild.apps!("", missing.map(|found| { dir: found, entry: "src/main.roc" })) ? |_| "Could not build the apps to record."
			if !problems.is_empty() {
				return Err(Str.join_with(problems, "\n"))
			}
		}
		for (app_dir, name) in required_specs {
			paths = app_dir.split_on("/")
			app_name = paths.last() ?? ""
			# Only paths from this invocation can supply gate captures. The
			# standalone stage and filtered checks fill in missing fixtures.
			saved = SpecCase.metadata(root, app_dir, "tests/specs/${name}.scm").capture_path
			path = if recorded.contains(saved) {
				saved
			} else {
				fresh = "${dir}/${paths.first() ?? ""}-${app_name}-${name}.db"
				CaptureChecks.spec!(root, app_dir, name, fresh)?
				fresh
			}
			if app_dir == "tests/apps/workers" and name == "file" {
				$worker_file = path
			}
			if app_dir == "tests/apps/streams" {
				$stream_file = path
			}
			if app_name == "tcp" and name == "many-lines" {
				$line_file = path
			}
			if name == "denied" or name == "after-denial" {
				CaptureChecks.denial!(path, dir, name)?
			}
			CaptureChecks.check_rows!(path, effect_rows_sql)?
			CaptureChecks.effect_fixture!(path, name)?
			if name == "inspect" or (app_name == "workers" and name == "file") {
				CaptureChecks.request_crossings!(path, dir, name)?
			}
			if app_name == "workers" and (name == "cancel" or name == "quit") {
				action = if (name == "cancel") "cancelEffect" else "teardownEffects"
				check = "SELECT count(*) FROM transitions t JOIN threads h ON h.id=t.thread_id WHERE t.model='service_requests' AND t.instance LIKE 'request-%' AND t.action='${action}' AND h.role='ui';"
				count = Validate.sqlite!(path, check)?.trim()
				if (U64.from_str(count) ?? 0) == 0 {
					return Err("The ${name} capture did not record ${action} for a worker request.")
				}
			}
			if name == "bands-metal" or name == "shaders" {
				CaptureChecks.check_rows!(path, frame_rows_sql)?
				CaptureChecks.frame_fixture!(path, name)?
			}
			$paths = $paths.append(path)
		}
		# Validate required fixtures first so other recordings cannot
		# consume their per-model step allowance.
		required = Set.from_list($paths)
		$paths = $paths.concat(recorded.drop_if(|path| required.contains(path)))
		if mode == Full {
			for name in ["grid@100", "list@1000", "jobs@8"] {
				path = "${dir}/bench-${name}.db"
				CaptureChecks.spec!(root, "bench/app", name, path)?
				$paths = $paths.append(path)
			}
		}
		cap = if (mode == Gate) Capped(2000) else Uncapped
		# Each judges something else, so one that fails keeps no other from being judged.
		results = [
			Validate.run!({ ..Validate.defaults, paths: $paths }, cap),
			CaptureChecks.corruptions!(dir, plain),
			CaptureChecks.effect_corruption!(dir, effects, effect_rows_sql),
			CaptureChecks.frame_corruption!(dir, frames, frame_rows_sql),
			CaptureChecks.worker_corruption!(dir, $worker_file),
			CaptureChecks.turn_corruption!(dir, $worker_file),
			CaptureChecks.stream_corruption!(dir, $stream_file),
			CaptureChecks.line_corruption!(dir, $line_file),
		]
		problems = results.fold(
			[],
			|found, result| match result {
				Ok({}) => found
				Err(message) => found.append(message)
			},
		)
		if !problems.is_empty() {
			return Err(Str.join_with(problems, "\n\n"))
		}
		Path.delete_all!(Path.utf8(dir)).map_err(|_| "Could not remove successful capture checks from ${dir}.")
	}

	threaded! : Str, Str, Str, Str => Try({}, Str)
	threaded! = |sanitizer, path, effects, frames| {
		result = Cmd.new("roc-stable")
			.args(["scripts/host_tests.roc", "--", "--sanitize", OsStr.from_str(sanitizer), "--filter", "threadedCapture"])
			.env("ROC_HANDLE_TABLE_TEST_CAPTURE", OsStr.from_str(path))
			.env("ROC_EFFECT_RECORDS_TEST_CAPTURE", OsStr.from_str(effects))
			.env("ROC_FRAME_RECORDS_TEST_CAPTURE", OsStr.from_str(frames))
			.inherit_stdio().run!() ? |_| "Could not run the ${sanitizer} threaded capture case."
		match result.status {
			Exited(0) => Ok({})
			_ => Err("The ${sanitizer} threaded capture case failed with ${Str.inspect(result.status)}.")
		}
	}

	check_rows! : Str, Str => Try({}, Str)
	check_rows! = |path, sql| {
		problem = Validate.sqlite!(path, sql)?.trim()
		if (problem.is_empty()) Ok({}) else Err("${path}: ${problem}.")
	}

	effect_fixture! : Str, Str => Try({}, Str)
	effect_fixture! = |path, name| {
		sql = match name {
			"answer" | "closed-port" => {
				outcome = if (name == "answer") "ok" else "failed"
				"SELECT sum(event='completed' AND outcome='${outcome}')=1 AND sum(event='delivered')=1 FROM effects WHERE kind=1;"
			}
			"timeout-cancel" => "SELECT sum(event='timed-out')=1 AND sum(event='cancelled')=1 FROM effects WHERE kind=1;"
			"progress" => "SELECT count(*)>0 FROM effects WHERE kind=1 AND event='progress';"
			"inspect" => "SELECT count(*)>0 FROM transitions WHERE model='effect_records' AND action='resultDelivered';"
			"crash" => "SELECT count(*)=1 FROM worker_jobs WHERE outcome='lost-crash';"
			"naps" => "SELECT sum(action='parked')>=4 AND sum(action='resumed')>=4 AND (SELECT count(*)=4 AND min(waits)=1 FROM worker_jobs) FROM transitions WHERE model='worker_pool';"
			"cancel" => "SELECT count(*)>0 FROM worker_jobs WHERE outcome='cancelled';"
			_ => return Ok({})
		}
		matched = Validate.sqlite!(path, sql)?
		if (matched.trim() == "1") Ok({}) else Err("The ${name} capture did not record its expected effect outcome.")
	}

	request_crossings! : Str, Str, Str => Try({}, Str)
	request_crossings! = |path, dir, name| {
		(posted, delivered) = if (name == "inspect") ("fileAnswerPosted", "fileAnswer") else ("deliverWorkPosted", "deliverWork")
		check = "SELECT count(*) FROM transitions start JOIN transitions post ON post.model=start.model AND post.instance=start.instance JOIN transitions reply ON reply.model=start.model AND reply.instance=start.instance JOIN threads producer ON producer.id=post.thread_id JOIN threads ui ON ui.id=reply.thread_id WHERE start.model='service_requests' AND start.instance LIKE 'request-%' AND start.action='effect' AND post.action='${posted}' AND reply.action='${delivered}' AND start.seq<post.seq AND post.seq<reply.seq AND start.thread_id=reply.thread_id AND producer.role='worker' AND ui.role='ui';"
		count = Validate.sqlite!(path, check)?.trim()
		if (U64.from_str(count) ?? 0) == 0 {
			return Err("The ${name} capture needs a service request crossing from its producer to the main actor.")
		}
		if name == "file" {
			bad = "${dir}/wrong-request-id.db"
			CaptureChecks.change!(path, bad, "UPDATE transitions SET args=rtrim(args, '0123456789') || '4294967296' WHERE seq=(SELECT min(seq) FROM transitions WHERE model='service_requests' AND action='deliverWork');")?
			CaptureChecks.refused!(bad, ["deliverWork failed at seq", "QNT513"])?
		}
		Ok({})
	}

	frame_fixture! : Str, Str => Try({}, Str)
	frame_fixture! = |path, name| {
		sql = if name == "bands-metal" {
			"SELECT count(*) > 0 FROM surface_frames;"
		} else {
			# Music's (require-metal) stops before the first stepped frame on
			# Macs without Metal. A stepped run must exercise the Metal model.
			"SELECT NOT EXISTS (SELECT 1 FROM ticks WHERE kind='paint') OR EXISTS (SELECT 1 FROM surface_frames WHERE renderer='metal');"
		}
		matched = Validate.sqlite!(path, sql)?
		if (matched.trim() == "1") Ok({}) else Err("The ${name} capture did not record its expected frames.")
	}

	frame_corruption! : Str, Str, Str => Try({}, Str)
	frame_corruption! = |dir, source, sql| {
		bad_crossing = "${dir}/bad-frame-crossing.db"
		CaptureChecks.change!(source, bad_crossing, "UPDATE transitions SET action='gpu' WHERE seq=(SELECT min(seq) FROM transitions WHERE model='frame_records' AND action='gpuPosted');")?
		CaptureChecks.refused!(bad_crossing, ["frame_records/", "gpu failed at seq", "QNT513"])?

		# The callback can arrive on the UI thread. Delivery must always run there.
		on_ui = "${dir}/ui-presentation.db"
		CaptureChecks.change!(source, on_ui, "UPDATE transitions SET thread_id=(SELECT id FROM threads WHERE role='ui') WHERE model='frame_records' AND action='presentedPosted';")?
		CaptureChecks.check_rows!(on_ui, sql)?
		off_ui = "${dir}/off-ui-delivery.db"
		CaptureChecks.change!(source, off_ui, "UPDATE transitions SET thread_id=(SELECT id FROM threads WHERE name='capture-gpu') WHERE model='frame_records' AND action='gpu';")?
		match CaptureChecks.check_rows!(off_ui, sql) {
			Err(message) if message.contains("Unexpected thread for frame transition") => {}
			_ => return Err("The frame row check accepted delivery off the main thread.")
		}

		misattributed = "${dir}/other-surface.db"
		CaptureChecks.change!(source, misattributed, "UPDATE surface_frames SET surface_id=-1 WHERE id=(SELECT min(id) FROM surface_frames);")?
		match CaptureChecks.check_rows!(misattributed, sql) {
			Err(message) if message.contains("Missing or different frame row") => {}
			_ => return Err("The frame row check accepted a frame from the wrong surface.")
		}

		missing = "${dir}/missing-frame-row.db"
		CaptureChecks.change!(source, missing, "DELETE FROM surface_frames WHERE id=(SELECT min(id) FROM surface_frames);")?
		match CaptureChecks.check_rows!(missing, sql) {
			Err(message) if message.contains("Missing or different frame row") => Ok({})
			_ => Err("The frame row check accepted a capture missing a frame.")
		}
	}

	effect_corruption! : Str, Str, Str => Try({}, Str)
	effect_corruption! = |dir, source, sql| {
		invalid_crossing = "${dir}/bad-effect-crossing.db"
		CaptureChecks.change!(source, invalid_crossing, "UPDATE transitions SET action='resultDelivered' WHERE seq=(SELECT min(seq) FROM transitions WHERE model='effect_records' AND action='resultPosted');")?
		CaptureChecks.refused!(invalid_crossing, ["effect_records/", "resultDelivered failed at seq", "QNT513"])?

		missing_row = "${dir}/missing-effect-row.db"
		CaptureChecks.change!(source, missing_row, "DELETE FROM effects WHERE event='delivered';")?
		match CaptureChecks.check_rows!(missing_row, sql) {
			Err(message) if message.contains("Missing or different effect row") => Ok({})
			_ => Err("The effect row check accepted a capture missing a delivery.")
		}
	}

	spec! : Str, Str, Str, Str => Try({}, Str)
	spec! = |root, app_dir, spec_name, path| {
		dir = "${root}/${app_dir}"
		spec = "tests/specs/${spec_name}.scm"
		built = Repo.app_program(Smoke, app_dir, "src/main.roc").output
		env = SpecCase.assets!(root, app_dir, built).append(("ROC_HOST_OBSERVE", "lossless,to=${path}"))
		run = TcpServer.during!([{ dir, spec }], || SpecRun.run!({ program: "${root}/${built}", dir, spec, update: Bool.False, bounds: Judged, metrics: Bool.False, failure_shot: NoFailureShot, args: [], env })) ? |problem| match problem {
			NoServer(message) => message
			_ => "Could not collect a capture from ${app_dir}/${spec}."
		}
		match run.outcome {
			Passed => Ok({})
			Failed(problems) => Err("${app_dir}/${spec} failed during capture collection.\n${Str.join_with(problems, "\n")}")
			_ => Err("${app_dir}/${spec} did not judge the captured run.")
		}
	}

	denial! : Str, Str, Str => Try({}, Str)
	denial! = |path, dir, name| {
		model = "model='service_requests' AND instance LIKE 'denial-%' AND kind='step'"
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
		CaptureChecks.change!(source, snap_path, "UPDATE transitions SET args=substr(args,1,4)||'999'||substr(args,4+instr(substr(args,5),' ')) WHERE seq=${snap_seq.to_str()};")?
		CaptureChecks.refused!(snap_path, ["snapshot failed at seq ${snap_seq.to_str()},", "the recorded snapshot differs from the model"])?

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

	## A job that just came goes on past its slice in this capture, and not in a first one.
	turn_corruption! : Str, Str => Try({}, Str)
	turn_corruption! = |dir, source| {
		first = "SELECT min(seq) FROM transitions WHERE model='worker_turns' AND action='given'"
		seq = Validate.sqlite!(source, "${first};")?.trim()
		if U64.from_str(seq).is_err() {
			return Err("The workers spec did not record which job got a thread.")
		}
		bad = "${dir}/bad-worker-turn.db"
		CaptureChecks.change!(source, bad, "UPDATE transitions SET args=substr(args, 1, instr(args, ' ')) || '2' WHERE seq=(${first});")?
		CaptureChecks.refused!(bad, ["worker_turns/turns given failed at seq ${seq}", "QNT513"])
	}

	worker_corruption! : Str, Str => Try({}, Str)
	worker_corruption! = |dir, source| {
		route = Validate.sqlite!(source, "SELECT t.seq, t.turn_id, t.instance, h.name, j.task, j.outcome FROM transitions t JOIN threads h ON h.id=t.thread_id JOIN worker_jobs j ON j.id=t.turn_id AND j.thread_id=t.thread_id WHERE h.role='worker' AND t.turn_id>0 AND t.model='handle_table' AND t.action='route' ORDER BY t.seq LIMIT 1;")?
		(seq, job, instance, name, task, outcome) = match route.drop_suffix("\n").split_on("\t") {
			[s, j, i, n, task_name, job_outcome] if U64.from_str(s).is_ok() and U64.from_str(j).is_ok() => (s, j, i, n, task_name, job_outcome)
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
				"Worker job ${job} ran task ${task} with outcome ${outcome}.",
				"QNT513",
			],
		)
	}

	## A frame with fewer updates than were queued when the job had to wait.
	stream_corruption! : Str, Str => Try({}, Str)
	stream_corruption! = |dir, source| {
		CaptureChecks.check_rows!(source, "SELECT 'No stream had to wait' WHERE NOT EXISTS (SELECT 1 FROM transitions WHERE model='stream_delivery' AND action='full') UNION ALL SELECT 'No frame was read' WHERE NOT EXISTS (SELECT 1 FROM transitions WHERE model='stream_delivery' AND action='finishReading');")?
		bad = "${dir}/lost-update.db"
		CaptureChecks.change!(source, bad, "UPDATE transitions SET args='1 1' WHERE seq=(SELECT min(t.seq) FROM transitions t JOIN transitions f ON f.model=t.model AND f.instance=t.instance AND f.action='full' AND f.seq<t.seq WHERE t.model='stream_delivery' AND t.action='take');")?
		CaptureChecks.refused!(bad, ["stream_delivery/", "take failed at seq", "QNT513"])
	}

	line_corruption! : Str, Str => Try({}, Str)
	line_corruption! = |dir, source| {
		CaptureChecks.check_rows!(source, "SELECT 'No line was read' WHERE NOT EXISTS (SELECT 1 FROM transitions WHERE model='tcp_connection' AND action='lines');")?
		bad = "${dir}/lost-bytes.db"
		CaptureChecks.change!(source, bad, "UPDATE transitions SET args='65537 0 0' WHERE seq=(SELECT min(seq) FROM transitions WHERE model='tcp_connection' AND action='received');")?
		CaptureChecks.refused!(bad, ["tcp_connection/", "received failed at seq", "QNT513"])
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
