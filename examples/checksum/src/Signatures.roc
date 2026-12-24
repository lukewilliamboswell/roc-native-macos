## Ask macOS who signed a file. This is apart from the digests: a signature needs nothing
## to compare with, so these files get no row.
import logic.Signature
import pf.Cmd
import pf.Engine exposing [Elem, File, Signal]
import pf.Ui
import pf.Worker

## The task, and how the window shows its answers.
Signatures := [].{

	## What macOS said about a file.
	Signed : { name : Str, answer : Signature.Answer }

	## The answers scroll, so that many of them leave the results in sight.
	answers : Signal(ctx, List(Signed)) -> Elem(ctx)
	answers = |found| Engine.when(
		found.map(|all| all.is_empty()),
		|| Ui.empty(),
		|| Ui.scroll(
			{ height: Fixed(72), width: Fill },
			Ui.text(found.map(|all| Str.join_with(all.map(|one| Signature.line(one.name, one.answer)), "\n")), { width: Fill, style: Caption1, overflow: Wrap }),
		),
	)

	# tag::check-signature[]
	## Ask whether this Mac would open each file. macOS reads all of a file, which can take
	## long for a large one, and the job waits.
	check : Worker.Task(List(File), List(Signed), {})
	check = Worker.task({
		name: "checksum/check-signatures",
		run!: |files| {
			var $found = []
			for file in files {
				$found = $found.append({ name: file.name(), answer: check_signature!(file) })
			}
			Ok($found)
		},
	})
}

check_signature! : File => Signature.Answer
check_signature! = |file| {
	name = file.name().with_ascii_lowercased()
	installs = name.ends_with(".pkg") or name.ends_with(".mpkg")
	kind = if (installs) ["--type", "install"] else ["--type", "open", "--context", "context:primary-signature"]
	answer = Cmd.new("/usr/sbin/spctl").args(["--assess", "-vvvv"].concat(kind)).arg_file(file).stderr(MergeStdout).output!()
	match answer {
		Ok({ exit: Exited(status), stdout, .. }) => Signature.read(status, stdout)
		Ok({ exit: Signalled(_), .. }) => NotChecked("the check was cut short, so try again")
		Err(FileArgument(_)) => NotChecked("it has gone or changed, so choose it again")
		Err(_) => NotChecked("this Mac could not start the check")
	}
}

# end::check-signature[]
