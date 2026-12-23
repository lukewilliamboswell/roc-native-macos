import cli.Cmd
import cli.Duration
import cli.OsStr
import cli.Path
import Jobs
import Spec
import SpecFile

## The server that specs with live TCP connections talk to, tests/tool/tcp_server.zig.
TcpServer := [].{

	## Run `body!` with the server if one of these specs needs it. The server ends
	## with its input, so also when this check is killed.
	during! : List({ dir : Str, spec : Str }), (() => Try(a, _)) => Try(a, _)
	during! = |specs, body!| {
		var $needed = Bool.False
		for { dir, spec } in specs {
			$needed = $needed or TcpServer.is_needed(Path.read_utf8!(Path.utf8("${dir}/${SpecFile.source_file(spec)}")) ?? "")
		}
		if !$needed {
			return body!()
		}
		built = Jobs.run!(1, [{ name: program, steps: [Jobs.step("zig", ["build-exe", "-lc", source, "-femit-bin=${program}", "--cache-dir", "build/zig-local", "--global-cache-dir", "build/zig-global"])] }]) ? |problem| NoServer(problem)
		Jobs.check(built) ? |problem| NoServer(problem)
		server = Cmd.new(OsStr.from_str("./${program}")).stdin(Pipe).stdout(Pipe).stderr(MergeWithStdout).spawn!() ? |error| NoServer("Could not start ${program}: ${Str.inspect(error)}.")
		result = match server.read!(Duration.seconds(30)) {
			Ok(Stdout(bytes)) if bytes == "ready\n".to_utf8() => body!()
			Ok(Stdout(bytes)) if bytes == "taken\n".to_utf8() => Err(NoServer(TcpServer.taken(Cmd.new("/usr/sbin/lsof").args(["-nP", "-iTCP:47017-47032", "-sTCP:LISTEN", "-Fpcn"].map(OsStr.from_str)).capture!() ?? "")))
			other => Err(NoServer("${program} did not listen: ${Str.inspect(other)}."))
		}
		server.kill!() ?? {}
		server.close!() ?? {}
		result
	}

	## Whether a spec makes real connections. One that can't be read fails when it runs.
	is_needed : Str -> Bool
	is_needed = |spec| match Spec.parse(spec) {
		Ok({ setup, .. }) => setup.live == TcpOnly or setup.live == All
		Err(_) => Bool.False
	}

	## Who has the port, from the fields that `lsof -Fpc` prints.
	taken : Str -> Str
	taken = |fields| {
		field = |letter| fields.split_on("\n").keep_if(|line| line.starts_with(letter)).map(|line| line.drop_prefix(letter)).first() ?? "unknown"
		"Port ${field("n").split_on(":").last() ?? "unknown"} is taken by ${field("c")}, process ${field("p")}, so specs with TCP connections can't run. Run them when that program has ended."
	}
}

source : Str
source = "tests/tool/tcp_server.zig"

program : Str
program = "build/tcp-server"

expect TcpServer.is_needed("(test \"a\" (setup (worker-pool 1)\n (live-effects   tcp)) (steps (await-work)))")
expect TcpServer.is_needed("(test \"a\" (setup (live-effects)) (steps (await-work)))")
expect !TcpServer.is_needed("; (live-effects tcp)\n(test \"a\" (setup (live-effects http)) (steps (await-work)))")
expect TcpServer.taken("p123\nctcp-server\nf3\nn127.0.0.1:47019\n") == "Port 47019 is taken by tcp-server, process 123, so specs with TCP connections can't run. Run them when that program has ended."
