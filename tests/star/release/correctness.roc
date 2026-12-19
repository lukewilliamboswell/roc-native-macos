app [target] {
	scripts: "../../../scripts/src/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import scripts.Release
import star.Fuzz
import star.Star

target = Star.suite([round_trip, rejected_inputs])

round_trip = Fuzz.target_with({
	name: "suite-json",
	generator: Fuzz.list(Fuzz.str, 20),
	test: |texts| {
		release = "0.0.4"
		dependencies = ["https://github.com/example/native/releases/download/0.0.4/platform.tar.zst"]
		apps = texts.map_with_index(
			|text, index| {
				path: "examples/demo-${index.to_str()}/src/main.roc",
				cases: [case("first", text), case("second", "")],
			},
		)
		match Release.suite({ release, dependencies, apps }) {
			Err(NoApplications) if texts.is_empty() => Fuzz.keep
			Ok(rendered) => {
				decoded : Try(Release.Suite, _)
				decoded = Json.parse(rendered)
				if decoded == Ok({ schema_version: 1, release, dependencies, apps }) {
					Fuzz.keep
				} else {
					crash "suite JSON lost an app or changed a case"
				}
			}
			_ => crash "suite rejected valid examples"
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "all-escapes", revision: "1", make: || ["click\tbutton\t−\n", "a \"quoted\" path\\dir", "café \u(0000)"] }),
		Fuzz.example({ name: "empty-app-list", revision: "1", make: || [] }),
	],
})

case : Str, Str -> Release.SuiteCase
case = |name, text| {
	name,
	args: ["--spec", ".."],
	stdin: "roc-spec 1\n0\ttime\t0\n${text}",
	stdout: "@1 obs\n|${text}\n@done\n",
	stderr: text,
	exit_code: 0,
}

rejected_inputs = Fuzz.target_with({
	name: "suite-validation",
	generator: Fuzz.u8,
	test: |choice| {
		path = "examples/demo/src/main.roc"
		one = { path, cases: [case("one", "")] }
		(apps, expected) = match choice % 6 {
			0 => ([], NoApplications)
			1 => ([{ ..one, cases: [] }], EmptyCases(path))
			2 => ([{ ..one, cases: [case("repeat", ""), case("repeat", "different")] }], DuplicateCaseName({ app_path: path, name: "repeat" }))
			3 => ([{ ..one, path: "examples/音/src/main.roc" }], NonAsciiPath("examples/音/src/main.roc"))
			4 => (List.repeat(one, 101), TooManyApps(101))
			_ => ([{ ..one, cases: List.repeat(case("one", ""), 101) }], TooManyCases({ app_path: path, count: 101 }))
		}
		if Release.suite({ release: "0.0.4", dependencies: [], apps }) == Err(expected) {
			Fuzz.keep
		} else {
			crash "invalid suite was accepted or misdiagnosed"
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "duplicate-case-name", revision: "1", make: || 2 }),
		Fuzz.example({ name: "case-count-limit", revision: "1", make: || 5 }),
	],
})
