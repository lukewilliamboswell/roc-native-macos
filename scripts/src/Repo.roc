## The pure decisions of the check script: which files are formatted, how
## stages are chosen, how package pins agree and how results print.
Repo := [].{

	## The check's stages, in the order a full run takes them.
	stages : List(Str)
	stages = ["pins", "engine", "fmt", "scripts", "specs", "manual", "tool", "glue", "build", "host-tests", "models", "test", "star", "examples", "fixtures", "bench", "matrix", "bundle"]

	## The stages named on the command line, or every stage when none is.
	## `--update` is an option of the manual, tool, examples, fixtures and matrix stages, not a
	## stage.
	selection : List(Str) -> Try({ stages : List(Str), update : Bool }, [Unknown(Str)])
	selection = |args| {
		update = args.contains("--update")
		named = args.drop_if(|arg| arg == "--" or arg == "--update")
		match named.find_first(|arg| !Repo.stages.contains(arg)) {
			Ok(unknown) => Err(Unknown(unknown))
			Err(_) =>
				if named.is_empty() {
					Ok({ stages: Repo.stages, update })
				} else {
					Ok({ stages: Repo.stages.keep_if(|stage| named.contains(stage)), update })
				}
		}
	}

	## One remote package dependency declared in a Roc module header.
	PackagePin := { name : Str, url : Str }.{
		is_eq : PackagePin, PackagePin -> Bool
		is_eq = |left, right| left.name == right.name and left.url == right.url
	}

	HeaderError : [MalformedPackageHeader({ line : U64, reason : Str })]

	## Read a platform's packages block or an app or package dependency map.
	## Return remote URLs as written, ignoring local paths and compiler pins.
	## The first malformed token is reported with its one-based line number.
	parse_package_pins : Str -> Try(List(PackagePin), HeaderError)
	parse_package_pins = |source|
		Repo.package_sources(source).map_ok(
			|entries| entries.keep_if(|entry| entry.source.contains("://")).map(|{ name, source: url }| PackagePin.{ name, url }),
		)

	PackageSource : { name : Str, source : Str }

	package_sources : Str -> Try(List(PackageSource), HeaderError)
	package_sources = |source| {
		start = Repo.skip_layout({ bytes: source.to_utf8(), index: 0, line: 1 })
		{ word, rest } = Repo.take_word(start)
		match word {
			"packages" => Repo.package_map(rest)
			"platform" => {
				label = Repo.quoted_header_text(rest)?
				required = Repo.expect_word(label.rest, "requires")?
				rigids = Repo.skip_header_group(required, '{', '}')?
				exposed = if Repo.header_byte(rigids) == '{' {
					Repo.skip_header_group(rigids, '{', '}')?
				} else {
					rigids
				}
				modules = Repo.expect_word(exposed, "exposes")?
				dependencies = Repo.skip_header_group(modules, '[', ']')?
				map = Repo.expect_word(dependencies, "packages")?
				Repo.package_map(map)
			}
			"app" | "package" => {
				map = Repo.skip_header_group(rest, '[', ']')?
				if word == "package" and Repo.header_byte(map) != '{' {
					Ok([])
				} else {
					Repo.package_map(map)
				}
			}
			_ => Ok([])
		}
	}

	HeaderCursor : { bytes : List(U8), index : U64, line : U64 }

	header_byte : HeaderCursor -> U8
	header_byte = |cursor| cursor.bytes.get(cursor.index) ?? 0

	advance : HeaderCursor -> HeaderCursor
	advance = |cursor| {
		# LF and CRLF count as one line, as does a bare CR.
		byte = Repo.header_byte(cursor)
		newline = byte == '\n' or (byte == '\r' and (cursor.bytes.get(cursor.index + 1) ?? 0) != '\n')
		{ ..cursor, index: cursor.index + 1, line: cursor.line + (if (newline) 1 else 0) }
	}

	skip_layout : HeaderCursor -> HeaderCursor
	skip_layout = |cursor| {
		var $rest = cursor
		while $rest.index < $rest.bytes.len() {
			match Repo.header_byte($rest) {
				' ' | '\t' | '\n' | '\r' => {
					$rest = Repo.advance($rest)
				}
				'#' => {
					while $rest.index < $rest.bytes.len() and Repo.header_byte($rest) != '\n' and Repo.header_byte($rest) != '\r' {
						$rest = Repo.advance($rest)
					}
				}
				_ => return $rest
			}
		}
		$rest
	}

	malformed_header : HeaderCursor, Str -> HeaderError
	malformed_header = |cursor, reason| MalformedPackageHeader({ line: cursor.line, reason })

	header_text : HeaderCursor, U64 -> Str
	header_text = |cursor, end| Str.from_utf8_lossy(cursor.bytes.sublist({ start: cursor.index, len: end - cursor.index }))

	word_byte : U8 -> Bool
	word_byte = |byte| (byte >= 'a' and byte <= 'z') or (byte >= 'A' and byte <= 'Z') or (byte >= '0' and byte <= '9') or byte == '_' or byte >= 128

	take_word : HeaderCursor -> { word : Str, rest : HeaderCursor }
	take_word = |cursor| {
		var $end = cursor.index
		while Repo.word_byte(cursor.bytes.get($end) ?? 0) {
			$end = $end + 1
		}
		{ word: Repo.header_text(cursor, $end), rest: Repo.skip_layout({ ..cursor, index: $end }) }
	}

	expect_word : HeaderCursor, Str -> Try(HeaderCursor, HeaderError)
	expect_word = |cursor, expected| {
		{ word, rest } = Repo.take_word(cursor)
		if (word == expected) Ok(rest) else Err(Repo.malformed_header(cursor, "expected ${expected}"))
	}

	quoted_header_text : HeaderCursor -> Try({ text : Str, rest : HeaderCursor }, HeaderError)
	quoted_header_text = |cursor| {
		if Repo.header_byte(cursor) != '"' {
			return Err(Repo.malformed_header(cursor, "expected a quoted package source"))
		}
		start = Repo.advance(cursor)
		var $end = start.index
		while $end < cursor.bytes.len() {
			match cursor.bytes.get($end) ?? 0 {
				'"' => return Ok({ text: Repo.header_text(start, $end), rest: Repo.skip_layout({ ..cursor, index: $end + 1 }) })
				'\n' | '\r' => return Err(Repo.malformed_header(cursor, "unclosed quoted package source"))
				'\\' => return Err(Repo.malformed_header(cursor, "a package source cannot contain an escape"))
				'$' if cursor.bytes.get($end + 1) == Ok('{') => return Err(Repo.malformed_header(cursor, "a package source cannot contain interpolation"))
				_ => {
					$end = $end + 1
				}
			}
		}
		Err(Repo.malformed_header(cursor, "unclosed quoted package source"))
	}

	## Skip the exposed names or requirements that precede the dependency
	## map, leaving matching braces in comments and literals out of the count.
	skip_header_group : HeaderCursor, U8, U8 -> Try(HeaderCursor, HeaderError)
	skip_header_group = |cursor, open, close| {
		if Repo.header_byte(cursor) != open {
			return Err(Repo.malformed_header(cursor, "expected ${Str.from_utf8_lossy([open])}"))
		}
		var $rest = Repo.skip_layout(Repo.advance(cursor))
		var $depth = 1
		while $rest.index < $rest.bytes.len() {
			byte = Repo.header_byte($rest)
			if byte == '"' {
				quoted = Repo.quoted_header_text($rest)?
				$rest = quoted.rest
			} else {
				if byte == open {
					$depth = $depth + 1
				} else if byte == close {
					$depth = $depth - 1
				}
				$rest = Repo.skip_layout(Repo.advance($rest))
				if $depth == 0 {
					return Ok($rest)
				}
			}
		}
		Err(Repo.malformed_header($rest, "expected ${Str.from_utf8_lossy([close])}"))
	}

	package_map : HeaderCursor -> Try(List(PackageSource), HeaderError)
	package_map = |cursor| {
		if Repo.header_byte(cursor) != '{' {
			return Err(Repo.malformed_header(cursor, "expected { before package dependencies"))
		}
		var $rest = Repo.skip_layout(Repo.advance(cursor))
		var $entries = []
		var $names = Set.empty()
		var $has_platform = Bool.False
		while Repo.header_byte($rest) != '}' {
			byte = Repo.header_byte($rest)
			if $rest.index == $rest.bytes.len() {
				return Err(Repo.malformed_header($rest, "expected } to close package dependencies"))
			}
			if (byte < 'a' or byte > 'z') and byte < 128 {
				return Err(Repo.malformed_header($rest, "expected a package name"))
			}
			{ word: name, rest: colon } = Repo.take_word($rest)
			if $names.contains(name) {
				return Err(Repo.malformed_header($rest, "package ${name} already has a source"))
			}
			$names = $names.insert(name)
			if Repo.header_byte(colon) != ':' {
				return Err(Repo.malformed_header(colon, "expected : after package ${name}"))
			}
			value = Repo.skip_layout(Repo.advance(colon))
			{ word, rest } = Repo.take_word(value)
			if word == "platform" {
				if $has_platform {
					return Err(Repo.malformed_header(value, "a header can name only one platform"))
				}
				$has_platform = Bool.True
			}
			if word == "platform" and Repo.header_byte(rest) != '"' {
				# The compiler-owned glue platform has no URL.
				$rest = Repo.expect_word(rest, "glue")?
			} else {
				source = if (word == "platform") rest else value
				{ text, rest: next } = Repo.quoted_header_text(source)?
				if text.is_empty() {
					return Err(Repo.malformed_header(source, "a package source cannot be empty"))
				}
				if name != "roc" {
					$entries = $entries.append({ name, source: text })
				}
				$rest = next
			}
			match Repo.header_byte($rest) {
				'}' => return Ok($entries)
				',' => {
					$rest = Repo.skip_layout(Repo.advance($rest))
				}
				_ => return Err(Repo.malformed_header($rest, "expected , or } after package ${name}"))
			}
		}
		Ok($entries)
	}

	## Compare the platform packages to their recorded downloads, the test
	## package and every app that names them. Index URLs and aliases once so
	## the total work is linear in the input size.
	package_pin_problems : { main_root : Str, test_root : Str, apps : List({ path : Str, source : Str }), licenses : Str, sbom : Str, docs : Str } -> List(Str)
	package_pin_problems = |{ main_root, test_root, apps, licenses, sbom, docs }| {
		pins = match Repo.parse_package_pins(main_root) {
			Ok(values) if !values.is_empty() => values
			Ok(_) => return ["platform/main.roc declares no remote package pins."]
			Err(MalformedPackageHeader(problem)) => return [Repo.header_problem("platform/main.roc", problem)]
		}

		composition : Try({ components : List({ download : Str }) }, _)
		composition = Json.parse(sbom)
		var $problems = match composition {
			Ok({ components }) => {
				downloads = components.fold(Set.empty(), |urls, component| urls.insert(component.download))
				pins.keep_if(|pin| !downloads.contains(pin.url)).map(
					|pin| "sbom/composition.json has no component download for ${pin.name} at ${pin.url}.",
				)
			}
			Err(_) => ["sbom/composition.json must contain a components array with download URLs."]
		}
		licensed = Repo.license_urls(licenses)
		for pin in pins {
			if !licensed.contains(pin.url) {
				$problems = $problems.append("THIRD_PARTY_LICENSES.md has no link for ${pin.name} at ${pin.url}.")
			}
		}
		$problems = $problems.concat(Repo.package_table_problems(pins, docs))
		index = {
			urls: pins.fold(Dict.empty(), |urls, pin| urls.insert(pin.url, pin)),
			aliases: pins.fold(Dict.empty(), |aliases, pin| aliases.insert(pin.name, pin)),
			bundles: pins.fold(Dict.empty(), |bundles, pin| bundles.insert(Repo.bundle_key(pin.url), pin)),
		}
		$problems = $problems.concat(Repo.app_pin_problems(index, { path: "platform/test.roc", source: test_root }, pins))
		for entry in apps {
			for problem in Repo.app_pin_problems(index, entry, []) {
				$problems = $problems.append(problem)
			}
		}
		$problems
	}

	header_problem : Str, { line : U64, reason : Str } -> Str
	header_problem = |path, { line, reason }| "${path}:${line.to_str()}: ${reason}."

	## Collect inline links from top-level license bullets and their
	## two-space continuations, the formats used in THIRD_PARTY_LICENSES.md.
	license_urls : Str -> Set(Str)
	license_urls = |licenses| {
		var $urls = Set.empty()
		var $comment = Bool.False
		var $item = Bool.False
		var $code_ticks = 0
		var $fence = ""
		for line in licenses.split_on("\n") {
			bullet = line.starts_with("- ")
			continuation = line.starts_with("  ") and !line.starts_with("   ") and !line.starts_with("  \t")
			item_text = if (bullet) line.drop_prefix("- ").trim() else line.trim()
			marker = Repo.fence_marker(item_text)
			if !marker.is_empty() and !$comment {
				if $fence.is_empty() {
					$fence = marker
				} else if item_text == $fence {
					$fence = ""
				}
				$item = Bool.False
			} else if $fence.is_empty() {
				continued = $item and continuation
				$item = bullet or continued
				ticks = if (continued) $code_ticks else 0
				parsed = Repo.license_line(line.to_utf8(), { urls: $urls, comment: $comment, code_ticks: ticks }, $item)
				$urls = parsed.urls
				$comment = parsed.comment
				$code_ticks = parsed.code_ticks
			}
		}
		$urls
	}

	fence_marker : Str -> Str
	fence_marker = |line|
		if (line.starts_with("```")) "```" else if (line.starts_with("~~~")) "~~~" else ""

	LicenseLinks : { urls : Set(Str), comment : Bool, code_ticks : U64 }

	license_line : List(U8), LicenseLinks, Bool -> LicenseLinks
	license_line = |bytes, state, active| {
		var $urls = state.urls
		var $comment = state.comment
		var $at = 0
		var $code_ticks = state.code_ticks
		var $in_label = Bool.False
		while $at < bytes.len() {
			byte = bytes.get($at) ?? 0
			if $comment {
				if byte == '-' and bytes.sublist({ start: $at, len: 3 }) == ['-', '-', '>'] {
					$comment = Bool.False
					$at = $at + 3
				} else {
					$at = $at + 1
				}
			} else if byte == '`' {
				var $end = $at + 1
				while bytes.get($end) == Ok('`') {
					$end = $end + 1
				}
				ticks = $end - $at
				if $code_ticks == 0 {
					$code_ticks = ticks
				} else if $code_ticks == ticks {
					$code_ticks = 0
				}
				$at = $end
			} else if $code_ticks != 0 {
				$at = $at + 1
			} else if byte == '<' and bytes.sublist({ start: $at, len: 4 }) == ['<', '!', '-', '-'] {
				$comment = Bool.True
				$at = $at + 4
			} else if byte == '\\' {
				$at = $at + 2
			} else if byte == '[' {
				$in_label = $at == 0 or bytes.get($at - 1) != Ok('!')
				$at = $at + 1
			} else if byte == ']' and $in_label and bytes.get($at + 1) == Ok('(') {
				start = $at + 2
				var $end = start
				while $end < bytes.len() and Repo.link_url_byte(bytes.get($end) ?? 0) {
					$end = $end + 1
				}
				if active and $end > start and bytes.get($end) == Ok(')') and bytes.get($at - 1) != Ok('[') {
					$urls = $urls.insert(Str.from_utf8_lossy(bytes.sublist({ start, len: $end - start })))
				}
				$in_label = Bool.False
				$at = $end
			} else {
				if byte == ']' {
					$in_label = Bool.False
				}
				$at = $at + 1
			}
		}
		{ urls: $urls, comment: $comment, code_ticks: $code_ticks }
	}

	link_url_byte : U8 -> Bool
	link_url_byte = |byte| byte > ' ' and byte != '(' and byte != ')' and byte != '<' and byte != '>' and byte != '`'

	## Follow Roc 0.1.0's URL identity for GitHub release URLs by dropping
	## the release tag and the trailing base58 content hash. Keep the asset
	## prefix, since one repository can publish multiple packages.
	bundle_key : Str -> Str
	bundle_key = |url|
		match url.split_on("/") {
			[scheme, "", host, owner, repo, "releases", "download", _, file] if (scheme == "https:" or scheme == "http:") and host.with_ascii_lowercased() == "github.com" and file.ends_with(".tar.zst") => {
				stem = file.drop_suffix(".tar.zst").to_utf8()
				var $end = stem.len()
				while $end > 0 and Repo.base58(stem.get($end - 1) ?? 0) {
					$end = $end - 1
				}
				if $end == stem.len() {
					url
				} else {
					prefix = Str.from_utf8_lossy(stem.sublist({ start: 0, len: $end }))
					"${owner.with_ascii_lowercased()}/${repo.with_ascii_lowercased()}/${prefix}"
				}
			}
			_ => url
		}

	base58 : U8 -> Bool
	base58 = |byte|
		(byte >= '1' and byte <= '9') or (byte >= 'A' and byte <= 'H') or (byte >= 'J' and byte <= 'N')
			or (byte >= 'P' and byte <= 'Z') or (byte >= 'a' and byte <= 'k') or (byte >= 'm' and byte <= 'z')

	PinIndex : { urls : Dict(Str, PackagePin), aliases : Dict(Str, PackagePin), bundles : Dict(Str, PackagePin) }

	app_pin_problems : PinIndex, { path : Str, source : Str }, List(PackagePin) -> List(Str)
	app_pin_problems = |index, { path, source }, required| {
		entries = match Repo.package_sources(source) {
			Ok(values) => values
			Err(MalformedPackageHeader(problem)) => return [Repo.header_problem(path, problem)]
		}
		var $problems = []
		var $found = Set.empty()
		for declared in entries {
			# Exact releases remain distinct even when their bundle keys coincide.
			released = match index.urls.get(declared.source) {
				Ok(pin) => Ok(pin)
				Err(_) => index.bundles.get(Repo.bundle_key(declared.source))
			}
			matched = match released {
				Ok(pin) => Ok(pin)
				Err(_) => {
					# Aliases belong to the importing app. Use an alias only
					# to catch a one-byte typo that changed the bundle key.
					pin = index.aliases.get(declared.name)
					match pin {
						Ok(same_alias) if Repo.one_byte_differs(same_alias.url, declared.source) => pin
						_ => Err(KeyNotFound)
					}
				}
			}
			match matched {
				Ok(pin) => {
					$found = $found.insert(pin.name)
					if declared.source != pin.url {
						$problems = $problems.append("${path} pins ${declared.name} to ${declared.source}, but platform/main.roc pins ${pin.name} to ${pin.url}.")
					}
				}
				Err(_) => {}
			}
		}
		for pin in required {
			if !$found.contains(pin.name) {
				$problems = $problems.append("${path} is missing ${pin.name} at ${pin.url}.")
			}
		}
		$problems
	}

	one_byte_differs : Str, Str -> Bool
	one_byte_differs = |expected, actual| {
		len = actual.count_utf8_bytes()
		if expected.count_utf8_bytes() != len {
			return Bool.False
		}
		left = expected.to_utf8()
		right = actual.to_utf8()
		var $index = 0
		var $different = Bool.False
		while $index < len {
			if left.get($index) != right.get($index) {
				if $different {
					return Bool.False
				}
				$different = Bool.True
			}
			$index = $index + 1
		}
		$different
	}

	## Keep the URL in the link target. The full digest is too wide for a PDF cell.
	package_row : PackagePin -> Str
	package_row = |pin| {
		version = pin.url.split_on("/").drop_last(1).last() ?? ""
		"| `${pin.name}` | ${pin.url}[${version}]"
	}

	package_table_problems : List(PackagePin), Str -> List(Str)
	package_table_problems = |pins, docs| {
		lines = docs.split_on("\n").map(Str.trim)
		begin = lines.find_first_index(|line| line == "// package-pins")
		end = lines.find_first_index(|line| line == "// end-package-pins")
		region = match (begin, end) {
			(Ok(first), Ok(last)) if first < last and lines.keep_if(|line| line == "// package-pins" or line == "// end-package-pins").len() == 2 =>
				lines.sublist({ start: first + 1, len: last - first - 1 })
			_ => return ["docs/develop.adoc is missing one delimited package-pins table."]
		}
		table = region.drop_if(|line| line.is_empty() or line.starts_with("[cols=") or line.starts_with("//"))
		rows = match table {
			["|===", "| Name | Release (copy the link address)", .. as body] if body.last() == Ok("|===") => body.drop_last(1)
			_ => return ["docs/develop.adoc has a malformed package-pins table."]
		}
		want = pins.fold(Set.empty(), |known, pin| known.insert(Repo.package_row(pin)))
		counts = rows.fold(Dict.empty(), |seen, row| seen.insert(row, (seen.get(row) ?? 0) + 1))
		pins.keep_if(|pin| counts.get(Repo.package_row(pin)) != Ok(1)).map(
			|pin| "docs/develop.adoc must list ${pin.name} once at ${pin.url}.",
		).concat(
			rows.keep_if(|row| !want.contains(row)).map(|row| "docs/develop.adoc has a package row that differs from platform/main.roc: ${row}."),
		)
	}

	## Where an example or a bench harness keeps its specs, relative to its
	## directory; the files they use are in `tests/fixtures/`, and the
	## starter's roc-star suites in `tests/star/`.
	specs : Str
	specs = "tests/specs"

	## Test screens are built and exercised with the examples but never shipped.
	fixture_apps : Str
	fixture_apps = "tests/apps"

	## A binary sits beside src/ and assets/. The assets fixture already
	## has a directory named after itself, so its executable needs a suffix.
	app_binary : Str -> Str
	app_binary = |name| if (name == "assets") "assets-fixture" else name

	## The apps the matrix stage builds every way, by directory, the specs it
	## runs against each build, and whether it builds them for every Mac
	## target or only for this Mac's own: the fixture `tests/matrix/arith`,
	## for every target, for the library calls 128-bit, `Dec` and float
	## arithmetic lower to, which differ by target; the example `workers`,
	## for this Mac's alone, for the worker threads' entry points and a
	## crashed job's unwind out of a guarded call, which do not.
	## TODO(slow-lambda-sets): `workers` takes 80 to 140 s a build with
	## `--specialize=yes`; build it for every target too once that is fast.
	matrix_apps : List({ name : Str, dir : Str, specs : List(Str), every_target : Bool })
	matrix_apps = [
		{ name: "arith", dir: "${Repo.matrix_fixtures}/arith", specs: ["${Repo.specs}/rows.scm", "${Repo.specs}/highest.scm"], every_target: Bool.True },
		{ name: "workers", dir: "examples/workers", specs: ["${Repo.specs}/crash.scm"], every_target: Bool.False },
	]

	## Where the apps that exist only for the matrix stage live, each laid
	## out as an example is, but never built, shipped or recorded as one.
	matrix_fixtures : Str
	matrix_fixtures = "tests/matrix"

	## One build of the matrix: a target, an `--opt` and a `--specialize`,
	## and whether this Mac runs what it builds.
	MatrixBuild : { target : Str, opt : Str, specialize : Str, run : Bool }

	## Every build of the matrix on a Mac whose own target is `native` and
	## which runs the programs of the targets `runs` names: every Mac target
	## with every `--opt` and `--specialize`, run when the Mac runs its
	## programs and linked only otherwise. `--opt=interpreter` builds only
	## for the native target, as roc allows.
	matrix : { native : Str, runs : List(Str) } -> List(MatrixBuild)
	matrix = |{ native, runs }| {
		var $builds = []
		for target in ["arm64mac", "x64mac", "x64v1mac"] {
			opts = if (target == native) ["speed", "size", "dev", "interpreter"] else ["speed", "size", "dev"]
			for opt in opts {
				for specialize in ["yes", "no"] {
					$builds = $builds.append({ target, opt, specialize, run: runs.contains(target) })
				}
			}
		}
		$builds
	}

	## The targets a Mac runs the programs of: its own, and `x64v1mac` on an
	## Intel Mac or under Rosetta. An `x64mac` program needs x86-64-v3, which
	## Rosetta does not offer (its CPU reports no AVX2 or BMI2), so it runs
	## only on an Intel Mac.
	matrix_runs : { intel : Bool, rosetta : Bool } -> { native : Str, runs : List(Str) }
	matrix_runs = |{ intel, rosetta }|
		if intel {
			{ native: "x64mac", runs: ["x64mac", "x64v1mac"] }
		} else if rosetta {
			{ native: "arm64mac", runs: ["arm64mac", "x64v1mac"] }
		} else {
			{ native: "arm64mac", runs: ["arm64mac"] }
		}

	## `roc build`'s flags for one build of the matrix.
	matrix_flags : MatrixBuild -> List(Str)
	matrix_flags = |{ target, opt, specialize, .. }| ["--target=${target}", "--opt=${opt}", "--specialize=${specialize}"]

	## The program one build of an app writes, under `build/matrix/`.
	matrix_name : Str, MatrixBuild -> Str
	matrix_name = |example, { target, opt, specialize, .. }| "${example}-${target}-${opt}-specialize-${specialize}"

	## The tool's modules the scripts use, each copied byte for byte into
	## `scripts/src/` (a script cannot import a module outside its own
	## directory): `check`'s tool stage fails when a copy differs.
	shared_modules : List(Str)
	shared_modules = ["Spec.roc", "SpecRun.roc"]

	## Every script, whose `expect`s the scripts stage runs.
	scripts : List(Str)
	scripts = ["scripts/check_all.roc", "scripts/build.roc", "scripts/link_inputs.roc", "scripts/bundle.roc", "scripts/release.roc", "scripts/record_demos.roc", "scripts/workflow.roc", "scripts/audio_fixtures.roc", "scripts/lower_spec.roc", "scripts/run.roc", "scripts/host_tests.roc", "scripts/models.roc", "scripts/star.roc"]

	## Files that would pin a compiler for the whole repository, which the
	## model forbids: only the scripts' headers name one.
	stray_pins : List(Str)
	stray_pins = [".roc-version", ".github/roc-nightly.json"]

	## The sources `roc fmt --check` skips, by path prefix, each printed as a
	## SKIP line on every run. Empty: every source is formatted. A skip is
	## temporary, and its reason names the issue that tracks it.
	fmt_skips : List({ prefix : Str, reason : Str })
	fmt_skips = []

	## Why `roc fmt --check` skips a path, if it does.
	fmt_skip : Str -> Try(Str, [Checked])
	fmt_skip = |path|
		match Repo.fmt_skips.find_first(|skip| path.starts_with(skip.prefix)) {
			Ok(skip) => Ok(skip.reason)
			Err(_) => Err(Checked)
		}

	## A result word, in its colour when `colour` is set: green for a pass,
	## red for a failure, yellow for a skip or a recording. The word itself
	## is always printed.
	paint : Str, Bool -> Str
	paint = |word, colour| {
		code = match word {
			"PASS" | "LINK" | "passed" => "32"
			"FAIL" | "failed" | "Failed" => "31"
			_ => "33"
		}
		if (colour) "\u(001b)[${code}m${word}\u(001b)[0m" else word
	}

	## A duration as whole milliseconds with digit separators: `1_204ms`.
	millis : U64 -> Str
	millis = |ms| "${Repo.separated(ms)}ms"

	separated : U64 -> Str
	separated = |n|
		if n < 1000 {
			n.to_str()
		} else {
			rest = n % 1000
			pad = if (rest < 10) "00" else if (rest < 100) "0" else ""
			"${Repo.separated(n // 1000)}_${pad}${rest.to_str()}"
		}

	## One line of a run's progress: its position, its name, its result and
	## its time, right-aligned.
	progress : { index : U64, total : U64, name : Str, outcome : Str, ms : U64 } -> Str
	progress = |{ index, total, name, outcome, ms }| {
		width = total.to_str().count_utf8_bytes()
		position = Repo.left_pad(index.to_str(), width)
		dots = Str.repeat(".", if (name.count_utf8_bytes() < 36) (38 - name.count_utf8_bytes()) else 2)
		" [${position}/${total.to_str()}] ${name} ${dots} ${outcome}${Repo.left_pad(Repo.millis(ms), 10)}"
	}

	left_pad : Str, U64 -> Str
	left_pad = |text, width| {
		len = text.count_utf8_bytes()
		if (len >= width) text else "${Str.repeat(" ", width - len)}${text}"
	}
}

