## Validate editable fields and preserve imported name components.
## Read VCard next for parsing and rendering, and Book for key and sort rules.
import engine.WireCodec

## A card keeps six editable fields, its structured name and vCard categories.
Contact := { name : Str, company : Str, email : Str, phone : Str, city : Str, note : Str, name_parts : Name, tags : List(Str) }.{

	## vCard N has five ordered components, each with zero or more values.
	Name : { family : List(Str), given : List(Str), additional : List(Str), prefixes : List(Str), suffixes : List(Str) }

	## Set the structured name read from an imported vCard.
	with_name_parts : Contact, Name -> Contact
	with_name_parts = |contact, parts| Contact.{ name: contact.name, company: contact.company, email: contact.email, phone: contact.phone, city: contact.city, note: contact.note, name_parts: parts, tags: contact.tags }

	## Keep the categories in their vCard order, including any escaped commas.
	with_tags : Contact, List(Str) -> Contact
	with_tags = |contact, tags| Contact.{ name: contact.name, company: contact.company, email: contact.email, phone: contact.phone, city: contact.city, note: contact.note, name_parts: contact.name_parts, tags: tags.map(storable) }

	## Saving the six editable fields preserves categories. Keep the imported
	## name components too, unless the full name itself has changed.
	with_prior_metadata : Contact, Contact -> Contact
	with_prior_metadata = |updated, prior| {
		named = if (updated.name == prior.name) updated.with_name_parts(prior.name_parts) else updated
		named.with_tags(prior.tags)
	}

	## An editor may hold incomplete fields until Save validates them.
	Draft : { name : Str, company : Str, email : Str, phone : Str, city : Str, note : Str }

	## Open the editor with all fields empty when creating a card.
	blank : Draft
	blank = { name: "", company: "", email: "", phone: "", city: "", note: "" }

	## Copy just the editable fields into the form's draft.
	draft : Contact -> Draft
	draft = |contact| { name: contact.name, company: contact.company, email: contact.email, phone: contact.phone, city: contact.city, note: contact.note }

	encoder_for : _
	parser_for : _

	## Compare editable fields, structured names and categories.
	is_eq : Contact, Contact -> Bool
	is_eq = |a, b| a.draft() == b.draft() and a.name_parts == b.name_parts and a.tags == b.tags

	## A name is required. Its spelling and spaces are preserved in the card.
	## Pasted text can hold control characters, which a vCard cannot store.
	## Drop them here and from tags, or the saved book could not be read again.
	validate : Draft -> Try(Contact, [MissingName])
	validate = |typed| {
		fields = {
			name: storable(typed.name),
			company: storable(typed.company),
			email: storable(typed.email),
			phone: storable(typed.phone),
			city: storable(typed.city),
			note: storable(typed.note),
		}
		Contact.validate_parts(fields, split_name(fields.name))
	}

	## Check the name and use the structured components supplied by the caller.
	validate_parts : Draft, Name -> Try(Contact, [MissingName])
	validate_parts = |fields, name_parts|
		if fields.name.trim().is_empty() {
			Err(MissingName)
		} else {
			Ok(
				Contact.{
					name: fields.name,
					company: fields.company,
					email: fields.email,
					phone: fields.phone,
					city: fields.city,
					note: fields.note,
					name_parts,
					tags: [],
				},
			)
		}

	## Write some values as one text that keeps every byte of them.
	pack_list : List(Str) -> Str
	pack_list = |values| pack_fields(values)

	unpack_list : Str -> Try(List(Str), [BadPack])
	unpack_list = |text| unpack_fields(text)

	## The five name components in one text, for a column of the book.
	pack_name : Contact -> Str
	pack_name = |{ name_parts: { family, given, additional, prefixes, suffixes }, .. }| pack_fields([family, given, additional, prefixes, suffixes].map(pack_fields))

	unpack_name : Str -> Try(Name, [BadPack])
	unpack_name = |text| match unpack_fields(text)? {
		[family, given, additional, prefixes, suffixes] => Ok({
			family: unpack_fields(family)?,
			given: unpack_fields(given)?,
			additional: unpack_fields(additional)?,
			prefixes: unpack_fields(prefixes)?,
			suffixes: unpack_fields(suffixes)?,
		})
		_ => Err(BadPack)
	}
}

