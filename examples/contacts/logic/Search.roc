## Filter contacts by name, company or city. Read Book for the order of the
## filtered rows, then src/main.roc's directory for the AppKit table.
import Contact

## Match names, companies and cities using ASCII case folding.
Search := [].{

	## Fold ASCII letters without changing the surrounding UTF-8.
	fold_ascii : Str -> Str
	fold_ascii = |text| Str.from_utf8(text.to_utf8().map(|byte| if (byte >= 'A' and byte <= 'Z') byte + 32 else byte)) ?? text

	## Compile the query once before testing the rows of a long list.
	matcher : Str -> (Contact -> Bool)
	matcher = |query| {
		needle = Search.fold_ascii(query)
		|contact| needle.is_empty()
			or Search.fold_ascii(contact.name).contains(needle)
			or Search.fold_ascii(contact.company).contains(needle)
			or Search.fold_ascii(contact.city).contains(needle)
	}

	## A case-insensitive substring in the name, company or city.
	is_match : Contact, Str -> Bool
	is_match = |contact, query| Search.matcher(query)(contact)
}

## Fold ASCII letters inside a UTF-8 string and keep the other bytes.
expect Search.fold_ascii("ÉLOÏSE, 東京!") == "ÉloÏse, 東京!"

## Match each of the searchable fields and leave private notes out.
expect {
	contact = Contact.validate({ ..Contact.blank, name: "Alma Ruiz", company: "Juniper Press", city: "Lisbon", note: "Garden" })?
	["ALMA", "PRES", "lisBON", ""].all(|query| Search.is_match(contact, query)) and !Search.is_match(contact, "Garden")
}
