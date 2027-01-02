import Build
import BuildProfile
import Facade
import Icon
import Meta
import Spec

## The pure decisions of the check script: which files are formatted, how
## stages are chosen, how package pins agree and how results print.
Repo := [].{

	## The check's stages, in the order a full run takes them.
	stages : List(Str)
	stages = ["pins", "engine", "fmt", "scripts", "specs", "manual", "glue", "build", "tool", "host-tests", "test", "star", "examples", "fixtures", "bench", "models", "matrix", "bundle"]

	## `Full` is the gate. `Smoke` is a quick check while work is in flight:
	## it leaves out some stages and reduces others (`Repo.not_run`). `Bench`
	## is only the expensive work of `bench_stages`, which a smoke run never
	## does and the gate always does.
	Tier : [Full, Smoke, Bench]

	## Every check builds apps in this profile. Three things use another: the
	## `matrix` stage, whose subject is every `--opt`, the `bundle` stage's
	## first steps, which try both profiles of the tool, and what is released.
	## roc-star's `--fuzz` needs LLVM too.
	profile : BuildProfile.Profile
	profile = Dev

	## What a smoke run leaves out: a whole stage, or part of one it runs.
	smoke_omits : List({ stage : Str, part : [Whole, Part], what : Str })
	smoke_omits = [
		{ stage: "build", part: Part, what: "the host for the other architecture, the audit of the compiler's run shims, and the bundles of the examples and fixture apps" },
		{ stage: "host-tests", part: Part, what: "Thread Sanitizer and Address Sanitizer builds, the long searches of the Zig worker runtime, and Roc jobs that give way as an app ships" },
		{ stage: "star", part: Part, what: "the campaigns and the growth ceilings" },
		{ stage: "examples", part: Part, what: "the recorder, symbol and run-mode checks" },
		{ stage: "bench", part: Whole, what: "the stress benches at each of their sizes" },
		{ stage: "models", part: Part, what: "2,000 samples a model (20 here) and the validation of recordings" },
		{ stage: "matrix", part: Whole, what: "every --opt, --specialize and Mac target" },
		{ stage: "bundle", part: Whole, what: "the platform bundle and an author's first steps" },
	]

	## These run what `build` makes, so they are skipped when it fails. The
	## smoke `test` stage links the host that `build` compiles.
	needs_build : Tier -> List(Str)
	needs_build = |tier| {
		runs = ["examples", "fixtures", "bench", "matrix", "bundle"]
		if (tier == Full) runs else runs.append("test")
	}

	smoke_stages : List(Str)
	smoke_stages = Repo.stages.drop_if(|stage| Repo.smoke_omits.any(|omit| omit.stage == stage and omit.part == Whole))

	bench_stages : List(Str)
	bench_stages = ["host-tests", "star", "bench", "models"]

	## Whether a run writes, runs or removes the apps' programs, or writes
	## captures. Two such runs in one checkout must take turns.
	shares_programs : List(Str) -> Bool
	shares_programs = |chosen| chosen.any(|stage| ["build", "test", "examples", "fixtures", "bench", "models"].contains(stage))

	## Every stage and part of a stage that this run did not cover.
	not_run : Tier, List(Str) -> List(Str)
	not_run = |tier, ran|
		Repo.stages.map(
			|stage| {
				omits = if (tier == Smoke) Repo.smoke_omits.keep_if(|omit| omit.stage == stage) else []
				part = tier == Bench and ran.contains(stage) and stage != "bench"
				if part {
					["${stage}: what a smoke run does"]
				} else if !ran.contains(stage) {
					["${stage}: all of it"]
				} else {
					omits.map(|omit| "${stage}: ${omit.what}")
				}
			},
		).join()

	Selection : { stages : List(Str), update : Bool, tier : Tier }

	## The stages named on the command line, or every stage of the tier when
	## none is. `--smoke` and `--bench` select the tier, and add `build`
	## before a stage that needs it, so that no stage tests an old host.
	## `--update` is an option of the manual, tool, examples, fixtures and
	## matrix stages, not a stage, and records only full runs.
	selection : List(Str) -> Try(Selection, [Unknown(Str), NotInTier({ stage : Str, tier : Tier }), TwoTiers, TierUpdate])
	selection = |args| {
		update = args.contains("--update")
		tier = match (args.contains("--smoke"), args.contains("--bench")) {
			(True, True) => return Err(TwoTiers)
			(True, False) => Smoke
			(False, True) => Bench
			(False, False) => Full
		}
		named = args.drop_if(|arg| ["--", "--update", "--smoke", "--bench"].contains(arg))
		available = Repo.stages_of(tier)
		if tier != Full and update {
			return Err(TierUpdate)
		}
		match named.find_first(|arg| !Repo.stages.contains(arg)) {
			Ok(unknown) => return Err(Unknown(unknown))
			Err(_) => {}
		}
		match named.find_first(|arg| !available.contains(arg)) {
			Ok(stage) => Err(NotInTier({ stage, tier }))
			Err(_) => {
				wanted = if (named.is_empty()) available else named
				built = tier != Full and wanted.any(|stage| Repo.needs_build(tier).contains(stage))
				Ok({ stages: Repo.stages.keep_if(|stage| wanted.contains(stage) or (built and stage == "build")), update, tier })
			}
		}
	}

	stages_of : Tier -> List(Str)
	stages_of = |tier| match tier {
		Full => Repo.stages
		Smoke => Repo.smoke_stages
		Bench => Repo.bench_stages
	}

	## The end-of-run table: each stage's time and its share of the total.
	times : List({ stage : Str, ms : U64 }) -> List(Str)
	times = |spent| {
		total = spent.fold(0, |sum, { ms, .. }| sum + ms)
		row = |name, ms| {
			share = if (total == 0) 0 else ms * 100 // total
			"  ${name}${Str.repeat(" ", 12 - name.count_utf8_bytes())}${Repo.left_pad(Repo.minutes(ms), 8)}${Repo.left_pad("${share.to_str()}%", 6)}"
		}
		spent.map(|{ stage, ms }| row(stage, ms)).append(row("total", total))
	}

	## A duration to the second, or to a tenth below a minute.
	minutes : U64 -> Str
	minutes = |ms| {
		seconds = ms // 1000
		if seconds < 60 {
			"${seconds.to_str()}.${(ms % 1000 // 100).to_str()}s"
		} else {
			rest = seconds % 60
			pad = if (rest < 10) "0" else ""
			"${(seconds // 60).to_str()}m${pad}${rest.to_str()}s"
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
	## package and every app that names them. `deps` is the dependency tree
	## that `roc deps platform/main.roc` prints: an app is built with every
	## package in it, also with those that only another package names. Index
	## URLs and aliases once so the total work is linear in the input size.
	package_pin_problems : { main_root : Str, deps : Str, test_root : Str, apps : List({ path : Str, source : Str }), licenses : Str, sbom : Str, docs : Str } -> List(Str)
	package_pin_problems = |{ main_root, deps, test_root, apps, licenses, sbom, docs }| {
		pins = match Repo.parse_package_pins(main_root) {
			Ok(values) if !values.is_empty() => values
			Ok(_) => return ["platform/main.roc declares no remote package pins."]
			Err(MalformedPackageHeader(problem)) => return [Repo.header_problem("platform/main.roc", problem)]
		}

		tree = Repo.dependency_urls(deps)
		var $problems = pins.keep_if(|pin| !tree.contains(pin.url)).map(|pin| "`roc deps platform/main.roc` does not print ${pin.url}, which its header names.")
		$problems = $problems.concat(Repo.unlisted(tree, { licenses, sbom }))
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

	## The package URLs in the tree that `roc deps` prints, one on a line.
	dependency_urls : Str -> List(Str)
	dependency_urls = |deps| deps.split_on("\n").map(
		|line| line.split_on(" ").keep_if(|word| word.starts_with("https://")),
	).join()

	## The packages whose download the licence notices or the platform's SBOM
	## do not name.
	unlisted : List(Str), { licenses : Str, sbom : Str } -> List(Str)
	unlisted = |urls, { licenses, sbom }| {
		composition : Try({ components : List({ download : Str }) }, _)
		composition = Json.parse(sbom)
		missing = match composition {
			Ok({ components }) => {
				downloads = components.fold(Set.empty(), |all, component| all.insert(component.download))
				urls.keep_if(|url| !downloads.contains(url)).map(|url| "sbom/composition.json has no component download for ${url}.")
			}
			Err(_) => ["sbom/composition.json must contain a components array with download URLs."]
		}
		licensed = Repo.license_urls(licenses)
		missing.concat(urls.keep_if(|url| !licensed.contains(url)).map(|url| "THIRD_PARTY_LICENSES.md has no link for ${url}."))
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
		begin = lines.find_first_index(|line| line == "// tag::package-pins[]")
		end = lines.find_first_index(|line| line == "// end::package-pins[]")
		region = match (begin, end) {
			(Ok(first), Ok(last)) if first < last and lines.keep_if(|line| line == "// tag::package-pins[]" or line == "// end::package-pins[]").len() == 2 =>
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

	## Where an example or a bench keeps its specs, relative to its
	## directory; the files they use are in `tests/fixtures/`, and the
	## media-player example's roc-star suites in `tests/star/`.
	specs : Str
	specs = "tests/specs"

	## Test screens are built and exercised with the examples but never shipped.
	fixture_apps : Str
	fixture_apps = "tests/apps"

	## A single-module example has no decision worth extracting to a logic package.
	single_module_examples : List(Str)
	single_module_examples = ["counter"]

	## Scaffolds get metadata from init and from the release archive.
	scaffold_examples : List(Str)
	scaffold_examples = ["counter", "media-player"]

	## Existing apps awaiting their polish. Remove an entry when it meets the bar.
	examples_below_bar : List(Str)
	examples_below_bar = []

	## One public feature whose use belongs in a checkout-only fixture.
	FixtureOnly : { name : Str, fixture : Str, reason : Str }

	## Features whose current use is an isolated control or service check.
	fixture_only : List(FixtureOnly)
	fixture_only = [
		{ name: "Audio.band_centres_hz", fixture: "audio", reason: "The equalizer fixture labels its gain controls with the equalizer’s centre frequencies." },
		{ name: "Audio.band_edges_hz", fixture: "audio", reason: "The signal analysis fixture labels the loudest band with its frequency bounds." },
		{ name: "Files.asset", fixture: "stored-files", reason: "The page opens a shipped file and sends it to a job, and no other app gets it." },
		{ name: "Files.object_url", fixture: "files", reason: "The files fixture mints a temporary URL for a given file handle and releases it." },
		{ name: "Files.remove", fixture: "stored-files", reason: "The page removes a stored file and checks that nothing is left." },
		{ name: "Files.remove!", fixture: "stored-files", reason: "A job removes a stored file." },
		{ name: "Files.sha256", fixture: "files", reason: "The files fixture digests a given file on the page and checks its bytes." },
		{ name: "Files.store!", fixture: "stored-files", reason: "A job stores a file and reports a full disk." },
		{ name: "Files.stored", fixture: "stored-files", reason: "The page opens a stored file after a reload." },
		{ name: "Ui.accessible_label", fixture: "builders", reason: "The account fixture checks which Unicode labels leave a field unnamed." },
		{ name: "Ui.asset_image_s", fixture: "assets", reason: "The asset fixture varies image layout while changing formats." },
		{ name: "Ui.box_s", fixture: "builders", reason: "The reactive-props fixture checks live Signals box styling updates." },
		{ name: "Ui.caret_at", fixture: "builders", reason: "The phone field counts digits before the caret while grouping them." },
		{ name: "Ui.caret_field", fixture: "builders", reason: "The phone field updates its displayed text and selection together." },
		{ name: "Ui.control", fixture: "builders", reason: "The keyboard fixture checks that a field keeps its Control bindings while a focused button leaves them available." },
		{ name: "Ui.decode_packaged_font", fixture: "windows", reason: "The windows fixture recovers the face, path and family of its packaged font." },
		{ name: "Ui.decode_toolbar_display", fixture: "menus", reason: "The menus fixture recovers the icon-only display mode from its native word." },
		{ name: "Ui.decode_toolbar_style", fixture: "menus", reason: "The menus fixture reads the compact unified style back from its native word." },
		{ name: "Ui.decode_window_bounds", fixture: "windows", reason: "The windows fixture reads its axis limits back from the native attribute grammar." },
		{ name: "Ui.decode_window_startup_pos", fixture: "windows", reason: "The windows fixture reads its signed startup coordinates back from the native attribute grammar." },
		{ name: "Ui.decode_window_startup_size", fixture: "windows", reason: "The windows fixture reads its requested opening size back from the native attribute grammar." },
		{ name: "Ui.decode_window_state", fixture: "windows", reason: "The windows fixture opens in the presentation state named by a test." },
		{ name: "Ui.decode_window_title", fixture: "windows", reason: "The windows fixture checks that a literal title remains distinct from AppTitle." },
		{ name: "Ui.drag_source", fixture: "files", reason: "The files fixture drags a file that it holds out of the app, with every answer that an app can give." },
		{ name: "Ui.encode_frame_name", fixture: "windows", reason: "The windows fixture checks the name used to restore its frame and rejects an embedded NUL." },
		{ name: "Ui.encode_packaged_font", fixture: "windows", reason: "The windows fixture checks the native word for its bold italic font." },
		{ name: "Ui.encode_toolbar_display", fixture: "menus", reason: "The menus fixture checks the display word for items showing only their icons." },
		{ name: "Ui.encode_toolbar_style", fixture: "menus", reason: "The menus fixture checks the style word for its compact toolbar." },
		{ name: "Ui.encode_window_bounds", fixture: "windows", reason: "The windows fixture checks the encoding of its one-axis size limit." },
		{ name: "Ui.encode_window_startup_pos", fixture: "windows", reason: "The windows fixture checks the encoding of its signed startup coordinates." },
		{ name: "Ui.encode_window_startup_size", fixture: "windows", reason: "The windows fixture checks the encoding of its requested opening size." },
		{ name: "Ui.encode_window_state", fixture: "windows", reason: "The windows fixture records the order of presentation changes reported by the host." },
		{ name: "Ui.encode_window_title", fixture: "windows", reason: "The windows fixture checks the encoding of a literal title." },
		{ name: "Ui.hover", fixture: "builders", reason: "The swatches isolate pointer entry and exit from app actions." },
		{ name: "Ui.hstack_s", fixture: "builders", reason: "The reactive-props fixture checks live Signals horizontal stack layout updates." },
		{ name: "Ui.image_s", fixture: "builders", reason: "The reactive-props fixture checks live Signals symbol image styling updates." },
		{ name: "Ui.label_attr_word", fixture: "builders", reason: "The account fixture checks that a blank label clears the native name and a nonblank label keeps its spaces." },
		{ name: "Ui.regions_text", fixture: "surface", reason: "The chart checks how its key, spoken value and bar rectangle travel together when the week changes." },
		{ name: "Ui.selectable_text", fixture: "builders", reason: "The selectable text fixture checks selection, a look rebuild, text changes and removal." },
		{ name: "Ui.table_list", fixture: "builders", reason: "The list fixtures check Signals windowed table_list sorting, filtering and selection." },
		{ name: "Ui.table_tiles", fixture: "builders", reason: "The large tile grid checks that scrolling materialises only the visible window of rows." },
		{ name: "Ui.toolbar_space", fixture: "menus", reason: "The menus fixture checks that two adjacent fixed spaces keep distinct positions." },
		{ name: "Ui.vstack_s", fixture: "builders", reason: "The reactive-props fixture checks live Signals vertical stack layout updates." },
		{ name: "Ui.with_alt", fixture: "builders", reason: "The keyboard fixture sends an Option shortcut with a button focused." },
		{ name: "Ui.with_shift", fixture: "builders", reason: "The keyboard fixture checks that a popup button can claim a shifted letter." },
		{ name: "Worker.explain_not_kept", fixture: "workers", reason: "The file job shows why its text was not kept. No example asks a worker again about one large input yet." },
		{ name: "Worker.explain_not_sent", fixture: "workers", reason: "The Lab shows why a job was not sent. No example gives a job an input that can be refused." },
		{ name: "Worker.gather", fixture: "worker-resources", reason: "The resource fixture checks the order of results from multiple jobs." },
		{ name: "Worker.preparation", fixture: "workers", reason: "The file job prepares the original lines once for repeated searches." },
		{ name: "Worker.resource", fixture: "worker-resources", reason: "The resource fixture checks that changes to input start a new job." },
		{ name: "Worker.resource_when", fixture: "worker-resources", reason: "The resource fixture checks that empty input clears a job’s answer." },
		{ name: "Worker.status", fixture: "worker-resources", reason: "The resource fixture checks the statuses of a completed and a skipped job." },
	]

	## Modules whose public builders and services need example or fixture coverage.
	## `SignalsUi` and `TeaUi` (along with re-exported `Look` values) share the `Ui`
	## namespace in coverage reports and `docs/examples.adoc`.
	coverage_modules : List(Str)
	coverage_modules = ["SignalsUi", "TeaUi", "Audio", "Cmd", "Files", "Worker"]

	## A directory's relevant files, keyed by path relative to the app.
	ExampleFiles : { name : Str, files : Dict(Str, List(U8)) }

	## A short front-door README starts with a title and a paragraph of prose.
	readme_intro : Str -> Str
	readme_intro = |text| {
		lines = skip_blank_lines(text.split_on("\n"))
		intro = match lines {
			[title, .. as rest] if atx_title(title) => skip_blank_lines(rest)
			[title, underline, .. as rest] if setext_title(title, underline) => skip_blank_lines(rest)
			_ => lines
		}
		end = intro.find_first_index(|line| line.trim().is_empty()) ?? intro.len()
		block = intro.take_first(end)
		if markdown_block_start(block) {
			return ""
		}
		paragraph = Str.join_with(block.map(Str.trim), " ")
		if (standalone_readme_link(paragraph)) "" else paragraph
	}

	## The validation used by the tool, with the fields an example supplies.
	example_metadata : Str -> Try(Meta.Fields, Str)
	example_metadata = |text| {
		fields = Meta.from_json(text) ? |problem| match problem {
			MetaMalformed({ line, expected }) => "line ${line.to_str()} needs ${expected}"
			MetaNotText({ field, line }) => "${field} on line ${line.to_str()} must be a string"
			MetaUnknownField({ field, line }) => "unknown field ${field} on line ${line.to_str()}"
			MetaDuplicate({ field, line }) => "field ${field} appears twice on line ${line.to_str()}"
			MetaWrongShape({ field, line, expected }) | MetaInvalid({ field, line, expected }) => "${field} on line ${line.to_str()} needs ${expected}"
			MetaSchemeMalformed({ value, line }) => "malformed URL scheme ${Str.inspect(value)} on line ${line.to_str()}"
			MetaSchemeReserved({ value, line }) => "reserved URL scheme ${Str.inspect(value)} on line ${line.to_str()}"
			MetaUtiMalformed({ value, line }) => "malformed uniform type identifier ${Str.inspect(value)} on line ${line.to_str()}"
			MetaSandboxGrant({ value, line, why }) => {
				reason = match why {
					SandboxNeedsNothing => "needs no entitlement in the App Sandbox"
					SandboxRefuses => "does not work in the App Sandbox"
					SandboxUnknown => "is not \"http\", \"tcp\", \"files\" or \"print\""
				}
				"sandbox entry ${Str.inspect(value)} on line ${line.to_str()}, which ${reason}"
			}
		}
		Meta.check(fields, File) ? |BadField({ field, value, .. })| "invalid ${field} ${Str.inspect(value)}"
		missing = [
			("name", fields.name),
			("id", fields.id),
			("version", fields.version),
			("category", fields.category),
			("copyright", fields.copyright),
		].keep_if(|(_, value)| value.trim().is_empty()).map(|(field, _)| field)
		if (missing.is_empty()) Ok(fields) else Err("missing required fields ${Str.join_with(missing, ", ")}")
	}

	## Files the layout and coverage checks need from an app directory.
	example_file : Str -> Bool
	example_file = |path|
		path == "README.md" or path == Meta.file or path == "assets/icon.png"
			or path == "tests/star/correctness.roc" or Repo.source_file(path)
			or match path.split_on("/") {
				["tests", "specs", file] => file.ends_with(".scm")
				_ => Bool.False
			}

	## An app's own modules, where its definitions and platform uses belong.
	source_file : Str -> Bool
	source_file = |path|
		match path.split_on("/") {
			[folder, file] => (folder == "src" or folder == "logic") and file.ends_with(".roc")
			_ => Bool.False
		}

	## Report one sentence for each missing or invalid part of an example.
	example_problems : ExampleFiles -> List(Str)
	example_problems = |{ name, files }| {
		dir = "examples/${name}"
		var $problems = []
		readme = files.get("README.md").map_ok(|bytes| Str.from_utf8(bytes) ?? "") ?? ""
		if files.get("README.md").is_err() {
			$problems = $problems.append("Add ${dir}/README.md.")
		} else {
			readme_lines = readme.split_on("\n").map_with_index(|line, index| (line, index + 1))
			(_, line_count) = readme_lines.keep_if(|(line, _)| !line.trim().is_empty()).last() ?? ("", 0)
			if line_count > 40 {
				$problems = $problems.append("Shorten ${dir}/README.md to at most 40 lines.")
			}
			if Repo.readme_intro(readme).is_empty() {
				$problems = $problems.append("Start ${dir}/README.md with a paragraph about the app.")
			}
			if !(readme.contains("](https://lukewilliamboswell.github.io/roc-native-macos/") or readme.contains("](../../docs/")) {
				$problems = $problems.append("Link to the manual from ${dir}/README.md.")
			}
		}
		match files.get(Meta.file) {
			Ok(bytes) => {
				text = Str.from_utf8(bytes) ?? ""
				match Repo.example_metadata(text) {
					Err(problem) => {
						$problems = $problems.append("Fix ${dir}/${Meta.file}, which has ${problem}.")
					}
					Ok(_) => {}
				}
			}
			Err(_) if !Repo.scaffold_examples.contains(name) => {
				$problems = $problems.append("Add ${dir}/${Meta.file}.")
			}
			Err(_) => {}
		}
		match files.get("assets/icon.png") {
			Ok(bytes) if png_icon(bytes) => {}
			Ok(_) => {
				$problems = $problems.append("Use a 1024 by 1024 PNG for ${dir}/assets/icon.png.")
			}
			Err(_) => {
				$problems = $problems.append("Add ${dir}/assets/icon.png.")
			}
		}
		if !Repo.single_module_examples.contains(name) {
			for path in ["logic/main.roc", "tests/star/correctness.roc"] {
				if files.get(path).is_err() {
					$problems = $problems.append("Add ${dir}/${path}.")
				}
			}
		}
		var $demo = Bool.False
		var $tests = Bool.False
		var $portable = Bool.False
		for (path, bytes) in files.to_list() {
			text = Str.from_utf8(bytes) ?? ""
			if path.starts_with("tests/specs/") and path.ends_with(".scm") {
				match Spec.parse(text) {
					Ok(spec) if path == "tests/specs/demo.scm" and spec.demo => {
						$demo = Bool.True
					}
					Ok(spec) if !spec.demo and path != "tests/specs/demo.scm" => {
						$tests = Bool.True
						$portable = $portable or Spec.portable(spec).is_ok()
					}
					_ => {}
				}
			} else if Repo.source_file(path) and !documented_first_definition(text) {
				$problems = $problems.append("Document the first definition in ${dir}/${path} with a ## comment.")
			}
		}
		if !$demo {
			$problems = $problems.append("Add a (demo …) spec in ${dir}/tests/specs/demo.scm.")
		}
		if !$tests {
			$problems = $problems.append("Add a (test …) spec under ${dir}/tests/specs/.")
		} else if !$portable {
			$problems = $problems.append("Add a portable test spec under ${dir}/tests/specs/.")
		}
		$problems
	}

	## Only incomplete examples named in the temporary list bypass the layout problems.
	example_gate_problems : Str, List(Str), List(Str) -> List(Str)
	example_gate_problems = |name, problems, below_bar|
		if below_bar.contains(name) {
			if (problems.is_empty()) ["Remove ${name} from Repo.examples_below_bar because it meets the example bar."] else []
		} else {
			problems
		}

	## A source file's text and the app directory that owns it.
	CoverageSource : { owner : Str, text : Str }

	## Platform modules by name, and the example and fixture modules that use them.
	CoverageInput : { modules : List(CoverageSource), examples : List(CoverageSource), fixtures : List(CoverageSource), fixture_only : List(FixtureOnly) }

	## Scan each source once and pair the results with the platform and reviewed list.
	coverage : CoverageInput -> { problems : List(Str), uses : Dict(Str, List(Str)) }
	coverage = |input| {
		exposed = input.modules.fold(
			Set.empty(),
			|all, { owner: name, text }| {
				namespace = canonical_coverage_module(name)
				lines = text.split_on("\n")
				start = lines.find_first_index(|line| line == "${name} := [].{") ?? lines.len()
				members = lines.drop_first(start + 1)
				end = members.find_first_index(|line| line == "}") ?? members.len()
				block = members.take_first(end)
				block.fold(
					all,
					|features, line| match Facade.member(line) {
						Ok(Value(value)) => features.insert("${namespace}.${value}")
						_ => features
					},
				)
			},
		)
		example_uses = uses_by_app(input.examples, exposed)
		fixture_uses = uses_by_app(input.fixtures, exposed)
		used = example_uses.to_list().fold(Set.empty(), |all, (_, uses)| uses.to_list().fold(all, |acc, feature| acc.insert(feature)))
		var $reviewed = Set.empty()
		var $problems = []
		for entry in input.fixture_only {
			if $reviewed.contains(entry.name) {
				$problems = $problems.append("Remove the duplicate fixture-only entry for ${entry.name}.")
			}
			$reviewed = $reviewed.insert(entry.name)
			if !exposed.contains(entry.name) or used.contains(entry.name) {
				$problems = $problems.append("Remove the stale fixture-only entry for ${entry.name}.")
			}
			if !(fixture_uses.get(entry.fixture) ?? Set.empty()).contains(entry.name) {
				$problems = $problems.append("Use ${entry.name} in tests/apps/${entry.fixture}/src or correct its fixture-only entry.")
			}
			if entry.reason.trim().is_empty() {
				$problems = $problems.append("Give a reason for the fixture-only entry for ${entry.name}.")
			}
		}
		for feature in exposed.to_list().sort_with(Build.compare) {
			if !used.contains(feature) and !$reviewed.contains(feature) {
				$problems = $problems.append("Use ${feature} in an example or add a reviewed fixture-only entry.")
			}
		}
		{ problems: $problems, uses: example_uses.to_list().fold(Dict.empty(), |all, (owner, uses)| all.insert(owner, uses.to_list().sort_with(Build.compare))) }
	}

	## Report uncovered public names and invalid fixture-only entries.
	coverage_problems : CoverageInput -> List(Str)
	coverage_problems = |input| Repo.coverage(input).problems

	## Generate the API uses table in the order of the author-written app rows.
	example_table : Str, List(Str), Dict(Str, List(Str)) -> Try(Str, Str)
	example_table = |manual, names, uses| {
		apps = marked_table(manual, "example-apps")?
		block = marked_table(manual, "example-uses")?
		var $rows = []
		var $seen = Set.empty()
		for line in apps.table.split_on("\n") {
			if line.starts_with("| `examples/") {
				match line.split_on(" | ") {
					[first, _, _, _] => {
						name = first.drop_prefix("| `examples/").drop_suffix("`")
						if !names.contains(name) or $seen.contains(name) {
							return Err("Fix the duplicate or unrecognised row for ${name} in docs/examples.adoc.")
						}
						$seen = $seen.insert(name)
						features = uses.get(name) ?? []
						cell = if (features.is_empty()) "—" else Str.join_with(features, ", ")
						$rows = $rows.append("${first} | ${cell}")
					}
					_ => return Err("Give each example row four cells in docs/examples.adoc.")
				}
			}
		}
		missing = names.drop_if(|name| $seen.contains(name))
		if !missing.is_empty() {
			return Err("Add rows for ${Str.join_with(missing, ", ")} to docs/examples.adoc.")
		}
		table = Str.join_with(["[cols=\"1,4\",options=\"header\"]", "|===", "| App | Uses", ""].concat($rows).concat(["|===", ""]), "\n")
		Ok("${block.before}${table}${block.after}")
	}

	## Render the fixture-only ledger from the same list used by coverage.
	fixture_table : Str, List(FixtureOnly) -> Try(Str, Str)
	fixture_table = |manual, entries| {
		block = marked_table(manual, "fixture-only")?
		rows = entries.map(|entry| "| `${entry.name}` | `tests/apps/${entry.fixture}` | ${entry.reason}")
		table = Str.join_with(["", "[cols=\"1,1,3\",options=\"header\"]", "|===", "| Feature | Fixture | Reason", ""].concat(rows).concat(["|===", ""]), "\n")
		Ok("${block.before}${table}${block.after}")
	}

	## A binary sits beside src/ and assets/. The assets fixture already
	## has a directory named after itself, so its executable needs a suffix.
	app_binary : Str -> Str
	app_binary = |name| if (name == "assets") "assets-fixture" else name

	## Whose programs a stage runs: the `build` stage's when the run has one,
	## and otherwise its own, where a smoke run keeps them.
	program_tier : Tier, Bool -> Tier
	program_tier = |tier, built| if (built) tier else Smoke

	## `--link-inputs DIR` apart from what `Repo.selection` reads.
	link_inputs : List(Str) -> Try({ link_inputs : Str, args : List(Str) }, [NoDirectory])
	link_inputs = |args|
		match args {
			[] => Ok({ link_inputs: "", args: [] })
			["--link-inputs", dir, .. as rest] if !dir.starts_with("--") => Repo.link_inputs(rest).map_ok(|found| { ..found, link_inputs: dir })
			["--link-inputs", ..] => Err(NoDirectory)
			[first, .. as rest] => Repo.link_inputs(rest).map_ok(|found| { ..found, args: [first].concat(found.args) })
		}

	## What `scripts/build.roc` takes for them.
	link_args : Str -> List(Str)
	link_args = |dir| if (dir.is_empty()) [] else ["--link-inputs", dir]

	## An app's own program: the shipped build beside its sources, or a smoke
	## run's, kept apart so that neither tier can test the other's.
	app_program : Tier, Str, Str -> { entry : Str, output : Str, flags : List(Str) }
	app_program = |tier, dir, entry| {
		binary = Repo.app_binary(dir.split_on("/").last() ?? "")
		folder = if (tier == Full) dir else "build/smoke/${dir}"
		{ entry: "${dir}/${entry}", output: "${folder}/${binary}", flags: BuildProfile.flags(Repo.profile) }
	}

	# TODO(slow-lambda-sets)
	## The apps the matrix stage builds every way, by directory, the specs it
	## runs against each build, and whether it builds them for every Mac
	## target or only for this Mac's own: the fixture `tests/matrix/arith`,
	## for every target, for the library calls 128-bit, `Dec` and float
	## arithmetic lower to, which differ by target; the fixture `workers`,
	## for this Mac's alone, for the worker threads' entry points and a
	## crashed job's unwind out of a guarded call, which do not.
	## `broken` has the builds that a known defect of the compiler stops. Each
	## names its section in `UPSTREAM_COMPILER_BUGS.md`.
	matrix_apps : List(MatrixApp)
	matrix_apps = [
		{ name: "arith", dir: "${Repo.matrix_fixtures}/arith", specs: ["${Repo.specs}/rows.scm", "${Repo.specs}/highest.scm"], every_target: Bool.True, broken: [] },
		{
			name: "workers",
			dir: "tests/apps/workers",
			specs: ["${Repo.specs}/crash.scm"],
			every_target: Bool.False,
			# TODO(specialized-crashes)
			broken: ["speed", "size", "dev", "interpreter"].map(|opt| { opt, specialize: "yes", bug: "specialized-crashes" }),
		},
	]

	MatrixApp : { name : Str, dir : Str, specs : List(Str), every_target : Bool, broken : List({ opt : Str, specialize : Str, bug : Str }) }

	## The builds of one app: those to make, and those left out for a defect of
	## the compiler. With `update`, only the first that this Mac runs is made.
	matrix_plan : MatrixApp, { native : Str, runs : List(Str) }, Bool -> { made : List(MatrixBuild), left_out : List({ build : MatrixBuild, bug : Str }) }
	matrix_plan = |subject, machine, update| {
		builds = Repo.matrix(machine).keep_if(|build| subject.every_target or build.target == machine.native)
		bugs = |build| subject.broken.keep_if(|known| known.opt == build.opt and known.specialize == build.specialize).map(|known| known.bug)
		made = builds.keep_if(|build| bugs(build).is_empty())
		if update {
			{ made: made.keep_if(|build| build.run).take_first(1), left_out: [] }
		} else {
			{ made, left_out: builds.join_map(|build| bugs(build).map(|bug| { build, bug })) }
		}
	}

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

	## When the matrix stops one `roc build`, several times what the slowest
	## needs on a busy Mac. Some builds take far longer.
	matrix_build_ends_after_s : U64
	matrix_build_ends_after_s = 600

	## `roc build`'s flags for one build of the matrix.
	matrix_flags : MatrixBuild -> List(Str)
	matrix_flags = |{ target, opt, specialize, .. }| ["--target=${target}", "--opt=${opt}", "--specialize=${specialize}"]

	## The profile of what is released.
	speed_flags : List(Str)
	speed_flags = BuildProfile.flags(Speed)

	## The program one build of an app writes, under `build/matrix/`.
	matrix_name : Str, MatrixBuild -> Str
	matrix_name = |example, { target, opt, specialize, .. }| "${example}-${target}-${opt}-specialize-${specialize}"

	## The tool's modules the scripts use, each copied byte for byte into
	## `scripts/src/` (a script cannot import a module outside its own
	## directory): `check`'s tool stage fails when a copy differs.
	shared_modules : List(Str)
	shared_modules = ["BuildProfile.roc", "HostName.roc", "Icon.roc", "InfoPlist.roc", "Meta.roc", "Spec.roc", "SpecFile.roc", "SpecRun.roc"]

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

expect Repo.shares_programs(["pins", "build"]) and Repo.shares_programs(["test"]) and !Repo.shares_programs(["pins", "manual", "star"])
expect Repo.selection([]) == Ok({ stages: Repo.stages, update: Bool.False, tier: Full })
expect Repo.selection(["--", "examples", "--update"]) == Ok({ stages: ["examples"], update: Bool.True, tier: Full })
expect Repo.selection(["test", "build"]) == Ok({ stages: ["build", "test"], update: Bool.False, tier: Full })
expect Repo.selection(["bogus"]) == Err(Unknown("bogus"))

## A run without `build` runs what it builds itself, not an earlier full
## build's.
expect Repo.app_program(Repo.program_tier(Full, Bool.False), "examples/counter", "src/main.roc").output == "build/smoke/examples/counter/counter"
expect Repo.app_program(Repo.program_tier(Full, Bool.True), "examples/counter", "src/main.roc").output == "examples/counter/counter"
expect Repo.link_inputs(["examples", "--link-inputs", "build/li"]) == Ok({ link_inputs: "build/li", args: ["examples"] })
expect Repo.link_inputs(["--link-inputs"]) == Err(NoDirectory) and Repo.link_args("") == []

## A smoke run takes stage names in any position and keeps the gate's order.
expect Repo.selection(["--smoke"]) == Ok({ stages: Repo.smoke_stages, update: Bool.False, tier: Smoke })
expect Repo.selection(["star", "--smoke", "fmt"]) == Ok({ stages: ["fmt", "star"], update: Bool.False, tier: Smoke })
expect ["test", "examples", "fixtures"].all(|stage| Repo.selection(["--smoke", stage]).map_ok(|found| found.stages) == Ok(["build", stage]))
expect Repo.selection(["--smoke", "fixtures", "host-tests"]) == Ok({ stages: ["build", "host-tests", "fixtures"], update: Bool.False, tier: Smoke })
expect Repo.selection(["--smoke", "matrix"]) == Err(NotInTier({ stage: "matrix", tier: Smoke })) and Repo.selection(["--smoke", "bogus"]) == Err(Unknown("bogus"))
expect Repo.selection(["--smoke", "tool", "--update"]) == Err(TierUpdate)

## The expensive work has one flag. It builds what it runs, and a smoke run
## has none of it.
expect Repo.selection(["--bench"]) == Ok({ stages: ["build", "host-tests", "star", "bench", "models"], update: Bool.False, tier: Bench })
expect Repo.selection(["--bench", "models"]) == Ok({ stages: ["models"], update: Bool.False, tier: Bench })
expect Repo.selection(["--bench", "examples"]) == Err(NotInTier({ stage: "examples", tier: Bench })) and Repo.selection(["--smoke", "bench"]) == Err(NotInTier({ stage: "bench", tier: Smoke })) and Repo.selection(["--bench", "--smoke"]) == Err(TwoTiers)
expect Repo.bench_stages.all(|stage| Repo.smoke_omits.any(|omit| omit.stage == stage))
expect Repo.not_run(Bench, ["build", "models"]).contains("models: what a smoke run does") and Repo.not_run(Bench, ["build", "models"]).contains("examples: all of it")

## Omissions name real stages, a full gate has none, and a smoke run lists
## each reduced stage and each stage it skipped.
expect Repo.smoke_omits.all(|omit| Repo.stages.contains(omit.stage)) and Repo.not_run(Full, Repo.stages) == []
expect Repo.stages.all(|stage| Repo.smoke_stages.contains(stage) or Repo.not_run(Smoke, Repo.smoke_stages).contains("${stage}: all of it"))
expect Repo.not_run(Smoke, ["host-tests"]).contains("host-tests: Thread Sanitizer and Address Sanitizer builds, the long searches of the Zig worker runtime, and Roc jobs that give way as an app ships") and Repo.not_run(Smoke, ["host-tests"]).contains("star: all of it")

expect Repo.times([{ stage: "pins", ms: 4_200 }, { stage: "host-tests", ms: 125_800 }]) == ["  pins            4.2s    3%", "  host-tests     2m05s   96%", "  total          2m10s  100%"]

expect Repo.matrix({ native: "arm64mac", runs: ["arm64mac"] }).len() == 20
expect Repo.matrix(Repo.matrix_runs({ intel: Bool.True, rosetta: Bool.False })).keep_if(|b| b.run).map(|b| b.target).drop_if(|t| t == "x64mac" or t == "x64v1mac") == []
expect Repo.matrix(Repo.matrix_runs({ intel: Bool.False, rosetta: Bool.True })).keep_if(|b| b.opt == "interpreter").map(|b| (b.target, b.run)) == [("arm64mac", Bool.True), ("arm64mac", Bool.True)]
expect Repo.matrix(Repo.matrix_runs({ intel: Bool.False, rosetta: Bool.True })).keep_if(|b| b.target == "x64v1mac").map(|b| (b.opt, b.specialize, b.run)) == [("speed", "yes", Bool.True), ("speed", "no", Bool.True), ("size", "yes", Bool.True), ("size", "no", Bool.True), ("dev", "yes", Bool.True), ("dev", "no", Bool.True)]
expect Repo.matrix(Repo.matrix_runs({ intel: Bool.False, rosetta: Bool.False })).keep_if(|b| b.run).len() == 8
expect Repo.matrix(Repo.matrix_runs({ intel: Bool.False, rosetta: Bool.True })).keep_if(|b| b.target == "x64mac").all(|b| !b.run)
expect {
	machine = Repo.matrix_runs({ intel: Bool.False, rosetta: Bool.False })
	plans = Repo.matrix_apps.map(|subject| Repo.matrix_plan(subject, machine, Bool.False))
	plans.map(|{ made, left_out }| (made.len(), left_out.map(|{ build, bug }| (build.opt, build.specialize, bug))))
		== [(20, []), (4, ["speed", "size", "dev", "interpreter"].map(|opt| (opt, "yes", "specialized-crashes")))]
}
expect {
	machine = Repo.matrix_runs({ intel: Bool.False, rosetta: Bool.False })
	plans = Repo.matrix_apps.map(|subject| Repo.matrix_plan(subject, machine, Bool.True))
	plans.map(|{ made, .. }| made.map(|build| (build.opt, build.specialize))) == [[("speed", "yes")], [("speed", "no")]]
}
expect Repo.matrix_flags({ target: "x64mac", opt: "dev", specialize: "no", run: Bool.False }) == ["--target=x64mac", "--opt=dev", "--specialize=no"]
expect Repo.matrix_name("arith", { target: "arm64mac", opt: "size", specialize: "yes", run: Bool.True }) == "arith-arm64mac-size-specialize-yes"
expect Repo.paint("LINK", Bool.True) == "\u(001b)[32mLINK\u(001b)[0m"

expect Repo.paint("PASS", Bool.False) == "PASS"
expect Repo.paint("PASS", Bool.True) == "\u(001b)[32mPASS\u(001b)[0m"
expect Repo.paint("failed", Bool.True) == "\u(001b)[31mfailed\u(001b)[0m"
expect Repo.paint("SKIP", Bool.True) == "\u(001b)[33mSKIP\u(001b)[0m"

expect Repo.fmt_skip("platform/SignalsUi.roc") == Err(Checked)
expect Repo.fmt_skip("platform/TeaUi.roc") == Err(Checked)
expect Repo.fmt_skip("platform/Look.roc") == Err(Checked)
expect Repo.fmt_skip("examples/todos/src/main.roc") == Err(Checked)

expect (Repo.millis(12), Repo.millis(1204), Repo.millis(10000), Repo.millis(1002003)) == ("12ms", "1_204ms", "10_000ms", "1_002_003ms")

expect Repo.progress({ index: 3, total: 20, name: "counter/increment", outcome: "PASS", ms: 1204 }) == " [ 3/20] counter/increment ..................... PASS   1_204ms"

## Fixtures run after the examples even when selected in the opposite order.
expect Repo.selection(["fixtures", "examples"]) == Ok({ stages: ["examples", "fixtures"], update: Bool.False, tier: Full })

## Building the assets fixture cannot overwrite its asset directory.
expect Repo.app_binary("assets") == "assets-fixture" and Repo.app_binary("audio") == "audio"

## A platform header can contain comments, blank lines, and trailing commas.
## Local paths are omitted, and comment markers in a URL are retained.
expect {
	source = "# packages { fake: \"https://fake.test/pkg\" }\r\nplatform \"\"\r\nrequires { [State : st] for grants : Grants.Config, main : Program.Program(State) }\r\nexposes [SignalsUi, TeaUi]\r\npackages {\r\n\t# comment }\r\n\tlocal: \"../code/main.roc\",\r\n\r\n\ttime: \"https://example.test/time#release\", # comment\r\n\tengine: \"https://example.test/engine\",\r\n}\r\n"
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

example_package_inputs : { main_root : Str, deps : Str, test_root : Str, apps : List({ path : Str, source : Str }), licenses : Str, sbom : Str, docs : Str }
example_package_inputs = {
	main_root: "platform \"\" requires {} exposes [SignalsUi, TeaUi] packages { time: \"${example_package_url}\" } provides {}",
	deps: "platform/main.roc (/work/platform/main.roc) [platform]\n└── ${example_package_url}",
	test_root: "package [SignalsUi, TeaUi] { time: \"${example_package_url}\" }",
	apps: [{ path: "tests/apps/packages/src/main.roc", source: "app [main] { pf: platform \"../platform/main.roc\", date: \"${example_package_url}\" }" }],
	licenses: "- [roc-time](${example_package_url})",
	sbom: "{\"components\":[{\"name\":\"roc-time\",\"download\":\"${example_package_url}\"}],\"profile\":\"example\"}",
	docs: "// tag::package-pins[]\n|===\n| Name | Release (copy the link address)\n| `time` | ${example_package_url}[0.6.1]\n|===\n// end::package-pins[]",
}

## Complete records agree even when an app uses another alias for the release.
expect Repo.package_pin_problems(example_package_inputs) == []

## A package that only another package names is listed like the platform's own.
expect {
	inner = "https://github.com/example/unicode/releases/download/1.0.0/XYZ456.tar.zst"
	deps = "platform/main.roc (/work/platform/main.roc) [platform]\n├── ../../signals/engine/main.roc (/work/signals/engine/main.roc)\n│   └── ${inner}\n└── ${example_package_url}"
	Repo.package_pin_problems({ ..example_package_inputs, deps }) == [
		"sbom/composition.json has no component download for ${inner}.",
		"THIRD_PARTY_LICENSES.md has no link for ${inner}.",
	]
}

## A tree that cannot be read is a problem, not a tree without packages.
expect Repo.package_pin_problems({ ..example_package_inputs, deps: "" }) == ["`roc deps platform/main.roc` does not print ${example_package_url}, which its header names."]

## Two releases of one bundle retain their own exact pins.
expect {
	old = example_package_url
	new = old.replace_each("0.6.1", "0.7.0").replace_each("ABC123", "XYZ456")
	header = "{ time: \"${old}\", newer: \"${new}\" }"
	inputs = {
		main_root: "packages ${header}",
		deps: "├── ${old}\n└── ${new}",
		test_root: "package [SignalsUi, TeaUi] ${header}",
		apps: [{ path: "examples/date/src/main.roc", source: "app [main] { date: \"${old}\" }" }],
		licenses: "- [roc-time 0.6.1](${old})\n- [roc-time 0.7.0](${new})",
		sbom: "{\"components\":[{\"download\":\"${old}\"},{\"download\":\"${new}\"}]}",
		docs: example_package_inputs.docs.replace_each("|===\n// end::package-pins[]", "| `newer` | ${new}[0.7.0]\n|===\n// end::package-pins[]"),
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
		"sbom/composition.json has no component download for ${example_package_url}.",
		"THIRD_PARTY_LICENSES.md has no link for ${example_package_url}.",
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
	docs = example_package_inputs.docs.replace_each("|===\n// end::package-pins[]", "| extra | https://example.test/new\n|===\n// end::package-pins[]")
	problems = Repo.package_pin_problems({ ..example_package_inputs, docs, test_root: "package [SignalsUi, TeaUi] {}" })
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
	parser = "https://github.com/lukewilliamboswell/roc-parser/releases/download/8.0.0/QPjv6NUUjYwRwr35Xfj1pjfTLRMre7ZnWq2zyQpxs7M.tar.zst"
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
	missing = ["THIRD_PARTY_LICENSES.md has no link for ${example_package_url}."]
	hidden.all(|licenses| Repo.package_pin_problems({ ..example_package_inputs, licenses }) == missing)
		and Repo.package_pin_problems({ ..example_package_inputs, licenses: "- roc-time\n  <!-- See the release. --> ${link}" }) == []
		and Repo.package_pin_problems({ ..example_package_inputs, licenses: "- Example `code\n- ${link}" }) == []
}

## Check the required PNG chunks, dimensions and CRCs without decoding pixels.
png_icon : List(U8) -> Bool
png_icon = |bytes| {
	size = bytes.len()
	if size < 33 or bytes.take_first(16) != [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 'I', 'H', 'D', 'R'] or Icon.be32(bytes, 16) != 1024 or Icon.be32(bytes, 20) != 1024 or !png_chunk_crc_valid(bytes, 8, 13) {
		return Bool.False
	}
	var $offset = 33
	var $has_payload = Bool.False
	var $saw_idat = Bool.False
	var $idat_closed = Bool.False
	while $offset + 12 <= size {
		length = Icon.be32(bytes, $offset).to_u64()
		next = $offset + 12 + length
		if length > 0x7fff_ffff or next > size or !png_chunk_crc_valid(bytes, $offset, length) {
			return Bool.False
		}
		chunk = bytes.sublist({ start: $offset + 4, len: 4 })
		match chunk {
			['I', 'H', 'D', 'R'] => return Bool.False
			['I', 'D', 'A', 'T'] => {
				if $idat_closed {
					return Bool.False
				}
				$saw_idat = Bool.True
				$has_payload = $has_payload or length > 0
			}
			['I', 'E', 'N', 'D'] => return $has_payload and length == 0 and next == size
			_ => {
				if !chunk.all(|b| (b >= 'A' and b <= 'Z') or (b >= 'a' and b <= 'z')) {
					return Bool.False
				}
				$idat_closed = $saw_idat
			}
		}
		$offset = next
	}
	Bool.False
}

## PNG stores a CRC-32 of each chunk's four-byte type and payload.
png_chunk_crc_valid : List(U8), U64, U64 -> Bool
png_chunk_crc_valid = |bytes, offset, length| {
	data = bytes.sublist({ start: offset + 4, len: length + 4 })
	crc = data.fold(0xffff_ffff.U32, |sum, byte| crc_nibble(crc_nibble(sum.bitwise_xor(byte.to_u32()))))
	Icon.be32(bytes, offset + 8 + length) == crc.bitwise_xor(0xffff_ffff)
}

## Four reflected CRC-32 steps per lookup, using polynomial 0xedb88320.
crc_nibble : U32 -> U32
crc_nibble = |crc| {
	table : List(U32)
	table = [
		0,
		0x1db71064,
		0x3b6e20c8,
		0x26d930ac,
		0x76dc4190,
		0x6b6b51f4,
		0x4db26158,
		0x5005713c,
		0xedb88320,
		0xf00f9344,
		0xd6d6a3e8,
		0xcb61b38c,
		0x9b64c2b0,
		0x86d3d2d4,
		0xa00ae278,
		0xbdbdf21c,
	]
	low = crc.bitwise_and(0xf).to_u64()
	crc.shr_zf_wrap(4).bitwise_xor(table.get(low) ?? 0)
}

skip_blank_lines : List(Str) -> List(Str)
skip_blank_lines = |lines| lines.drop_first(lines.find_first_index(|line| !line.trim().is_empty()) ?? lines.len())

## An initial level-one title can use either Markdown heading syntax.
atx_title : Str -> Bool
atx_title = |raw| {
	line = raw.trim()
	!markdown_code_indent(raw) and (line == "#" or line.starts_with("# ") or line.starts_with("#\t"))
}

setext_title : Str, Str -> Bool
setext_title = |title, underline| {
	marks = underline.trim().to_utf8()
	!markdown_block_start([title]) and !markdown_code_indent(underline) and !marks.is_empty() and marks.all(|byte| byte == '=')
}

markdown_code_indent : Str -> Bool
markdown_code_indent = |line| {
	initial = line.to_utf8().take_first(4)
	spaces = initial.find_first_index(|byte| byte != ' ') ?? initial.len()
	spaces == 4 or initial.get(spaces) == Ok('\t')
}

## A README's first content block must be prose after its optional title.
markdown_block_start : List(Str) -> Bool
markdown_block_start = |lines| {
	raw = lines.first() ?? ""
	line = raw.trim()
	word = line.replace_each("\t", " ").split_on(" ").first() ?? ""
	heading = !word.is_empty() and word.to_utf8().all(|b| b == '#')
	number = word.drop_suffix(".").drop_suffix(")")
	ordered = number != word and !number.is_empty() and number.to_utf8().all(|b| b >= '0' and b <= '9')
	next = (lines.get(1) ?? "").trim()
	setext = !next.is_empty() and (next.to_utf8().all(|b| b == '=') or next.to_utf8().all(|b| b == '-'))
	break_mark = |mark| line.starts_with(mark) and line.replace_each(mark, "").trim().is_empty() and line.count_utf8_bytes() >= 3
	heading or ordered or setext or ["-", "+", "*"].contains(word)
		or ["```", "~~~", ">", "<", "|"].any(|prefix| line.starts_with(prefix))
		or markdown_code_indent(raw)
		or (line.starts_with("[") and line.contains("]:"))
		or ["-", "*", "_"].any(break_mark)
}

## A linked label or image can accompany the introduction, but cannot be all of it.
standalone_readme_link : Str -> Bool
standalone_readme_link = |paragraph| {
	if !(paragraph.starts_with("[") or paragraph.starts_with("![")) {
		return Bool.False
	}
	match paragraph.split_on("](") {
		[_, target] => target.ends_with(")") and !target.drop_suffix(")").contains(")")
		_ => paragraph.contains("][") and paragraph.ends_with("]")
	}
}

## Imports and app/package headers precede the first top-level definition.
documented_first_definition : Str -> Bool
documented_first_definition = |text| {
	lines = text.split_on("\n")
	var $documented = Bool.False
	for line in lines {
		match line.to_utf8().first() {
			Ok(first) if (first >= 'a' and first <= 'z') or (first >= 'A' and first <= 'Z') => {
				if line.starts_with("app ") or line == "app" or line.starts_with("package ") or line == "package" or line.starts_with("import ") {
					$documented = Bool.False
				} else {
					return $documented
				}
			}
			Ok('#') => {
				$documented = line.starts_with("##")
			}
			_ => {}
		}
	}
	Bool.True
}

## Map peer UI frontends and shared `Look` helpers into the `Ui` coverage namespace.
canonical_coverage_module : Str -> Str
canonical_coverage_module = |name|
	if (["SignalsUi", "TeaUi", "Look"].contains(name)) "Ui" else name

## Collect public names used by each app, reading each source file once.
uses_by_app : List(Repo.CoverageSource), Set(Str) -> Dict(Str, Set(Str))
uses_by_app = |sources, exposed| {
	var $all = Dict.empty()
	for { owner, text } in sources {
		var $aliases = Dict.empty()
		var $bare = Dict.empty()
		var $uses = $all.get(owner) ?? Set.empty()
		for line in text.split_on("\n") {
			trimmed = line.trim()
			if !trimmed.starts_with("\\\\") {
				words = code_words(trimmed)
				match words {
					["import", path, .. as rest] => {
						match path.split_on(".") {
							["pf", module_name] if Repo.coverage_modules.contains(module_name) or module_name == "Look" => {
								namespace = canonical_coverage_module(module_name)
								(alias, trailing) = match rest {
									["as", renamed, .. as remaining] => (renamed, remaining)
									_ => (module_name, rest)
								}
								$aliases = $aliases.insert(alias, namespace)
								match trailing {
									["exposing", .. as names] => {
										for name in names {
											$bare = $bare.insert(name, "${namespace}.${name}")
										}
									}
									_ => {}
								}
							}
							_ => {}
						}
					}
					_ => {
						for (word, index) in words.map_with_index(|word, index| (word, index)) {
							feature = match word.split_on(".") {
								[alias, name, ..] =>
									match $aliases.get(alias) {
										Ok(module_name) => "${module_name}.${name}"
										Err(_) => ""
									}
								[name] if words.get(index + 1) != Ok(":") => $bare.get(name) ?? ""
								_ => ""
							}
							if exposed.contains(feature) {
								$uses = $uses.insert(feature)
							}
						}
					}
				}
			}
		}
		$all = $all.insert(owner, $uses)
	}
	$all
}

## Keep identifiers and colons outside comments and in interpolation code.
code_words : Str -> List(Str)
code_words = |line| {
	var $words = []
	var $word = []
	var $quote = 0.U8
	var $escaped = Bool.False
	var $dollar = Bool.False
	var $interpolation = []
	for byte in line.to_utf8() {
		if $quote != 0 {
			if $escaped {
				$escaped = Bool.False
				$dollar = Bool.False
			} else if $quote == '"' and $dollar and byte == '{' {
				$interpolation = $interpolation.append($quote)
				$quote = 0
				$dollar = Bool.False
			} else if byte == '\\' {
				$escaped = Bool.True
			} else if byte == $quote {
				$quote = 0
				$dollar = Bool.False
			} else {
				$dollar = byte == '$'
			}
		} else if (byte >= 'a' and byte <= 'z') or (byte >= 'A' and byte <= 'Z') or (byte >= '0' and byte <= '9') or byte == '_' or byte == '.' or byte == '!' {
			$word = $word.append(byte)
		} else {
			if !$word.is_empty() {
				$words = $words.append(Str.from_utf8($word) ?? "")
				$word = []
			}
			if byte == ':' {
				$words = $words.append(":")
			}
			if byte == '#' {
				break
			}
			if byte == '"' or byte == '\'' {
				$quote = byte
			} else if !$interpolation.is_empty() {
				if byte == '{' {
					$interpolation = $interpolation.append(0)
				} else if byte == '}' {
					$quote = $interpolation.last() ?? 0
					$interpolation = $interpolation.take_first($interpolation.len() - 1)
				}
			}
		}
	}
	if ($word.is_empty()) $words else $words.append(Str.from_utf8($word) ?? "")
}

## Treat the markers as part of the document and replace only their contents.
marked_table : Str, Str -> Try({ before : Str, table : Str, after : Str }, Str)
marked_table = |manual, label| {
	begin = "// tag::${label}[]\n"
	end = "// end::${label}[]"
	match manual.split_on(begin) {
		[before, rest] =>
			match rest.split_on(end) {
				[table, after] => Ok({ before: "${before}${begin}", table, after: "${end}${after}" })
				_ => Err("Add one ending marker for ${label} in docs/examples.adoc.")
			}
		_ => Err("Add one opening marker for ${label} in docs/examples.adoc.")
	}
}

## A 1024-square black 1-bit grayscale PNG with a compressed IDAT.
black_png : List(U8)
black_png = {
	header = [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 'I', 'H', 'D', 'R', 0, 0, 4, 0, 0, 0, 4, 0, 1, 0, 0, 0, 0, 87, 102, 22, 46]
	image = [0, 0, 0, 150, 'I', 'D', 'A', 'T', 120, 156, 237, 193, 1, 1, 0, 0, 0, 130, 32, 255, 175, 110, 72, 64, 1]
	header.concat(image).concat(List.repeat(0, 127)).concat([239, 6, 4, 30, 0, 1, 159, 33, 210, 230, 0, 0, 0, 0, 'I', 'E', 'N', 'D', 174, 66, 96, 130])
}

## PNG chunks must hold bounded image data and end with IEND.
expect {
	no_payload = black_png.take_first(33).concat(black_png.drop_first(195))
	empty_idat = no_payload.take_first(33).concat([0, 0, 0, 0, 'I', 'D', 'A', 'T', 53, 175, 6, 30]).concat(no_payload.drop_first(33))
	overrun = black_png.take_first(33).concat([0, 1, 0, 0]).concat(black_png.drop_first(37))
	png_icon(black_png) and !png_icon(black_png.take_first(34)) and !png_icon(black_png.take_first(195))
		and !png_icon(no_payload) and !png_icon(empty_idat) and !png_icon(overrun) and !png_icon(black_png.append(0))
}

## The gate rejects both a corrupt header checksum and corrupt image data.
expect {
	bad_header = black_png.take_first(29).concat([0, 0, 0, 0]).concat(black_png.drop_first(33))
	bad_image = black_png.take_first(41).append(0).concat(black_png.drop_first(42))
	png_icon(black_png) and !png_icon(bad_header) and !png_icon(bad_image)
}

## A complete synthetic example exercises each required file and readable source.
complete_example : Repo.ExampleFiles
complete_example = {
	name: "complete",
	files: Dict.empty()
		.insert("README.md", "# Complete\n\nCount the days.\n\n[Manual](../../docs/examples.adoc)\n".to_utf8())
		.insert("macos.json", "{\"name\":\"Complete\",\"id\":\"dev.roc.complete\",\"version\":\"1.2.0-rc.1\",\"category\":\"public.app-category.utilities\",\"copyright\":\"© 2026\"}".to_utf8())
		.insert("assets/icon.png", black_png)
		.insert("src/main.roc", "app [main] {}\n\nimport pf.TeaUi as Ui\n# This is a file note.\n## What the app does.\nmain = 1\n".to_utf8())
		.insert("logic/main.roc", "package [Logic] {}\n".to_utf8())
		.insert("tests/star/correctness.roc", [])
		.insert("tests/specs/demo.scm", "(demo \"demo\" (steps (window)))".to_utf8())
		.insert("tests/specs/show.scm", "(test \"show\" (steps (expect-visible (text \"Days\"))))".to_utf8()),
}

## A complete example passes, including a prerelease version.
expect Repo.example_problems(complete_example) == []

## Each missing file gives one problem rather than a second derivative failure.
expect {
	cases = [
		("README.md", "Add examples/complete/README.md."),
		("macos.json", "Add examples/complete/macos.json."),
		("assets/icon.png", "Add examples/complete/assets/icon.png."),
		("logic/main.roc", "Add examples/complete/logic/main.roc."),
		("tests/star/correctness.roc", "Add examples/complete/tests/star/correctness.roc."),
		("tests/specs/demo.scm", "Add a (demo …) spec in examples/complete/tests/specs/demo.scm."),
		("tests/specs/show.scm", "Add a (test …) spec under examples/complete/tests/specs/."),
	]
	cases.all(|(path, message)| Repo.example_problems({ ..complete_example, files: complete_example.files.remove(path) }) == [message])
}

## The README length ignores trailing blank lines but rejects a 41-line file.
expect {
	prefix = "# Complete\n\nCount the days.\n\n[Manual](../../docs/examples.adoc)\n"
	boundary = "${prefix}${Str.repeat("Line\n", 35)}\n\n"
	over = "${boundary.trim()}\nLine\n"
	Repo.example_problems({ ..complete_example, files: complete_example.files.insert("README.md", boundary.to_utf8()) }) == []
		and Repo.example_problems({ ..complete_example, files: complete_example.files.insert("README.md", over.to_utf8()) }) == ["Shorten examples/complete/README.md to at most 40 lines."]
}

## A heading is insufficient and the README needs a link to the manual.
expect
	Repo.example_problems({ ..complete_example, files: complete_example.files.insert("README.md", "# Complete\n".to_utf8()) }) == [
		"Start examples/complete/README.md with a paragraph about the app.",
		"Link to the manual from examples/complete/README.md.",
	]

## Plain file-header comments do not document the first definition.
expect
	Repo.example_problems({ ..complete_example, files: complete_example.files.insert("src/main.roc", "app [main] {}\n# File note.\nmain = 1".to_utf8()) }) == [
		"Document the first definition in examples/complete/src/main.roc with a ## comment.",
	]

## The icon needs a PNG header with both dimensions set to 1024.
expect
	Repo.example_problems({ ..complete_example, files: complete_example.files.insert("assets/icon.png", [137, 80]) }) == [
		"Use a 1024 by 1024 PNG for examples/complete/assets/icon.png.",
	]

## A hardware prerequisite or machine-dependent diagnostic leaves the app without a portable case.
expect ["(renderer metal)", "(require-av-timing)", "(window)"].all(
	|step| Repo.example_problems({ ..complete_example, files: complete_example.files.insert("tests/specs/show.scm", "(test \"show\" (steps ${step} (expect-visible (text \"Days\"))))".to_utf8()) }) == [
		"Add a portable test spec under examples/complete/tests/specs/.",
	],
)

## The counter is both a single-module example and a scaffold.
expect {
	files = complete_example.files.remove("logic/main.roc").remove("tests/star/correctness.roc").remove("macos.json")
	Repo.example_problems({ name: "counter", files }) == []
}

## Metadata uses the tool's JSON parser and value checks with required fields.
expect {
	Repo.example_metadata("{\"name\":1}") == Err("name on line 1 must be a string")
		and Repo.example_metadata("{\"name\":\"Good\",\"id\":\"bad\"}") == Err("invalid id \"bad\"")
		and Repo.example_metadata("{}") == Err("missing required fields name, id, version, category, copyright")
		and Repo.example_metadata("{\"name\":\"a\",\"name\":\"b\"}") == Err("field name appears twice on line 1")
}

## Both an unexplained layout failure and a stale exception fail the stage.
expect {
	Repo.example_gate_problems("complete", ["An issue."], []) == ["An issue."]
		and Repo.example_gate_problems("complete", ["An issue."], ["complete"]) == []
		and Repo.example_gate_problems("complete", [], ["complete"]) == ["Remove complete from Repo.examples_below_bar because it meets the example bar."]
}

## A tiny platform exposes peer UI modules and keeps other lowercase definitions private.
coverage_examples : Repo.CoverageInput
coverage_examples = {
	modules: [
		{ owner: "SignalsUi", text: "SignalsUi := [].{\n\tbox : Str -> Str\n\tbox = |s| s\n\ttext = |s| s\n\tencode_scheme = |s| s\n}\n\nprivate = 1\n" },
		{ owner: "TeaUi", text: "TeaUi := [].{\n\tbox : Str -> Str\n\tbox = |s| s\n\ttext = |s| s\n\tencode_scheme = |s| s\n}\n" },
	],
	examples: [{ owner: "demo", text: "import pf.TeaUi as Native\nimport pf.Look\nthing = Native.box(\"content\")\nscheme = Look.encode_scheme(\"dark\")\n# Native.text(\"comment\")\nword = \"Native.text in a literal\"\n" }],
	fixtures: [{ owner: "builder", text: "import pf.SignalsUi exposing [text]\nthing = text(\"body\")\n" }],
	fixture_only: [{ name: "Ui.text", fixture: "builder", reason: "Tests a text control in isolation." }],
}

## A qualified alias counts, `pf.Look` maps into `Ui`, and a fixture can use a feature through exposing.
expect {
	report = Repo.coverage(coverage_examples)
	report.problems == [] and report.uses.get("demo") == Ok(["Ui.box", "Ui.encode_scheme"])
}

## Public values in comments and quoted prose do not satisfy coverage.
expect Repo.coverage_problems({ ..coverage_examples, fixture_only: [] }) == ["Use Ui.text in an example or add a reviewed fixture-only entry."]

## The scan follows qualified uses in interpolation and receiver notation.
expect {
	dollar = "$"
	text = "import pf.SignalsUi as Ui\nview = \"${dollar}{Ui.text(\"words\").method()}\"\n"
	report = Repo.coverage({ ..coverage_examples, examples: coverage_examples.examples.append({ owner: "demo", text }) })
	report.problems == ["Remove the stale fixture-only entry for Ui.text."]
		and report.uses.get("demo") == Ok(["Ui.box", "Ui.encode_scheme", "Ui.text"])
}

## A repeated ledger entry and a fixture that only imports the value both fail.
expect {
	fixtures = [{ owner: "builder", text: "import pf.SignalsUi exposing [text]\n" }]
	entries = coverage_examples.fixture_only.concat(coverage_examples.fixture_only)
	problems = Repo.coverage_problems({ ..coverage_examples, fixtures, fixture_only: entries })
	problems == [
		"Use Ui.text in tests/apps/builder/src or correct its fixture-only entry.",
		"Remove the duplicate fixture-only entry for Ui.text.",
		"Use Ui.text in tests/apps/builder/src or correct its fixture-only entry.",
	]
}

## A link or image alone does not supply the example's purpose.
expect {
	link = "# Complete\n\n[Manual](../../docs/examples.adoc)\n"
	image = "# Complete\n\n![Complete](complete.png)\n\n[Manual](../../docs/examples.adoc)\n"
	problem = ["Start examples/complete/README.md with a paragraph about the app."]
	[link, image].all(|readme| Repo.example_problems({ ..complete_example, files: complete_example.files.insert("README.md", readme.to_utf8()) }) == problem)
		and Repo.readme_intro("[Pick files](files.adoc) to sort them.") == "[Pick files](files.adoc) to sort them."
}

## A README heading or another Markdown block cannot stand in for its purpose.
expect {
	blocks = ["## Usage", "# Usage", "Usage\n-----", "> Start here", "```sh\nroc run\n```", "    roc run", "---", "- Open a file", "1. Open a file", "<details>"]
	problem = ["Start examples/complete/README.md with a paragraph about the app."]
	blocks.all(
		|block| {
			readme = "# Complete\n\n${block}\n\n[Manual](../../docs/examples.adoc)\n"
			Repo.example_problems({ ..complete_example, files: complete_example.files.insert("README.md", readme.to_utf8()) }) == problem
		},
	)
		and Repo.readme_intro("# Complete\n\nTrack your files over time.\n\n## Usage\n") == "Track your files over time."
}

## The first H1 may be Setext or an ATX heading indented by at most three spaces.
expect {
	titles = ["Complete\n========", " Complete\n   ========", " # Complete", "  # Complete", "   # Complete"]
	titles.all(
		|title| {
			readme = "${title}\n\nCount the days.\n\n[Manual](../../docs/examples.adoc)\n"
			Repo.readme_intro(readme) == "Count the days."
				and Repo.example_problems({ ..complete_example, files: complete_example.files.insert("README.md", readme.to_utf8()) }) == []
		},
	)
		and Repo.readme_intro("    # Complete\n\nCount the days.") == ""
		and Repo.readme_intro("# Complete\n\nMore headings\n=======\n\nCount the days.") == ""
}

## Record field labels do not use an exposed platform name.
expect {
	text = "import pf.TeaUi exposing [text]\nconfig = { text : 1 }\n"
	report = Repo.coverage({ ..coverage_examples, examples: coverage_examples.examples.append({ owner: "demo", text }) })
	report.problems == [] and report.uses.get("demo") == Ok(["Ui.box", "Ui.encode_scheme"])
}
