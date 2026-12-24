## Generate the Engine and Layout facades from the pinned engine and the
## platform modules that implement macOS services.
Facade := [].{

	## The package modules the platform re-exposes, in `exposes` order.
	modules : List(Str)
	modules = ["Engine", "Layout"]

	## A re-export source and its selection. Upstream members keep their
	## names. Local modules explicitly list their public members and any aliases.
	Source : { module_name : Str, import_as : Str, upstream : Bool, selection : [Except(List(Str)), Only(List((Str, Str)))] }

	sources : Str -> List(Source)
	sources = |name| {
		upstream = |excluded| { module_name: name, import_as: "Upstream", upstream: True, selection: Except(excluded) }
		if name == "Engine" {
			[
				# The platform program carries boot declarations and worker registrations.
				# The host tells of no element's scroll or visibility, and of a size only through `Ui.surface`.
				upstream(["Program", "ProgramBuilder", "ProgramProps", "program", "program_store", "program_startup", "program_startup_store", "mounts", "on_scroll", "on_size", "on_seen", "SeenProps"]),
				local("HostEffects", "HostEffects", ["Method", "Cache", "Credentials", "HttpProps", "UploadProps", "UploadMethod", "HttpFailure", "Response", "WorkFault", "http", "upload", "timer", "interval", "storage_get", "session_get", "storage_set", "storage_remove", "environment", "EnvironmentError", "media_changes", "object_url", "Digested", "sha256"]),
				{ module_name: "Boot", import_as: "HostBoot", upstream: False, selection: Only([("Facts", "Boot"), ("ProgramProps", "ProgramProps"), ("Zone", "Zone"), ("utc", "utc"), ("boot_storage", "boot_storage"), ("boot_session", "boot_session"), ("boot_env", "boot_env"), ("boot_media", "boot_media"), ("boot_url", "boot_url")]) },
				local("ProgramCore", "ProgramCore", ["Program", "program", "program_boot", "program_store", "program_startup", "program_startup_store", "mounts"]),
				local("FileInternal", "FileInternal", ["File", "Builder", "FileError", "ReadProps"]),
				local("GivenInternal", "GivenInternal", ["Received", "FilesHandler", "on_files"]),
				local("WorkerRuntime", "WorkerRuntime", ["Registration"]),
			]
		} else {
			[upstream(["Scroll", "Seen"])]
		}
	}

	## The engine package as the `engine:` entry of the platform root's
	## `packages` names it: a release's URL, or the path of a checkout's
	## `main.roc`, from `platform/`.
	package_url : Str -> Try(Str, [NoPackage])
	package_url = |root|
		match root.split_on("engine: \"") {
			[_, rest, ..] =>
				match rest.split_on("\"") {
					[url, ..] if (url.starts_with("https://") and url.ends_with(".tar.zst")) or (url.starts_with("../") and url.ends_with("/main.roc")) => Ok(url)
					_ => Err(NoPackage)
				}
			_ => Err(NoPackage)
		}

	## The commit of roc-signals that an engine named by a path is built from.
	## To try another engine, commit it there and name that commit here.
	engine_commit : Str
	engine_commit = "0f18e4309e9abefc425068230f72ab6d77a64b79"

	## Whether the checkout in `dir` is what `engine_commit` says: `head` is
	## its commit, and `changes` what `git status` lists below `engine/`.
	checkout : { dir : Str, head : Try(Str, _), changes : Str } -> Try({}, Str)
	checkout = |{ dir, head, changes }| {
		move = "`git -C ${dir} checkout --detach ${Facade.engine_commit}`"
		match head {
			Err(_) => Err("${dir} is no checkout of roc-signals, which holds the engine: run `git clone https://github.com/lukewilliamboswell/roc-signals ${dir}`, then ${move}")
			Ok(found) if found != Facade.engine_commit => Err("the engine in ${dir} is at ${found}, not at the commit this checkout is tested with: run ${move}")
			Ok(_) if !changes.is_empty() => Err("the engine in ${dir} has changes that no commit names: put them aside with `git -C ${dir} stash -u -- engine`")
			Ok(_) => Ok({})
		}
	}

	## Merge the sources in priority order, forwarding each declaration once.
	## A value's annotation supplies its comment and its definition is skipped.
	source_of : Str, List({ source : Source, text : Str }), Str -> Try(Str, [NoBlock(Str), NoMember({ module_name : Str, member : Str })])
	source_of = |name, sources_with_text, url| {
		var $imports = []
		var $members = []
		var $seen = []
		for { source, text } in sources_with_text {
			block = declarations(source.module_name, text)?
			match source.selection {
				Only(picks) =>
					for (member_name, _) in picks {
						if !block.any(|entry| name_of(entry.member) == member_name) {
							return Err(NoMember({ module_name: source.module_name, member: member_name }))
						}
					}
				Except(_) => {}
			}
			var $used = False
			for entry in block {
				original = name_of(entry.member)
				public_name = match source.selection {
					Except(excluded) => if (excluded.contains(original)) "" else original
					Only(picks) => match picks.find_first(|(key, _)| key == original) {
						Ok((_, found)) => found
						Err(_) => ""
					}
				}
				if !public_name.is_empty() and !$seen.contains(public_name) {
					$seen = $seen.append(public_name)
					$used = True
					qualifier = source.import_as
					line = match entry.member {
						Type(declared) => "\t${public_name}${declared.drop_prefix(original)} : ${qualifier}.${declared}"
						Value(_) => "\t${public_name} = ${qualifier}.${original}"
					}
					$members = $members.append(Str.join_with(entry.doc.append(line), "\n"))
				}
			}
			if $used {
				path = if (source.upstream) "engine.${source.module_name}" else source.module_name
				alias = if (source.import_as == source.module_name) "" else " as ${source.import_as}"
				$imports = $imports.append("import ${path}${alias}")
			}
		}
		header = $imports.concat([
			"",
			"## Generated by `blueprint run build -- engine` from the engine package",
			"## ${url} and any platform sources listed above.",
			"${name} := [].{",
			"",
		])
		Ok("${Str.join_with(header, "\n")}\n${Str.join_with($members, "\n\n")}\n}\n")
	}

	## What a line one tab into the block declares: a type with its
	## parameters (`Cell(st, a)`), or a value's name (`cell`, `work!`).
	member : Str -> Try([Type(Str), Value(Str)], [NotAMember])
	member = |line| {
		if !line.starts_with("\t") or line.starts_with("\t\t") or line.starts_with("\t ") {
			return Err(NotAMember)
		}
		text = line.drop_prefix("\t")
		by_colon = text.split_on(" :").first() ?? text
		by_equals = text.split_on(" =").first() ?? text
		declared = if (by_colon.count_utf8_bytes() < by_equals.count_utf8_bytes()) by_colon else by_equals
		if declared == text {
			Err(NotAMember)
		} else if Facade.type_head(declared) {
			Ok(Type(declared))
		} else if Facade.value_name(declared) {
			Ok(Value(declared))
		} else {
			Err(NotAMember)
		}
	}

	## `Name` or `Name(a, b)`: an uppercase name with closed parameters.
	type_head : Str -> Bool
	type_head = |text|
		match text.to_utf8() {
			[first, ..] if first >= 'A' and first <= 'Z' =>
				!text.contains("(") or (text.ends_with(")") and !text.contains("{") and !text.contains("["))
			_ => Bool.False
		}

	## A lowercase name, possibly ending in `!`.
	value_name : Str -> Bool
	value_name = |text|
		match text.to_utf8() {
			[first, ..] if first >= 'a' and first <= 'z' => text.to_utf8().all(|c| (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '_' or c == '!')
			_ => Bool.False
		}
}

local : Str, Str, List(Str) -> Facade.Source
local = |module_name, import_as, members| { module_name, import_as, upstream: False, selection: Only(members.map(|member| (member, member))) }

Member : [Type(Str), Value(Str)]

name_of : Member -> Str
name_of = |named| match named {
	Type(declared) => declared.split_on("(").first() ?? declared
	Value(name) => name
}

declarations : Str, Str -> Try(List({ member : Member, doc : List(Str) }), [NoBlock(Str)])
declarations = |name, source| {
	lines = source.split_on("\n")
	opening = "${name} := [].{"
	block = match lines.find_first_index(|line| line == opening) {
		Ok(index) => lines.drop_first(index + 1)
		Err(_) => return Err(NoBlock(name))
	}
	var $members = []
	var $doc = []
	for line in block {
		if line == "}" {
			break
		}
		if line.starts_with("\t##") {
			$doc = $doc.append(line)
		} else {
			match Facade.member(line) {
				Ok(member) => {
					$members = $members.append({ member, doc: $doc })
				}
				Err(_) => {}
			}
			$doc = []
		}
	}
	Ok($members)
}

expect Facade.package_url("\tpackages { engine: \"https://x.invalid/engine-A.tar.zst\" }\n") == Ok("https://x.invalid/engine-A.tar.zst")
expect Facade.package_url("\tpackages { engine: \"../../signals/engine/main.roc\" }\n") == Ok("../../signals/engine/main.roc")
expect Facade.package_url("\tpackages { cbor: \"https://x.invalid/c.tar.zst\" }\n") == Err(NoPackage)

expect Facade.checkout({ dir: "../signals", head: Ok(Facade.engine_commit), changes: "" }) == Ok({})
expect Facade.checkout({ dir: "../signals", head: Ok("87d78c64"), changes: "" }) == Err("the engine in ../signals is at 87d78c64, not at the commit this checkout is tested with: run `git -C ../signals checkout --detach ${Facade.engine_commit}`")
expect Facade.checkout({ dir: "../signals", head: Ok(Facade.engine_commit), changes: " M engine/Core.roc" }).is_err()
expect Facade.checkout({ dir: "../signals", head: Err(NoCheckout), changes: "" }).is_err()

expect Facade.member("\tCell(st, a) : EngineCell(st, a)") == Ok(Type("Cell(st, a)"))
expect Facade.member("\tCells(whole, st, h) :: { d : Core.Cells(whole, st, h) }.{") == Ok(Type("Cells(whole, st, h)"))
expect Facade.member("\twork! : Engine.Program(st) => List(U8)") == Ok(Value("work!"))
expect Facade.member("\tevery_row = { start: 0, count: U64.highest }") == Ok(Value("every_row"))
expect Facade.member("\t\tnested = 1") == Err(NotAMember)
expect Facade.member("\t# a comment") == Err(NotAMember)
expect Facade.member("") == Err(NotAMember)

facade_source : Str
facade_source =
	\\import Core
	\\
	\\Thing := [].{
	\\
	\\	## A cell.
	\\	Cell(st, a) : Core.Cell(st, a)
	\\
	\\	## Make one.
	\\	## Twice documented.
	\\	cell : a -> Cell(st, a)
	\\	cell = |init| Core.cell(init)
	\\
	\\	helper = 1
	\\}
	\\
	\\Other := [A].{
	\\	ignored = 2
	\\}
	\\

facade_expected : Str
facade_expected =
	\\import engine.Thing as Upstream
	\\
	\\## Generated by `blueprint run build -- engine` from the engine package
	\\## https://x.invalid/e.tar.zst and any platform sources listed above.
	\\Thing := [].{
	\\
	\\	## A cell.
	\\	Cell(st, a) : Upstream.Cell(st, a)
	\\
	\\	## Make one.
	\\	## Twice documented.
	\\	cell = Upstream.cell
	\\
	\\	helper = Upstream.helper
	\\}
	\\

thing_source : { source : Facade.Source, text : Str }
thing_source = { source: { module_name: "Thing", import_as: "Upstream", upstream: True, selection: Except([]) }, text: facade_source }

expect Facade.source_of("Thing", [thing_source], "https://x.invalid/e.tar.zst") == Ok(facade_expected)

expect Facade.source_of("Missing", [{ ..thing_source, source: { ..thing_source.source, module_name: "Missing" } }], "u") == Err(NoBlock("Missing"))

## The engine wins a collision; local aliases preserve type parameters and private names stay private.
expect {
	text =
		\\Local := [].{
		\\	Cell(st, a) : Other.Cell(st, a)
		\\	cell = 2
		\\	extra = 3
		\\	private = 4
		\\}
	upstream = { ..thing_source, source: { ..thing_source.source, selection: Except(["helper"]) } }
	service = { source: { module_name: "Local", import_as: "Host", upstream: False, selection: Only([("Cell", "HostCell"), ("cell", "cell"), ("extra", "extra")]) }, text }
	generated = Facade.source_of("Thing", [upstream, service], "u")?
	generated.contains("HostCell(st, a) : Host.Cell(st, a)")
		and generated.contains("cell = Upstream.cell")
		and generated.contains("extra = Host.extra")
		and !generated.contains("cell = Host.cell")
		and !generated.contains("helper")
		and !generated.contains("private")
}
