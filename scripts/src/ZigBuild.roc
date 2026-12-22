import cli.Cmd
import cli.Env
import cli.OsStr
import cli.Path
import cli.Stderr
import Build
import Jobs

## The installed compiler and the checkout's own caches, shared by the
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

	## Zig 0.17.1 takes the global cache via its environment. Its `--cache-dir`
	## and `--pkg-dir` switches put local files below the target directory,
	## so a compile never writes into the fingerprinted `host/zig/`.
	compile! : Build.HostTarget, Str, Build.Sanitizer => Try({}, Str)
	compile! = |target, dir, sanitizer| {
		step = ZigBuild.step!(target, dir, sanitizer, Library)?
		result = step.command.inherit_stdio().run!() ? |_| "Could not run Zig for ${target.roc}."
		match result.status {
			Exited(0) => Ok({})
			_ => Err("Zig could not build the worker runtime for ${target.roc} in ${dir} (${Str.inspect(result.status)}).")
		}
	}

	## The command that installs the library, or runs its own tests.
	step! : Build.HostTarget, Str, Build.Sanitizer, [Library, Tests] => Try(Jobs.Step, Str)
	step! = |target, dir, sanitizer, goal| {
		root = Env.cwd!() ? |_| "Could not find the checkout to build the worker runtime."
		base = root.display()
		args = Build.zig_args(target, "${base}/${dir}", sanitizer)
		step = Jobs.step("zig", if (goal == Tests) args.append("test") else args)
		Ok({ ..step, command: step.command.cwd(Path.utf8("host/zig")).env("ZIG_GLOBAL_CACHE_DIR", OsStr.from_str("${base}/build/zig-cache")) })
	}
}
