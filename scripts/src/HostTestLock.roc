import cli.Cmd
import cli.Env
import cli.OsStr
import cli.Path
import cli.Signal
import cli.Stderr
import cli.System

## One workspace has one trace tree and shared Swift test executables. Hold
## the macOS advisory lock from generation through replay. A child that
## builds the runner inherits the marker and the parent's protection.
HostTestLock := [].{
	held! : () => Bool
	held! = || (Env.var_str!(OsStr.from_str("ROC_MACOS_HOST_TEST_LOCK")) ?? "") == "1"

	run! : Str, List(OsStr) => Try({}, _)
	run! = |script, args| HostTestLock.locked!(script, args, "build/host-tests.lock", "ROC_MACOS_HOST_TEST_LOCK")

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
		cmd = Cmd.new("lockf").args(["-k", path, "roc-stable", script, "--"].map(OsStr.from_str).concat(args)).env(OsStr.from_str(marker), "1")
		# Cancellation must also stop the compiler or Quint before another run.
		match cmd.manage_tree(Bool.True).inherit_stdio().run!() {
			Ok({ status: Exited(0), .. }) => Ok({})
			Ok({ status: Exited(code), .. }) => Err(Exit(code))
			Ok({ status: Signaled(signal), .. }) => Err(Exit(128 + signal))
			Err(Interrupted) => Err(Interrupted)
			Err(CmdErr(_)) => {
				Stderr.line!("Could not run ${script} under the macOS lockf utility.")?
				Err(Exit(1))
			}
		}
	}
}
