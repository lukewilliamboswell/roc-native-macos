#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "0.1.0",
}

import cli.Cmd
import cli.Duration
import cli.Env
import cli.OsStr
import cli.Path
import cli.Stderr
import cli.Stdout
import src/Demo
import src/Spec
import src/SpecRun

## Record the README's animated tiles, `docs/images/<example>.gif`, from the
## built examples (`blueprint run build` first):
##
##     roc-stable scripts/record_demos.roc                  # every example with a demo
##     roc-stable scripts/record_demos.roc -- counter todos # the named ones
##
## An example's demo is its one spec written `(demo …)` among
## `examples/<example>/tests/specs/*.scm` (`SpecRun.is_demo!`, the rule that
## keeps `test` and the check from running it). The example runs it from its
## own directory in the light appearance. The host records the content
## view as PNGs. ffmpeg scales them and makes a looping palette GIF.
## Use --native to take a GIF directly from the host without ffmpeg.
## The loopback server gives the http-fetch demo a local URL.
main! : List(OsStr) => Try({}, _)
main! = |raw_args| {
	args = raw_args.map(OsStr.display)
	native = args.contains("--native")
	named = args.drop_if(|arg| arg == "--" or arg == "--native")
	listed = Path.list!(Path.utf8("examples"))?.keep_oks(|path| Path.filename(path).map_ok(Path.display))
	var $demos = []
	for name in listed.sort_with(compare_str) {
		if named.is_empty() or named.contains(name) {
			match demo_of!(name) {
				Ok(spec) => {
					$demos = $demos.append({ name, spec })
				}
				Err(NoDemo) => {}
				Err(Several(specs)) => {
					warn!("record_demos: examples/${name} has more than one (demo …) spec: ${Str.join_with(specs, ", ")}")
					return Err(Exit(2))
				}
			}
		}
	}
	for name in named {
		if !$demos.any(|demo| demo.name == name) {
			warn!("record_demos: examples/${name}/tests/specs holds no (demo …) spec")
			return Err(Exit(2))
		}
	}
	server = Cmd.new("python3")
		.args(["-I", "-m", "http.server", "8737", "--bind", "127.0.0.1", "--directory", "."])
		.stdin(Null)
		.stdout(Null)
		.stderr(Null)
		.spawn!()?
	var $problems = []
	for { name, spec } in $demos {
		match record!(name, spec, native) {
			Ok(made) => note!("docs/images/${name}.gif: ${kb(made.bytes)}, ${made.frames.to_str()} frames, ${Demo.seconds(made.ms)} s")
			Err(problem) => {
				warn!("${name}: ${problem}")
				$problems = $problems.append(name)
			}
		}
	}
	server.close!() ?? {}
	if $problems.is_empty() {
		Ok({})
	} else {
		warn!("record_demos: failed for ${Str.join_with($problems, ", ")}")
		Err(Exit(1))
	}
}

## An example's demo: the one spec among its `tests/specs/` that is a
## `(demo …)`, by its path relative to the example.
demo_of! : Str => Try(Str, [NoDemo, Several(List(Str))])
demo_of! = |name| {
	app_dir = "examples/${name}"
	specs = (Path.list!(Path.utf8("${app_dir}/tests/specs")) ?? []).keep_oks(|path| Path.filename(path).map_ok(Path.display))
	var $demos = []
	for spec in SpecRun.names(specs).map(|file| "tests/specs/${file}") {
		if SpecRun.is_demo!("${app_dir}/${spec}") {
			$demos = $demos.append(spec)
		}
	}
	match $demos {
		[] => Err(NoDemo)
		[one] => Ok(one)
		several => Err(Several(several))
	}
}

