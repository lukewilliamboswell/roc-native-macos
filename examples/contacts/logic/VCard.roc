## Read and write the UTF-8 vCard 3.0 subset used by the address book.
## Read Contact for structured names or Book for the saved snapshot format.
import Contact

## The UTF-8 vCard 3.0 subset this address book reads and writes.
VCard := [].{

	## Distinguish invalid bytes, an empty file and a malformed logical line.
	Error : [InvalidUtf8, EmptyInput, MalformedVCard({ line : U64, reason : Str })]

	## Parse the entire file before returning any cards. A damaged card
	## rejects the import so a partial address book cannot be mistaken for it.
	parse : List(U8) -> Try(List(Contact), Error)
	parse = |bytes| {
		text = Str.from_utf8(bytes) ? |_| InvalidUtf8
		if text.trim().is_empty() {
			return Err(EmptyInput)
		}
		var $contacts = []
		var $card = Between
		var $pieces = []
		var $origin = 1.U64
		var $index = 1.U64
		for physical in text.drop_prefix("\u(feff)").split_on("\n") {
			line = physical.drop_suffix("\r")
			if line.starts_with(" ") or line.starts_with("\t") {
				if $pieces.is_empty() {
					return Err(MalformedVCard({ line: $index, reason: "Continuation without a property." }))
				}
				$pieces = $pieces.append(Str.from_utf8(line.to_utf8().drop_first(1)) ?? "")
			} else {
				if !$pieces.is_empty() {
					match read_line($card, unfold($pieces), $origin)? {
						Continue(card) => {
							$card = card
						}
						Finished(contact) => {
							$contacts = $contacts.append(contact)
							$card = Between
						}
					}
				}
				$pieces = [line]
				$origin = $index
			}
			$index = $index + 1
		}
		match read_line($card, unfold($pieces), $origin)? {
			Continue(Open(_)) => Err(MalformedVCard({ line: $origin, reason: "Expected END:VCARD." }))
			Continue(Between) => if ($contacts.is_empty()) Err(EmptyInput) else Ok($contacts)
			Finished(contact) => Ok($contacts.append(contact))
		}
	}

	## Split what has been read of a file after its last whole card, so that a
	## long import parses and writes a piece at a time. The first `seen` bytes were
	## in an earlier piece and hold no end of a card.
	whole_cards : List(U8), U64 -> { cards : List(U8), rest : List(U8) }
	whole_cards = |bytes, seen| {
		floor = seen - seen.min(end_line.len() + 2)
		var $at = bytes.len()
		while $at > floor {
			$at = $at - 1
			if bytes.get($at) == Ok('\n') and ends_card(bytes, $at) {
				return { cards: bytes.take_first($at + 1), rest: bytes.drop_first($at + 1) }
			}
		}
		{ cards: [], rest: bytes }
	}

	## Render all cards with CRLF endings and vCard TEXT escapes.
	render : List(Contact) -> List(U8)
	render = |contacts| VCard.render_text(contacts).to_utf8()

	## Return the rendered cards as text for a local storage snapshot.
	render_text : List(Contact) -> Str
	render_text = |contacts| contacts.fold("", VCard.append_card)

	## Add a complete card with folded lines to the text of an export or
	## a snapshot. Every save writes the whole book, so the cards share one
	## growing string instead of each building and joining its own lines.
	append_card : Str, Contact -> Str
	append_card = |text, contact| {
		card = text.concat("BEGIN:VCARD\r\nVERSION:3.0\r\n")
			|> append_line("FN:", escape(contact.name))
			|> append_line("N:", render_name(contact.name_parts))
			|> append_line("ORG:", escape(contact.company))
			|> append_line("EMAIL:", escape(contact.email))
			|> append_line("TEL:", escape(contact.phone))
			|> append_line("ADR:", ";;;${escape(contact.city)};;;")
			|> append_line("NOTE:", escape(contact.note))
		tagged = if (contact.tags.is_empty()) card else append_line(card, "CATEGORIES:", render_name_part(contact.tags))
		tagged.concat("END:VCARD\r\n")
	}
}

end_line : List(U8)
end_line = "end:vcard".to_utf8()