expect Repo.selection([]) == Ok({ stages: Repo.stages, update: Bool.False })
expect Repo.selection(["--", "examples", "--update"]) == Ok({ stages: ["examples"], update: Bool.True })
expect Repo.selection(["test", "build"]) == Ok({ stages: ["build", "test"], update: Bool.False })
expect Repo.selection(["bogus"]) == Err(Unknown("bogus"))

expect Repo.matrix({ native: "arm64mac", runs: ["arm64mac"] }).len() == 20
expect Repo.matrix(Repo.matrix_runs({ intel: Bool.True, rosetta: Bool.False })).keep_if(|b| b.run).map(|b| b.target).drop_if(|t| t == "x64mac" or t == "x64v1mac") == []
expect Repo.matrix(Repo.matrix_runs({ intel: Bool.False, rosetta: Bool.True })).keep_if(|b| b.opt == "interpreter").map(|b| (b.target, b.run)) == [("arm64mac", Bool.True), ("arm64mac", Bool.True)]
expect Repo.matrix(Repo.matrix_runs({ intel: Bool.False, rosetta: Bool.True })).keep_if(|b| b.target == "x64v1mac").map(|b| (b.opt, b.specialize, b.run)) == [("speed", "yes", Bool.True), ("speed", "no", Bool.True), ("size", "yes", Bool.True), ("size", "no", Bool.True), ("dev", "yes", Bool.True), ("dev", "no", Bool.True)]
expect Repo.matrix(Repo.matrix_runs({ intel: Bool.False, rosetta: Bool.False })).keep_if(|b| b.run).len() == 8
expect Repo.matrix(Repo.matrix_runs({ intel: Bool.False, rosetta: Bool.True })).keep_if(|b| b.target == "x64mac").all(|b| !b.run)
expect Repo.matrix_flags({ target: "x64mac", opt: "dev", specialize: "no", run: Bool.False }) == ["--target=x64mac", "--opt=dev", "--specialize=no"]
expect Repo.matrix_name("arith", { target: "arm64mac", opt: "size", specialize: "yes", run: Bool.True }) == "arith-arm64mac-size-specialize-yes"
expect Repo.paint("LINK", Bool.True) == "\u(001b)[32mLINK\u(001b)[0m"