## A directory belongs to this run. Publish a tile only when the host and
## any extra compression step both succeeded within the README size limit.
record! : Str, Str, Bool => Try({ bytes : U64, frames : U64, ms : U64 }, Str)
record! = |name, spec, native| {
	root = Env.cwd!().map_ok(|cwd| cwd.display()) ? |_| "could not locate the checkout"
	app_dir = "${root}/examples/${name}"
	exe = "${app_dir}/${name}"
	if !(Path.exists!(Path.utf8(exe)) ?? Bool.False) {
		return Err("examples/${name}/${name} is not built: run `blueprint run build` first")
	}
	text = Path.read_utf8!(Path.utf8("${app_dir}/${spec}")) ? |error| "could not read ${spec}: ${Str.inspect(error)}"
	dir = "${root}/build/demos/${name}"
	steps = Demo.steps(text, dir, if (native) "gif" else "png", if (native) 400 else 800) ? |problem| "${spec} is not usable: ${Str.inspect(problem)}"
	if Path.exists!(Path.utf8(dir)) ?? Bool.False {
		Path.delete_all!(Path.utf8(dir)) ? |error| "could not clear ${dir}: ${Str.inspect(error)}"
	}
	Path.create_all!(Path.utf8(dir)) ? |error| "could not create ${dir}: ${Str.inspect(error)}"
	note!("record_demos: ${name}")
	demo = Cmd.new(OsStr.from_str(exe))
		.cwd(Path.utf8(app_dir))
		.args(["--spec", "."])
		.env("ROC_APPEARANCE", "light")
		.stdin(Bytes(steps.to_utf8()))
		.timeout(Duration.seconds(180))
		.run!() ? |error| "could not record ${name}: ${Str.inspect(error)}"
	if demo.status != Exited(0) {
		return Err("recording failed: ${Str.from_utf8_lossy(demo.stderr_bytes)}")
	}
	report = Demo.report(Str.from_utf8_lossy(demo.stdout_bytes)) ? |_| "the host did not finish recording"
	if !native {
		compress!(dir, report)?
	}
	recording = Path.utf8("${dir}/demo.gif")
	bytes = Path.size_in_bytes!(recording) ? |error| "could not measure the GIF: ${Str.inspect(error)}"
	if bytes == 0 or bytes >= 400 * 1024 {
		return Err("the ${kb(bytes)} GIF in ${dir} must be below 400 KB before it can replace the README tile")
	}
	Path.copy!(recording, Path.utf8("docs/images/${name}.gif")) ? |error| "could not save the tile: ${Str.inspect(error)}"
	Ok({ bytes, frames: report.frames, ms: report.ms })
}

compress! : Str, { frames : U64, ms : U64 } => Try({}, Str)
compress! = |dir, report| {
	manifest = Path.read_utf8!(Path.utf8("${dir}/frames.txt")) ? |_| "the host wrote no frame list"
	frames = Spec.parse_frames_txt(manifest) ? |_| "the host wrote an invalid frame list"
	var $timings = []
	var $sizes = []
	var $elapsed = 0
	for { file, ms } in frames {
		bytes = Path.read_bytes!(Path.utf8("${dir}/${file}")) ? |_| "could not read ${file}"
		size = Demo.png_size(bytes) ? |_| "${file} is not a PNG"
		$sizes = $sizes.append(size)
		$timings = $timings.append({ file, at_ms: $elapsed })
		$elapsed = $elapsed + ms
	}
	if $elapsed != report.ms or frames.len() != report.frames {
		return Err("the frames disagree with the host's count or duration")
	}
	Path.write_utf8!(Path.utf8("${dir}/frames.ffconcat"), Demo.concat_list($timings, $elapsed)) ? |_| "could not write the frame list"
	ffmpeg!(["-f", "concat", "-safe", "1", "-i", "${dir}/frames.ffconcat", "-filter_complex", Demo.frames_filter(Demo.tile_height($sizes)), "-fps_mode", "vfr", "-c:v", "ffv1", "${dir}/frames.mkv"])?
	ffmpeg!(["-i", "${dir}/frames.mkv", "-filter_complex", Demo.gif_filter, "-fps_mode", "vfr", "-loop", "0", "-final_delay", "150", "${dir}/demo.gif"])
}

ffmpeg! : List(Str) => Try({}, Str)
ffmpeg! = |args| {
	output = Cmd.new("ffmpeg").args(["-v", "error", "-y"].concat(args).map(OsStr.from_str)).stdin(Null).run!() ? |error| "could not run ffmpeg (is it on PATH?): ${Str.inspect(error)}"
	match output.status {
		Exited(0) => Ok({})
		_ => Err("ffmpeg ${Str.join_with(args, " ")} failed:\n${Str.from_utf8_lossy(output.stderr_bytes)}")
	}
}

kb : U64 -> Str
kb = |bytes| "${((bytes + 512) // 1024).to_str()} KB"

compare_str : Str, Str -> [Before, Same, After]
compare_str = |a, b| compare_bytes(a.to_utf8(), b.to_utf8())

compare_bytes : List(U8), List(U8) -> [Before, Same, After]
compare_bytes = |a, b|
	match (a, b) {
		([], []) => Same
		([], _) => Before
		(_, []) => After
		([x, .. as xs], [y, .. as ys]) => if (x < y) Before else if (x > y) After else compare_bytes(xs, ys)
	}

note! : Str => {}
note! = |line| Stdout.line!(line) ?? {}

warn! : Str => {}
warn! = |line| Stderr.line!(line) ?? {}

expect kb(300_000) == "293 KB"
