## What the samples of text fields say about the text in them.
Fields := [].{

	longest_name : U64
	longest_name = 24

	## What is wrong with the name of a project, or what is left of its length.
	name_note : Str -> [Fine(Str), Wrong(Str)]
	name_note = |typed| {
		# A letter outside ASCII has more than one byte, and all but the first start with the bits 10.
		count = typed.trim().to_utf8().count_if(|byte| byte < 128 or byte >= 192)
		if (count == 0) Wrong("A project needs a name.") else if (typed.contains("/")) Wrong("A name can’t have a slash.") else if (count > Fields.longest_name) Wrong("${(count - Fields.longest_name).to_str()} too long.") else Fine("${(Fields.longest_name - count).to_str()} left")
	}

	## How hard a password is to guess, from 0 for none to 4: a point for 8 and for
	## 14 characters, one for a digit, and one for something else than a letter or
	## a digit.
	strength : Str -> I64
	strength = |password| {
		bytes = password.to_utf8()
		is_digit = |byte| byte >= '0' and byte <= '9'
		is_letter = |byte| (byte >= 'a' and byte <= 'z') or (byte >= 'A' and byte <= 'Z')
		points = [bytes.len() >= 8, bytes.len() >= 14, bytes.any(is_digit), bytes.any(|byte| !is_digit(byte) and !is_letter(byte))]
		points.fold(0, |sum, met| if (met) sum + 1 else sum)
	}

	strength_name : I64 -> Str
	strength_name = |points| match points {
		0 => "No protection"
		1 => "Weak"
		2 => "Fair"
		3 => "Good"
		_ => "Strong"
	}

	## The tags in the order in which they were typed, each once. A tag in capitals
	## is the same tag.
	tags : List(Str) -> List(Str)
	tags = |typed| typed.fold(
		{ seen: Set.empty(), kept: [] },
		|{ seen, kept }, tag| {
			name = tag.trim()
			key = name.with_ascii_lowercased()
			if (name.is_empty() or seen.contains(key)) { seen, kept } else { seen: seen.insert(key), kept: kept.append(name) }
		},
	).kept
}

expect Fields.name_note("Harbour") == Fine("17 left") and Fields.name_note("  ") == Wrong("A project needs a name.")

expect Fields.name_note("a/b") == Wrong("A name can’t have a slash.") and Fields.name_note("The harbour in the morning") == Wrong("2 too long.")

expect Fields.name_note("Café") == Fine("20 left")

expect ["", "sail", "sailboat", "sailboat7", "sailboat 7", "a sailboat at 7"].map(Fields.strength) == [0, 0, 1, 2, 3, 4]

## A tag that is there already, in any letters, is left out.
expect Fields.tags(["brand", " Print ", "", "Brand", "print"]) == ["brand", "Print"]