expect Repo.paint("PASS", Bool.False) == "PASS"
expect Repo.paint("PASS", Bool.True) == "\u(001b)[32mPASS\u(001b)[0m"
expect Repo.paint("failed", Bool.True) == "\u(001b)[31mfailed\u(001b)[0m"
expect Repo.paint("SKIP", Bool.True) == "\u(001b)[33mSKIP\u(001b)[0m"

expect Repo.fmt_skip("platform/Ui.roc") == Err(Checked)
expect Repo.fmt_skip("examples/todos/src/main.roc") == Err(Checked)

expect (Repo.millis(12), Repo.millis(1204), Repo.millis(10000), Repo.millis(1002003)) == ("12ms", "1_204ms", "10_000ms", "1_002_003ms")

expect Repo.progress({ index: 3, total: 20, name: "counter/increment", outcome: "PASS", ms: 1204 }) == " [ 3/20] counter/increment ..................... PASS   1_204ms"

## Fixtures run after the examples even when selected in the opposite order.
expect Repo.selection(["fixtures", "examples"]) == Ok({ stages: ["examples", "fixtures"], update: Bool.False })

## Building the assets fixture cannot overwrite its asset directory.
expect Repo.app_binary("assets") == "assets-fixture" and Repo.app_binary("audio") == "audio"

