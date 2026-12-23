app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
	tool: "../../../cli/test.roc",
}

import star.Fuzz
import star.Star
import tool.Command
import tool.Observe
import tool.Queries

target = Star.suite([paths, filenames, unknown_queries])

paths = Fuzz.target_with({
	name: "sqlite-filename-arguments",
	generator: Fuzz.map2(Fuzz.str, Fuzz.str, |capture, other| { capture, other }),
	test: |input| {
		if path_roundtrip(input) {
			Fuzz.keep
		} else {
			crash "SQLite's arguments changed a capture filename"
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "spaces-and-quotes", revision: "1", make: || { capture: "a 'full' \"run\".db", other: "b's \"new\" run's.db" } }),
		Fuzz.example({ name: "option-prefix", revision: "1", make: || { capture: "-readonly", other: "-help" } }),
		Fuzz.example({ name: "special-sqlite-syntax", revision: "1", make: || { capture: ":memory:", other: "file:run.db?mode=memory" } }),
	],
})

filenames = Fuzz.target_with({
	name: "queries-present-in-pack",
	generator: Fuzz.u8,
	test: |index| {
		query = Observe.queries.get(U8.to_u64(index) % Observe.queries.len()) ?? Health
		name = Observe.query_name(query)
		files = Queries.all.keep_if(|entry| entry.filename == "${name}.sql")
		if pack_matches() and files.map(|entry| entry.name) == [name] {
			Fuzz.keep
		} else {
			crash "Each query must name a unique file in the embedded pack"
		}
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "last-query", revision: "1", make: || 8.U8 })],
})

unknown_queries = Fuzz.target_with({
	name: "unknown-query-diagnostic",
	generator: Fuzz.str,
	test: |suffix| {
		name = "unknown-${suffix}"
		match Command.parse(["observe", "capture.db", name]) {
			Err(ObserveProblem(UnknownQuery(given)) as problem) if given == name => {
				{ code, text } = Command.explain(problem)
				if code == 2 and Observe.query_names.all(|known| text.contains(known)) {
					Fuzz.keep
				} else {
					crash "The diagnostic must list the available queries"
				}
			}
			_ => crash "An unknown name must fail to parse"
		}
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "control-characters", revision: "1", make: || "n\n'other'" })],
})

path_roundtrip : { capture : Str, other : Str } -> Bool
path_roundtrip = |{ capture, other: compared }| {
	args = Observe.sqlite_args({ capture, query_file: "compare.sql", reading: Compare({ other: compared }) })
	match args {
		["-batch", "-bail", "-readonly", "-header", "-column", "-cmd", attach, "-cmd", setup, path, ".read compare.sql"] => {
			literal = attach.drop_prefix("ATTACH '").drop_suffix("' AS other")
			parts = literal.split_on("''")
			setup.starts_with(".read ") and setup.ends_with("targets.sql") and attach.starts_with("ATTACH '") and attach.ends_with("' AS other")
				and parts.all(|part| !part.contains("'"))
				and valid_path(compared, Str.join_with(parts, "'"))
				and valid_path(capture, path)
		}
		_ => Bool.False
	}
}

valid_path : Str, Str -> Bool
valid_path = |original, actual|
	if original.starts_with("-") or original.starts_with("file:") or original == ":memory:" {
		actual == "./${original}"
	} else {
		actual == original
	}

pack_matches : () -> Bool
pack_matches = || {
	names = Observe.queries.map(Observe.query_name).concat(["checks", "compare", "growth", "rises", "targets", "transition_at"])
	entries = Queries.all
	entries.len() == names.len()
		and names.all(|name| entries.keep_if(|entry| entry.name == name and entry.filename == "${name}.sql" and !entry.sql.is_empty()).len() == 1)
}

expect pack_matches()
expect path_roundtrip({ capture: "- space \"run\"", other: "x''y' z" })
