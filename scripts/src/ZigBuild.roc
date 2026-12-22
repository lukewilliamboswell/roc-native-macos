import cli.Cmd
import cli.Env
import cli.OsStr
import cli.Path
import cli.Stderr
import Build
import Jobs
import Programs
import Reuse

## The installed compiler and the worker runtime, shared by the
## host build and by the headless Swift test runners.
ZigBuild := [].{
	check! : Str => Try({ version : Str, audit_note : Str }, Str)
	check! = |override| {
		path = Build.zig_pin_path
		action = Path.read_utf8!(Path.utf8(path)) ? |_| "Could not read ${path}."
		expected = Build.zig_pin(action) ? |NoPin(field)| "Missing Zig pin ${field} in ${path}."
		found = (Cmd.new("zig").args(["version"]).capture!() ?? "").trim()
		match Build.zig_check(expected, found, override)? {
			Pinned => {}
			Differs(version) => {
				Stderr.line!("build: ROC_HOST_TOOLCHAIN=any allows Zig ${version} in place of ${expected} pinned in ${path}.") ? |_| "Could not report the Zig version."
			}
		}
		Ok({ version: found, audit_note: Build.zig_audit_note(expected, found) })
	}

	## The worker runtime for a target, built when `host/zig` or its options
	## have changed. Packages come from Zig's own global cache. Its local
	## files stay outside the fingerprinted `host/zig/`.
	library! : Build.HostTarget, Build.Sanitizer => Try(Str, Str)
	library! = |target, sanitizer| {
		work = ZigBuild.work!(target, sanitizer, Library)?
		match Programs.run!(Reuse, 1, [work])?.first() {
			Ok(problem) => Err(problem)
			Err(_) => Ok(work.output)
		}
	}

	## Install the library, or run its own tests.
	work! : Build.HostTarget, Build.Sanitizer, [Library, Tests] => Try(Programs.Work, Str)
	work! = |target, sanitizer, goal| {
		dir = Build.zig_dir(target, sanitizer)
		root = root!()?
		args = Build.zig_args(target, { prefix: "${root}/${dir}", caches: "${root}/build" }, sanitizer)
		step = Jobs.step("zig", if (goal == Tests) args.append("test") else args)
		# Zig compiles the C sources against the selected Xcode's SDK.
		xcode = Cmd.new("xcodebuild").args(["-version"]).capture!() ?? ""
		Ok({
			subject: {
				name: if (goal == Tests) "zig-tests" else dir,
				roots: [],
				files: Reuse.sources!(["host/zig"])?,
				facts: [Reuse.tool!("zig", ["version"])?, "xcode ${xcode.trim()}", step.shown],
			},
			output: if (goal == Tests) "" else Build.zig_library(dir),
			steps: [{ ..step, command: step.command.cwd(Path.utf8("host/zig")) }],
		})
	}

	## A runtime built apart from every other, to compare two hosts.
	private! : Build.HostTarget, Str => Try(Str, Str)
	private! = |target, dir| {
		root = root!()?
		args = Build.zig_args(target, { prefix: "${root}/${dir}/zig", caches: "${root}/${dir}" }, Plain)
		step = Jobs.step("zig", args)
		command = step.command.cwd(Path.utf8("host/zig")).env("ZIG_GLOBAL_CACHE_DIR", OsStr.from_str("${root}/build/zig-global"))
		result = command.inherit_stdio().run!() ? |_| "Could not run Zig for ${target.roc}."
		match result.status {
			Exited(0) => Ok(Build.zig_library("${dir}/zig"))
			_ => Err("Zig could not build the worker runtime for ${target.roc} in ${dir} (${Str.inspect(result.status)}).")
		}
	}
}

root! : () => Try(Str, Str)
root! = || Env.cwd!().map_ok(|root| root.display()).map_err(|_| "Could not find the checkout to build the worker runtime.")
