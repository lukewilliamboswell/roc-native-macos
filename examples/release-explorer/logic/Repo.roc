## A repository name validated before it can enter a URL or the history.
Repo :: { owner : Str, name : Str }.{
	is_eq : _

	RepoName : Repo

	## Accept one owner and one repository. The only separator is the
	## slash between them, so neither component needs URL escaping.
	parse : Str -> Try(RepoName, [InvalidName])
	parse = |text| {
		if text.count_utf8_bytes() > 140 {
			return Err(InvalidName)
		}
		{ before: owner, after: name } = text.split_first("/") ? |_| InvalidName
		if owner.is_empty() or owner.count_utf8_bytes() > 39 or owner.starts_with("-") or owner.ends_with("-") or !owner.to_utf8().all(owner_byte) {
			return Err(InvalidName)
		}
		if name.is_empty() or name.count_utf8_bytes() > 100 or name == "." or name == ".." or !name.to_utf8().all(|b| owner_byte(b) or b == '.' or b == '_') {
			return Err(InvalidName)
		}
		Ok(Repo.{ owner, name })
	}

	## Preserve the publisher's spelling for display.
	to_str : Repo -> Str
	to_str = |Repo.{ owner, name }| "${owner}/${name}"

	## This is the only URL the public build requests.
	to_url : Repo -> Str
	to_url = |repo| "https://api.github.com/repos/${repo.to_str()}/releases"

	## Put the most recently loaded project first. GitHub names ignore case.
	remember : List(Str), Repo -> List(Str)
	remember = |history, repo| Repo.recent([repo.to_str()].concat(history))

	## Local storage holds one project per line. Ignore damaged entries.
	restore : Str -> List(Str)
	restore = |text| Repo.recent(text.split_on("\n"))

	recent : List(Str) -> List(Str)
	recent = |lines| {
		var $seen = Dict.with_capacity(20)
		var $names = []
		for line in lines {
			if Repo.parse(line).is_ok() {
				key = line.with_ascii_lowercased()
				if !$seen.contains(key) {
					$seen = $seen.insert(key, {})
					$names = $names.append(line)
					if $names.len() == 20 {
						break
					}
				}
			}
		}
		$names
	}
}

owner_byte : U8 -> Bool
owner_byte = |b| (b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z') or (b >= '0' and b <= '9') or b == '-'

## Owner and name lengths are independent. Dots inside a name are fine.
expect {
	owner = Str.repeat("A", 39)
	name = Str.repeat("0", 100)
	Repo.parse("${owner}/${name}").is_ok() and Repo.parse("${owner}a/r").is_err() and Repo.parse("a/${name}a").is_err()
		and Repo.parse("A-1/.x_y.z").map_ok(Repo.to_url) == Ok("https://api.github.com/repos/A-1/.x_y.z/releases")
}

## Reject paths, fragments and whitespace before the request is issued.
expect ["", "/", "abc", "a/", "/b", "-a/b", "a-/b", "a.b/c", "a/.", "a/..", "a/b/c", "a/ b", "a/b\n", "a/b?", "a/b#", "a/b%2F", "a/ß", " a/b"].all(|s| Repo.parse(s).is_err())

## History keeps the newest spelling and bounds even an oversized old value.
expect {
	stored = Repo.restore("invalid\nRoc-lang/Roc\nroc-lang/roc\nbad@name\nother/thing")
	again = Repo.parse("OTHER/thing")?
	Repo.remember(stored, again) == ["OTHER/thing", "Roc-lang/Roc"]
		and Repo.restore(Str.join_with((0.U64).until(30).map(|i| "org/a${i.to_str()}").collect(), "\n")).len() == 20
}
