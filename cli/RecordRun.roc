import cli.Cmd
import cli.Duration
import cli.Env
import cli.File
import cli.OsStr
import cli.Path
import cli.Signal
import cli.Stdout
import cli.System
import App
import Command
import Record
import Spec
import SpecOutput
import SpecFile
import SpecRun
import VariantFiles

## Compile and record one validated demo through the spec driver's standard input.
RecordRun := [].{
	run! : Record.Options => Try({}, _)
	run! = |options| {
		target = match App.system(System.target!()) {
			Mac(own) => own
			Other(system) => return Err(RecordNotAMac(system))
		}
		path = Path.utf8(options.spec)
		source = Path.read_utf8!(path) ? |_| DemoFailed({ spec: options.spec, reason: "the spec could not be read" })
		parsed = Record.parse_demo(options.spec, source)?
		relative = SpecRun.spec_output(path)?
		root = Path.canonicalize!(Path.utf8("."))?.display()
		work = Path.utf8("${root}/${App.work}")
		SpecOutput.ensure_directory!(work)?
		# Cmd reaps a child interrupted from the terminal and returns so
		# the tool can release the output lock and remove the private build.
		match System.target!().os() {
			MacOS(os) => Signal.catch!([Interrupt, Terminate(os.unix())])?
			_ => {}
		}
		stage = Env.create_temp_dir_in!(work, "demo-run-") ? |_| RecordingDirectory(work.display())
		run = build_and_record!(options, parsed, target, root, relative, stage.display())
		if run.is_err() {
			# A caught signal during compilation can leave later I/O interrupted.
			_ = Signal.poll!()
		}
		cleaned = if Path.is_dir!(work) == Ok(Bool.True) {
			Path.delete_all!(stage)
		} else {
			Err(RecordingDirectory(work.display()))
		}
		run?
		cleaned
	}
}

build_and_record! : Record.Options, Spec.Parsed, Str, Str, Str, Str => Try({}, _)
build_and_record! = |options, parsed, target, root, relative, stage| {
	entry = App.entry!()?
	selection = VariantFiles.select!(TestCmd, DefaultVariant)?
	{ program, .. } = App.compile_in!(entry, { how: Native(target), profile: Dev, owner: "" }, [], selection, stage)?
	capture = "${stage}/recording"
	Path.create_dir!(Path.utf8(capture))?
	SpecOutput.with_lock!(root, relative, |directory| record!(options, parsed, program, root, directory, relative, capture))
}

