import cli.Cmd
import cli.Env
import cli.OsStr
import cli.Path
import cli.Stderr
import Build
import Jobs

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

	## The worker runtime for a target. Zig keeps what has not changed.
	## Packages come from Zig's own global cache. Its local files stay outside
	## the fingerprinted `host/zig/`.
	library! : Build.HostTarget, Build.Sanitizer => Try(Str, Str)
	library! = |target, sanitizer| {
		run!(target, sanitizer, [])?
		Ok(Build.zig_library(Build.zig_dir(target, sanitizer)))
	}

	## Run the library's own tests.
	test! : Build.HostTarget => Try({}, Str)
	test! = |target| run!(target, Plain, ["test"])

	## Run the library's long searches, which no smoke run does.
	bench! : Build.HostTarget => Try({}, Str)
	bench! = |target| run!(target, Plain, ["bench"])

	## The host of the Roc jobs in `tests/switch`.
	switch_host! : Build.HostTarget => Try(Str, Str)
	switch_host! = |target| {
		run!(target, Plain, ["switch-host"])?
		Ok("${Build.zig_dir(target, Plain)}/lib/libzl-switch-host.a")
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

run! : Build.HostTarget, Build.Sanitizer, List(Str) => Try({}, Str)
run! = |target, sanitizer, goal| {
	root = root!()?
	args = Build.zig_args(target, { prefix: "${root}/${Build.zig_dir(target, sanitizer)}", caches: "${root}/build" }, sanitizer)
	step = Jobs.step("zig", args.concat(goal))
	Jobs.check(Jobs.run!(1, [{ name: "zig", steps: [{ ..step, command: step.command.cwd(Path.utf8("host/zig")) }] }])?)
}

root! : () => Try(Str, Str)
root! = || Env.cwd!().map_ok(|root| root.display()).map_err(|_| "Could not find the checkout to build the worker runtime.")