## A platform header can contain comments, blank lines, and trailing commas.
## Local paths are omitted, and comment markers in a URL are retained.
expect {
	source = "# packages { fake: \"https://fake.test/pkg\" }\r\nplatform \"\"\r\nrequires { [Store : st] for main : Engine.Program(st) }\r\nexposes [Ui]\r\npackages {\r\n\t# comment }\r\n\tlocal: \"../code/main.roc\",\r\n\r\n\ttime: \"https://example.test/time#release\", # comment\r\n\tengine: \"https://example.test/engine\",\r\n}\r\n"
	Repo.parse_package_pins(source) == Ok([
		Repo.PackagePin.{ name: "time", url: "https://example.test/time#release" },
		Repo.PackagePin.{ name: "engine", url: "https://example.test/engine" },
	])
}

## An app's map may mix a local platform, compiler version, and remote packages.
## A string in the body does not supply a package header.
expect {
	header = "#!/usr/bin/env roc\napp [main!] { pf: platform \"../platform/main.roc\", roc: \"0.1.0\", time: \"https://example.test/time\" }\n"
	Repo.parse_package_pins(header) == Ok([Repo.PackagePin.{ name: "time", url: "https://example.test/time" }])
		and Repo.parse_package_pins("value = \"packages {}\"") == Ok([])
		and Repo.parse_package_pins("package [Test] {}") == Ok([])
}