## Whether the line that ends at this newline closes a card. A folded line
## begins with a space, so it cannot look like one.
ends_card : List(U8), U64 -> Bool
ends_card = |bytes, newline| {
	end = if (newline > 0 and bytes.get(newline - 1) == Ok('\r')) newline - 1 else newline
	if end < end_line.len() {
		return Bool.False
	}
	start = end - end_line.len()
	word = bytes.sublist({ start, len: end_line.len() }).map(|byte| if (byte >= 'A' and byte <= 'Z') byte + 32 else byte)
	word == end_line and (start == 0 or bytes.get(start - 1) == Ok('\n'))
}

## A piece can end inside a card, a line, a character or the closing word.
expect {
	one = "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Ève\r\nEND:VCARD\r\n".to_utf8()
	two = one.concat(one)
	one.map_with_index(|_, more| two.take_first(one.len() + more)).all(
		|bytes| VCard.whole_cards(bytes, 0) == { cards: one, rest: bytes.drop_first(one.len()) },
	)
		and VCard.whole_cards(two, one.len() - 1).rest.is_empty()
		and VCard.whole_cards("NOTE:x\n END:VCARD\nXEND:VCARD\n".to_utf8(), 0).cards.is_empty()
}

## Track whether a card is open and which fields and version line it holds.
CardState : [Between, Open({ fields : Contact.Draft, name_parts : [Missing, Held(Contact.Name)], tags : List(Str), version : Bool })]

## Join physical lines after their continuation prefixes are removed.
unfold : List(Str) -> Str
unfold = |lines| match lines {
	[line] => line
	_ => Str.join_with(lines, "")
}

## The logical line's number is the first physical line before unfolding.
read_line : CardState, Str, U64 -> Try([Continue(CardState), Finished(Contact)], VCard.Error)
read_line = |card_state, text, line| {
	problem = |reason| MalformedVCard({ line, reason })
	if text.to_utf8().any(|byte| (byte < 32 and byte != '\t') or byte == 127) {
		return Err(problem("Unescaped control character."))
	}
	match card_state {
		Between =>
			if text.is_empty() {
				Ok(Continue(Between))
			} else if text.with_ascii_lowercased() == "begin:vcard" {
				Ok(Continue(Open({ fields: Contact.blank, name_parts: Missing, tags: [], version: Bool.False })))
			} else {
				Err(problem("Expected BEGIN:VCARD."))
			}
		Open(card) => {
			(key, value) = property(text) ? |_| problem("Expected a property and a colon.")
			match key {
				"begin" => Err(problem("Expected END:VCARD before another card."))
				"end" =>
					if text.with_ascii_lowercased() != "end:vcard" {
						Err(problem("Expected END:VCARD."))
					} else if !card.version {
						Err(problem("Expected VERSION:3.0."))
					} else {
						checked = match card.name_parts {
							Missing => Contact.validate(card.fields)
							Held(parts) => Contact.validate_parts(card.fields, parts)
						}
						contact = checked ? |_| problem("Expected a full name (FN).")
						Ok(Finished(contact.with_tags(card.tags)))
					}
				"version" =>
					if value == "3.0" and !card.version {
						Ok(Continue(Open({ ..card, version: Bool.True })))
					} else {
						Err(problem("Expected one VERSION:3.0."))
					}
				"categories" => {
					tags = components(value, ',') ? |_| problem("Invalid vCard text escape.")
					Ok(Continue(Open({ ..card, tags: card.tags.concat(tags.drop_if(Str.is_empty)) })))
				}
				"n" => {
					parts = structured_name(value) ? |error| match error {
						BadEscape => problem("Invalid vCard text escape.")
						TooManyParts => problem("Expected at most five structured name components.")
					}
					wanted = match card.name_parts {
						Missing => Held(parts)
						Held(_) => card.name_parts
					}
					Ok(Continue(Open({ ..card, name_parts: wanted })))
				}
				_ => {
					fields = read_property(card.fields, key, value) ? |_| problem("Invalid vCard text escape.")
					Ok(Continue(Open({ ..card, fields })))
				}
			}
		}
	}
}

