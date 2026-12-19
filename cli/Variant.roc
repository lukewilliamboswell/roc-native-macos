## Build variants and their copy plan, before the tool writes any files.
Variant := [].{

	## The name of a directory under config/, excluding the output directory.
	VariantName :: { name : Str }.{
		from_str : Str -> Try(VariantName, [EmptyVariant, ReservedVariant, BadVariantChar(U8), TooLong])
		from_str = |name| {
			if name.is_empty() {
				return Err(EmptyVariant)
			}
			if name == "selected" {
				return Err(ReservedVariant)
			}
			bytes = name.to_utf8()
			if bytes.len() > 64 {
				return Err(TooLong)
			}
			for byte in bytes {
				if !((byte >= 'a' and byte <= 'z') or (byte >= '0' and byte <= '9') or byte == '-' or byte == '_') {
					return Err(BadVariantChar(byte))
				}
			}
			Ok(VariantName.{ name })
		}

		from_quote : Str -> Try(VariantName, [BadQuotedBytes(Str)])
		from_quote = |name| VariantName.from_str(name).map_err(|_| BadQuotedBytes(name))

		to_str : VariantName -> Str
		to_str = |value| value.name

		to_inspect : VariantName -> Str
		to_inspect = |value| "VariantName(${value.name})"

		is_eq : _
	}

	CommandKind : [BuildCmd, RunCmd, DevCmd, TestCmd, PackageCmd, CiPackageCmd]

	## The original flag value is kept until the available names can be listed.
	Option : [DefaultVariant, ConfigName(Str)]

	Requested : [DefaultVariant, Named(VariantName)]

	SelectionPlan : {
		variant : VariantName,
		files : List({ source : Str, destination : Str }),
		stamp : Str,
	}

	ChoiceError : [UnknownVariant({ name : Str, available : List(Str) }), DevelopmentVariant(Str)]

	PlanError : [UnknownVariant({ name : Str, available : List(Str) }), DevelopmentVariant(Str), UnsafeVariantFile(Str), MissingVariantFiles(List(Str))]

	## Decide which directory to inventory before planning its files.
	choose : CommandKind, Requested, List(Str) -> Try([NoConfig, Chosen(VariantName)], ChoiceError)
	choose = |command, requested, available| {
		name = match requested {
			DefaultVariant if available.is_empty() => return Ok(NoConfig)
			DefaultVariant if command == DevCmd and available.contains("dev") => "dev"
			DefaultVariant => "release"
			Named(variant) => variant.to_str()
		}
		if !available.contains(name) {
			return Err(UnknownVariant({ name, available }))
		}
		if (command == PackageCmd or command == CiPackageCmd) and (name == "dev" or name.starts_with("dev-")) {
			return Err(DevelopmentVariant(name))
		}
		Ok(Chosen(VariantName.from_str(name) ? |_| UnknownVariant({ name, available })))
	}

	## Paths are relative UTF-8 file names with slash separators. Directory
	## entries and symlinks are checked while collecting this inventory.
	plan : { command : CommandKind, requested : Requested, available : List(Str), files : List(Str) } -> Try([NoConfig, Selected(SelectionPlan)], PlanError)
	plan = |{ command, requested, available, files }| {
		variant = match Variant.choose(command, requested, available)? {
			NoConfig => return Ok(NoConfig)
			Chosen(name) => name
		}
		folder = "config/${variant.to_str()}"
		var $copied = Set.empty()
		var $pairs = []
		var $files = []
		for file in files {
			if !safe_file(file) {
				return Err(UnsafeVariantFile("${folder}/${file}"))
			}
			leaf = file.split_on("/").last() ?? ""
			match example_target(file, leaf) {
				Ok(target) => {
					$pairs = $pairs.append(target)
				}
				Err(NotAnExample) if leaf == ".DS_Store" or leaf.contains(".example.") => {}
				Err(NotAnExample) if !$copied.contains(file) => {
					$copied = $copied.insert(file)
					$files = $files.append({ source: "${folder}/${file}", destination: "config/selected/${file}" })
				}
				Err(NotAnExample) => {}
			}
		}
		var $seen = Set.empty()
		var $missing = []
		for file in $pairs {
			if !$copied.contains(file) and !$seen.contains(file) {
				$seen = $seen.insert(file)
				$missing = $missing.append("${folder}/${file}")
			}
		}
		if !$missing.is_empty() {
			return Err(MissingVariantFiles($missing))
		}
		Ok(Selected({ variant, files: $files, stamp: "${variant.to_str()}\t" }))
	}

	## A canonical target must be strictly inside the variant, on a path
	## component boundary. The effect supplies the OS-native ancestors.
	contained_by : a, List(a) -> Bool where [a.is_eq : a, a -> Bool]
	contained_by = |root, ancestors| ancestors.contains(root)
}