## Reject broken entries, duplicate aliases and missing braces with line numbers.
expect {
	headers = [
		("packages {\n # line two\n time \"https://example.test/time\"\n}", 3),
		("app [main] {\n pf: platform \"../platform/main.roc\"\n time: \"https://example.test/time\"\n}", 3),
		("package [Test] {\n first: \"unterminated\n}", 2),
		("packages {\n time: \"../code/main.roc\",\n time: \"https://example.test/time\"\n}", 3),
		("packages {\n time: \"https://example.test/time\",\n", 3),
		("app [main] { pf: platform \"./platform/main.roc\",\n other: platform glue }", 2),
	]
	headers.all(
		|(source, expected)| match Repo.parse_package_pins(source) {
			Err(MalformedPackageHeader({ line, reason })) => line == expected and !reason.is_empty()
			Ok(_) => Bool.False
		},
	)
}

example_package_url : Str
example_package_url = "https://github.com/example/roc-time/releases/download/0.6.1/roc-time-ABC123.tar.zst"

example_package_inputs : { main_root : Str, test_root : Str, apps : List({ path : Str, source : Str }), licenses : Str, sbom : Str, docs : Str }
example_package_inputs = {
	main_root: "platform \"\" requires {} exposes [Ui] packages { time: \"${example_package_url}\" } provides {}",
	test_root: "package [Ui] { time: \"${example_package_url}\" }",
	apps: [{ path: "tests/apps/packages/src/main.roc", source: "app [main] { pf: platform \"../platform/main.roc\", date: \"${example_package_url}\" }" }],
	licenses: "- [roc-time](${example_package_url})",
	sbom: "{\"components\":[{\"name\":\"roc-time\",\"download\":\"${example_package_url}\"}],\"profile\":\"example\"}",
	docs: "// package-pins\n|===\n| Name | Release (copy the link address)\n| `time` | ${example_package_url}[0.6.1]\n|===\n// end-package-pins",
}