## A whitespace-only name is missing. Optional fields may be blank.
expect Contact.validate({ ..Contact.blank, name: " \t\n" }) == Err(MissingName)

## Keep line breaks and tabs, and drop the other control characters.
storable : Str -> Str
storable = |text| {
	control = |byte| (byte < 32 and byte != '\n' and byte != '\r' and byte != '\t') or byte == 127
	bytes = text.to_utf8()
	if (bytes.any(control)) Str.from_utf8_lossy(bytes.drop_if(control)) else text
}

expect Contact.validate({ ..Contact.blank, name: "\u(0008)Lee\u(007F) Park" }).map_ok(Contact.draft) == Ok({ ..Contact.blank, name: "Lee Park" })
	and Contact.validate({ ..Contact.blank, name: "\u(0008)" }) == Err(MissingName)

## A valid draft makes a contact without changing its fields.
expect {
	fields = { ..Contact.blank, name: " Lee Park ", note: "Line one\nLine two" }
	Contact.validate(fields).map_ok(Contact.draft) == Ok(fields)
}

## An entered full name has the same family and given parts for sorting
## and for export. Imported names can supply these components directly.
split_name : Str -> Contact.Name
split_name = |name| {
	words = name.trim().split_on(" ").drop_if(Str.is_empty)
	{
		family: words.take_last(1),
		given: if (words.len() <= 1) [] else [Str.join_with(words.drop_last(1), " ")],
		additional: [],
		prefixes: [],
		suffixes: [],
	}
}

## Concatenate length-prefixed fields in their original order.
pack_fields : List(Str) -> Str
pack_fields = |fields| match fields {
	[] => ""
	[field] => pack_field(field)
	_ => Str.join_with(fields.map(pack_field), "")
}

## Prefix a field with its UTF-8 byte length so delimiters can occur in the text.
pack_field : Str -> Str
pack_field = |field| "${field.count_utf8_bytes().to_str()}:${field}"

## Read the packed values of one structured name component.
unpack_fields : Str -> Try(List(Str), [BadPack])
unpack_fields = |text| {
	bytes = text.to_utf8()
	var $at = 0.U64
	var $fields = []
	while $at < bytes.len() {
		field = take_field(bytes, $at)?
		$fields = $fields.append(field.text)
		$at = field.next
	}
	Ok($fields)
}

## Read a byte-length prefix and bound the field before decoding its UTF-8.
take_field : List(U8), U64 -> Try({ text : Str, next : U64 }, [BadPack])
take_field = |bytes, at| {
	var $end = at
	while $end < bytes.len() and $end - at <= 20 {
		match bytes.get($end) {
			Ok(':') => {
				digits = Str.from_utf8(bytes.sublist({ start: at, len: $end - at })) ? |_| BadPack
				len = U64.from_str(digits) ? |_| BadPack
				start = $end + 1
				if len > bytes.len() - start {
					return Err(BadPack)
				}
				text = Str.from_utf8(bytes.sublist({ start, len })) ? |_| BadPack
				return Ok({ text, next: start + len })
			}
			Ok(digit) if digit >= '0' and digit <= '9' => {
				$end = $end + 1
			}
			_ => return Err(BadPack)
		}
	}
	Err(BadPack)
}

## A contact goes to a job and back unchanged, with arbitrary UTF-8 in each field, including a colon,
## embedded NUL, backslash and newline.
expect {
	fields = { name: "Sámi:7", company: "A\u(0000)B", email: "", phone: "+1", city: "東京", note: "2:\\\n" }
	base = Contact.validate(fields)?
	card = base.with_name_parts({ family: ["London, Jr."], given: ["M\u(0000)"], additional: [], prefixes: ["Dr.", "Past Chair"], suffixes: ["2:🌿"] }).with_tags(["Work", "Family, friends", "趣味"])
	read : Try(Contact, WireCodec.Error)
	read = WireCodec.decode(WireCodec.encode(card))
	read == Ok(card)
}

## The decoder rejects a truncated or overflowing length without slicing
## past the text.
expect unpack_fields("2:A") == Err(BadPack) and unpack_fields("18446744073709551616:A") == Err(BadPack)
