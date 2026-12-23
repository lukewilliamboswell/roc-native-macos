import CmdHost
import Engine
import FileInternal
import ServiceWire

## Run another program of the Mac from a worker job, such as `codesign` or a tool
## of your own. List `Grants.cmd` with its path, and `Grants.workers`.
##
## No shell reads the command, so an argument reaches the program as it is
## written. A job that waits for a program holds no worker, so other jobs run
## meanwhile. A program ends with its job, and when the app quits.
Cmd := [].{

	## What macOS reported for a failure that has no tag of its own. `NoFixture`:
	## a spec starts no programs unless it has `(live-effects cmd)`.
	Cause : [Posix(I32), NoFixture]

	## How a program ended: with a status, which is 0 for success, or by a signal.
	Exit : [Exited(U8), Signalled(U8)]

	Output : { exit : Exit, stdout : List(U8), stderr : List(U8) }

	RunError : [
		## `Grants.cmd` does not list this path, letter by letter. A name without a
		## folder is in no list, and nothing is looked up in `PATH`.
		NotGranted,

		## There is nothing at the path, or a script's interpreter is not there.
		NotFound,

		## It is a folder, may not be run, or is in no form that macOS runs.
		NotExecutable,

		## The argument at this place has a NUL byte. The first one has 0.
		InvalidArgument({ index : U64 }),

		## The file at this place is only a part of one, was made by a job or came
		## with a response, or has gone or changed since it was picked.
		FileArgument({ index : U64 }),

		## `cwd` is no folder with an absolute path, or `env` has a name that is
		## empty, has a `=` or starts with `DYLD_`, or a NUL byte.
		InvalidSetting,

		## The job, or the app, runs as many as it may.
		TooManyProcesses({ limit : U64 }),

		## The program wrote more than this to one stream. It was ended.
		TooLarge({ limit : U64 }),
		Unavailable(Cause),
		WrongContext,
	]

	## The program at an absolute path.
	new : Str -> Command
	new = |program| Command.({ program, arguments: [], folder: Root, environment: [], errors: Unset })

	## A program to run. Building one starts nothing.
	Command :: {
		program : Str,
		arguments : List([Text(Str), Whole(Engine.File)]),
		folder : [Root, Folder(Str)],
		environment : List({ name : Str, value : Str }),
		errors : [Unset, Pipe, Discard, MergeStdout],
	}.{

		## Add arguments. Put `--` before one that a person or a server wrote, or
		## the program can take it for an option.
		args : Command, List(Str) -> Command
		args = |command, texts| { ..command, arguments: command.arguments.concat(texts.map(|text| Text(text))) }

		## Add the path of a file that a person picked or dropped.
		arg_file : Command, Engine.File -> Command
		arg_file = |command, file| { ..command, arguments: command.arguments.append(Whole(file)) }

		## The folder that the program starts in, as an absolute path. It is `/`
		## otherwise.
		cwd : Command, Str -> Command
		cwd = |command, folder| { ..command, folder: Folder(folder) }

		## Set a variable. The program has `HOME`, `USER`, `LOGNAME` and `TMPDIR` of
		## the app and the `PATH` `/usr/bin:/bin:/usr/sbin:/sbin`, and no other.
		env : Command, { name : Str, value : Str } -> Command
		env = |command, variable| { ..command, environment: command.environment.append(variable) }

		## Where its errors go. Unless this says otherwise, `output!` gives them as
		## `stderr`. `MergeStdout` puts them into the output, in the order written.
		stderr : Command, [Pipe, Discard, MergeStdout] -> Command
		stderr = |command, errors| {
			..command,
			errors: match errors {
				Pipe => Pipe
				Discard => Discard
				MergeStdout => MergeStdout
			},
		}

		## Run it to its end, with an empty input. It holds up to 16 MiB of each
		## stream. A status other than 0 is no error here, so look at `exit`. It also
		## waits for a program that this one started and that still has its output.
		output! : Command => Try(Output, RunError)
		output! = |command| ran(CmdHost.output!(command_request(command, Pipe)))
	}

	## Private to the platform's tests: every answer has one tag.
	decode_output : List(U8) -> Try(Output, RunError)
	decode_output = |answer| ran(answer)

	encode : Command -> List(U8)
	encode = |command| command_request(command, Pipe)
}