## Complete records agree even when an app uses another alias for the release.
expect Repo.package_pin_problems(example_package_inputs) == []

## Two releases of one bundle retain their own exact pins.
expect {
	old = example_package_url
	new = old.replace_each("0.6.1", "0.7.0").replace_each("ABC123", "XYZ456")
	deps = "{ time: \"${old}\", newer: \"${new}\" }"
	inputs = {
		main_root: "packages ${deps}",
		test_root: "package [Ui] ${deps}",
		apps: [{ path: "examples/date/src/main.roc", source: "app [main] { date: \"${old}\" }" }],
		licenses: "- [roc-time 0.6.1](${old})\n- [roc-time 0.7.0](${new})",
		sbom: "{\"components\":[{\"download\":\"${old}\"},{\"download\":\"${new}\"}]}",
		docs: example_package_inputs.docs.replace_each("|===\n// end-package-pins", "| `newer` | ${new}[0.7.0]\n|===\n// end-package-pins"),
	}
	Repo.package_pin_problems(inputs) == []
}

## Plain mentions and a component's other fields do not supply its download.
expect {
	inputs = {
		..example_package_inputs,
		licenses: "roc-time release: ${example_package_url}",
		sbom: "{\"components\":[{\"identity\":\"${example_package_url}\",\"download\":\"NOASSERTION\"}],\"download\":\"${example_package_url}\"}",
	}
	Repo.package_pin_problems(inputs) == [
		"sbom/composition.json has no component download for time at ${example_package_url}.",
		"THIRD_PARTY_LICENSES.md has no link for time at ${example_package_url}.",
	]
}

