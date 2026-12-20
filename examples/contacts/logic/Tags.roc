## Keep the first spelling of each normalized tag in the order requested.
## Contacts searches and matches categories using ASCII case folding.
Tags := [].{

	## A card accepts at most ten distinct, non-blank tags. Clean each
	## requested value as it arrives so a duplicate never uses a slot.
	accepted : List(Str) -> List(Str)
	accepted = |asked| {
		var $kept = []
		for text in asked {
			tag = clean(text)
			if !tag.is_empty() and !$kept.contains(tag) {
				$kept = $kept.append(tag)
				if $kept.len() == 10 {
					return $kept
				}
			}
		}
		$kept
	}

	## Complete from categories already used in the book, in the order
	## the user met them. Apply the limit after matching the prefix.
	matching : List(Str), Str -> List(Str)
	matching = |known, typing| {
		prefix = clean(typing)
		if (prefix.is_empty()) [] else Tags.accepted(known.keep_if(|value| clean(value).starts_with(prefix)))
	}
}

## Keep the tag on one line and drop control bytes that vCard cannot store.
clean : Str -> Str
clean = |text| {
	one_line = text.replace_each("\r", " ").replace_each("\n", " ")
	cleaned = Str.from_utf8(one_line.to_utf8().keep_if(|b| b == '\t' or (b >= 32 and b != 127))) ?? ""
	cleaned.trim().with_ascii_lowercased()
}

## Spaces, case and duplicates do not change the order of a user's tags.
expect Tags.accepted([" Work ", "work", "東京", "\n", "Climb\ning", "A\u(0000)B", " Work"]) == ["work", "東京", "climb ing", "ab"]

## The first ten distinct values win, even when the input starts with
## more than ten duplicates or a useful completion is late in the book.
expect {
	ten = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "10"]
	known = List.repeat("1", 12).concat(ten).concat(["Climbing", "CLIMBING", "Club"])
	Tags.accepted(known) == ten and Tags.matching(known, " CL ") == ["climbing", "club"] and Tags.matching(known, "") == []
}