## `program:str has_folder:u8 [folder:str] errors:u8`, then a count and the
## arguments, each `0 text:str` or `1 token:u64 start:u64 length:u64`, then a
## count and the variables, each `name:str value:str`.
command_request : Cmd.Command, [Pipe, Discard] -> List(U8)
command_request = |{ program, arguments, folder, environment, errors }, otherwise| {
	place = match folder {
		Root => [0.U8]
		Folder(path) => ServiceWire.put_str([1], path)
	}
	rule = match errors {
		Pipe => 0.U8
		Discard => 1
		MergeStdout => 2
		Unset =>
			match otherwise {
				Pipe => 0
				Discard => 1
			}
	}
	head = ServiceWire.put_str([], program).concat(place).append(rule) |> ServiceWire.put_u32(arguments.len().to_u32_wrap())
	with_arguments = arguments.fold(
		head,
		|out, argument| match argument {
			Text(text) => ServiceWire.put_str(out.append(0), text)
			Whole(file) => {
				{ token, start, len } = FileInternal.file_ref(file)
				out.append(1) |> ServiceWire.put_u64(token) |> ServiceWire.put_u64(start) |> ServiceWire.put_u64(len)
			}
		},
	)
	environment.fold(
		with_arguments |> ServiceWire.put_u32(environment.len().to_u32_wrap()),
		|out, { name, value }| out |> ServiceWire.put_str(name) |> ServiceWire.put_str(value),
	)
}

ran : List(U8) -> Try(Cmd.Output, Cmd.RunError)
ran = |answer| match answer {
	[0, how, code, .. as rest] => {
		length = ServiceWire.get_u64(rest, 0) ?? crash "contract: the output of a program lacks its length"
		Ok({ exit: ended(how, code), stdout: rest.sublist({ start: 8, len: length }), stderr: rest.drop_first(8 + length) })
	}
	_ => Err(refused(answer))
}

ended : U8, U8 -> Cmd.Exit
ended = |how, code| match how {
	0 => Exited(code)
	1 => Signalled(code)
	_ => crash "contract: a program ended in an unknown way"
}

refused : List(U8) -> Cmd.RunError
refused = |answer| match answer {
	[160] => NotFound
	[161] => NotExecutable
	[162, ..] => InvalidArgument({ index: number(answer) })
	[163, ..] => FileArgument({ index: number(answer) })
	[164] => InvalidSetting
	[165, ..] => TooManyProcesses({ limit: number(answer) })
	[166, ..] => TooLarge({ limit: number(answer) })
	[167, ..] => Unavailable(cause(answer))
	[253] => NotGranted
	[254] => WrongContext
	_ => crash "contract: malformed answer about a program"
}

number : List(U8) -> U64
number = |answer| ServiceWire.get_u64(answer, 1) ?? crash "contract: an answer about a program lacks its number"

cause : List(U8) -> Cmd.Cause
cause = |answer| match answer.get(1) {
	Ok(0) => NoFixture
	Ok(1) => Posix((ServiceWire.get_u32(answer, 2) ?? crash "contract: an answer about a program lacks its code").to_i32_wrap())
	_ => crash "contract: an answer about a program names an unknown source"
}

expect {
	command = Cmd.new("/a").args(["b", ""]).env({ name: "N", value: "v" }).cwd("/")
	head = [2, 0, 0, 0, '/', 'a', 1, 1, 0, 0, 0, '/', 0]
	arguments = [2, 0, 0, 0, 0, 1, 0, 0, 0, 'b', 0, 0, 0, 0, 0]
	variables = [1, 0, 0, 0, 1, 0, 0, 0, 'N', 1, 0, 0, 0, 'v']
	Cmd.encode(command) == head.concat(arguments).concat(variables)
}

expect Cmd.encode(Cmd.new("").stderr(MergeStdout)) == [0, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0]
expect ran([0, 0, 3, 1, 0, 0, 0, 0, 0, 0, 0, 'o', 'e', 'r']) == Ok({ exit: Exited(3), stdout: ['o'], stderr: ['e', 'r'] })
expect ran([0, 1, 9, 0, 0, 0, 0, 0, 0, 0, 0]) == Ok({ exit: Signalled(9), stdout: [], stderr: [] })
expect ran([160]) == Err(NotFound)
expect ran([162, 2, 0, 0, 0, 0, 0, 0, 0]) == Err(InvalidArgument({ index: 2 }))
expect ran([165, 16, 0, 0, 0, 0, 0, 0, 0]) == Err(TooManyProcesses({ limit: 16 }))
expect ran([167, 0, 0, 0, 0, 0]) == Err(Unavailable(NoFixture))
expect ran([167, 1, 7, 0, 0, 0]) == Err(Unavailable(Posix(7)))
expect ran([253]) == Err(NotGranted)
