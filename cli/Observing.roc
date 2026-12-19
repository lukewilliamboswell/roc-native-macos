## Recording options shared by dev, run and test.
Observing := [].{
	Detail : [Summary, Standard, Full]
	Pressure : [Drop, Wait]
	Destination : [DefaultPath, At(Str)]

	Settings := {
		detail : Detail ?? Standard,
		pressure : Pressure ?? Drop,
		max_mib : U32 ?? 2048,
		to : Destination ?? DefaultPath,
	}.{
		is_eq : Settings, Settings -> Bool
		is_eq = |a, b| a.detail == b.detail and a.pressure == b.pressure and a.max_mib == b.max_mib and a.to == b.to
	}

	Observing : [Unrecorded, Recorded(Settings)]
	ParseError : [UnknownSetting(Str), ConflictingSetting(Str), InvalidLimit(Str), EmptyPath, EmptySettings]

	default : Settings
	default = {}

	## Read the text after --observe=, using the host's grammar.
	parse : Str -> Try(Settings, ParseError)
	parse = |text|
		match text {
			"" => Err(EmptySettings)
			"1" => Ok(Observing.default)
			_ => scan(text, Observing.default, Bool.False, Bool.False)
		}

	## The environment value for a launch, with the destination always last.
	host_variable : Observing.Observing -> [Set(Str), Cleared]
	host_variable = |observing|
		match observing {
			Unrecorded => Cleared
			Recorded({ detail, pressure, max_mib, to }) => {
				detail_words = match detail {
					Summary => ["summary"]
					Standard => []
					Full => ["full"]
				}
				pressure_words = if (pressure == Wait) detail_words.append("lossless") else detail_words
				limit_words = if (max_mib != 2048) pressure_words.append("max=${max_mib.to_str()}") else pressure_words
				words = match to {
					DefaultPath => limit_words
					At(path) => limit_words.append("to=${path}")
				}
				Set(if (words.is_empty()) "1" else Str.join_with(words, ","))
			}
		}

	## Supply a destination only when the author left it to the tool.
	with_destination : Observing.Observing, Str -> Observing.Observing
	with_destination = |observing, path|
		match observing {
			Recorded({ to: DefaultPath, .. } as settings) => Recorded({ ..settings, to: At(path) })
			other => other
		}
}

scan : Str, Observing.Settings, Bool, Bool -> Try(Observing.Settings, Observing.ParseError)
scan = |tail, settings, detail_set, limit_set| {
	if tail.starts_with("to=") {
		path = tail.drop_prefix("to=")
		if path.is_empty() {
			return Err(EmptyPath)
		}
		return Ok({ ..settings, to: At(path) })
	}
	split = tail.split_first(",")
	word = match split {
		Ok({ before, .. }) => before
		Err(_) => tail
	}
	detail = match word {
		"summary" => Ok(Summary)
		"standard" => Ok(Standard)
		"full" => Ok(Full)
		_ => Err(Other)
	}
	(next, has_detail, has_limit) = if detail.is_ok() {
		if detail_set {
			return Err(ConflictingSetting(word))
		}
		({ ..settings, detail: detail ?? Standard }, Bool.True, limit_set)
	} else if word == "lossless" {
		if settings.pressure == Wait {
			return Err(ConflictingSetting(word))
		}
		({ ..settings, pressure: Wait }, detail_set, limit_set)
	} else if word.starts_with("max=") {
		if limit_set {
			return Err(ConflictingSetting("max"))
		}
		digits = word.drop_prefix("max=")
		if digits.is_empty() or !digits.to_utf8().all(|byte| byte >= 48 and byte <= 57) {
			return Err(InvalidLimit(digits))
		}
		limit = U32.from_str(digits) ? |_| InvalidLimit(digits)
		if limit < 1 or limit > 1_048_576 {
			return Err(InvalidLimit(digits))
		}
		({ ..settings, max_mib: limit }, detail_set, Bool.True)
	} else {
		return Err(UnknownSetting(word))
	}
	match split {
		Ok({ after, .. }) => scan(after, next, has_detail, has_limit)
		Err(_) => Ok(next)
	}
}

expect Observing.parse("1") == Ok(Observing.default)
expect Observing.parse("full,lossless,max=512,to=--a, b,") == Ok({ detail: Full, pressure: Wait, max_mib: 512, to: At("--a, b,") })
expect Observing.parse("summary,full") == Err(ConflictingSetting("full"))
expect Observing.parse("max=1,max=2") == Err(ConflictingSetting("max"))
expect ["0", "-1", "+1", "x", "1048577", "4294967296", ""].all(|digits| Observing.parse("max=${digits}") == Err(InvalidLimit(digits)))
expect Observing.parse("to=") == Err(EmptyPath)
expect Observing.parse("") == Err(EmptySettings)
expect Observing.parse("loseless") == Err(UnknownSetting("loseless"))
expect Observing.host_variable(Unrecorded) == Cleared
expect Observing.host_variable(Recorded(Observing.default)) == Set("1")
expect Observing.host_variable(Recorded({ detail: Full, pressure: Wait, max_mib: 512, to: At("--a, b,") })) == Set("full,lossless,max=512,to=--a, b,")
