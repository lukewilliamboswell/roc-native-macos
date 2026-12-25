import Bundle
import Spec

## The pure decisions of the release script: versions, release names and
## URLs, the archives' headers, and the release notes.
Release := [].{

	## The repository a release is published from, when `GITHUB_REPOSITORY`
	## does not say.
	repository : Str
	repository = "lukewilliamboswell/roc-native-macos"

	## The version a pull request's dry run builds under. Roc rejects 0.0.0
	## in a package URL.
	dry_run : Str
	dry_run = "0.0.1-dryrun"

	## A release version: `MAJOR.MINOR.PATCH`, optionally followed by a
	## prerelease suffix of letters, digits, `.` and `-` (`0.1.0-rc1`). No
	## `v` prefix, no leading zeros and no build metadata.
	version_ok : Str -> Bool
	version_ok = |version| {
		(core, suffix) = match version.split_on("-") {
			[only] => (only, Ok(""))
			[first, .. as rest] => (first, Err(Str.join_with(rest, "-")))
			[] => ("", Ok(""))
		}
		suffix_ok = match suffix {
			Ok(_) => Bool.True
			Err(text) => !text.is_empty() and text.to_utf8().all(|byte| Release.is_alnum(byte) or byte == '.' or byte == '-')
		}
		match core.split_on(".") {
			[major, minor, patch] => Release.number_ok(major) and Release.number_ok(minor) and Release.number_ok(patch) and suffix_ok
			_ => Bool.False
		}
	}

	## Whether a version is a prerelease, published as one and never as the
	## latest release.
	prerelease : Str -> Bool
	prerelease = |version| version.contains("-")

	number_ok : Str -> Bool
	number_ok = |text| {
		bytes = text.to_utf8()
		!bytes.is_empty() and bytes.all(|byte| byte >= '0' and byte <= '9') and (bytes.len() == 1 or !text.starts_with("0"))
	}

	is_alnum : U8 -> Bool
	is_alnum = |byte| (byte >= '0' and byte <= '9') or (byte >= 'a' and byte <= 'z') or (byte >= 'A' and byte <= 'Z')

	## The examples archive's name, without `.zip`; it is also the one
	## directory the archive holds.
	examples_name : Str -> Str
	examples_name = |version| "roc-native-macos-examples-${version}"

	## The internal fixtures archive's name, without `.zip`.
	fixtures_name : Str -> Str
	fixtures_name = |version| "roc-native-macos-fixtures-${version}"

	is_fixtures_zip : Str -> Bool
	is_fixtures_zip = |name| name.starts_with("roc-native-macos-fixtures-") and name.ends_with(".zip")

	## The platform header of an archived app names the release's bundle.
	archive_main : Str, Str, Str -> Try(Str, [NoPlatformPath])
	archive_main = |source, checkout_platform, url| {
		local = "platform \"${checkout_platform}\""
		if (source.contains(local)) Ok(source.replace_each(local, "platform \"${url}\"")) else Err(NoPlatformPath)
	}

	## Format consumed by roc-automation's release-package and nightly runners.
	SuiteCase : { name : Str, args : List(Str), stdin : Str, stdout : Str, stderr : Str, exit_code : I32 }

	SuiteApp : { path : Str, cases : List(SuiteCase) }

	Suite : { schema_version : U64, release : Str, dependencies : List(Str), apps : List(SuiteApp) }

	SuiteError : [NoApplications, EmptyCases(Str), DuplicateCaseName({ app_path : Str, name : Str }), NonPortableSpec({ app_path : Str, spec : Str }), TooManyApps(U64), TooManyCases({ app_path : Str, count : U64 }), NonAsciiPath(Str), InvalidAppPath(Str), DuplicateAppPath(Str), EmptyCaseName(Str)]

	portable_case : Str, Str, Spec.Parsed -> Try(Spec.Parsed, SuiteError)
	portable_case = |app_path, spec, parsed| {
		if parsed.demo {
			return Err(NonPortableSpec({ app_path, spec }))
		}
		Spec.portable(parsed).map_err(|_| NonPortableSpec({ app_path, spec }))
	}

	suite : { release : Str, dependencies : List(Str), apps : List(SuiteApp) } -> Try(Str, SuiteError)
	suite = |{ release, dependencies, apps }| {
		if apps.is_empty() {
			return Err(NoApplications)
		}
		if apps.len() > 100 {
			return Err(TooManyApps(apps.len()))
		}
		var $paths = Set.empty()
		for { path, cases } in apps {
			if !path.to_utf8().all(|byte| byte < 128) {
				return Err(NonAsciiPath(path))
			}
			match path.split_on("/") {
				["examples", name, "src", "main.roc"] if !name.is_empty() and name != "." and name != ".." and name.to_utf8().all(|byte| Release.is_alnum(byte) or byte == '-' or byte == '_' or byte == '.') => {}
				_ => return Err(InvalidAppPath(path))
			}
			if $paths.contains(path) {
				return Err(DuplicateAppPath(path))
			}
			$paths = $paths.insert(path)
			if cases.is_empty() {
				return Err(EmptyCases(path))
			}
			if cases.len() > 100 {
				return Err(TooManyCases({ app_path: path, count: cases.len() }))
			}
			var $names = Set.empty()
			for { name, .. } in cases {
				if name.is_empty() {
					return Err(EmptyCaseName(path))
				}
				if $names.contains(name) {
					return Err(DuplicateCaseName({ app_path: path, name }))
				}
				$names = $names.insert(name)
			}
		}
		document : Suite
		document = { schema_version: 1, release, dependencies, apps }
		Ok("${Json.to_str(document)}\n")
	}

	describe_suite_error : SuiteError -> Str
	describe_suite_error = |error| match error {
		NoApplications => "the suite has no example apps"
		EmptyCases(app_path) => "${app_path} has no portable test specs"
		DuplicateCaseName({ app_path, name }) => "${app_path} has duplicate case ${name}"
		NonPortableSpec({ app_path, spec }) => "${app_path} has a non-portable spec ${spec}"
		TooManyApps(count) => "the suite has ${count.to_str()} apps (limit 100)"
		TooManyCases({ app_path, count }) => "${app_path} has ${count.to_str()} cases (limit 100)"
		NonAsciiPath(path) => "${path} must use an ASCII path"
		InvalidAppPath(path) => "${path} must be an app under examples/<name>/src/main.roc"
		DuplicateAppPath(path) => "${path} is already in the suite"
		EmptyCaseName(path) => "${path} has a case with an empty name"
	}

	## The release URL a compiled app declares, for `--replace-dep`.
	declared_bundle : Str, Str -> Try(Str, [NoReleaseUrl])
	declared_bundle = |source, bundle|
		match source.split_on("platform \"") {
			[_, after] =>
				match after.split_on("\"") {
					[released, .. as rest] if !rest.is_empty() and released.starts_with("https://") and released.ends_with("/${bundle}") =>
						Ok(released)
					_ => Err(NoReleaseUrl)
				}
			_ => Err(NoReleaseUrl)
		}

	## Where a release's assets are downloaded from.
	download_root : Str, Str -> Str
	download_root = |repo, version| "https://github.com/${repo}/releases/download/${version}"

	## An archived example's `main.roc` with its released platform URL, which
	## must end in the bundle's file name, replaced by `url`: the test serves
	## the same bytes from localhost for the duration of a run.
	served_main : Str, Str, Str -> Try(Str, [NoReleaseUrl])
	served_main = |source, bundle, url|
		Release.declared_bundle(source, bundle).map_ok(|declared| source.replace_each("platform \"${declared}\"", "platform \"${url}\""))

	## Prefix the tool's content hash with an underscore-separated version,
	## so the dotted release tag is the sole version in a release URL.
	tool_prefix : Str -> Str
	tool_prefix = |version| "macos-${version.replace_each(".", "_")}-"

	tool_bundle : Str, Str -> Str
	tool_bundle = |version, hashed| "${Release.tool_prefix(version)}${hashed}"

	## The platform archive has a bare, base58-encoded 32-byte content hash.
	## The historical init-macos installer and the tool have filename prefixes.
	platform_bundle : List(Str) -> Try(Str, [NotOne(U64)])
	platform_bundle = |names|
		Release.one_bundle(
			names.keep_if(
				|name| {
					hash = name.drop_suffix(".tar.zst")
					bytes = hash.to_utf8()
					base58 = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz".to_utf8()
					name.ends_with(".tar.zst") and bytes.len() >= 32 and bytes.len() <= 44 and bytes.all(|byte| base58.contains(byte))
				},
			),
		)

	find_tool_bundle : List(Str) -> Try(Str, [NotOne(U64)])
	find_tool_bundle = |names| Release.one_bundle(names.keep_if(Release.is_tool_bundle))

	one_bundle : List(Str) -> Try(Str, [NotOne(U64)])
	one_bundle = |names|
		match names {
			[one] => Ok(one)
			_ => Err(NotOne(names.len()))
		}

	## Whether a file in a release directory is the tool's bundle.
	is_tool_bundle : Str -> Bool
	is_tool_bundle = |name| name.starts_with("macos-") and name.ends_with(".tar.zst")

	## The archive table links to each app’s README and takes its first sentence.
	example_row : Str, Str -> Str
	example_row = |name, intro| {
		purpose = match intro.split_on(". ") {
			[first, _, ..] => "${first}."
			_ => intro
		}
		cell = purpose.replace_each("|", "\\|")
		"| [${name}](examples/${name}/README.md) | ${cell} | [The examples](https://lukewilliamboswell.github.io/roc-native-macos/examples.html#browse-examples) |"
	}

	## The name and bundle identifier of an example that has no `macos.json` in
	## the checkout, because `init` writes one for each new app.
	scaffold_metadata : Str -> { name : Str, id : Str }
	scaffold_metadata = |name| {
		display_name = match name {
			"media-player" => "Music"
			"counter" => "Counter"
			_ => name
		}
		{ name: display_name, id: "dev.roc.native.${name}" }
	}

	## The archive copy gets default metadata while the checkout lacks its own.
	example_metadata : Str, Str -> Str
	example_metadata = |name, version| {
		given = Release.scaffold_metadata(name)
		\\{
		\\  "name": "${given.name}",
		\\  "id": "${given.id}",
		\\  "version": "${version}",
		\\  "category": "public.app-category.utilities",
		\\  "copyright": "© Roc native macOS contributors"
		\\}
		\\
	}

	## The examples among tracked paths: each example's name and its app's
	## entry, `src/main.roc` (with a logic package beside `src/` in
	## media-player), in order.
	examples : List(Str) -> List({ name : Str, entry : Str })
	examples = |paths| {
		found = paths.keep_oks(
			|path|
				match path.split_on("/") {
					["examples", name, "src", "main.roc"] => Ok({ name, entry: "src/main.roc" })
					_ => Err(NotAnEntry)
				},
		)
		found.sort_with(|a, b| Release.compare_text(a.name, b.name))
	}

	## The fixture apps among tracked paths, in order.
	fixtures : List(Str) -> List({ name : Str, entry : Str })
	fixtures = |paths| {
		found = paths.keep_oks(
			|path|
				match path.split_on("/") {
					["tests", "apps", name, "src", "main.roc"] => Ok({ name, entry: "src/main.roc" })
					_ => Err(NotAnEntry)
				},
		)
		found.sort_with(|a, b| Release.compare_text(a.name, b.name))
	}

	## The templates `roc run macos init` writes, each an example of this
	## repository. Plain `init` uses media-player and `init --simple` uses the counter.
	## Each template's name identifies its file list in `Bundle.roc`, and `about`
	## is that list's doc comment.
	templates : List({ name : Str, example : Str, about : List(Str) })
	templates = [
		{ name: "starter", example: "examples/media-player", about: ["The files `init` writes: the media-player example (`examples/media-player`),", "with its logic package, assets and tests."] },
		{ name: "simple", example: "examples/counter", about: ["The files `init --simple` writes: the counter example", "(`examples/counter`), with its specs."] },
	]

	## The templates' examples, whose tracked files are the scaffold.
	template_dirs : List(Str)
	template_dirs = Release.templates.map(|template| template.example)

	## The first line of a template's spec that expects the example's own
	## name, in a window's title or a menu item such as `Hide counter`. A new
	## app has the name its author chose, so the spec would fail there.
	names_own_app : Str, Str -> Try(U64, [NoLine])
	names_own_app = |example, spec| {
		name = example.split_on("/").last() ?? example
		found = spec.split_on("\n").map_with_index(|line, index| (line, index + 1)).find_first(
			|(line, _)| !line.trim().starts_with(";") and (line.contains("\"${name}\"") or line.contains(" ${name}\"")),
		)
		match found {
			Ok((_, number)) => Ok(number)
			Err(_) => Err(NoLine)
		}
	}

	## The cross jobs build a universal media-player and a bundle for each app
	## with assets. Fixture outputs include their `fixtures/` prefix.
	cross_bundle_required : Str, Bool -> Bool
	cross_bundle_required = |output, has_assets| output == "media-player" or has_assets

	## The scaffold `roc run macos init` writes, from tracked paths of the
	## checkout: every file of each template's example, by its template, its
	## path in the new app and its path in the checkout, a template at a
	## time and each template's files in order. Other paths are ignored.
	scaffold : List(Str) -> List({ template : Str, path : Str, source : Str })
	scaffold = |tracked|
		Release.templates.fold(
			[],
			|found, { name, example, .. }| {
				prefix = "${example}/"
				files = tracked.keep_if(|source| source.starts_with(prefix)).map(|source| source.drop_prefix(prefix)).sort_with(Release.compare_text)
				found.concat(files.map(|path| { template: name, path, source: "${prefix}${path}" }))
			},
		)

	## Where a release stages a scaffold file beside its `Bundle.roc`.
	staged : { template : Str, path : Str, source : Str } -> Str
	staged = |file| "scaffold/${file.template}/${file.path}"

	## Whether a scaffold file is bytes, such as an image, rather than text.
	binary : Str -> Bool
	binary = |path| [".png", ".jpg", ".jpeg", ".pdf", ".icns", ".wav", ".mp3"].any(|ext| path.ends_with(ext))

	## The checked-in `cli/Bundle.roc`: the tool in a checkout, importing the
	## scaffold from the working tree.
	development_bundle : List(Str) -> Str
	development_bundle = |tracked|
		Release.bundle_module(
			{ version: "development", platform_url: "../platform/main.roc", roc_version: "development" },
			Release.scaffold(tracked).map(|file| { template: file.template, path: file.path, from: "../${file.source}" }),
		)

	## A release's `Bundle.roc`, importing the scaffold staged beside it
	## under `scaffold/<template>/`.
	release_bundle : { version : Str, platform_url : Str, roc_version : Str }, List(Str) -> Str
	release_bundle = |facts, tracked| Release.bundle_module(facts, Release.scaffold(tracked).map(|file| { template: file.template, path: file.path, from: Release.staged(file) }))

	## The tool's `Bundle.roc`, exactly as `roc fmt` writes it, with a file
	## list for each template. An image is imported as bytes, every other
	## file as text.
	bundle_module : { version : Str, platform_url : Str, roc_version : Str }, List({ template : Str, path : Str, from : Str }) -> Str
	bundle_module = |{ version, platform_url, roc_version }, files| {
		import_lines = files.map(|file| "import \"${file.from}\" as ${Release.alias(file.template, file.path)} : ${if (Release.binary(file.path)) "List(U8)" else "Str"}")
		lists = Release.templates.map(
			|{ name, about, .. }| {
				entries = files.keep_if(|file| file.template == name).map(|file| "\t\t{ path: \"${file.path}\", contents: ${Bundle.scaffold_contents(file.path, Release.alias(file.template, file.path), Release.binary(file.path))} },")
				Str.join_with([""].concat(about.map(|line| "\t## ${line}")).concat(["\t${name} : List(File)", "\t${name} = ["]).concat(entries).concat(["\t]"]), "\n")
			},
		)
		header =
			\\# Generated by scripts/src/Release.roc: for each release, bundled beside
			\\# copies of the files it imports, and as cli/Bundle.roc for a checkout, where
			\\# it imports them from the working tree. `check` fails when cli/Bundle.roc
			\\# differs from what the script generates for a checkout.
		body =
			\\## What this copy of the tool ships with: the release it belongs to, that
			\\## release's platform, the Roc it was tested with, and the templates `init` writes.
			\\Bundle := [].{
			\\
			\\	## A file `init` writes, by its path in the app: text, or bytes such
			\\	## as an image.
			\\	File : { path : Str, contents : [Text(Str), Bytes(List(U8))] }
			\\
			\\	## The roc-native-macos release this copy of the tool belongs to.
			\\	version : Str
			\\	version = "${version}"
			\\
			\\	## The release's platform bundle, which `init` names in the app's
			\\	## `src/main.roc`.
			\\	platform_url : Str
			\\	platform_url = "${platform_url}"
			\\
			\\	## The versioned filename prefix of the tool bundle.
			\\	tool_prefix : Str
			\\	tool_prefix = "${Release.tool_prefix(version)}"
			\\
			\\	## The Roc the release was built and tested with.
			\\	roc_version : Str
			\\	roc_version = "${roc_version}"
		Str.join_with([header, "import Scaffold"].concat(import_lines).concat(["", body]).concat(lists).concat(["}", ""]), "\n")
	}

	## SQL embedded in the tool so its bundle needs no checkout or sidecar files.
	query_module : Str, List({ filename : Str, sql : Str }) -> Str
	query_module = |capture_schema, files| {
		sorted = files.sort_with(|a, b| Release.compare_text(a.filename, b.filename))
		definitions = sorted.map(
			|{ filename, sql }| {
				name = filename.drop_suffix(".sql")
				lines = sql.split_on("\n").map(
					|line| {
						escaped = line.replace_each("\\", "\\\\").replace_each("$", "\\u(0024)")
						"\t\\\\${escaped}"
					},
				)
				"sql_${name} =\n${Str.join_with(lines, "\n")}\n"
			},
		)
		entries = sorted.map(
			|{ filename, .. }| {
				name = filename.drop_suffix(".sql")
				"\t\t{ name: ${Str.inspect(name)}, filename: ${Str.inspect(filename)}, sql: sql_${name} },"
			},
		)
		head =
			\\# Generated by scripts/src/Release.roc from observatory/queries/ and
			\\# host/observe/ObserveSchema.swift.
			\\
			\\Queries := [].{
			\\
			\\	## The only version of a capture these queries read.
			\\	capture_schema : Str
			\\	capture_schema = ${Str.inspect(capture_schema)}
			\\
			\\	Entry : { name : Str, filename : Str, sql : Str }
			\\	all : List(Entry)
			\\	all = [
		"${head}\n${Str.join_with(entries, "\n")}\n\t]\n}\n\n${Str.join_with(definitions, "\n")}"
	}

	## A Roc name for a file of a template: the template's name and the
	## file's path, with `_` for anything but a letter or a digit.
	alias : Str, Str -> Str
	alias = |template, path| "${template}_${Str.from_utf8_lossy(path.to_utf8().map(|c| if ((c >= 'a' and c <= 'z') or (c >= '0' and c <= '9')) c else if (c >= 'A' and c <= 'Z') c + 32 else '_'))}"

	## The files `roc bundle` packs for the tool, relative to its stage: the
	## app entry first, then its modules, the generated `Bundle.roc`, the
	## scaffold and the notices.
	tool_files : List(Str), List(Str) -> List(Str)
	tool_files = |modules, tracked|
		["main.roc"]
			.concat(modules.drop_if(|name| name == "main.roc" or name == "Bundle.roc" or name == "test.roc" or name == "development.roc").sort_with(Release.compare_text))
			.concat(["Bundle.roc"])
			.concat(Release.scaffold(tracked).map(Release.staged))
			.concat(["LICENSE", "THIRD_PARTY_LICENSES.md"])

	## The platform a package's or an app's header names.
	platform_of : Str -> Try(Str, [NoPlatform])
	platform_of = |source|
		match source.split_on("platform \"") {
			[_, rest, ..] => rest.split_on("\"").first().map_err(|_| NoPlatform)
			_ => Err(NoPlatform)
		}

	## The highest release version among the notes files in `docs/releases/`
	## (`0.0.1.adoc`): the notes a dry run renders.
	highest : List(Str) -> Try(Str, [NoNotes])
	highest = |files| {
		versions = files.keep_if(|name| name.ends_with(".adoc")).map(|name| name.drop_suffix(".adoc")).keep_if(Release.version_ok)
		match versions.sort_with(Release.compare_versions).last() {
			Ok(found) => Ok(found)
			Err(_) => Err(NoNotes)
		}
	}

	## Release versions in order: by major, minor and patch, and a final
	## release after its prereleases, which order by their suffixes.
	compare_versions : Str, Str -> [Before, Same, After]
	compare_versions = |a, b| {
		key = |version| {
			(core, suffix) = match version.split_on("-") {
				[only] => (only, "")
				[first, .. as rest] => (first, Str.join_with(rest, "-"))
				[] => ("", "")
			}
			numbers = core.split_on(".").map(|part| U64.from_str(part) ?? 0)
			(numbers, suffix)
		}
		(an, asuf) = key(a)
		(bn, bsuf) = key(b)
		match Release.compare_numbers(an, bn) {
			Same =>
				if asuf == bsuf {
					Same
				} else if asuf.is_empty() {
					After
				} else if bsuf.is_empty() {
					Before
				} else {
					Release.compare_text(asuf, bsuf)
				}
			other => other
		}
	}

	compare_numbers : List(U64), List(U64) -> [Before, Same, After]
	compare_numbers = |a, b|
		match (a, b) {
			([], []) => Same
			([], _) => Before
			(_, []) => After
			([x, .. as xs], [y, .. as ys]) => if (x < y) Before else if (x > y) After else Release.compare_numbers(xs, ys)
		}

	compare_text : Str, Str -> [Before, Same, After]
	compare_text = |a, b| Release.compare_numbers(a.to_utf8().map(U8.to_u64), b.to_utf8().map(U8.to_u64))

	## What `roc bump --expect` must check before `version` is released,
	## given the latest final release (empty when there is none). A first
	## release has nothing to compare with. A version past the latest's
	## breaking boundary (the major; before 1.0 the minor; before 0.1 the
	## patch, as Cargo reads `0.0.z`) permits every
	## API change, as roc-automation's release utility accepts without a diff.
	## Otherwise the API comparison decides.
	bump_plan : Str, Str -> Try([FirstRelease, NewBoundary, Compare], [NotAfter])
	bump_plan = |version, latest|
		if latest.is_empty() {
			Ok(FirstRelease)
		} else if Release.compare_versions(version, latest) != After {
			Err(NotAfter)
		} else if Release.compare_numbers(Release.boundary(version), Release.boundary(latest)) == After {
			Ok(NewBoundary)
		} else {
			Ok(Compare)
		}

	## The breaking-change boundary of a version: `[major]`, `[0, minor]`
	## before 1.0, or `[0, 0, patch]` before 0.1, where every release may
	## break.
	boundary : Str -> List(U64)
	boundary = |version| {
		numbers = Release.number_part(version).split_on(".").map(|part| U64.from_str(part) ?? 0)
		match numbers {
			[0, 0, patch, ..] => [0, 0, patch]
			[0, minor, ..] => [0, minor]
			[major, ..] => [major]
			[] => []
		}
	}

	## A version without its prerelease suffix: `0.2.0-rc1` is `0.2.0`, the
	## number `roc bump --expect` takes.
	number_part : Str -> Str
	number_part = |version| version.split_on("-").first() ?? version

	## The release notes, from `docs/releases/<version>.adoc`, as the
	## Markdown body of the GitHub release. The source opens with
	## `= roc-native-macos <version>` and writes the bundle's URL as
	## `{platform-url}`, which does not exist until the release builds the
	## bundle, and may write `{examples-url}` for the examples archive and
	## `{tool-url}` for the tool bundle. Its
	## headings and `[source,LANG]` blocks become Markdown; other lines are
	## kept as written, so links are written in Markdown.
	render_notes : { source : Str, version : Str, platform_url : Str, examples_url : Str, tool_url : Str } -> Try(Str, [WrongTitle(Str), NoPlatformUrl, Unresolved(Str), UnclosedBlock])
	render_notes = |{ source, version, platform_url, examples_url, tool_url }| {
		title = "= roc-native-macos ${version}"
		lines = source.split_on("\n")
		if lines.first() != Ok(title) {
			return Err(WrongTitle(title))
		}
		if !source.contains("{platform-url}") {
			return Err(NoPlatformUrl)
		}
		var $out = []
		var $in_block = Bool.False
		var $pending = Err(NoLanguage)
		for line in lines {
			resolved = line.replace_each("{platform-url}", platform_url).replace_each("{examples-url}", examples_url).replace_each("{tool-url}", tool_url)
			if $in_block {
				if line == "----" {
					$out = $out.append("```")
					$in_block = Bool.False
				} else {
					$out = $out.append(resolved)
				}
			} else if line.starts_with("[source") {
				$pending = Ok(line.drop_prefix("[source").drop_prefix(",").drop_suffix("]"))
			} else if line == "----" {
				$out = $out.append("```${$pending ?? ""}")
				$in_block = Bool.True
				$pending = Err(NoLanguage)
			} else if line.starts_with("=== ") {
				$out = $out.append("### ${resolved.drop_prefix("=== ")}")
			} else if line.starts_with("== ") {
				$out = $out.append("## ${resolved.drop_prefix("== ")}")
			} else if line.starts_with("= ") {
				$out = $out.append("# ${resolved.drop_prefix("= ")}")
			} else {
				$out = $out.append(resolved)
			}
		}
		if $in_block {
			return Err(UnclosedBlock)
		}
		rendered = Str.join_with($out, "\n")
		match rendered.split_on("-url}") {
			[_] => Ok(rendered)
			[before, ..] => Err(Unresolved("${before.split_on("{").last() ?? ""}-url"))
			[] => Ok(rendered)
		}
	}
}

expect Release.version_ok("0.0.1")
expect Release.version_ok("0.1.0-rc1")
expect Release.version_ok(Release.dry_run)
expect !Release.version_ok("v0.0.1")
expect !Release.version_ok("0.01.0")
expect !Release.version_ok("0.1")
expect !Release.version_ok("0.1.0-")
expect !Release.version_ok("0.1.0+build")
expect Release.prerelease("0.1.0-rc1") and !Release.prerelease("0.0.1")

expect Release.highest(["0.0.1.adoc", "0.1.0-rc1.adoc", "0.1.0.adoc", "README.md"]) == Ok("0.1.0")
expect Release.highest(["0.0.1.adoc", "0.0.10.adoc", "0.0.9.adoc"]) == Ok("0.0.10")
expect Release.highest(["0.2.0-rc1.adoc", "0.2.0-rc2.adoc"]) == Ok("0.2.0-rc2")
expect Release.highest([]) == Err(NoNotes)

## The archived header names the release; the test serves it from localhost.
expect Release.served_main("app [main] { pf: platform \"https://github.com/o/r/releases/download/0.0.1/Abc.tar.zst\" }\n\nimport pf.Ui\n", "Abc.tar.zst", "http://localhost:8000/Abc.tar.zst") == Ok("app [main] { pf: platform \"http://localhost:8000/Abc.tar.zst\" }\n\nimport pf.Ui\n")

## A header that names another bundle, or a checkout path, is refused.
expect Release.served_main("app [main] { pf: platform \"https://x/Other.tar.zst\" }", "Abc.tar.zst", "http://localhost:1/Abc.tar.zst") == Err(NoReleaseUrl)
expect Release.served_main("app [main] { pf: platform \"../../../platform/main.roc\" }", "Abc.tar.zst", "http://localhost:1/Abc.tar.zst") == Err(NoReleaseUrl)

expect Release.render_notes({ source: "= roc-native-macos 0.0.1\n\nThe first release.\n\n== Use it\n\n[source,roc]\n----\napp [main] { pf: platform \"{platform-url}\" }\n----\n\nThe [examples]({examples-url}).\n", version: "0.0.1", platform_url: "https://u/B.tar.zst", examples_url: "https://u/e.zip", tool_url: "https://u/macos-0_0_1-Abc.tar.zst" }) == Ok("# roc-native-macos 0.0.1\n\nThe first release.\n\n## Use it\n\n```roc\napp [main] { pf: platform \"https://u/B.tar.zst\" }\n```\n\nThe [examples](https://u/e.zip).\n")

expect Release.render_notes({ source: "= roc-native-macos 0.0.2\n{platform-url}\n", version: "0.0.1", platform_url: "u", examples_url: "e", tool_url: "l" }) == Err(WrongTitle("= roc-native-macos 0.0.1"))
expect Release.render_notes({ source: "= roc-native-macos 0.0.1\nno url\n", version: "0.0.1", platform_url: "u", examples_url: "e", tool_url: "l" }) == Err(NoPlatformUrl)
expect Release.render_notes({ source: "= roc-native-macos 0.0.1\n{platform-url} {manual-url}\n", version: "0.0.1", platform_url: "u", examples_url: "e", tool_url: "l" }) == Err(Unresolved("manual-url"))
expect Release.render_notes({ source: "= roc-native-macos 0.0.1\n{platform-url}\n----\nx\n", version: "0.0.1", platform_url: "u", examples_url: "e", tool_url: "l" }) == Err(UnclosedBlock)

## The tool's bundle is told apart from the platform's by its prefix.
expect Release.tool_bundle("0.1.0-rc.1", "Abc.tar.zst") == "macos-0_1_0-rc_1-Abc.tar.zst" and Release.is_tool_bundle("macos-Abc.tar.zst") and !Release.is_tool_bundle("Abc.tar.zst")

## Release 0.0.3 included a separate initializer and a tool package.
expect {
	platform_file = "FP1iN18iYRojQZEFqPqGFSqAJnx1ZW3d4VTGNQJBazMZ.tar.zst"
	initializer = "init-macos-4NAttTyjpJ2FbZY7ah4v14zQ7VbfNaa3wMbDqrU5ugWg.tar.zst"
	tool = "macos-j2PAhchpAJEgQspzgZnVAG79zgtYBAiTCiLB3tdNNtN.tar.zst"
	files = [platform_file, initializer, tool, "roc-native-macos-examples-0.0.3.zip"]
	Release.platform_bundle(files) == Ok(platform_file)
		and Release.find_tool_bundle(files) == Ok(tool)
		and Release.platform_bundle([initializer, tool]) == Err(NotOne(0))
}

expect {
	platform_file = "FP1iN18iYRojQZEFqPqGFSqAJnx1ZW3d4VTGNQJBazMZ.tar.zst"
	other = "j2PAhchpAJEgQspzgZnVAG79zgtYBAiTCiLB3tdNNtN.tar.zst"
	tool = Release.tool_bundle("0.1.0", other)
	Release.platform_bundle([tool, platform_file, "${platform_file}.cdx.json"]) == Ok(platform_file)
		and Release.platform_bundle([platform_file, other]) == Err(NotOne(2))
		and Release.find_tool_bundle([tool, platform_file]) == Ok(tool)
}

## An example's entry is its src/main.roc; a top-level main.roc, a logic
## package's or a roc-star suite is not one.
expect
	Release.examples(["examples/todos/src/main.roc", "examples/old/main.roc", "examples/media-player/logic/main.roc", "examples/media-player/src/main.roc", "examples/media-player/tests/star/correctness.roc", "tests/apps/assets/src/main.roc"])
		== [{ name: "media-player", entry: "src/main.roc" }, { name: "todos", entry: "src/main.roc" }]

expect
	Release.fixtures(["tests/apps/surface/src/main.roc", "examples/counter/src/main.roc", "tests/apps/audio/tests/star/correctness.roc", "tests/matrix/arith/src/main.roc", "tests/apps/assets/src/main.roc"])
		== [{ name: "assets", entry: "src/main.roc" }, { name: "surface", entry: "src/main.roc" }]

expect Release.fixtures_name("0.0.4") == "roc-native-macos-fixtures-0.0.4"
expect Release.is_fixtures_zip("roc-native-macos-fixtures-0.0.4.zip") and !Release.is_fixtures_zip("roc-native-macos-examples-0.0.4.zip")

expect
	Release.cross_bundle_required("media-player", Bool.False)
		and Release.cross_bundle_required("fixtures/assets", Bool.True)
		and Release.cross_bundle_required("counter", Bool.True)
		and !Release.cross_bundle_required("counter", Bool.False)
		and !Release.cross_bundle_required("fixtures/media-player", Bool.False)

expect {
	fixture = "app [main] { pf: platform \"../../../../platform/main.roc\" }\n"
	Release.archive_main(fixture, "../../../../platform/main.roc", "https://u/B.tar.zst") == Ok("app [main] { pf: platform \"https://u/B.tar.zst\" }\n")
		and Release.archive_main(fixture, "../../../platform/main.roc", "https://u/B.tar.zst") == Err(NoPlatformPath)
}

## The scaffold is every file of each template's example, the starter's
## first, each sorted by path.
expect
	Release.scaffold(["examples/counter/src/main.roc", "examples/media-player/src/main.roc", "examples/media-player/assets/icon.png", "examples/about/src/main.roc", "examples/counter/tests/specs/reset.scm", "examples/media-player/tests/specs/presets.scm"])
		== [
			{ template: "starter", path: "assets/icon.png", source: "examples/media-player/assets/icon.png" },
			{ template: "starter", path: "src/main.roc", source: "examples/media-player/src/main.roc" },
			{ template: "starter", path: "tests/specs/presets.scm", source: "examples/media-player/tests/specs/presets.scm" },
			{ template: "simple", path: "src/main.roc", source: "examples/counter/src/main.roc" },
			{ template: "simple", path: "tests/specs/reset.scm", source: "examples/counter/tests/specs/reset.scm" },
		]

## `init` writes the starter, `init --simple` the counter.
expect Release.template_dirs == ["examples/media-player", "examples/counter"]

## A template's spec leaves the app's name open.
expect
	[
		"(steps\n  (expect-accessibility (window \"counter\" _)))",
		"(expect-menu-bar (item \"Hide counter\"))",
		"(expect-accessibility (window _ (static-text :value \"Counter\")))",
		"; a window titled \"counter\"\n(steps)",
		"(expect-visible (text \"counters\"))",
	].map(|spec| Release.names_own_app("examples/counter", spec)) == [Ok(2), Ok(1), Err(NoLine), Err(NoLine), Err(NoLine)]

## A checkout's Bundle.roc imports the working tree; a release's, its
## copies. Each template has its own list, and an image is imported as
## bytes.
expect {
	dev = Release.development_bundle(["examples/media-player/tests/specs/a.scm", "examples/media-player/assets/icon.png", "examples/counter/src/main.roc"])
	rel = Release.release_bundle({ version: "0.0.1", platform_url: "https://u/B.tar.zst", roc_version: "r" }, ["examples/media-player/src/main.roc", "examples/counter/src/main.roc"])
	dev.contains("import \"../examples/media-player/tests/specs/a.scm\" as starter_tests_specs_a_scm : Str\n")
		and dev.contains("import \"../examples/media-player/assets/icon.png\" as starter_assets_icon_png : List(U8)\n")
		and dev.contains("import \"../examples/counter/src/main.roc\" as simple_src_main_roc : Str\n")
		and dev.contains("\tstarter = [\n\t\t{ path: \"assets/icon.png\", contents: Bytes(starter_assets_icon_png) },\n")
		and dev.contains("\tsimple = [\n\t\t{ path: \"src/main.roc\", contents: Text(Scaffold.source(simple_src_main_roc, \"#\")) },\n\t]\n}\n")
		and dev.contains("\tversion = \"development\"\n")
		and rel.contains("import \"scaffold/starter/src/main.roc\" as starter_src_main_roc : Str\n")
		and rel.contains("import \"scaffold/simple/src/main.roc\" as simple_src_main_roc : Str\n")
		and rel.contains("\tplatform_url = \"https://u/B.tar.zst\"\n")
		and rel.contains("\t\t{ path: \"src/main.roc\", contents: Text(Scaffold.source(starter_src_main_roc, \"#\")) },\n")
}

expect Release.tool_files(["MacOS.roc", "main.roc", "Bundle.roc", "App.roc", "test.roc", "development.roc"], ["examples/counter/src/main.roc", "examples/media-player/src/main.roc", "examples/media-player/assets/icon.png"]) == ["main.roc", "App.roc", "MacOS.roc", "Bundle.roc", "scaffold/starter/assets/icon.png", "scaffold/starter/src/main.roc", "scaffold/simple/src/main.roc", "LICENSE", "THIRD_PARTY_LICENSES.md"]

expect Release.platform_of("package\n\t[MacOS]\n\t{\n\t\tcli: platform \"https://b/c.tar.zst\",\n\t}\n") == Ok("https://b/c.tar.zst")

## A first release compares with nothing; a new breaking boundary needs no
## diff; within one, the API comparison decides; an older version is refused.
expect Release.bump_plan("0.1.0", "") == Ok(FirstRelease)
expect Release.bump_plan("0.2.0", "0.1.3") == Ok(NewBoundary)
expect Release.bump_plan("1.0.0-rc1", "0.9.0") == Ok(NewBoundary)
expect Release.bump_plan("0.1.4", "0.1.3") == Ok(Compare)
expect Release.bump_plan("0.0.2", "0.0.1") == Ok(NewBoundary)
expect Release.bump_plan("0.1.0", "0.0.9") == Ok(NewBoundary)
expect Release.bump_plan("1.3.0", "1.2.0") == Ok(Compare)
expect Release.bump_plan("0.1.3", "0.1.3") == Err(NotAfter)
expect Release.bump_plan("0.1.0", "0.2.0") == Err(NotAfter)
expect Release.number_part("0.2.0-rc1") == "0.2.0" and Release.number_part("0.2.0") == "0.2.0"

## The archive index uses a README's first sentence and keeps the Markdown table intact.
expect Release.example_row("counter", "Count by hand. Reset as needed.") == "| [counter](examples/counter/README.md) | Count by hand. | [The examples](https://lukewilliamboswell.github.io/roc-native-macos/examples.html#browse-examples) |"

## A scaffold uses its app name in the archive and its directory for the bundle ID.
expect {
	music = Release.example_metadata("media-player", "0.0.1")
	counter = Release.example_metadata("counter", "0.0.1")
	music.contains("\"name\": \"Music\"")
		and music.contains("\"id\": \"dev.roc.native.media-player\"")
		and counter.contains("\"name\": \"Counter\"")
}

suite_path = "examples/counter/src/main.roc"

suite_case : Release.SuiteCase
suite_case = { name: "increment", args: ["--spec", ".."], stdin: "roc-spec 1\n0\ttime\t0\n", stdout: "@done\n", stderr: "", exit_code: 0 }

suite_input : { release : Str, dependencies : List(Str), apps : List(Release.SuiteApp) }
suite_input = {
	release: "0.0.4",
	dependencies: ["https://github.com/o/r/releases/download/0.0.4/abc.tar.zst"],
	apps: [{ path: suite_path, cases: [suite_case] }],
}

expect {
	result : Try(Release.Suite, _)
	result = Json.parse(Release.suite(suite_input) ?? "")
	result == Ok({ schema_version: 1, release: suite_input.release, dependencies: suite_input.dependencies, apps: suite_input.apps })
}

expect Release.suite({ ..suite_input, apps: [] }) == Err(NoApplications)
expect Release.suite({ ..suite_input, apps: [{ path: suite_path, cases: [] }] }) == Err(EmptyCases(suite_path))
expect Release.suite({ ..suite_input, apps: [{ path: suite_path, cases: [suite_case, suite_case] }] }) == Err(DuplicateCaseName({ app_path: suite_path, name: "increment" }))
expect Release.suite({ ..suite_input, apps: List.repeat({ path: suite_path, cases: [suite_case] }, 101) }) == Err(TooManyApps(101))
expect Release.suite({ ..suite_input, apps: [{ path: suite_path, cases: List.repeat(suite_case, 101) }] }) == Err(TooManyCases({ app_path: suite_path, count: 101 }))

expect Release.suite({ ..suite_input, apps: [{ path: "examples/音/src/main.roc", cases: [suite_case] }] }) == Err(NonAsciiPath("examples/音/src/main.roc"))
expect Release.suite({ ..suite_input, apps: [{ path: "tests/apps/counter/src/main.roc", cases: [suite_case] }] }) == Err(InvalidAppPath("tests/apps/counter/src/main.roc"))
expect Release.suite({ ..suite_input, apps: suite_input.apps.concat(suite_input.apps) }) == Err(DuplicateAppPath(suite_path))
expect Release.suite({ ..suite_input, apps: [{ path: suite_path, cases: [{ ..suite_case, name: "" }] }] }) == Err(EmptyCaseName(suite_path))

expect Spec.parse("(test \"metal\" (steps (require-metal)))").map_ok(|parsed| Release.portable_case(suite_path, "metal.scm", parsed).map_ok(Spec.lower)) == Ok(Err(NonPortableSpec({ app_path: suite_path, spec: "metal.scm" })))
