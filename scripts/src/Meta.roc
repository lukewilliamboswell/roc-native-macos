import HostName

## The app's metadata: what `Info.plist` says about it, from `macos.json`
## beside `main.roc` and from the command line's flags, which override it.
##
## `macos.json` is a JSON object of optional fields:
##
## ```json
## {
##   "name": "Counter",
##   "id": "com.example.counter",
##   "version": "1.2.0",
##   "build": "7",
##   "copyright": "© 2026 Jane Doe",
##   "category": "public.app-category.utilities",
##   "minimum_macos": "26.0",
##   "language": "en",
##   "url_schemes": ["counter-app"],
##   "sandbox": ["files"],
##   "insecure_http_hosts": ["printer.example.com"],
##   "local_network": "Finds the label printer on your network.",
##   "dock_icon": false
## }
## ```
##
## It is named for the tool that reads it, and does not
## clash with another tool's `app.json` in the same repository. The tool
## reads it with its own strict parser, so that each mistake is reported by
## its line and field.
Meta := [].{

	## The file, beside `main.roc`.
	file : Str
	file = "macos.json"

	## A URL scheme the app answers to, checked when `macos.json` is read.
	Scheme :: Str.{
		from_str : Str -> Try(Scheme, [SchemeMalformed(Str), SchemeReserved(Str)])
		from_str = |value| {
			bytes = value.to_utf8()
			if bytes.len() < 2 or bytes.len() > 32 or !lowercase(bytes.first() ?? 0) {
				return Err(SchemeMalformed(value))
			}
			if !bytes.all(|b| lowercase(b) or (b >= '0' and b <= '9') or b == '+' or b == '.' or b == '-') {
				return Err(SchemeMalformed(value))
			}
			if reserved_schemes.contains(value) {
				return Err(SchemeReserved(value))
			}
			Ok(Scheme.(value))
		}

		from_quote : Str -> Try(Scheme, [BadQuotedBytes(Str)])
		from_quote = |value| Scheme.from_str(value).map_err(|_| BadQuotedBytes(value))

		to_str : Scheme -> Str
		to_str = |Scheme.(value)| value

		to_inspect : Scheme -> Str
		to_inspect = |Scheme.(value)| "Scheme(${value})"

		is_eq : _
		to_hash : _
	}

	## A uniform type identifier, checked when `macos.json` is read.
	Uti :: Str.{
		from_str : Str -> Try(Uti, [UtiMalformed(Str)])
		from_str = |value|
			if value.count_utf8_bytes() <= 255 and valid_id(value) {
				Ok(Uti.(value))
			} else {
				Err(UtiMalformed(value))
			}

		from_quote : Str -> Try(Uti, [BadQuotedBytes(Str)])
		from_quote = |value| Uti.from_str(value).map_err(|_| BadQuotedBytes(value))

		to_str : Uti -> Str
		to_str = |Uti.(value)| value

		to_inspect : Uti -> Str
		to_inspect = |Uti.(value)| "Uti(${value})"

		is_eq : _
		to_hash : _
	}

	## The ending of a file's name, without its dot, as `Files.FileExtension` has it.
	Extension :: Str.{
		from_str : Str -> Try(Extension, [ExtensionMalformed(Str)])
		from_str = |value| {
			bytes = value.to_utf8()
			if bytes.is_empty() or bytes.len() > 31 or !bytes.all(|b| lowercase(b) or (b >= '0' and b <= '9') or b == '-' or b == '_') {
				Err(ExtensionMalformed(value))
			} else {
				Ok(Extension.(value))
			}
		}

		to_str : Extension -> Str
		to_str = |Extension.(value)| value

		is_eq : _
	}

	## A kind of file the app opens, by its types, by endings, or by both.
	DocumentType := { name : Str, types : List(Uti), extensions : List(Extension), role : [Viewer, Editor], rank : [Owner, Default, Alternate] }.{
		is_eq : _
	}

	## A grant that the App Sandbox allows only with an entitlement.
	SandboxGrant := [Http, Tcp, Files, Print].{
		from_str : Str -> Try(SandboxGrant, [SandboxNeedsNothing, SandboxRefuses, SandboxUnknown])
		from_str = |name| match name {
			"http" => Ok(Http)
			"tcp" => Ok(Tcp)
			"files" => Ok(Files)
			"print" => Ok(Print)
			"workers" | "sqlite" | "audio" | "clipboard" | "notifications" | "open_urls" | "open_files" => Err(SandboxNeedsNothing)
			"cmd" => Err(SandboxRefuses)
			_ => Err(SandboxUnknown)
		}

		to_str : SandboxGrant -> Str
		to_str = |grant| match grant {
			Http => "http"
			Tcp => "tcp"
			Files => "files"
			Print => "print"
		}

		is_eq : _
	}

	## Whether the app is signed into the App Sandbox, and the grants that need an
	## entitlement there.
	Sandbox : [NoSandbox, Sandboxed(List(SandboxGrant))]

	## Each field as it was given; empty means not given.
	Fields : {
		name : Str,
		id : Str,
		version : Str,
		build : Str,
		copyright : Str,
		category : Str,
		minimum_macos : Str,
		language : Str,
		url_schemes : List(Scheme),
		document_types : List(DocumentType),
		sandbox : Sandbox,
		insecure_http_hosts : List(Str),
		local_network : Str,
		dock_icon : Bool,
	}

	## The text field names, in the order the file and help list them. Each is
	## also a flag, `--minimum-macos` for `minimum_macos`.
	names : List(Str)
	names = ["name", "id", "version", "build", "copyright", "category", "minimum_macos", "language", "local_network"]

	## No field given.
	none : Fields
	none = { name: "", id: "", version: "", build: "", copyright: "", category: "", minimum_macos: "", language: "", url_schemes: [], document_types: [], sandbox: NoSandbox, insecure_http_hosts: [], local_network: "", dock_icon: Bool.True }

	## The app's metadata, every field decided. `release` is the version as
	## given, with any pre-release suffix (`1.0.0-beta.1`), which names the
	## zip and the GitHub release; `version` is its numbers alone (`1.0.0`),
	## as `CFBundleShortVersionString` must be.
	Resolved : {
		name : Str,
		id : Str,
		version : Str,
		release : Str,
		build : Str,
		copyright : Str,
		category : Str,
		minimum_macos : Str,
		language : Str,
		url_schemes : List(Scheme),
		document_types : List(DocumentType),
		sandbox : Sandbox,
		insecure_http_hosts : List(Str),
		local_network : Str,
		dock_icon : Bool,
	}

	## The version an app has when nothing names one.
	default_version : Str
	default_version = "0.1"

	## The oldest macOS the platform runs on: the deployment target its Swift
	## host is compiled for (Roc's linker writes `minos` 11.0, but the host
	## needs the Swift runtime of macOS 15).
	oldest_macos : Str
	oldest_macos = "15.0"

	## Set the field `name` to `text`.
	set : Fields, Str, Str -> Try(Fields, [UnknownField(Str)])
	set = |fields, name, text|
		match name {
			"name" => Ok({ ..fields, name: text })
			"id" => Ok({ ..fields, id: text })
			"version" => Ok({ ..fields, version: text })
			"build" => Ok({ ..fields, build: text })
			"copyright" => Ok({ ..fields, copyright: text })
			"category" => Ok({ ..fields, category: text })
			"minimum_macos" => Ok({ ..fields, minimum_macos: text })
			"language" => Ok({ ..fields, language: text })
			"local_network" => Ok({ ..fields, local_network: text })
			_ => Err(UnknownField(name))
		}

	## The field a flag sets: `--minimum-macos` sets `minimum_macos`.
	flag_field : Str -> Try(Str, [NotAField])
	flag_field = |flag| {
		name = flag.drop_prefix("--").replace_each("-", "_")
		if (flag.starts_with("--") and Meta.names.contains(name)) Ok(name) else Err(NotAField)
	}

	## The fields of `macos.json`'s text.
	from_json : Str -> Try(Fields, ParseError)
	from_json = |text| parse_object(text.to_utf8())

	## Parse and validate the written fields, before any flags can override them.
	validate_file : Str -> Try(Fields, _)
	validate_file = |source| {
		fields = Meta.from_json(source)?
		Meta.check(fields, File)?
		Ok(fields)
	}

	## Check every field that was given, saying where it came from.
	check : Fields, [File, Flag] -> Try({}, [BadField({ field : Str, value : Str, from : [File, Flag] })])
	check = |fields, from| {
		given = [
			("name", fields.name),
			("id", fields.id),
			("version", fields.version),
			("build", fields.build),
			("copyright", fields.copyright),
			("category", fields.category),
			("minimum_macos", fields.minimum_macos),
			("language", fields.language),
			("local_network", fields.local_network),
		]
		for (field, value) in given {
			if !value.is_empty() and !Meta.valid(field, value) {
				return Err(BadField({ field, value, from }))
			}
		}
		if fields.url_schemes.len() > 16 or duplicate_scheme(fields.url_schemes).is_ok() {
			return Err(BadField({ field: "url_schemes", value: "", from }))
		}
		if fields.document_types.len() > 16 {
			return Err(BadField({ field: "document_types", value: "", from }))
		}
		for doc in fields.document_types {
			if !valid_document_name(doc.name) or (doc.types.is_empty() and doc.extensions.is_empty()) or doc.types.len() > 16 or doc.extensions.len() > 16 {
				return Err(BadField({ field: "document_types", value: doc.name, from }))
			}
		}
		Ok({})
	}

	## Whether `value` is a good value for `field`. Free-text fields are
	## written as XML 1.0 character data.
	valid : Str, Str -> Bool
	valid = |field, value|
		match field {
			"id" => valid_id(value)
			"version" => Meta.release_parts(value).is_ok()
			"build" => Meta.version_parts(value).is_ok()
			"minimum_macos" =>
				match Meta.version_parts(value) {
					Ok([major, ..]) => major >= 15
					_ => Bool.False
				}
			"category" => valid_category(value)
			"language" => valid_language(value)
			_ =>
				!value.to_utf8().any(|b| b < 0x20 or b == 0x7F)
					and !value.contains("\u(fffe)")
					and !value.contains("\u(ffff)")
		}

	## The numbers of a version: one to three dot-separated whole numbers,
	## as `CFBundleShortVersionString` and `CFBundleVersion` take them.
	version_parts : Str -> Try(List(U64), [NotAVersion])
	version_parts = |text| {
		parts = text.split_on(".")
		if parts.len() > 3 {
			return Err(NotAVersion)
		}
		var $numbers = []
		for part in parts {
			bytes = part.to_utf8()
			if bytes.is_empty() or bytes.len() > 9 or !bytes.all(|b| b >= '0' and b <= '9') {
				return Err(NotAVersion)
			}
			$numbers = $numbers.append(bytes.fold(0, |n, b| n * 10 + (b - '0').to_u64()))
		}
		Ok($numbers)
	}

	## A release version's numbers and its pre-release suffix, if any:
	## `1.0.0-beta.1` is `1.0.0` and `beta.1`. The suffix is letters,
	## digits, dots and hyphens, as SemVer's pre-release is.
	release_parts : Str -> Try({ numbers : Str, suffix : Str }, [NotAVersion])
	release_parts = |text| {
		{ numbers, suffix } = match text.split_on("-") {
			[only] => { numbers: only, suffix: "" }
			[first, .. as rest] => { numbers: first, suffix: Str.join_with(rest, "-") }
			[] => return Err(NotAVersion)
		}
		suffix_ok = suffix.to_utf8().all(|b| (b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z') or (b >= '0' and b <= '9') or b == '.' or b == '-')
		if text.ends_with("-") or !suffix_ok or Meta.version_parts(numbers).is_err() {
			Err(NotAVersion)
		} else {
			Ok({ numbers, suffix })
		}
	}

	## The `.app`'s file name, without `.app`, for the app's name: what
	## Finder, the Dock and Launchpad show. A `/` or `:`, which a file name
	## cannot hold on macOS, becomes `-`.
	bundle_name : Str -> Str
	bundle_name = |name| name.replace_each("/", "-").replace_each(":", "-")

	## The zip `package` writes, for the app's name and release: spaces
	## become `-`, so that the name survives as a download's URL.
	zip_name : Str, Str -> Str
	zip_name = |name, release| "${Meta.bundle_name(name).replace_each(" ", "-")}-${release}.zip"

	## The flags' fields over the file's: a flag that was given wins.
	over : Fields, Fields -> Fields
	over = |flags, written| {
		pick = |flag, from_file| if (flag.is_empty()) from_file else flag
		{
			name: pick(flags.name, written.name),
			id: pick(flags.id, written.id),
			version: pick(flags.version, written.version),
			build: pick(flags.build, written.build),
			copyright: pick(flags.copyright, written.copyright),
			category: pick(flags.category, written.category),
			minimum_macos: pick(flags.minimum_macos, written.minimum_macos),
			language: pick(flags.language, written.language),
			url_schemes: written.url_schemes,
			document_types: written.document_types,
			sandbox: written.sandbox,
			insecure_http_hosts: written.insecure_http_hosts,
			local_network: pick(flags.local_network, written.local_network),
			dock_icon: written.dock_icon,
		}
	}

	## Every field decided, for the app whose directory is named `dir_name`:
	## the name is `dir_name`, the bundle identifier `com.example.<dir_name>`, the
	## version 0.1, the build number the version's numbers, the oldest
	## macOS 15.0 and the language English.
	resolve : Fields, Str -> Resolved
	resolve = |fields, dir_name| {
		given_or = |given, default| if (given.is_empty()) default else given
		release = given_or(fields.version, Meta.default_version)
		version = match Meta.release_parts(release) {
			Ok({ numbers, .. }) => numbers
			Err(_) => release
		}
		{
			name: given_or(fields.name, dir_name),
			id: given_or(fields.id, "com.example.${dir_name}"),
			version,
			release,
			build: given_or(fields.build, version),
			copyright: fields.copyright,
			category: fields.category,
			minimum_macos: given_or(fields.minimum_macos, Meta.oldest_macos),
			language: given_or(fields.language, "en"),
			url_schemes: fields.url_schemes,
			document_types: fields.document_types,
			sandbox: fields.sandbox,
			insecure_http_hosts: fields.insecure_http_hosts,
			local_network: fields.local_network,
			dock_icon: fields.dock_icon,
		}
	}

	## What the host reads as an app starts, as JSON with the keys of
	## `Info.plist`: for a program outside a bundle, which has no `Info.plist`. The
	## usage text is left out, because only its presence counts.
	launch_info : Fields -> Str
	launch_info = |fields| {
		quoted = |text| "\"${text}\""
		sandbox = match fields.sandbox {
			NoSandbox => []
			Sandboxed(listed) => ["\"RocSandbox\":[${Str.join_with(listed.map(|grant| quoted(SandboxGrant.to_str(grant))), ",")}]"]
		}
		exceptions = fields.insecure_http_hosts.map(|host| "${quoted(host)}:{\"NSExceptionAllowsInsecureHTTPLoads\":true}")
		transport = if (exceptions.is_empty()) [] else ["\"NSAppTransportSecurity\":{\"NSExceptionDomains\":{${Str.join_with(exceptions, ",")}}}"]
		usage = if (fields.local_network.is_empty()) [] else ["\"NSLocalNetworkUsageDescription\":\"\""]
		agent = if (fields.dock_icon) [] else ["\"LSUIElement\":true"]
		"{${Str.join_with(sandbox.concat(transport).concat(usage).concat(agent), ",")}}"
	}

	## The `macos.json` that `init` writes for the app in directory `dir_name`.
	starter : Str -> Str
	starter = |dir_name|
		\\{
		\\  "name": "${dir_name}",
		\\  "id": "com.example.${dir_name}",
		\\  "version": "0.1.0",
		\\  "category": "public.app-category.utilities"
		\\}
		\\
}

## Whether `id` is a bundle identifier: two or more dot-separated parts,
## each of letters, digits and hyphens.
valid_id : Str -> Bool
valid_id = |id| {
	parts = id.split_on(".")
	parts.len() >= 2
		and parts.all(
			|part| {
				bytes = part.to_utf8()
				!bytes.is_empty() and bytes.all(|b| (b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z') or (b >= '0' and b <= '9') or b == '-')
			},
		)
}

## A language as macOS names it: two or three letters, and then parts of 2 to 8 letters
## and digits, as in `zh-Hant` and `pt-BR`.
valid_language : Str -> Bool
valid_language = |value| match value.split_on("-") {
	[code, .. as parts] => {
		is_letter = |b| (b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z')
		letters = code.to_utf8()
		letters.len() >= 2 and letters.len() <= 3 and letters.all(is_letter) and parts.len() <= 3
			and parts.all(
				|part| {
					bytes = part.to_utf8()
					bytes.len() >= 2 and bytes.len() <= 8 and bytes.all(|b| is_letter(b) or (b >= '0' and b <= '9'))
				},
			)
	}
	[] => Bool.False
}

expect ["en", "zh-Hant", "pt-BR", "es-419", "gsw", "e", "english", "en_GB", "en-", "", "12"].map(|language| Meta.valid("language", language)) == [Bool.True, Bool.True, Bool.True, Bool.True, Bool.True, Bool.False, Bool.False, Bool.False, Bool.False, Bool.False, Bool.False]

## Whether `category` is an `LSApplicationCategoryType`:
## `public.app-category.` and a lower-case name, such as `utilities`.
valid_category : Str -> Bool
valid_category = |category| {
	prefix = "public.app-category."
	rest = category.drop_prefix(prefix).to_utf8()
	category.starts_with(prefix) and !rest.is_empty() and rest.all(|b| (b >= 'a' and b <= 'z') or b == '-')
}

lowercase : U8 -> Bool
lowercase = |b| b >= 'a' and b <= 'z'

reserved_schemes : List(Str)
reserved_schemes = [
	"http",
	"https",
	"file",
	"ftp",
	"ftps",
	"ws",
	"wss",
	"data",
	"javascript",
	"vbscript",
	"mailto",
	"tel",
	"sms",
	"about",
	"blob",
	"chrome",
	"devtools",
	"edge",
	"ms-settings",
	"smb",
	"afp",
	"nfs",
	"ssh",
	"sftp",
	"itms",
	"itms-apps",
	"macappstore",
	"applewebdata",
	"x-apple-helpbasic",
	"help",
	"dict",
	"feed",
	"irc",
	"news",
	"nntp",
	"urn",
]

valid_document_name : Str -> Bool
valid_document_name = |name| {
	trimmed = name.trim()
	!trimmed.is_empty() and trimmed.count_utf8_bytes() <= 128 and Meta.valid("name", name)
}

## The first duplicate's index, so its line can be named.
duplicate_scheme : List(Meta.Scheme) -> Try({ index : U64, scheme : Meta.Scheme }, [Distinct])
duplicate_scheme = |declared| {
	var $seen = Dict.empty()
	var $index = 0
	for candidate in declared {
		if $seen.get(candidate).is_ok() {
			return Ok({ index: $index, scheme: candidate })
		}
		$seen = $seen.insert(candidate, {})
		$index = $index + 1
	}
	Err(Distinct)
}

ParseError : [
	MetaMalformed({ line : U64, expected : Str }),
	MetaNotText({ field : Str, line : U64 }),
	MetaUnknownField({ field : Str, line : U64 }),
	MetaDuplicate({ field : Str, line : U64 }),
	MetaWrongShape({ field : Str, line : U64, expected : Str }),
	MetaInvalid({ field : Str, line : U64, expected : Str }),
	MetaSchemeMalformed({ line : U64, value : Str }),
	MetaSchemeReserved({ line : U64, value : Str }),
	MetaUtiMalformed({ line : U64, value : Str }),
	MetaSandboxGrant({ line : U64, value : Str, why : [SandboxNeedsNothing, SandboxRefuses, SandboxUnknown] }),
]

Parsed(a) : { value : a, next : U64 }

parse_object : List(U8) -> Try(Meta.Fields, ParseError)
parse_object = |bytes| {
	start = skip_space(bytes, 0)
	if bytes.get(start) != Ok('{') {
		return Err(MetaMalformed({ line: line_at(bytes, start), expected: "an object, starting with {" }))
	}
	var $at = skip_space(bytes, start + 1)
	var $fields = Meta.none
	var $seen = []
	if bytes.get($at) != Ok('}') {
		while Bool.True {
			{ field, value_at } = member(bytes, $at)?
			if $seen.contains(field) {
				return Err(MetaDuplicate({ field, line: line_at(bytes, $at) }))
			}
			$seen = $seen.append(field)
			after_value = match field {
				"url_schemes" => {
					{ value, next } = schemes(bytes, value_at)?
					$fields = { ..$fields, url_schemes: value }
					next
				}
				"document_types" => {
					{ value, next } = array(bytes, value_at, { field: "document_types", most: 16 }, document)?
					$fields = { ..$fields, document_types: value.map(|entry| entry.value) }
					next
				}
				"sandbox" => {
					{ value, next } = sandbox_grants(bytes, value_at)?
					$fields = { ..$fields, sandbox: Sandboxed(value) }
					next
				}
				"insecure_http_hosts" => {
					{ value, next } = http_hosts(bytes, value_at)?
					$fields = { ..$fields, insecure_http_hosts: value }
					next
				}
				"dock_icon" => {
					{ value, next } = truth(bytes, value_at, field)?
					$fields = { ..$fields, dock_icon: value }
					next
				}
				_ => {
					if !Meta.names.contains(field) {
						return Err(MetaUnknownField({ field, line: line_at(bytes, $at) }))
					}
					{ value, next } = text_value(bytes, value_at, field)?
					$fields = match Meta.set($fields, field, value) {
						Ok(updated) => updated
						Err(_) => return Err(MetaUnknownField({ field, line: line_at(bytes, $at) }))
					}
					next
				}
			}
			next = skip_space(bytes, after_value)
			match bytes.get(next) {
				Ok(',') => {
					$at = skip_space(bytes, next + 1)
				}
				Ok('}') => {
					$at = next
					break
				}
				_ => return Err(MetaMalformed({ line: line_at(bytes, next), expected: "a comma or the closing }" }))
			}
		}
	}
	end = skip_space(bytes, $at + 1)
	if end < bytes.len() {
		Err(MetaMalformed({ line: line_at(bytes, end), expected: "nothing after the closing }" }))
	} else {
		Ok($fields)
	}
}

## Read a member's key and locate its value.
member : List(U8), U64 -> Try({ field : Str, value_at : U64 }, ParseError)
member = |bytes, at| {
	if bytes.get(at) != Ok('"') {
		return Err(MetaMalformed({ line: line_at(bytes, at), expected: "a field's name in double quotes" }))
	}
	{ value: field, next } = string(bytes, at + 1)?
	colon = skip_space(bytes, next)
	if bytes.get(colon) != Ok(':') {
		return Err(MetaMalformed({ line: line_at(bytes, colon), expected: "a colon after ${Str.inspect(field)}" }))
	}
	Ok({ field, value_at: skip_space(bytes, colon + 1) })
}

text_value : List(U8), U64, Str -> Try(Parsed(Str), ParseError)
text_value = |bytes, at, field|
	match bytes.get(at) {
		Ok('"') => string(bytes, at + 1)
		Err(_) | Ok(',') | Ok('}') | Ok(']') => Err(MetaMalformed({ line: line_at(bytes, at), expected: "a value for ${Str.inspect(field)}" }))
		Ok(_) => Err(MetaNotText({ field, line: line_at(bytes, at) }))
	}

truth : List(U8), U64, Str -> Try(Parsed(Bool), ParseError)
truth = |bytes, at, field| {
	word = bytes.drop_first(at).take_first(5)
	if word == "false".to_utf8() {
		Ok({ value: Bool.False, next: at + 5 })
	} else if word.take_first(4) == "true".to_utf8() {
		Ok({ value: Bool.True, next: at + 4 })
	} else {
		Err(MetaWrongShape({ field, line: line_at(bytes, at), expected: "true or false" }))
	}
}

## Read a bounded array of values and keep each value's starting byte.
array : List(U8), U64, { field : Str, most : U64 }, (List(U8), U64 -> Try(Parsed(a), ParseError)) -> Try(Parsed(List({ at : U64, value : a })), ParseError)
array = |bytes, start, { field, most }, item| {
	if bytes.get(start) != Ok('[') {
		return Err(MetaWrongShape({ field, line: line_at(bytes, start), expected: "an array" }))
	}
	var $at = skip_space(bytes, start + 1)
	var $items = []
	if bytes.get($at) == Ok(']') {
		return Ok({ value: [], next: $at + 1 })
	}
	while Bool.True {
		match bytes.get($at) {
			Err(_) | Ok(',') | Ok(']') => return Err(MetaMalformed({ line: line_at(bytes, $at), expected: "an array item" }))
			Ok(_) => {}
		}
		if $items.len() == most {
			return Err(MetaInvalid({ field, line: line_at(bytes, $at), expected: "at most ${most.to_str()} entries" }))
		}
		{ value, next: after_item } = item(bytes, $at)?
		$items = $items.append({ at: $at, value })
		next = skip_space(bytes, after_item)
		match bytes.get(next) {
			Ok(',') => {
				$at = skip_space(bytes, next + 1)
			}
			Ok(']') => return Ok({ value: $items, next: next + 1 })
			_ => return Err(MetaMalformed({ line: line_at(bytes, next), expected: "a comma or the closing ]" }))
		}
	}
}

schemes : List(U8), U64 -> Try(Parsed(List(Meta.Scheme)), ParseError)
schemes = |bytes, at| {
	{ value: entries, next } = array(bytes, at, { field: "url_schemes", most: 16 }, scheme)?
	values = entries.map(|entry| entry.value)
	match duplicate_scheme(values) {
		Ok({ index, scheme: repeated }) => {
			here = entries.get(index).map_ok(|entry| entry.at) ?? at
			Err(MetaDuplicate({ field: "URL scheme ${Meta.Scheme.to_str(repeated)}", line: line_at(bytes, here) }))
		}
		Err(Distinct) => Ok({ value: values, next })
	}
}

## The grants in the order of the entitlements, however they are written.
sandbox_grants : List(U8), U64 -> Try(Parsed(List(Meta.SandboxGrant)), ParseError)
sandbox_grants = |bytes, at| {
	{ value: entries, next } = array(bytes, at, { field: "sandbox", most: 16 }, sandbox_grant)?
	var $seen = []
	for { at: here, value } in entries {
		if $seen.contains(value) {
			return Err(MetaDuplicate({ field: "sandbox grant ${Meta.SandboxGrant.to_str(value)}", line: line_at(bytes, here) }))
		}
		$seen = $seen.append(value)
	}
	all : List(Meta.SandboxGrant)
	all = [Http, Tcp, Files, Print]
	Ok({ value: all.keep_if(|grant| $seen.contains(grant)), next })
}

sandbox_grant : List(U8), U64 -> Try(Parsed(Meta.SandboxGrant), ParseError)
sandbox_grant = |bytes, at| {
	{ value, next } = text_value(bytes, at, "sandbox")?
	grant = Meta.SandboxGrant.from_str(value) ? |why| MetaSandboxGrant({ line: line_at(bytes, at), value, why })
	Ok({ value: grant, next })
}

## Hosts in the form that a grant has, as many as `Grants.http` takes origins.
http_hosts : List(U8), U64 -> Try(Parsed(List(Str)), ParseError)
http_hosts = |bytes, at| {
	{ value: entries, next } = array(bytes, at, { field: "insecure_http_hosts", most: 64 }, http_host)?
	var $seen = []
	for { at: here, value } in entries {
		if $seen.contains(value) {
			return Err(MetaDuplicate({ field: "insecure HTTP host ${value}", line: line_at(bytes, here) }))
		}
		$seen = $seen.append(value)
	}
	Ok({ value: $seen, next })
}

http_host : List(U8), U64 -> Try(Parsed(Str), ParseError)
http_host = |bytes, at| {
	field = "insecure_http_hosts"
	{ value, next } = text_value(bytes, at, field)?
	host = HostName.name(value) ? |_| MetaInvalid({ field, line: line_at(bytes, at), expected: "host names or IPv4 addresses, without a scheme, a port or a path, such as \"printer.example.com\"" })
	Ok({ value: host, next })
}

scheme : List(U8), U64 -> Try(Parsed(Meta.Scheme), ParseError)
scheme = |bytes, at| {
	{ value, next } = text_value(bytes, at, "url_schemes")?
	checked = match Meta.Scheme.from_str(value) {
		Ok(found) => found
		Err(SchemeMalformed(_)) => return Err(MetaSchemeMalformed({ line: line_at(bytes, at), value }))
		Err(SchemeReserved(_)) => return Err(MetaSchemeReserved({ line: line_at(bytes, at), value }))
	}
	Ok({ value: checked, next })
}

document : List(U8), U64 -> Try(Parsed(Meta.DocumentType), ParseError)
document = |bytes, start| {
	if bytes.get(start) != Ok('{') {
		return Err(MetaWrongShape({ field: "document_types", line: line_at(bytes, start), expected: "objects" }))
	}
	var $at = skip_space(bytes, start + 1)
	var $name = ""
	var $types = []
	var $extensions = []
	var $role = Viewer
	var $rank = Alternate
	var $seen = []
	if bytes.get($at) != Ok('}') {
		while Bool.True {
			{ field, value_at } = member(bytes, $at)?
			path = "document_types.${field}"
			if $seen.contains(field) {
				return Err(MetaDuplicate({ field: path, line: line_at(bytes, $at) }))
			}
			$seen = $seen.append(field)
			after_value = match field {
				"name" => {
					{ value, next } = text_value(bytes, value_at, path)?
					if !valid_document_name(value) {
						return Err(MetaInvalid({ field: path, line: line_at(bytes, value_at), expected: "1 to 128 UTF-8 bytes after trimming, without control characters, U+FFFE, or U+FFFF" }))
					}
					$name = value.trim()
					next
				}
				"types" => {
					{ value, next } = array(bytes, value_at, { field: path, most: 16 }, uti)?
					if value.is_empty() {
						return Err(MetaInvalid({ field: path, line: line_at(bytes, value_at), expected: "at least one UTI" }))
					}
					$types = value.map(|entry| entry.value)
					next
				}
				"extensions" => {
					{ value, next } = array(bytes, value_at, { field: path, most: 16 }, extension)?
					if value.is_empty() {
						return Err(MetaInvalid({ field: path, line: line_at(bytes, value_at), expected: "at least one extension" }))
					}
					$extensions = value.map(|entry| entry.value)
					next
				}
				"role" => {
					{ value, next } = text_value(bytes, value_at, path)?
					$role = match value {
						"viewer" => Viewer
						"editor" => Editor
						_ => return Err(MetaInvalid({ field: path, line: line_at(bytes, value_at), expected: "\"viewer\" or \"editor\"" }))
					}
					next
				}
				"rank" => {
					{ value, next } = text_value(bytes, value_at, path)?
					$rank = match value {
						"owner" => Owner
						"default" => Default
						"alternate" => Alternate
						_ => return Err(MetaInvalid({ field: path, line: line_at(bytes, value_at), expected: "\"owner\", \"default\", or \"alternate\"" }))
					}
					next
				}
				_ => return Err(MetaUnknownField({ field: path, line: line_at(bytes, $at) }))
			}
			next = skip_space(bytes, after_value)
			match bytes.get(next) {
				Ok(',') => {
					$at = skip_space(bytes, next + 1)
				}
				Ok('}') => {
					$at = next
					break
				}
				_ => return Err(MetaMalformed({ line: line_at(bytes, next), expected: "a comma or the closing }" }))
			}
		}
	}
	if $name.is_empty() {
		return Err(MetaInvalid({ field: "document_types.name", line: line_at(bytes, $at), expected: "a value for this required field" }))
	}
	if $types.is_empty() and $extensions.is_empty() {
		return Err(MetaInvalid({ field: "document_types", line: line_at(bytes, $at), expected: "types or extensions in each entry" }))
	}
	doc = Meta.DocumentType.{ name: $name, types: $types, extensions: $extensions, role: $role, rank: $rank }
	Ok({ value: doc, next: $at + 1 })
}

extension : List(U8), U64 -> Try(Parsed(Meta.Extension), ParseError)
extension = |bytes, at| {
	{ value, next } = text_value(bytes, at, "document_types.extensions")?
	checked = Meta.Extension.from_str(value) ? |_| MetaInvalid({ field: "document_types.extensions", line: line_at(bytes, at), expected: "endings of 1 to 31 lowercase ASCII letters, digits, hyphens and underscores, without a dot" })
	Ok({ value: checked, next })
}

## A uniform type identifier, or the word that `Files.FileFilter` has for one.
uti : List(U8), U64 -> Try(Parsed(Meta.Uti), ParseError)
uti = |bytes, at| {
	{ value, next } = text_value(bytes, at, "document_types.types")?
	name = match value {
		"audio" => "public.audio"
		"image" => "public.image"
		"video" => "public.movie"
		_ => value
	}
	checked = Meta.Uti.from_str(name) ? |_| MetaUtiMalformed({ line: line_at(bytes, at), value })
	Ok({ value: checked, next })
}

## A JSON string's text, from just after its opening quote, and where it
## ends.
string : List(U8), U64 -> Try(Parsed(Str), ParseError)
string = |bytes, start| {
	var $at = start
	var $out = []
	unterminated = || MetaMalformed({ line: line_at(bytes, start), expected: "a closing double quote on the same line" })
	while Bool.True {
		match bytes.get($at) {
			Err(_) => return Err(unterminated())
			Ok('"') =>
				return match Str.from_utf8($out) {
					Ok(value) => Ok({ value, next: $at + 1 })
					Err(_) => Err(MetaMalformed({ line: line_at(bytes, start), expected: "text in UTF-8" }))
				}
			Ok('\\') =>
				if bytes.get($at + 1) == Ok('u') {
					{ code, next } = unicode_escape(bytes, $at)?
					$out = $out.concat(utf8(code))
					$at = next
				} else {
					escaped = escape(bytes.get($at + 1) ?? 0) ? |_| MetaMalformed({ line: line_at(bytes, $at), expected: "an escape such as \\\" or \\n after the backslash" })
					$out = $out.append(escaped)
					$at = $at + 2
				}
			Ok(b) if b < 0x20 => return Err(unterminated())
			Ok(b) => {
				$out = $out.append(b)
				$at = $at + 1
			}
		}
	}
}

## The byte a one-letter escape, `\n` say, stands for.
escape : U8 -> Try(U8, [NotAnEscape])
escape = |letter|
	match letter {
		'"' => Ok('"')
		'\\' => Ok('\\')
		'/' => Ok('/')
		'b' => Ok(0x08)
		'f' => Ok(0x0C)
		'n' => Ok('\n')
		'r' => Ok('\r')
		't' => Ok('\t')
		_ => Err(NotAnEscape)
	}

## The code point of the `\uXXXX` escape at `at` (or the surrogate pair
## starting there), and where it ends.
unicode_escape : List(U8), U64 -> Try({ code : U32, next : U64 }, ParseError)
unicode_escape = |bytes, at| {
	bad = || MetaMalformed({ line: line_at(bytes, at), expected: "four hex digits after \\u" })
	high = hex4(bytes, at + 2) ? |_| bad()
	if high >= 0xD800 and high <= 0xDBFF {
		if bytes.get(at + 6) != Ok('\\') or bytes.get(at + 7) != Ok('u') {
			return Err(bad())
		}
		low = hex4(bytes, at + 8) ? |_| bad()
		if low < 0xDC00 or low > 0xDFFF {
			return Err(bad())
		}
		Ok({ code: 0x10000 + (high - 0xD800).shl_wrap(10) + (low - 0xDC00), next: at + 12 })
	} else if high >= 0xDC00 and high <= 0xDFFF {
		Err(bad())
	} else {
		Ok({ code: high, next: at + 6 })
	}
}

hex4 : List(U8), U64 -> Try(U32, [NotHex])
hex4 = |bytes, at| {
	digits = bytes.drop_first(at).take_first(4)
	if digits.len() != 4 {
		return Err(NotHex)
	}
	var $n = 0
	for b in digits {
		d = if b >= '0' and b <= '9' {
			b - '0'
		} else if b >= 'a' and b <= 'f' {
			b - 'a' + 10
		} else if b >= 'A' and b <= 'F' {
			b - 'A' + 10
		} else {
			return Err(NotHex)
		}
		$n = $n * 16 + d.to_u32()
	}
	Ok($n)
}

## A code point as UTF-8.
utf8 : U32 -> List(U8)
utf8 = |c|
	if c < 0x80 {
		[c.to_u8_wrap()]
	} else if c < 0x800 {
		[(0xC0 + c.shr_zf_wrap(6)).to_u8_wrap(), (0x80 + c.bitwise_and(0x3F)).to_u8_wrap()]
	} else if c < 0x10000 {
		[(0xE0 + c.shr_zf_wrap(12)).to_u8_wrap(), (0x80 + c.shr_zf_wrap(6).bitwise_and(0x3F)).to_u8_wrap(), (0x80 + c.bitwise_and(0x3F)).to_u8_wrap()]
	} else {
		[(0xF0 + c.shr_zf_wrap(18)).to_u8_wrap(), (0x80 + c.shr_zf_wrap(12).bitwise_and(0x3F)).to_u8_wrap(), (0x80 + c.shr_zf_wrap(6).bitwise_and(0x3F)).to_u8_wrap(), (0x80 + c.bitwise_and(0x3F)).to_u8_wrap()]
	}

## The first byte at or after `at` that is not JSON white space.
skip_space : List(U8), U64 -> U64
skip_space = |bytes, at|
	match bytes.get(at) {
		Ok(' ') | Ok('\t') | Ok('\n') | Ok('\r') => skip_space(bytes, at + 1)
		_ => at
	}

## The line `at` is on, counting from 1. A CRLF ends at its LF.
line_at : List(U8), U64 -> U64
line_at = |bytes, at| {
	var $line = 1
	var $index = 0
	for byte in bytes.take_first(at) {
		if byte == '\n' or (byte == '\r' and bytes.get($index + 1) != Ok('\n')) {
			$line = $line + 1
		}
		$index = $index + 1
	}
	$line
}

## A starter file is valid, and names the app.
expect {
	parsed = Meta.from_json(Meta.starter("counter"))
	parsed == Ok({ ..Meta.none, name: "counter", id: "com.example.counter", version: "0.1.0", category: "public.app-category.utilities" })
		and (parsed ?? Meta.none).name == "counter"
		and Meta.check(parsed ?? Meta.none, File) == Ok({})
}

## Escapes, including a surrogate pair, become the text they stand for.
expect {
	parsed = Meta.from_json("{ \"copyright\": \"\\u00a9 2026 \\\"Q\\\" \\ud83d\\ude00\", \"name\": \"A/B\\\\C\" }")
	parsed == Ok({ ..Meta.none, copyright: "© 2026 \"Q\" 😀", name: "A/B\\C" })
}

expect Meta.from_json("  {}\n") == Ok(Meta.none)

## A mistake is reported by its line and what was expected there.
expect {
	actual = [
		Meta.from_json("{\n  \"name\": \"x\"\n  \"id\": \"y\"\n}"),
		Meta.from_json("{ \"name\": \"x\", }"),
		Meta.from_json("[]"),
		Meta.from_json("{ \"name\": \"x\" } extra"),
		Meta.from_json("{ \"name\": \"x"),
		Meta.from_json("{ \"name\" \"x\" }"),
	]
	expected = [
		Err(MetaMalformed({ line: 3, expected: "a comma or the closing }" })),
		Err(MetaMalformed({ line: 1, expected: "a field's name in double quotes" })),
		Err(MetaMalformed({ line: 1, expected: "an object, starting with {" })),
		Err(MetaMalformed({ line: 1, expected: "nothing after the closing }" })),
		Err(MetaMalformed({ line: 1, expected: "a closing double quote on the same line" })),
		Err(MetaMalformed({ line: 1, expected: "a colon after \"name\"" })),
	]
	actual == expected
}

## A value that is not text, a field the tool does not know, or a field
## given twice, is named.
expect {
	actual = [
		Meta.from_json("{\n\"build\": 7\n}"),
		Meta.from_json("{ \"nmae\": \"x\" }"),
		Meta.from_json("{ \"id\": \"a.b\", \"id\": \"c.d\" }"),
	]
	actual == [Err(MetaNotText({ field: "build", line: 2 })), Err(MetaUnknownField({ field: "nmae", line: 1 })), Err(MetaDuplicate({ field: "id", line: 1 }))]
}

## Versions are one to three whole numbers, and may have a pre-release
## suffix; build numbers may not.
expect {
	actual = ["1", "1.2", "1.2.3", "10.0.15", "1.0.0-beta.1", "2.0-rc-2", "v1.2", "1.2.3.4", "1..2", "", "1.2-", "1.2-be ta", "1.x"].map(|v| Meta.valid("version", v))
	builds = ["7", "1.2.3", "1.0.0-beta.1"].map(|v| Meta.valid("build", v))
	actual == [Bool.True, Bool.True, Bool.True, Bool.True, Bool.True, Bool.True, Bool.False, Bool.False, Bool.False, Bool.False, Bool.False, Bool.False, Bool.False]
		and builds == [Bool.True, Bool.True, Bool.False]
}

expect [Meta.release_parts("1.0.0-beta.1"), Meta.release_parts("2.1"), Meta.release_parts("2.0-rc-2")] == [Ok({ numbers: "1.0.0", suffix: "beta.1" }), Ok({ numbers: "2.1", suffix: "" }), Ok({ numbers: "2.0", suffix: "rc-2" })]

## A pre-release keeps its suffix in the zip's name, not in Info.plist.
expect {
	meta = Meta.resolve({ ..Meta.none, name: "Tom & Jerry", version: "1.0.0-beta.1" }, "tom")
	meta.version == "1.0.0" and meta.release == "1.0.0-beta.1" and meta.build == "1.0.0" and Meta.zip_name(meta.name, meta.release) == "Tom-&-Jerry-1.0.0-beta.1.zip"
}

expect [Meta.bundle_name("Counter"), Meta.bundle_name("A/B: C")] == ["Counter", "A-B- C"]

## The oldest macOS is 15 or later; a category is one of the App Store's.
expect {
	macos = ["15.0", "26", "15.2.1", "14.7", "eleven"].map(|v| Meta.valid("minimum_macos", v))
	categories = ["public.app-category.utilities", "public.app-category.developer-tools", "utilities", "public.app-category.", "public.app-category.Games"].map(|v| Meta.valid("category", v))
	macos == [Bool.True, Bool.True, Bool.True, Bool.False, Bool.False] and categories == [Bool.True, Bool.True, Bool.False, Bool.False, Bool.False]
}

expect [valid_id("com.example.counter"), valid_id("com.example.my-app"), valid_id("counter"), valid_id("com..app"), valid_id("com.my_app")] == [Bool.True, Bool.True, Bool.False, Bool.False, Bool.False]

## The first field that is wrong is named, with where it came from.
expect {
	actual = [
		Meta.check({ ..Meta.none, version: "v1.0" }, Flag),
		Meta.check({ ..Meta.none, id: "counter", version: "1.0" }, File),
		Meta.check({ ..Meta.none, name: "Tab\there" }, File),
		Meta.check({ ..Meta.none, name: "Tom & Jerry", copyright: "© 2026" }, File),
	]
	actual == [Err(BadField({ field: "version", value: "v1.0", from: Flag })), Err(BadField({ field: "id", value: "counter", from: File })), Err(BadField({ field: "name", value: "Tab\there", from: File })), Ok({})]
}

## Flags win over the file; what neither gives has its default.
expect {
	file = { ..Meta.none, name: "Counter", version: "1.2.0", copyright: "© me" }
	flags = { ..Meta.none, version: "1.3.0", id: "org.me.counter" }
	Meta.resolve(Meta.over(flags, file), "counter") == { name: "Counter", id: "org.me.counter", version: "1.3.0", release: "1.3.0", build: "1.3.0", copyright: "© me", category: "", minimum_macos: "15.0", language: "en", url_schemes: [], document_types: [], sandbox: NoSandbox, insecure_http_hosts: [], local_network: "", dock_icon: Bool.True }
}

expect Meta.resolve(Meta.none, "counter") == { name: "counter", id: "com.example.counter", version: "0.1", release: "0.1", build: "0.1", copyright: "", category: "", minimum_macos: "15.0", language: "en", url_schemes: [], document_types: [], sandbox: NoSandbox, insecure_http_hosts: [], local_network: "", dock_icon: Bool.True }

expect [Meta.flag_field("--minimum-macos"), Meta.flag_field("--id"), Meta.flag_field("--sign"), Meta.flag_field("name")] == [Ok("minimum_macos"), Ok("id"), Err(NotAField), Err(NotAField)]

## An empty metadata object leaves the defaults in place and invalid fields are named.
expect Meta.validate_file("{}") == Ok(Meta.none)
	and Meta.validate_file("{\"id\":\"invalid\"}") == Err(BadField({ field: "id", value: "invalid", from: File }))

expect {
	name = "roc+todos.v2"
	from_str = Meta.Scheme.from_str(name)
	from_str == Meta.Scheme.from_quote(name)
		and from_str.map_ok(Meta.Scheme.to_str) == Ok(name)
		and from_str.map_ok(Str.inspect) == Ok("Scheme(roc+todos.v2)")
		and (
			["x", "Todo", "a😺", "+todos", "a/b", Str.repeat("z", 33)].all(
				|bad| Meta.Scheme.from_str(bad) == Err(SchemeMalformed(bad)) and Meta.Scheme.from_quote(bad) == Err(BadQuotedBytes(bad)),
			)
		)
		and Meta.Scheme.from_str(Str.repeat("z", 32)).is_ok()
		and Meta.Scheme.from_str("itms-apps") == Err(SchemeReserved("itms-apps"))
		and Meta.Scheme.from_quote("itms-apps") == Err(BadQuotedBytes("itms-apps"))
}

expect {
	id = "com.Example.roc-project"
	from_str = Meta.Uti.from_str(id)
	boundary = "a.${Str.repeat("b", 253)}"
	from_str == Meta.Uti.from_quote(id)
		and from_str.map_ok(Meta.Uti.to_str) == Ok(id)
		and from_str.map_ok(Str.inspect) == Ok("Uti(com.Example.roc-project)")
		and (
			["single", "a..b", ".a", "a.", "a._", "a.é", "${boundary}c"].all(
				|bad| Meta.Uti.from_str(bad) == Err(UtiMalformed(bad)) and Meta.Uti.from_quote(bad) == Err(BadQuotedBytes(bad)),
			)
		)
		and Meta.Uti.from_str(boundary).is_ok()
}

## Optional lists, trimmed names, explicit settings and defaults survive flags.
expect {
	source =
		\\{
		\\  "url_schemes": ["roc-todos", "todo+2.v"],
		\\  "name": "Todos",
		\\  "document_types": [
		\\    { "types": ["public.json"], "name": " JSON 🐈 " },
		\\    { "role": "editor", "rank": "owner", "types": ["com.Example.todo", "public.data"], "name": "Todo" },
		\\    { "rank": "default", "name": "Other", "types": ["public.text"] }
		\\  ]
		\\}
	match Meta.validate_file(source) {
		Ok(fields) => {
			meta = Meta.resolve(Meta.over({ ..Meta.none, name: "Changed" }, fields), "Todos")
			meta.name == "Changed"
				and meta.url_schemes.map(Meta.Scheme.to_str) == ["roc-todos", "todo+2.v"]
				and meta.document_types.map(|doc| (doc.name, doc.types.map(Meta.Uti.to_str), doc.role, doc.rank)) ==
					[
						("JSON 🐈", ["public.json"], Viewer, Alternate),
						("Todo", ["com.Example.todo", "public.data"], Editor, Owner),
						("Other", ["public.text"], Viewer, Default),
					]
		}
		Err(_) => Bool.False
	}
}

expect {
	Meta.validate_file("{\"url_schemes\": [], \"document_types\": []}") == Ok(Meta.none)
		and Meta.flag_field("--url-schemes") == Err(NotAField)
		and Meta.flag_field("--document-types") == Err(NotAField)
}

## A type can be a word of `Files.FileFilter`, and an entry can name endings instead.
expect {
	kinds = |fields| Meta.from_json("{\"document_types\":[{\"name\":\"Data\"${fields}}]}")
		.map_ok(|read| read.document_types.map(|doc| (doc.types.map(Meta.Uti.to_str), doc.extensions.map(Meta.Extension.to_str))))
	kinds(",\"types\":[\"audio\",\"image\",\"video\",\"public.json\"]") == Ok([(["public.audio", "public.image", "public.movie", "public.json"], [])])
		and kinds(",\"extensions\":[\"csv\",\"tar_2-x\"]") == Ok([([], ["csv", "tar_2-x"])])
		and kinds(",\"types\":[\"image\"],\"extensions\":[\"map\"]") == Ok([(["public.image"], ["map"])])
		and [",\"extensions\":[]", ",\"extensions\":[\".csv\"]", ",\"extensions\":[\"CSV\"]", ",\"extensions\":[\"\"]", ",\"types\":[\"music\"]", ""].all(|fields| kinds(fields).is_err())
}

## Bounded lists refuse the item on its own line and accept the last allowed one.
expect {
	schemes_16 = Str.join_with(List.repeat({}, 16).map_with_index(|_, i| "\"test-${i.to_str()}\""), ", ")
	types_16 = Str.join_with(List.repeat("\"public.data\"", 16), ", ")
	document_16 = "{\"name\":\"Data\",\"types\":[${types_16}]}"
	documents_16 = Str.join_with(List.repeat(document_16, 16), ", ")
	Meta.from_json("{\"url_schemes\":[${schemes_16}],\"document_types\":[${documents_16}]}").is_ok()
		and Meta.from_json("{\"url_schemes\":[${schemes_16},\n\"scheme-17\"]}") == Err(MetaInvalid({ field: "url_schemes", line: 2, expected: "at most 16 entries" }))
		and Meta.from_json("{\"document_types\":[${documents_16},\n${document_16}]}") == Err(MetaInvalid({ field: "document_types", line: 2, expected: "at most 16 entries" }))
		and Meta.from_json("{\"document_types\":[{\"name\":\"Data\",\"types\":[${types_16},\n\"public.text\"]}]}") == Err(MetaInvalid({ field: "document_types.types", line: 2, expected: "at most 16 entries" }))
}

## Values, keys and punctuation carry the line at which each error starts.
expect {
	sources = [
		"{\"url_schemes\":[\n\"http\"]}",
		"{\"url_schemes\":[\"roc-todos\",\n\"\\u0072oc-todos\"]}",
		"{\"url_schemes\":[\n\"Roc-todos\"]}",
		"{\"document_types\":[{\"name\":\"Data\",\"types\":[\n\"public..data\"]}]}",
		"{\"document_types\":[{\n\"type\":\"Data\"}]}",
		"{\"document_types\":[{\"name\":\"Data\",\n\"name\":\"Other\"}]}",
		"{\"document_types\":[{\"name\":\"Data\"\n\"types\":[\"public.data\"]}]}",
		"{\"document_types\":[{\"name\":\"Data\",\"types\":[\"public.data\",\n]}]}",
		"{\"document_types\":[{\n\"name\": [\"Data\"]}]}",
		"{\"document_types\":[{\n\"types\":{}}]}",
		"{\"document_types\":[\n[]]}",
		"{\"document_types\":\n{\"name\":1}}",
		"{\"url_schemes\":\n\"a-b\"}",
		"{\"id\":\"a.b\",\n\"id\":\"c.d\"}",
	]
	sources.map(Meta.from_json) == [
		Err(MetaSchemeReserved({ line: 2, value: "http" })),
		Err(MetaDuplicate({ field: "URL scheme roc-todos", line: 2 })),
		Err(MetaSchemeMalformed({ line: 2, value: "Roc-todos" })),
		Err(MetaUtiMalformed({ line: 2, value: "public..data" })),
		Err(MetaUnknownField({ field: "document_types.type", line: 2 })),
		Err(MetaDuplicate({ field: "document_types.name", line: 2 })),
		Err(MetaMalformed({ line: 2, expected: "a comma or the closing }" })),
		Err(MetaMalformed({ line: 2, expected: "an array item" })),
		Err(MetaNotText({ field: "document_types.name", line: 2 })),
		Err(MetaWrongShape({ field: "document_types.types", line: 2, expected: "an array" })),
		Err(MetaWrongShape({ field: "document_types", line: 2, expected: "objects" })),
		Err(MetaWrongShape({ field: "document_types", line: 2, expected: "an array" })),
		Err(MetaWrongShape({ field: "url_schemes", line: 2, expected: "an array" })),
		Err(MetaDuplicate({ field: "id", line: 2 })),
	]
}

## A name needs visible text and the roles and ranks are closed sets.
expect {
	boundary = Str.repeat("é", 64)
	Meta.from_json("{\"document_types\":[{\"name\":\" ${boundary} \",\"types\":[\"public.text\"]}]}").is_ok()
		and ["", "  ", "a\\u0000b", "hi\\u007f", "${boundary}e"].all(
			|name| Meta.from_json("{\"document_types\":[{\"name\":\"${name}\",\"types\":[\"public.text\"]}]}").is_err(),
		)
		and [
			"{\"types\":[\"public.text\"]}",
			"{\"name\":\"Data\"}",
			"{\"name\":\"Data\",\"types\":[]}",
			"{\"name\":\"Data\",\"types\":[\"public.data\"],\"role\":\"Viewer\"}",
			"{\"name\":\"Data\",\"types\":[\"public.data\"],\"rank\":\"unranked\"}",
		].all(|entry| Meta.from_json("{\"document_types\":[${entry}]}").is_err())
}

## JSON diagnostics count CR, LF and CRLF once, even in nested values.
expect {
	["\r", "\n", "\r\n"].all(
		|nl|
			Meta.from_json("{${nl}\"url_schemes\":[${nl}\"https\"]}") == Err(MetaSchemeReserved({ line: 3, value: "https" }))
				and Meta.from_json("{${nl}\"document_types\":[{${nl}\"name\":\"Data\"${nl}\"types\":[\"public.data\"]}]}") ==
					Err(MetaMalformed({ line: 4, expected: "a comma or the closing }" })),
	)
		and Meta.from_json("{\r\n\"document_types\":[{\r\"name\":\"Data\", \n\"types\":[\"public.data\"],\r\n\"name\":\"Again\"}]}") ==
			Err(MetaDuplicate({ field: "document_types.name", line: 5 }))
		and Meta.from_json("{\r\"document_types\":[{\r\n\"types\":[\nfalse]}]}") ==
			Err(MetaNotText({ field: "document_types.types", line: 4 }))
}

## Both bytes of CRLF belong to the same line break.
expect {
	bytes = "\r\r\n\nx".to_utf8()
	[0.U64, 1, 2, 3, 4, 5].map(|at| line_at(bytes, at)) == [1, 2, 2, 3, 4, 4]
}

## A document name can carry supplementary scalars but must be valid XML text.
expect {
	invalid_format = "1 to 128 UTF-8 bytes after trimming, without control characters, U+FFFE, or U+FFFF"
	["\\ufffe", "\\uffff", "\u(fffe)", "\u(ffff)"].all(
		|bad|
			Meta.from_json("{\r\n\"document_types\":[{\"name\":\r\"Data${bad}\",\"types\":[\"public.data\"]}]}") ==
				Err(MetaInvalid({ field: "document_types.name", line: 3, expected: invalid_format })),
	)
		and (
			match Meta.validate_file("{\"document_types\":[{\"name\":\"Data \\ud83d\\udcc4 🐈\",\"types\":[\"public.data\"]}]}") {
				Ok(fields) => fields.document_types.map(|doc| doc.name) == ["Data 📄 🐈"]
				Err(_) => Bool.False
			}
		)
}

## Fields assembled directly are subject to the same XML text rules.
expect {
	match Meta.Uti.from_str("public.data") {
		Ok(uti_value) =>
			["\u(fffe)", "\u(ffff)"].all(
				|invalid| {
					doc = Meta.DocumentType.{ name: invalid, types: [uti_value], extensions: [], role: Viewer, rank: Alternate }
					Meta.check({ ..Meta.none, document_types: [doc] }, File) ==
						Err(BadField({ field: "document_types", value: invalid, from: File }))
						and Meta.check({ ..Meta.none, name: invalid }, Flag) == Err(BadField({ field: "name", value: invalid, from: Flag }))
						and Meta.check({ ..Meta.none, copyright: invalid }, File) == Err(BadField({ field: "copyright", value: invalid, from: File }))
				},
			)
		Err(_) => Bool.False
	}
}

## The sandbox lists each grant that needs an entitlement once, in any order.
expect {
	sandbox = |list| Meta.from_json("{\"sandbox\":${list}}").map_ok(|fields| fields.sandbox)
	[sandbox("[]"), sandbox("[\"files\",\"http\"]"), sandbox("[\"tcp\",\"print\"]"), Meta.from_json("{}").map_ok(|fields| fields.sandbox)]
		== [Ok(Sandboxed([])), Ok(Sandboxed([Http, Files])), Ok(Sandboxed([Tcp, Print])), Ok(NoSandbox)]
}

## Any other name is an error at its line, with the reason.
expect {
	problem = |name| Meta.from_json("{\"sandbox\":[\n\"${name}\"]}")
	[problem("workers"), problem("cmd"), problem("Files")]
		== [
			Err(MetaSandboxGrant({ line: 2, value: "workers", why: SandboxNeedsNothing })),
			Err(MetaSandboxGrant({ line: 2, value: "cmd", why: SandboxRefuses })),
			Err(MetaSandboxGrant({ line: 2, value: "Files", why: SandboxUnknown })),
		]
}

expect Meta.from_json("{\"sandbox\":[\"http\",\n\"http\"]}") == Err(MetaDuplicate({ field: "sandbox grant http", line: 2 }))

## A host is kept as a grant writes it, up to 64 of them, each once.
expect {
	hosts = |list| Meta.from_json("{\"insecure_http_hosts\":${list}}").map_ok(|fields| fields.insecure_http_hosts)
	many = |count| "[${Str.join_with(List.repeat({}, count).map_with_index(|_, index| "\"h${index.to_str()}.example\""), ",")}]"
	hosts("[]") == Ok([])
		and hosts("[\"Printer.Example.COM.\",\"192.168.1.20\"]") == Ok(["printer.example.com", "192.168.1.20"])
		and hosts(many(64)).map_ok(List.len) == Ok(64)
		and hosts(many(65)) == Err(MetaInvalid({ field: "insecure_http_hosts", line: 1, expected: "at most 64 entries" }))
		and hosts("[\"a.example\",\n\"A.example\"]") == Err(MetaDuplicate({ field: "insecure HTTP host a.example", line: 2 }))
		and hosts("[1]") == Err(MetaNotText({ field: "insecure_http_hosts", line: 1 }))
		and hosts("\"a.example\"") == Err(MetaWrongShape({ field: "insecure_http_hosts", line: 1, expected: "an array" }))
}

expect ["http://a.example", "a.example:80", "a.example/", "*.example", "127.1", "::1", "", "a b"].all(
	|bad| match Meta.from_json("{\"insecure_http_hosts\":[\n\"${bad}\"]}") {
		Err(MetaInvalid({ field, line, .. })) => field == "insecure_http_hosts" and line == 2
		_ => Bool.False
	},
)

expect Meta.launch_info(Meta.none) == "{}"
expect Meta.launch_info({ ..Meta.none, sandbox: Sandboxed([Http, Files]), insecure_http_hosts: ["a.example", "1.2.3.4"], local_network: "Finds \"it\"" })
	== "{\"RocSandbox\":[\"http\",\"files\"],\"NSAppTransportSecurity\":{\"NSExceptionDomains\":{\"a.example\":{\"NSExceptionAllowsInsecureHTTPLoads\":true},\"1.2.3.4\":{\"NSExceptionAllowsInsecureHTTPLoads\":true}}},\"NSLocalNetworkUsageDescription\":\"\"}"

## An app has its Dock icon unless the file says false.
expect {
	icon = |value| Meta.from_json("{\"dock_icon\":${value},\n\"name\":\"A\"}").map_ok(|fields| (fields.dock_icon, fields.name))
	wrong = Err(MetaWrongShape({ field: "dock_icon", line: 1, expected: "true or false" }))
	[icon("false"), icon("true"), icon("\"false\""), icon("0"), icon(""), icon("falsey")]
		== [Ok((Bool.False, "A")), Ok((Bool.True, "A")), wrong, wrong, wrong, Err(MetaMalformed({ line: 1, expected: "a comma or the closing }" }))]
}

expect Meta.launch_info({ ..Meta.none, dock_icon: Bool.False }) == "{\"LSUIElement\":true}"

expect Meta.from_json("{\"sandbox\":true}") == Err(MetaWrongShape({ field: "sandbox", line: 1, expected: "an array" }))
