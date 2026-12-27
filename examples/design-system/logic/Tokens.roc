## Search and sort the colours and text styles of the system. The rows are in
## sections, and a section shows its heading while it has a row to show.
Tokens := [].{

	Section : [Colors, TextStyles]

	sections : List(Section)
	sections = [Colors, TextStyles]

	title : Section -> Str
	title = |section| match section {
		Colors => "Colours"
		TextStyles => "Text styles"
	}

	## `look` is what the view draws. Nothing here reads it.
	Token(look) : { section : Section, name : Str, use : Str, look : look }

	Row(look) : [Heading(Section), Item(Token(look))]

	## The rows with their keys: each heading, and then the tokens of its section.
	rows : List(Token(look)) -> List({ key : U64, row : Row(look) })
	rows = |tokens| Tokens.sections.map(|section| [Heading(section)].concat(tokens.keep_if(|token| token.section == section).map(|token| Item(token))))
		.join()
		.map_with_index(|row, key| { key, row })

	Order : [AsListed, By([Name, Use], [Ascending, Descending])]

	## What the table asks: the text in lower case, the order, and the sections
	## that have a row with the text.
	Question := { wanted : Str, order : Order, present : List(Section) }.{
		is_eq : _
	}

	question : List({ key : U64, row : Row(look) }), Str, Order -> Question
	question = |held, search, order| {
		wanted = search.trim().with_ascii_lowercased()
		present = Tokens.sections.keep_if(
			|section| held.any(
				|{ row, .. }| match row {
					Heading(_) => Bool.False
					Item(token) => token.section == section and says(token, wanted)
				},
			),
		)
		{ wanted, order, present }
	}

	is_shown : Question, Row(look) -> Bool
	is_shown = |{ wanted, present, .. }, row| match row {
		Heading(section) => present.contains(section)
		Item(token) => says(token, wanted)
	}

	## Where a row goes: by section, the heading first, then by the chosen column.
	Place :: { section : U64, text : [Top, Text(List(U8))], falls : Bool }.{
		order_relative_to : Place, Place -> [Before, Same, After]
		order_relative_to = |one, other| match one.section.order_relative_to(other.section) {
			Same => match (one.text, other.text) {
				(Top, Top) => Same
				(Top, _) => Before
				(_, Top) => After
				(Text(a), Text(b)) => if (one.falls) by_bytes(b, a) else by_bytes(a, b)
			}
			apart => apart
		}
	}

	## Rows of one place keep the order in which they are listed.
	place : Question, Row(look) -> Place
	place = |{ order, .. }, row| match row {
		Heading(section) => { section: at(section), text: Top, falls: Bool.False }
		Item(token) => match order {
			AsListed => { section: at(token.section), text: Text([]), falls: Bool.False }
			By(column, way) => {
				section: at(token.section),
				text: Text((if (column == Name) token.name else token.use).with_ascii_lowercased().to_utf8()),
				falls: way == Descending,
			}
		}
	}
}

says : Tokens.Token(look), Str -> Bool
says = |{ name, use, .. }, wanted| wanted.is_empty() or name.with_ascii_lowercased().contains(wanted) or use.with_ascii_lowercased().contains(wanted)

at : Tokens.Section -> U64
at = |section| match section {
	Colors => 0
	TextStyles => 1
}

by_bytes : List(U8), List(U8) -> [Before, Same, After]
by_bytes = |a, b| {
	length = a.len().min(b.len())
	var $at = 0.U64
	while $at < length {
		match (a.get($at) ?? 0).order_relative_to(b.get($at) ?? 0) {
			Same => {
				$at = $at + 1
			}
			apart => return apart
		}
	}
	a.len().order_relative_to(b.len())
}

some_rows : List({ key : U64, row : Tokens.Row({}) })
some_rows = Tokens.rows([
	{ section: TextStyles, name: "Body", use: "Reading", look: {} },
	{ section: Colors, name: "Red", use: "Danger", look: {} },
	{ section: Colors, name: "Accent", use: "Emphasis", look: {} },
])

## The keys of the rows as the table shows them.
shown : Str, Tokens.Order -> List(U64)
shown = |search, order| {
	question = Tokens.question(some_rows, search, order)
	some_rows
		.keep_if(|{ row, .. }| Tokens.is_shown(question, row))
		.sort_with(|a, b| Tokens.place(question, a.row).order_relative_to(Tokens.place(question, b.row)))
		.map(|{ key, .. }| key)
}

## Each section starts with its heading, in every order.
expect shown("", AsListed) == [0, 1, 2, 3, 4]

expect shown("", By(Name, Ascending)) == [0, 2, 1, 3, 4]

expect shown("", By(Use, Descending)) == [0, 2, 1, 3, 4]

expect shown("", By(Name, Descending)) == [0, 1, 2, 3, 4]

## A section without a match leaves with its heading.
expect shown(" DANGER ", AsListed) == [0, 1]

expect shown("body", By(Name, Ascending)) == [3, 4]

expect shown("nothing", AsListed) == []
