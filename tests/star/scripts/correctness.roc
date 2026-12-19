app [target] {
	scripts: "../../../scripts/src/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import star.Fuzz
import star.Star
import scripts.Repo

target = Star.suite([header_reader, pin_drift])

## Generate lists of package names and URLs, interleaved with comment text.
## A second parse leaves the map open and must report the line where it ends.
header_reader = Fuzz.target_with({
	name: "package-header",
	generator: Fuzz.map2(Fuzz.list(Fuzz.u8, 24), Fuzz.str, |choices, noise| { choices, noise }),
	test: |{ choices, noise }| {
		if reads_package_header(choices, noise) and reports_valid_line(noise) {
			Fuzz.keep
		} else {
			crash "The header reader lost a package pin or its malformed line"
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "empty-map", revision: "1", make: || { choices: [], noise: "}" } }),
		Fuzz.example({ name: "comments-and-inline-entries", revision: "1", make: || { choices: [0, 1, 2, 255], noise: "\" # }\r\n packages {" } }),
	],
})

reads_package_header : List(U8), Str -> Bool
reads_package_header = |choices, noise| {
	comment = noise.replace_each("\n", " ").replace_each("\r", " ")
	pins = choices.map_with_index(
		|byte, index| Repo.PackagePin.{
			name: "pkg_${index.to_str()}",
			url: "https://example.test/pkg/releases/download/0.1.${byte.to_str()}/asset.tar.zst",
		},
	)
	lines = pins.map_with_index(
		|pin, index| {
			field = "${pin.name}: \"${pin.url}\","
			if (choices.get(index) ?? 0) % 2 == 0 {
				"\t${field} # ${comment}\n\n"
			} else {
				"\t# ${comment}\n\t${field} "
			}
		},
	)
	prefix = ["# ${comment}\n", "app [main] { pf: platform \"local/main.roc\",\n"]
	entries = Str.join_with(prefix.concat(lines), "")
	line_count = entries.split_on("\n").len()
	Repo.parse_package_pins("${entries}\n}") == Ok(pins) and
		match Repo.parse_package_pins(entries) {
			Err(MalformedPackageHeader({ line, reason })) => line == line_count and !reason.is_empty()
			Ok(_) => Bool.False
		}
}

reports_valid_line : Str -> Bool
reports_valid_line = |noise| {
	source = "app [main] {\n${noise.replace_each("\r", "\n")}"
	match Repo.parse_package_pins(source) {
		Ok(_) => Bool.True
		Err(MalformedPackageHeader({ line, reason })) => line > 0 and line <= source.split_on("\n").len() and !reason.is_empty()
	}
}

## A substituted byte anywhere in the app's URL must fail package policy.
pin_drift = Fuzz.target_with({
	name: "package-pin-drift",
	generator: Fuzz.map2(Fuzz.u8, Fuzz.u8, |position, byte| { position, byte }),
	test: |{ position, byte }| {
		if detects_drift(position.to_u64(), byte) {
			Fuzz.keep
		} else {
			crash "The package policy missed a one-byte URL change"
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "scheme-separator", revision: "1", make: || { position: 5, byte: 7 } }),
		Fuzz.example({ name: "archive-byte", revision: "2", make: || { position: 72, byte: 3 } }),
	],
})

pin_url : Str
pin_url = "${pin_release}${pin_hash}.tar.zst"

pin_release : Str
pin_release = "https://github.com/example/roc-time/releases/download/0.6.1/roc-time-"

pin_hash : Str
pin_hash = "ABC123"

detects_drift : U64, U8 -> Bool
detects_drift = |position, byte| {
	url = pin_url
	bytes = url.to_utf8()
	offset = position % bytes.len()
	replacement = 'a' + (byte % 26)
	new_byte = if (bytes.get(offset) == Ok(replacement)) '0' else replacement
	wrong = Str.from_utf8_lossy(bytes.set(offset, new_byte) ?? bytes)
	path = "tests/apps/packages/src/main.roc"
	check = |alias, candidate| Repo.package_pin_problems({
		main_root: "packages { time: \"${url}\" }",
		test_root: "package [Ui] { time: \"${url}\" }",
		apps: [{ path, source: "app [main] { ${alias}: \"${candidate}\" }" }],
		licenses: "- [roc-time](${url})",
		sbom: "{\"components\":[{\"download\":\"${url}\"}]}",
		docs: "// package-pins\n|===\n| Name | Release (copy the link address)\n| `time` | ${url}[0.6.1]\n|===\n// end-package-pins",
	})
	# Only the hash changes here. Both URLs therefore identify the same
	# release bundle even though the app uses a different Roc alias.
	hash = pin_hash.to_utf8()
	hash_offset = position % hash.len()
	hash_byte = if (hash.get(hash_offset) == Ok('1' + (byte % 9))) 'A' else '1' + (byte % 9)
	changed_hash = Str.from_utf8_lossy(hash.set(hash_offset, hash_byte) ?? hash)
	renamed = "${pin_release}${changed_hash}.tar.zst"
	check("time", url) == []
		and check("dates", url) == []
		and check("time", wrong).any(|problem| problem.starts_with("${path} pins time"))
		and check("dates", renamed).any(|problem| problem.starts_with("${path} pins dates"))
}

## Include one case for every possible changed position independently of fuzz sampling.
expect pin_url.to_utf8().map_with_index(|_, index| detects_drift(index, 0)).all(|ok| ok)
