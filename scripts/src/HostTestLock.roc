import cli.Cmd
import cli.Env
import cli.OsStr
import cli.Path
import cli.Signal
import cli.Stderr
import cli.System

## One workspace has one trace tree and shared Swift test executables. Hold
## an advisory lock from generation through replay. A child that
## builds the runner inherits the marker and the parent's protection.
HostTestLock := [].{
	held! : () => Bool
	held! = || (Env.var_str!(OsStr.from_str("ROC_MACOS_HOST_TEST_LOCK")) ?? "") == "1"

	run! : Str, List(OsStr) => Try({}, _)
	run! = |script, args| HostTestLock.locked!(script, args, "build/host-tests.lock", "ROC_MACOS_HOST_TEST_LOCK")

	## The suites' programs and reports have one home below `build/star`. A
	## run clears and trims reports, so it must be the only one there.
	star_held! : () => Bool
	star_held! = || (Env.var_str!(OsStr.from_str("ROC_MACOS_STAR_LOCK")) ?? "") == "1"

	star! : List(OsStr) => Try({}, _)
	star! = |args| HostTestLock.locked!("scripts/star.roc", args, "build/star.lock", "ROC_MACOS_STAR_LOCK")

	## Independent gates need separate markers. The capture directory
	## stays locked through its last consumer, even when that consumer
	## takes the Swift test lock to validate the recordings.
	locked! : Str, List(OsStr), Str, Str => Try({}, _)
	locked! = |script, args, path, marker| {
		match System.target!().os() {
			MacOS(os) => Signal.catch!([Interrupt, Terminate(os.unix())])?
			Linux(os) => Signal.catch!([Interrupt, Terminate(os.unix())])?
			Windows(_) => Signal.catch!([Interrupt])?
		}
		Path.create_all!(Path.utf8("build"))?
		# Keep the file across runs so every waiter locks the same inode.
		script_args = ["roc-stable", script, "--"]
		{ program, before } = match System.target!().os() {
			MacOS(_) => { program: "lockf", before: ["-k", path].concat(script_args) }
			Linux(_) => { program: "flock", before: [path].concat(script_args) }
			# Windows has no such tool, and only the suites run there.
			Windows(_) => { program: "roc-stable", before: script_args.drop_first(1) }
		}
		cmd = Cmd.new(OsStr.from_str(program)).args(before.map(OsStr.from_str).concat(args)).env(OsStr.from_str(marker), "1")
		# Cancellation must also stop the compiler or Quint before another run.
		match cmd.manage_tree(Bool.True).inherit_stdio().run!() {
			Ok({ status: Exited(0), .. }) => Ok({})
			Ok({ status: Exited(code), .. }) => Err(Exit(code))
			Ok({ status: Signaled(signal), .. }) => Err(Exit(128 + signal))
			Err(Interrupted) => Err(Interrupted)
			Err(CmdErr(_)) => {
				Stderr.line!("Could not run ${script} with ${program}.")?
				Err(Exit(1))
			}
		}
	}
}