safe_file : Str -> Bool
safe_file = |file|
	(file.split_on("/").first() ?? "").with_ascii_lowercased() != ".macos-variant"
		and file.split_on("/").all(
			|part| {
				!part.is_empty()
					and !part.ends_with(".")
					and !part.ends_with(" ")
					and part.to_utf8().all(|byte| byte >= 32 and byte != '\\' and byte != ':' and byte != '<' and byte != '>' and byte != '|' and byte != '?' and byte != '*' and byte != '"')
			},
		)

example_target : Str, Str -> Try(Str, [NotAnExample])
example_target = |file, leaf|
	match leaf.split_on(".example.") {
		[stem, .. as rest] if !stem.is_empty() and !rest.is_empty() => {
			ext = Str.join_with(rest, ".example.")
			if ext.is_empty() {
				Err(NotAnExample)
			} else {
				Ok("${file.drop_suffix(leaf)}${stem}.${ext}")
			}
		}
		_ => Err(NotAnExample)
	}

expect {
	["", "../x", "selected", "a/b", "a\\b", "a\u(0000)b", "A", Str.join_with(List.repeat("a", 65), "")].all(
		|name| Variant.VariantName.from_str(name).is_err() and Variant.VariantName.from_quote(name) == Err(BadQuotedBytes(name)),
	)
}

expect {
	name = "dev-local_1"
	match Variant.VariantName.from_quote(name) {
		Ok(value) => value.to_str() == name and Str.inspect(value) == "VariantName(dev-local_1)" and Ok(value) == Variant.VariantName.from_str(name)
		Err(_) => Bool.False
	}
}

expect {
	input = { command: BuildCmd, requested: DefaultVariant, available: ["dev", "release"], files: ["nested/local.example.txt", "nested/local.txt", ".DS_Store", "nested/local.txt"] }
	match (Variant.plan(input), Variant.plan({ ..input, command: DevCmd })) {
		(Ok(Selected(release)), Ok(Selected(dev))) =>
			release.files == [{ source: "config/release/nested/local.txt", destination: "config/selected/nested/local.txt" }]
				and release.stamp == "release\t"
				and dev.variant.to_str() == "dev"
		_ => Bool.False
	}
}

expect {
	Variant.plan({ command: BuildCmd, requested: DefaultVariant, available: [], files: [] }) == Ok(NoConfig)
		and Variant.plan({ command: TestCmd, requested: DefaultVariant, available: ["release"], files: ["local.example.txt", "nested/other.example.json"] })
			== Err(MissingVariantFiles(["config/release/local.txt", "config/release/nested/other.json"]))
}

expect ["dev", "dev-personal"].all(
	|name| match Variant.VariantName.from_str(name) {
		Ok(variant) => [PackageCmd, CiPackageCmd].all(
			|command| Variant.plan({ command, requested: Named(variant), available: [name], files: [] }) == Err(DevelopmentVariant(name)),
		)
		Err(_) => Bool.False
	},
)

expect {
	input = { command: BuildCmd, requested: DefaultVariant, available: ["release"], files: ["../outside"] }
	Variant.plan(input) == Err(UnsafeVariantFile("config/release/../outside"))
		and Variant.contained_by("/app/config/release", ["/app/config/release/nested", "/app/config/release", "/app/config"])
		and !Variant.contained_by("/app/config/release", ["/app/config/release-other", "/app/config"])
}
