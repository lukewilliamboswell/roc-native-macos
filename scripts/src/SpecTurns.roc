import cli.Cmd
import cli.Path
import cli.Stdout
import SpecCase

## Run the gate's runner on a program that loses drags, because macOS does so
## too rarely to test it: which specs start again, when, and what counts.
SpecTurns := [].{

	run! : () => Try(List(Str), _)
	run! = || {
		dir = "build/spec-turns"
		if Path.exists!(Path.utf8(dir))? {
			Path.delete_all!(Path.utf8(dir))?
		}
		Path.create_all!(Path.utf8("${dir}/tests/specs"))?
		Path.create_all!(Path.utf8(SpecCase.directory))?
		Path.write_utf8!(Path.utf8("${dir}/app"), program)?
		_ = Cmd.new("/bin/chmod").args(["+x", "${dir}/app"]).run!()?
		specs = ["once", "always", "quiet", "other"].map(|name| { name, spec: "tests/specs/${name}.scm" })
		for { name, spec } in specs {
			Path.write_utf8!(Path.utf8("${dir}/${spec}"), "(test \"${name}\" (steps (window-size ${width(name)} 300)))\n")?
			SpecCase.clear!(dir, spec)?
		}
		Stdout.line!("Four runs of a program that loses drags. The spec \"always\" is to fail.")?
		done = SpecCase.run_all!(4, specs.map(|{ spec, .. }| { dir, spec, program: "${dir}/app", bounds: Judged, metrics: Bool.False, how: Built }), Bool.False)?
		log = Path.read_utf8!(Path.utf8("${dir}/log"))?.drop_suffix("\n").split_on("\n")
		first = |name| "${SpecCase.first_directory}/${SpecCase.capture(dir, "tests/specs/${name}.scm").drop_suffix(".db")}.lost-drag.db"
		sql = "SELECT value FROM metadata WHERE key='run';"
		second = SpecCase.query!("${SpecCase.directory}/${SpecCase.capture(dir, "tests/specs/once.scm")}", sql)
		firsts = (SpecCase.query!(first("once"), sql), SpecCase.query!(first("always"), sql))
		alone = |name| ["start ${width(name)}", "end ${width(name)}"]
		last = log.take_last(4)
		checks = [
			(log.len() == 12, "Six starts and ends were due, and the log has ${Str.inspect(log)}."),
			(last == alone("once").concat(alone("always")) or last == alone("always").concat(alone("once")), "The two lost specs must come last, one after the other, and the log has ${Str.inspect(log)}."),
			(done.problems.len() == 1 and done.problems.all(|text| text.starts_with("${dir}/tests/specs/always.scm: ")), "Only the spec that lost both drags must fail, and the problems are ${Str.inspect(done.problems)}."),
			(done.kept.len() == 4, "Each spec counts once, and ${done.kept.len().to_str()} were counted."),
			(second == Ok(["2"]) and firsts == (Ok(["1"]), Ok(["1"])), "The second recording must be in place and the first ones kept, and they are ${Str.inspect((second, firsts))}."),
		]
		problems = checks.drop_if(|(holds, _)| holds).map(|(_, text)| "A spec that lost its drag: ${text}")
		for { spec, .. } in specs {
			SpecCase.clear!(dir, spec)?
		}
		for path in [first("once"), first("always")].map(|name| [name, "${name}-wal"]).join() {
			if Path.exists!(Path.utf8(path))? {
				Path.delete!(Path.utf8(path))?
			}
		}
		if problems.is_empty() {
			Path.delete_all!(Path.utf8(dir))?
		}
		Ok(problems)
	}
}

## The program reads which spec it runs from the width in its steps.
width : Str -> Str
width = |name| match name {
	"once" => "601"
	"always" => "602"
	"quiet" => "603"
	_ => "604"
}

program : Str
program =
	\\#!/bin/sh
	\\width=$(awk '$2 == "window-size" { print $3 }')
	\\echo "start $width" >> log
	\\run=1
	\\[ ! -e "ran-$width" ] || run=2
	\\: > "ran-$width"
	\\db=$(echo "$ROC_HOST_OBSERVE" | sed 's/.*to=//')
	\\/usr/bin/sqlite3 "$db" "CREATE TABLE metadata (key, value); INSERT INTO metadata VALUES ('roc_peak_bytes', '7'), ('run', '$run');"
	\\[ "$width" -lt 603 ] || sleep 0.2
	\\echo "  memory        peak Roc heap 7 bytes" >&2
	\\echo "end $width" >> log
	\\if [ "$width" = 602 ] || [ "$width$run" = 6011 ]; then
	\\  echo "@1 lost-drag the window stopped"
	\\  exit 1
	\\fi
	\\echo "@done"
	\\