record! : Record.Options, Spec.Parsed, Str, Str, Str, Str, Str => Try({}, _)
record! = |options, parsed, program, root, directory, relative, capture| {
	failure = |reason| DemoFailed({ spec: options.spec, reason })
	previous_frames = SpecRun.recorded_frames!(".") ? |reason| failure("${reason} in ${Command.quote(directory)}")
	clear_outputs!(directory, previous_frames)?
	# A killed host can leave scratch PNGs. Keep them in the tool's
	# private stage until it has reaped the child and verified completion.
	wire = Spec.lower_recording(parsed, capture, Record.format_name(options.format), options.width)
	# The driver caps capture at 120 s. Leave time to launch and finalize.
	command = Cmd.new(OsStr.from_str(program))
		.args(SpecRun.arguments([]).map(OsStr.from_str))
		.cwd(Path.utf8(root))
		.env("ROC_HOST_OBSERVE", "")
		.envs([Spec.no_printers].map(|(key, setting)| (OsStr.from_str(key), OsStr.from_str(setting))))
		.stdin(Bytes(wire.to_utf8()))
		.timeout(Duration.seconds(150))
	output = match command.run!() {
		Ok(result) => result
		Err(Interrupted) => {
			_ = Signal.poll!()
			return Err(failure("the run was interrupted"))
		}
		Err(problem) => return Err(failure("the app could not finish (${Command.quote(Str.inspect(problem))})"))
	}
	printed = Str.from_utf8_lossy(output.stdout_bytes)
	host_run = Spec.read_run(printed)
	match host_run.failed {
		Ok({ step, message, .. }) => return Err(failure("step ${step.to_str()} failed (${Command.quote(message)})"))
		Err(_) => {}
	}
	if host_run.skipped.is_ok() {
		return Err(failure("the app skipped a step"))
	}
	match output.status {
		Exited(0) => {}
		_ => {
			detail = Str.from_utf8_lossy(output.stderr_bytes).split_on("\n")
				.keep_if(|line| line.starts_with("roc-native-macos: "))
				.last().map_ok(|line| line.drop_prefix("roc-native-macos: "))
			if detail == Ok("no frames captured") {
				return Err(NoFramesCaptured(options.spec))
			}
			reason = match detail {
				Ok(message) => "the host reported ${Command.quote(message)}"
				Err(_) => "the app stopped (${Str.inspect(output.status)})"
			}
			return Err(failure(reason))
		}
	}
	{ problems, .. } = Spec.judge(parsed, host_run, Spec.bounds(Dev))
	match problems.first() {
		Ok(problem) => return Err(failure(Command.quote(SpecFile.located(options.spec, problem))))
		Err(_) => {}
	}
	summary = Record.read_completion(printed) ? |_| failure("the app did not report a completed recording")
	(path, size) = match options.format {
		Gif => {
			file = "demo.gif"
			bytes = output_size!(file, capture)?
			verify_gif!(Path.utf8("${capture}/${file}")) ? |_| failure("the app did not write a complete GIF")
			publish!([file], capture, directory) ? failure
			("${relative}/${file}", bytes)
		}
		Png => {
			manifest = "frames.txt"
			_ = output_size!(manifest, capture)?
			source = Path.read_utf8!(Path.utf8("${capture}/${manifest}")) ? |_| failure("frames.txt could not be read")
			frames = Record.parse_frames_txt(source) ? |problem| failure("frames.txt is invalid (${Str.inspect(problem)})")
			if Record.summarize(frames) != Ok(summary) {
				return Err(failure("frames.txt does not match the host's frame count and duration"))
			}
			var $bytes = source.to_utf8().len()
			for frame in frames {
				$bytes = $bytes + output_size!(frame.file, capture)?
			}
			publish!(frames.map(|frame| frame.file).append(manifest), capture, directory) ? failure
			("${relative}/", $bytes)
		}
	}
	Stdout.line!("Recorded ${path} (${size.to_str()} bytes, ${summary.count.to_str()} frames, ${summary.duration.to_str()} ms).")
}

## A valid manifest owns only its sequential frame names. Check the exact
## entries before deleting anything, since the directory can hold test shots.
clear_outputs! : Str, List(Str) => Try({}, _)
clear_outputs! = |directory, frames| {
	var $previous = []
	for leaf in ["demo.gif", "frames.txt"].concat(frames) {
		path = Path.utf8(leaf)
		match Path.type!(path) {
			Ok(IsFile) => {
				$previous = $previous.append(path)
			}
			Err(PathErr(NotFound, _)) => {}
			Err(problem) => return Err(problem)
			Ok(_) => return Err(RecordingFile("${directory}/${leaf}"))
		}
	}
	for path in $previous {
		Path.delete!(path)?
	}
	Ok({})
}

## Move a complete recording into the locked directory. Publish the PNG
## manifest last and remove any installed frames if a later rename fails.
publish! : List(Str), Str, Str => Try({}, Str)
publish! = |files, capture, directory| {
	for file in files {
		if Path.exists!(Path.utf8(file)) ? |_| "could not inspect ${Command.quote("${directory}/${file}")}" {
			return Err("the output ${Command.quote("${directory}/${file}")} already exists")
		}
	}
	var $installed = []
	for file in files {
		destination = Path.utf8(file)
		match Path.rename!(Path.utf8("${capture}/${file}"), destination) {
			Ok({}) => {
				$installed = $installed.append(destination)
			}
			Err(_) => {
				for previous in $installed {
					_ = Path.delete!(previous)
				}
				return Err("could not publish ${Command.quote("${directory}/${file}")}")
			}
		}
	}
	Ok({})
}

verify_gif! : Path.Path => Try({}, _)
verify_gif! = |path| {
	reader = File.open_reader!(path)?
	header = reader.read_exactly!(6)?
	_ = reader.seek!(End(-1))?
	trailer = reader.read_exactly!(1)?
	if header == "GIF89a".to_utf8() and trailer == [0x3b] {
		Ok({})
	} else {
		Err(BadGif)
	}
}

output_size! : Str, Str => Try(U64, _)
output_size! = |file, directory| {
	path = Path.utf8("${directory}/${file}")
	if !Path.is_file!(path)? {
		return Err(RecordingFile("${directory}/${file}"))
	}
	bytes = Path.size_in_bytes!(path)?
	if bytes == 0 {
		Err(EmptyRecordingFile("${directory}/${file}"))
	} else {
		Ok(bytes)
	}
}