## Validate the content line before discarding its group and parameters.
## RFC 2425 section 5.8.2 permits one group and quoted parameter values.
property : Str -> Try((Str, Str), [MissingColon])
property = |text| {
	spans = if (text.contains("\"")) quoted_property(text) else text.split_first(":").map_err(|_| MissingColon)
	{ before: header, after: value } = spans?
	base = match header.split_first(";") {
		Ok({ before, after }) => if (valid_parameters(after)) before else return Err(MissingColon)
		Err(_) => header
	}
	key = match base.split_first(".") {
		Ok({ before, after }) => if (token(before)) after else return Err(MissingColon)
		Err(_) => base
	}
	if (token(key)) Ok((key.with_ascii_lowercased(), value)) else Err(MissingColon)
}

## Property, group and parameter names share the same token grammar.
token : Str -> Bool
token = |word| !word.is_empty() and word.to_utf8().all(token_byte)

## A single ASCII letter, digit or hyphen.
token_byte : U8 -> Bool
token_byte = |c| (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '-'

## Quoted strings may include the delimiters that otherwise separate
## parameters and values. A closing quote must end that value.
valid_parameters : Str -> Bool
valid_parameters = |parameters| {
	var $part = BeforeName
	for byte in parameters.to_utf8() {
		$part = match ($part, byte) {
			(BeforeName, _) | (Name, _) if token_byte(byte) => Name
			(Name, '=') => BeforeValue
			(BeforeValue, '"') => Quoted
			(Quoted, '"') => Closed
			(Quoted, _) => Quoted
			(BeforeValue, ';') | (Plain, ';') | (Closed, ';') => BeforeName
			(BeforeValue, ',') | (Plain, ',') | (Closed, ',') => BeforeValue
			(BeforeValue, _) | (Plain, _) if byte != '"' => Plain
			_ => return Bool.False
		}
	}
	$part == Plain or $part == Closed or $part == BeforeValue
}

## Find the first colon outside quotes when a parameter can contain one.
quoted_property : Str -> Try({ before : Str, after : Str }, [MissingColon])
quoted_property = |text| {
	bytes = text.to_utf8()
	var $quoted = Bool.False
	var $index = 0.U64
	for byte in bytes {
		match byte {
			'"' => {
				$quoted = !$quoted
			}
			':' if !$quoted => {
				header = Str.from_utf8(bytes.take_first($index)) ?? ""
				return Ok({ before: header, after: Str.from_utf8(bytes.drop_first($index + 1)) ?? "" })
			}
			_ => {}
		}
		$index = $index + 1
	}
	Err(MissingColon)
}

## Read the supported contact fields and ignore other properties.
read_property : Contact.Draft, Str, Str -> Try(Contact.Draft, [BadEscape])
read_property = |fields, key, value|
	match key {
		"fn" => Ok({ ..fields, name: text_value(value)? })
		"org" => Ok({ ..fields, company: components(value, ';')?.first() ?? "" })
		"email" => {
			email = text_value(value)?
			Ok({ ..fields, email: first_nonempty(fields.email, email) })
		}
		"tel" => {
			phone = text_value(value)?
			Ok({ ..fields, phone: first_nonempty(fields.phone, phone) })
		}
		"adr" => {
			city = components(value, ';')?.get(3) ?? ""
			Ok({ ..fields, city: first_nonempty(fields.city, city) })
		}
		"note" => Ok({ ..fields, note: text_value(value)? })
		_ => Ok(fields)
	}

## Keep the first non-empty email, phone or city encountered.
first_nonempty : Str, Str -> Str
first_nonempty = |prior, read| if (prior.is_empty()) read else prior

## RFC 2426 section 3.1.2 separates name components with semicolons and the
## values within each component with commas. Split the outer level
## before decoding escapes at the inner level.
structured_name : Str -> Try(Contact.Name, [BadEscape, TooManyParts])
structured_name = |text| {
	parts = split_name_parts(text)
	if parts.len() > 5 {
		return Err(TooManyParts)
	}
	Ok({
		family: name_part(parts.get(0) ?? "")?,
		given: name_part(parts.get(1) ?? "")?,
		additional: name_part(parts.get(2) ?? "")?,
		prefixes: name_part(parts.get(3) ?? "")?,
		suffixes: name_part(parts.get(4) ?? "")?,
	})
}

## Decode the comma-separated values inside one name component.
name_part : Str -> Try(List(Str), [BadEscape])
name_part = |part|
	if part.is_empty() {
		Ok([])
	} else if !part.contains(",") and !part.contains("\\") {
		Ok([part])
	} else {
		components(part, ',')
	}

## Split on unescaped semicolons and keep escapes for each component.
split_name_parts : Str -> List(Str)
split_name_parts = |text| {
	if !text.contains("\\") {
		return text.split_on(";")
	}
	bytes = text.to_utf8()
	var $start = 0.U64
	var $index = 0.U64
	var $escaped = Bool.False
	var $parts = []
	for byte in bytes {
		if $escaped {
			$escaped = Bool.False
		} else if byte == '\\' {
			$escaped = Bool.True
		} else if byte == ';' {
			$parts = $parts.append(Str.from_utf8(bytes.sublist({ start: $start, len: $index - $start })) ?? "")
			$start = $index + 1
		}
		$index = $index + 1
	}
	$parts.append(Str.from_utf8(bytes.drop_first($start)) ?? "")
}

## Decode TEXT escapes in a field that has no structural separator.
text_value : Str -> Try(Str, [BadEscape])
text_value = |value| if (value.contains("\\")) Ok(components(value, 0)?.first() ?? "") else Ok(value)

## Split structural delimiters while decoding escapes. Escaped delimiters
## remain part of their original field.
components : Str, U8 -> Try(List(Str), [BadEscape])
components = |value, separator| {
	if !value.contains("\\") {
		return Ok(value.split_on(if (separator == ',') "," else ";"))
	}
	var $fields = []
	var $out = []
	var $escaping = Bool.False
	for byte in value.to_utf8() {
		if $escaping {
			$out = $out.append(
				match byte {
					'n' | 'N' => '\n'
					'\\' | ',' | ';' => byte
					_ => return Err(BadEscape)
				},
			)
			$escaping = Bool.False
		} else if byte == '\\' {
			$escaping = Bool.True
		} else if byte == separator {
			$fields = $fields.append(Str.from_utf8($out) ? |_| BadEscape)
			$out = []
		} else {
			$out = $out.append(byte)
		}
	}
	if $escaping {
		Err(BadEscape)
	} else {
		Ok($fields.append(Str.from_utf8($out) ? |_| BadEscape))
	}
}

## Join the five name components in vCard order.
render_name : Contact.Name -> Str
render_name = |{ family, given, additional, prefixes, suffixes }|
	"${render_name_part(family)};${render_name_part(given)};${render_name_part(additional)};${render_name_part(prefixes)};${render_name_part(suffixes)}"

## Join the escaped values of a name component or category list with commas.
render_name_part : List(Str) -> Str
render_name_part = |part| match part {
	[] => ""
	[value] => escape(value)
	_ => Str.join_with(part.map(escape), ",")
}

## Escape vCard TEXT punctuation and newlines before rendering. Most
## fields have none, and a replacement copies the text even without a match.
## Every line break becomes a newline first, since a raw CR cannot be read back.
escape : Str -> Str
escape = |text|
	if text.contains("\\") or text.contains(",") or text.contains(";") or text.contains("\n") or text.contains("\r") {
		text.replace_each("\r\n", "\n").replace_each("\r", "\n").replace_each("\\", "\\\\").replace_each(",", "\\,").replace_each(";", "\\;").replace_each("\n", "\\n")
	} else {
		text
	}

## Add one property and its line ending, folding only a line that is too long.
append_line : Str, Str, Str -> Str
append_line = |out, property_name, value|
	if property_name.count_utf8_bytes() + value.count_utf8_bytes() <= 75 {
		out.concat(property_name).concat(value).concat("\r\n")
	} else {
		out.concat(fold_line("${property_name}${value}")).concat("\r\n")
	}

## Fold a long line at UTF-8 boundaries, including the continuation space
## in the next line's 75-byte count.
fold_line : Str -> Str
fold_line = |text| {
	bytes = text.to_utf8()
	var $out = []
	var $column = 0.U64
	for byte in bytes {
		if $column >= 72 and (byte < 128 or byte >= 192) {
			$out = $out.concat(['\r', '\n', ' '])
			$column = 1
		}
		$out = $out.append(byte)
		$column = $column + 1
	}
	Str.from_utf8($out) ?? crash "A folded vCard line was not UTF-8."
}

## Accept UTF-8 text and unfold both kinds of continuation. A street and
## city can each contain a semicolon while remaining distinct components.
expect {
	card = "BEGIN:VCARD\r\nVERSION:3.0\r\nfn:Renée\r\n \tCruz\nORG:Juniper\\; Press;Studio\r\nitem1.EMAIL;TYPE=\"work:office\":renee@example.com\r\nADR:;;22 Bay\\; Road;Paris\\; Texas;;;US\r\nNOTE:First\\Nsecond\r\nEND:VCARD"
	VCard.parse(card.to_utf8()).map_ok(|contacts| contacts.map(Contact.draft)) == Ok([
		{ name: "Renée\tCruz", company: "Juniper; Press", city: "Paris; Texas", email: "renee@example.com", phone: "", note: "First\nsecond" },
	])
}

## A malformed header cannot supply the required name or be ignored on
## an otherwise valid card. Grouped and quoted fields still import.
expect {
	card = |header| VCard.parse("BEGIN:VCARD\nVERSION:3.0\n${header}:Fake Person\nN:Person;Fake;;;\nEND:VCARD\n".to_utf8())
	card("item-1.FN;LANGUAGE=en;X-TYPE=\"a,b;c:d\",home").is_ok()
		and [".FN", "bad..FN", "bad group.FN", "FN;BROKEN", "FN;", "FN;=x", "FN;TYPE=\"quoted\"tail", "FN;TYPE=ab\"cd\""].all(
			|header| card(header) == Err(MalformedVCard({ line: 3, reason: "Expected a property and a colon." })),
		)
}

## Categories from several lines survive edits and export as one escaped list.
expect {
	input = "BEGIN:VCARD\nVERSION:3.0\nFN:A\nCATEGORIES:Family,Book\\, club\nCATEGORIES:Work\nEND:VCARD"
	held = VCard.parse(input.to_utf8())?.first()?
	edited = Contact.validate({ ..Contact.blank, name: "B" })?.with_prior_metadata(held)
	edited.tags == ["Family", "Book, club", "Work"] and VCard.parse(VCard.render([edited])) == Ok([edited])
}

## Escaped punctuation and literal backslashes survive a complete round trip.
expect {
	fields = { name: "Jana, PhD;\nNg\\S", company: "A;B", email: "jana@example.com", phone: "+1-415-555-0101", city: "Paris; Texas", note: Str.repeat("🌿,;\\n\n", 40) }
	kept = Contact.validate(fields)?
	VCard.parse(VCard.render([kept])) == Ok([kept])
}

## Reject invalid UTF-8, an empty file, and a truncated card distinctly.
expect VCard.parse([255]) == Err(InvalidUtf8) and VCard.parse("\r\n".to_utf8()) == Err(EmptyInput) and VCard.parse("BEGIN:VCARD\nVERSION:3.0\nFN:A".to_utf8()) == Err(MalformedVCard({ line: 3, reason: "Expected END:VCARD." }))

## Card delimiters are case-insensitive, with no group or parameters.
expect {
	prefix = "bEgIn:VcArD\nVERSION:3.0\nFN:A\n"
	VCard.parse("${prefix}eNd:vCaRd".to_utf8()).is_ok()
		and ["item1.END:VCARD", "END;TYPE=work:VCARD"].all(
			|line| VCard.parse("${prefix}${line}".to_utf8()) == Err(MalformedVCard({ line: 4, reason: "Expected END:VCARD." })),
		)
}

## Report the physical line with a control character or bad escape.
expect {
	prefix = "BEGIN:VCARD\nVERSION:3.0\nFN:A\nNOTE:"
	VCard.parse("${prefix}\u(0001)\nEND:VCARD".to_utf8()) == Err(MalformedVCard({ line: 4, reason: "Unescaped control character." }))
		and VCard.parse("${prefix}\\q\nEND:VCARD".to_utf8()) == Err(MalformedVCard({ line: 4, reason: "Invalid vCard text escape." }))
}

## Every supported property is checked, including later occurrences whose
## decoded value would not be shown as the first email, phone, city or name.
expect {
	prefix = "BEGIN:VCARD\nVERSION:3.0\nFN:A\nN:B;A;;;\nEMAIL:a@example.com\nTEL:123\nADR:;;;Lisbon;;;\n"
	["EMAIL:b\\q", "TEL:4\\q", "ADR:;;;Bad\\q;;;", "N:B;Bad\\q"].all(
		|extra| VCard.parse("${prefix}${extra}\nEND:VCARD".to_utf8()) == Err(MalformedVCard({ line: 8, reason: "Invalid vCard text escape." })),
	)
}

## Preserve the external representation of every structured name
## component, distinguishing literal punctuation from list separators.
expect {
	names = "N:van der Harten;Rene;J.\\, Jr.,Alex;Sir;R.D.O.N.\\; Retired"
	input = "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Sir Rene van der Harten\r\n${names}\r\nEND:VCARD\r\n"
	cards = VCard.parse(input.to_utf8())?
	contact = cards.first()?
	contact.name_parts == { family: ["van der Harten"], given: ["Rene"], additional: ["J., Jr.", "Alex"], prefixes: ["Sir"], suffixes: ["R.D.O.N.; Retired"] }
		and VCard.render_text(cards).contains("\r\n${names}\r\n")
}

## Each new or renamed contact exports the same family and given parts
## used by the table. Editing another field keeps the import's name.
expect {
	imported = VCard.parse("BEGIN:VCARD\nVERSION:3.0\nFN:Anne de Luz\nN:de Luz;Anne;;Dr.;\nEND:VCARD\n".to_utf8())?.first()?
	fields = imported.draft()
	edited = Contact.validate({ ..fields, city: "Porto" })?.with_prior_metadata(imported)
	renamed = Contact.validate({ ..fields, name: "Anne Mora" })?.with_prior_metadata(imported)
	created = Contact.validate({ ..Contact.blank, name: "Mary Jane Park" })?
	VCard.render_text([edited, renamed, created]).split_on("\r\n").keep_if(|line| line.starts_with("N:")) == ["N:de Luz;Anne;;Dr.;", "N:Mora;Anne;;;", "N:Park;Mary Jane;;;"]
}

## Each escape is written on its own. The parser accepts a bare comma or
## semicolon, so a round trip alone would not notice a missing escape.
expect [(",", "\\,"), (";", "\\;"), ("\\", "\\\\"), ("\n", "\\n")].all(
	|(note, written)| {
		contact = Contact.validate({ ..Contact.blank, name: "Ada Bell", note }) ?? crash "The name is present."
		VCard.render_text([contact]).contains("\r\nNOTE:${written}\r\n")
	},
)

## A line of 75 bytes stays whole. At 76 bytes it folds after byte 72.
expect {
	render = |note| VCard.render_text([Contact.validate({ ..Contact.blank, name: "Ada Bell", note }) ?? crash "The name is present."])
	letters = |count| Str.repeat("x", count)
	render(letters(70)).contains("\r\nNOTE:${letters(70)}\r\n")
		and render(letters(71)).contains("\r\nNOTE:${letters(67)}\r\n ${letters(4)}\r\n")
}

## vCard has one escape for a line break, so CRLF and a lone CR are both
## written as a newline. A raw CR would make the saved book unreadable.
expect ["a\rb", "a\r\nb"].all(
	|text| {
		contact = Contact.validate({ name: text, company: text, email: text, phone: text, city: text, note: text }) ?? crash "The name is present."
		line = "a\nb"
		match VCard.parse(VCard.render([contact.with_tags([text])])) {
			Ok([loaded]) =>
				loaded.draft() == { name: line, company: line, email: line, phone: line, city: line, note: line }
					and loaded.name_parts.family == [line] and loaded.tags == [line]
			_ => Bool.False
		}
	},
)