## A one-byte drift in a renamed package is diagnosed against its release bundle.
expect {
	wrong = example_package_url.replace_each("0.6.1", "0.6.2")
	apps = example_package_inputs.apps.map(|entry| { ..entry, source: entry.source.replace_each(example_package_url, wrong) })
	Repo.package_pin_problems({ ..example_package_inputs, apps }) == [
		"tests/apps/packages/src/main.roc pins date to ${wrong}, but platform/main.roc pins time to ${example_package_url}.",
	]
}

## The manual is an exact table of pins, and the pure test root must name them.
expect {
	docs = example_package_inputs.docs.replace_each("|===\n// end-package-pins", "| extra | https://example.test/new\n|===\n// end-package-pins")
	problems = Repo.package_pin_problems({ ..example_package_inputs, docs, test_root: "package [Ui] {}" })
	problems.contains("docs/develop.adoc has a package row that differs from platform/main.roc: | extra | https://example.test/new.")
		and problems.contains("platform/test.roc is missing time at ${example_package_url}.")
}

## An unrelated local package and another bundle from the same repository
## can both appear next to the shared package without a pin mismatch.
expect {
	sibling = example_package_url.replace_each("roc-time-ABC123", "other-bundle-ABC123")
	apps = [{ path: "examples/date/src/main.roc", source: "app [main] { time: \"./logic/main.roc\", other: \"${sibling}\" }" }]
	Repo.package_pin_problems({ ..example_package_inputs, apps }) == []
}

