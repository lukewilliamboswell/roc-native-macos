import cli.Cmd
import cli.Duration
import cli.Monotonic
import cli.OsStr
import cli.Path
import cli.Sleep
import cli.Stdout
import Jobs
import Spec
import SpecFile

## The servers that specs with live TCP connections talk to: tests/tool/tcp_server.zig,
## and tests/tool/tls_server.py over TLS.
TcpServer := [].{

	## Run `body!` with the servers if one of these specs needs them. A server ends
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
		with_server!("./${program}", [], || with_server!("python3", ["tests/tool/tls_server.py"], body!))
	}

	## Whether a spec makes real connections. One that can't be read fails when it runs.
	is_needed : Str -> Bool
	is_needed = |spec| match Spec.parse(spec) {
		Ok({ setup, .. }) => setup.live == TcpOnly or setup.live == All
		Err(_) => Bool.False
	}

	## Who has the port, from the fields that `lsof -Fpc` prints.
	holder : Str -> Str
	holder = |fields| {
		field = |letter| fields.split_on("\n").keep_if(|line| line.starts_with(letter)).map(|line| line.drop_prefix(letter)).first() ?? "unknown"
		"Port ${field("n").split_on(":").last() ?? "unknown"} is taken by ${field("c")}, process ${field("p")}"
	}

	waits : Str -> Str
	waits = |fields| "${TcpServer.holder(fields)}. Waiting for it to end, for ${patience_minutes.to_str()} minutes at most."

	taken : Str -> Str
	taken = |fields| "${TcpServer.holder(fields)}, so specs with TCP connections can't run. Run them when that program has ended."
}

with_server! : Str, List(Str), (() => Try(a, _)) => Try(a, _)
with_server! = |command, args, body!| {
	server = started!(command, args, Monotonic.now!(), Bool.False)?
	result = body!()
	stop!(server)
	result
}

## Another checkout can run the same specs, and its servers end with them. So wait for
## the ports, longer than a run of all fixture apps takes.
started! = |command, args, began, told| {
	name = args.first() ?? command
	server = Cmd.new(OsStr.from_str(command)).args(args.map(OsStr.from_str)).stdin(Pipe).stdout(Pipe).stderr(MergeWithStdout).spawn!() ? |error| NoServer("Could not start ${name}: ${Str.inspect(error)}.")
	match server.read!(Duration.seconds(30)) {
		Ok(Stdout(bytes)) if bytes == "ready\n".to_utf8() => Ok(server)
		Ok(Stdout(bytes)) if bytes == "taken\n".to_utf8() => {
			stop!(server)
			fields = Cmd.new("/usr/sbin/lsof").args(["-nP", "-iTCP:47017-47033", "-sTCP:LISTEN", "-Fpcn"].map(OsStr.from_str)).capture!() ?? ""
			if Monotonic.elapsed!(began).to_millis() >= patience_minutes * 60_000 {
				Err(NoServer(TcpServer.taken(fields)))
			} else {
				if !told {
					Stdout.line!(TcpServer.waits(fields)) ? |_| NoServer("Could not write to standard output.")
				}
				Sleep.millis!(500) ? |_| NoServer("The wait for the ports was interrupted.")
				started!(command, args, began, Bool.True)
			}
		}
		other => {
			stop!(server)
			Err(NoServer("${name} did not listen: ${Str.inspect(other)}."))
		}
	}
}

stop! = |server| {
	server.kill!() ?? {}
	server.close!() ?? {}
}

patience_minutes : U64
patience_minutes = 5

source : Str
source = "tests/tool/tcp_server.zig"

program : Str
program = "build/tcp-server"

expect TcpServer.is_needed("(test \"a\" (setup (worker-pool 1)\n (live-effects   tcp)) (steps (await-work)))")
expect TcpServer.is_needed("(test \"a\" (setup (live-effects)) (steps (await-work)))")
expect !TcpServer.is_needed("; (live-effects tcp)\n(test \"a\" (setup (live-effects http)) (steps (await-work)))")
expect TcpServer.taken("p123\nctcp-server\nf3\nn127.0.0.1:47019\n") == "Port 47019 is taken by tcp-server, process 123, so specs with TCP connections can't run. Run them when that program has ended."
expect TcpServer.waits("p123\nctcp-server\nf3\nn127.0.0.1:47019\n") == "Port 47019 is taken by tcp-server, process 123. Waiting for it to end, for 5 minutes at most."
