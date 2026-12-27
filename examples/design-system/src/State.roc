import logic.Catalog
import logic.Palette
import logic.Tokens as TokenRows
import pf.Engine exposing [OrderedTable, Table]
import pf.SystemFacts
import pf.Ui
import time.ClockTime
import time.GregorianDate
import Theme

## What the gallery remembers while it runs. The project of Inputs is here too,
## because a person who comes back from another category wants to go on with it.
## The samples of the others keep their state in their module, and start afresh.
State := [Gallery].{

	## What a row of the table of tokens draws.
	Look : [Fill(Ui.Color), Style(Ui.TextStyle)]

	Token : TokenRows.Row(Look)

	## The size limits of the window to try, by name.
	Limits : [Compact, Standard, AnySize]

	## The look of the window to try.
	Preview : { background : Ui.WindowBackground, title_bar : Ui.WindowTitleBar, limits : Limits }

	usual_preview : Preview
	usual_preview = { background: Opaque, title_bar: Standard, limits: AnySize }

	## The details of a project, which Inputs asks for.
	Project : {
		name : Str,
		client : Str,
		password : Str,
		font : Str,
		tags : List(Str),
		typing : Str,
		notes : Str,
		day : GregorianDate,
		time : ClockTime,
	}

	## The first day that a project can start.
	launch : GregorianDate
	launch = GregorianDate.parse("2027-05-03") ?? crash "A day in the calendar."

	new_project : Project
	new_project = { name: "Harbour", client: "", password: "", font: "SF Pro", tags: ["Poster"], typing: "", notes: "", day: State.launch, time: ClockTime.parse("09:30:00") ?? crash "A time of day." }

	store = Engine.store(
		State.Gallery,
		{
			category: Engine.cell(Collections),
			search: Engine.cell(""),
			are_samples_on: Engine.cell(Bool.True),
			scheme: Engine.cell(FollowSystem),
			theme: Engine.cell(System),
			tokens: Engine.selectable_table({
				rows: Table.empty({}),
				selectable: |_, row| match row {
					Heading(_) => Bool.False
					Item(_) => Bool.True
				},
			}),
			token_search: Engine.cell(""),
			token_sort: Engine.cell(Unsorted),
			colors: Engine.selectable_ordered_table({ rows: OrderedTable.empty({}), selectable: |_, _| Bool.True }),
			other_lines: Engine.cell([]),
			history: Engine.cell(Palette.History.none),
			layout: Engine.cell(AsList),
			said: Engine.cell(""),
			facts: Engine.cell(SystemFacts.usual),
			project: Engine.cell(State.new_project),
			preview: Engine.cell(State.usual_preview),
			saved_preview: Engine.cell(State.usual_preview),
			is_preview_open: Engine.cell(Bool.False),
			preview_state: Engine.cell(Normal),
			copying: Engine.outbox_cell({}),
			leaving: Engine.outbox_cell({}),
		}.Engine.Cells,
	)

	# TODO(open-top-level)
	## Views and handlers read and write the store through these. Give every cell
	## its type here, because an empty list or a tag leaves the type open, and Roc
	## then builds the whole store again at each reference to `cells`.
	cells : {
		category : Engine.Cell(_, Catalog.Category),
		search : Engine.Cell(_, Str),
		are_samples_on : Engine.Cell(_, Bool),
		scheme : Engine.Cell(_, Ui.WindowScheme),
		theme : Engine.Cell(_, Theme.Name),
		tokens : Engine.SelectableTable(_, U64, Token),
		token_search : Engine.Cell(_, Str),
		token_sort : Engine.Cell(_, Ui.ColumnSort),
		colors : Engine.SelectableOrderedTable(_, U64, Palette.Color),
		other_lines : Engine.Cell(_, List(Str)),
		history : Engine.Cell(_, Palette.History),
		layout : Engine.Cell(_, [AsList, AsTiles]),
		said : Engine.Cell(_, Str),
		facts : Engine.Cell(_, SystemFacts),
		project : Engine.Cell(_, Project),
		preview : Engine.Cell(_, Preview),
		saved_preview : Engine.Cell(_, Preview),
		is_preview_open : Engine.Cell(_, Bool),
		preview_state : Engine.Cell(_, Ui.WindowState),
		copying : Engine.OutboxCell(_, Str),
		leaving : Engine.OutboxCell(_, Engine.Command),
	}
	cells = State.store.cells()

	## Show another category. What was said about the last one is over.
	show : Catalog.Category -> List(Engine.Write(_))
	show = |category| [State.cells.category.set(category), State.cells.said.set("")]

	limits_word : Limits -> Str
	limits_word = |limits| match limits {
		Compact => "compact"
		Standard => "standard"
		AnySize => "any"
	}

	limits_from : Str -> Try(Limits, [UnknownLimits(Str)])
	limits_from = |word| match word {
		"compact" => Ok(Compact)
		"standard" => Ok(Standard)
		"any" => Ok(AnySize)
		_ => Err(UnknownLimits(word))
	}

	## The look in three words, for the storage of the app.
	preview_to_text : Preview -> Str
	preview_to_text = |{ background, title_bar, limits }| Str.join_with([Ui.encode_window_background(background), Ui.encode_window_title_bar(title_bar), State.limits_word(limits)], " ")

	## A word that this version doesn't know gives the usual choice.
	preview_from_text : Str -> Preview
	preview_from_text = |text| match text.split_on(" ") {
		[background, title_bar, limits] => {
			background: Ui.decode_window_background(background) ?? State.usual_preview.background,
			title_bar: Ui.decode_window_title_bar(title_bar) ?? State.usual_preview.title_bar,
			limits: State.limits_from(limits) ?? State.usual_preview.limits,
		}
		_ => State.usual_preview
	}
}

## A look comes back as it was saved, and a word from another version gives the
## usual choice for its part alone.
expect {
	look = { background: Material(Sidebar), title_bar: OverContent, limits: Compact }
	State.preview_from_text(State.preview_to_text(look)) == look
		and State.preview_from_text("glass over-content compact") == { ..look, background: Opaque }
		and State.preview_from_text("") == State.usual_preview
}