## Apps can name an unrelated remote package under a platform package's alias.
expect {
	parser = "https://github.com/lukewilliamboswell/roc-parser/releases/download/6.0.0-rc.5/822J9njyNR1vgyX1KG4ck496dBx3AnLfvn2zHXn15Ksw.tar.zst"
	same_length = example_package_url.replace_each("roc-time", "roc-tags")
	[parser, same_length].all(
		|url| Repo.package_pin_problems({
			..example_package_inputs,
			apps: [{ path: "examples/contacts/src/main.roc", source: "app [main] { time: \"${url}\" }\nimport time.CSV" }],
		}) == [],
	)
}

## Only visible Markdown links count. A wrapped license item may carry its
## download on the next indented line.
expect {
	link = "[archive](${example_package_url})"
	hidden = [
		"- <!-- ${link} -->",
		"- <!--\n  ${link}\n  -->",
		"- wrong ](${example_package_url})",
		"- `${link}`",
		"- Example `code\n  ${link}`",
		"- !${link}",
		"${link}",
		"~~~markdown\n${link}\n~~~",
		"~~~markdown\n- ${link}\n~~~",
		"- roc-time\n  ~~~markdown\n  ${link}\n  ~~~",
		"    ${link}",
		"- roc-time\n\n      ${link}",
	]
	missing = ["THIRD_PARTY_LICENSES.md has no link for time at ${example_package_url}."]
	hidden.all(|licenses| Repo.package_pin_problems({ ..example_package_inputs, licenses }) == missing)
		and Repo.package_pin_problems({ ..example_package_inputs, licenses: "- roc-time\n  <!-- See the release. --> ${link}" }) == []
		and Repo.package_pin_problems({ ..example_package_inputs, licenses: "- Example `code\n- ${link}" }) == []
}
