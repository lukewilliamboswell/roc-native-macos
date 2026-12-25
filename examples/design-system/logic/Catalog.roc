## The eight categories of the gallery, and what each control in them is for.
## The sidebar, the search, the inspector and the tree of all controls read
## this list, so a control is described once.
Catalog := [].{

	Category : [Appearance, Buttons, Selection, Inputs, Collections, Layout, Feedback, Tokens]

	## A control, the name of its builder in `Ui`, and when to choose it.
	Control : { name : Str, builder : Str, use : Str }

	Entry : { category : Category, title : Str, symbol : Str, summary : Str, controls : List(Control) }

	## The categories in the order of the sidebar.
	all : List(Category)
	all = [Appearance, Buttons, Selection, Inputs, Collections, Layout, Feedback, Tokens]

	## Where a category stands in the sidebar, from 0.
	place : Category -> U64
	place = |category| Catalog.all.find_first_index(|other| other == category) ?? 0

	entries : List(Entry)
	entries = Catalog.all.map(Catalog.about)

	about : Category -> Entry
	about = |category| match category {
		Appearance => {
			category,
			title: "Appearance",
			symbol: "macwindow",
			summary: "Choose the colours, the material and the title bar of a window.",
			controls: [
				{ name: "Window", builder: "window", use: "Holds a task of its own. Let the system choose light or dark unless the content needs one of them." },
				{ name: "Sidebar and inspector", builder: "panes", use: "Stand beside the content of a window. This gallery has the categories in one and these notes in the other." },
				{ name: "Toolbar", builder: "toolbar", use: "Holds the commands that a window needs most, at its top. The search of the gallery is in one." },
				{ name: "Menu bar", builder: "menu_bar", use: "Holds every command of the app, with its key. See Palette and Category at the top of the screen." },
			],
		}
		Buttons => {
			category,
			title: "Buttons",
			symbol: "button.horizontal",
			summary: "Start an action, or offer several in a menu.",
			controls: [
				{ name: "Button", builder: "button", use: "Starts an action at once. Give a window one default button, and name it with a verb." },
				{ name: "Menu button", builder: "menu_button", use: "Offers a few related actions where they apply." },
				{ name: "Context menu", builder: "context_menu", use: "Repeats the commands for one item. Nobody sees it, so offer them elsewhere too." },
				{ name: "Link", builder: "link", use: "Opens a page or a document. Use a button for an action." },
				{ name: "Tooltip", builder: "tooltip", use: "Names a button that shows only a symbol." },
			],
		}
		Selection => {
			category,
			title: "Selection",
			symbol: "checklist",
			summary: "Choose between options, or set a value in a range.",
			controls: [
				{ name: "Checkbox", builder: "checkbox", use: "Turns one of several independent options on or off." },
				{ name: "Switch", builder: "toggle_switch", use: "Turns a setting on or off that applies at once and matters more than a checkbox." },
				{ name: "Radio buttons", builder: "radio_group", use: "Shows two to five choices, of which one is taken." },
				{ name: "Segmented control", builder: "segmented", use: "Switches between a few views or modes with short names." },
				{ name: "Pop-up menu", builder: "dropdown", use: "Takes one of many choices in little space." },
				{ name: "Slider", builder: "slider", use: "Sets a value whose effect a person sees at once. Add marks when only some values make sense." },
				{ name: "Stepper", builder: "stepper", use: "Changes a small number by one beside the number itself." },
				{ name: "Level indicator", builder: "level_indicator", use: "Shows how much there is of something, or a rating." },
			],
		}
		Inputs => {
			category,
			title: "Inputs",
			symbol: "character.cursor.ibeam",
			summary: "Take text, passwords, dates and times.",
			controls: [
				{ name: "Text field", builder: "text_field", use: "Takes one line. Say what is wrong beside it while the person types." },
				{ name: "Secure field", builder: "secure_field", use: "Takes a password, and hides it." },
				{ name: "Combo box", builder: "combo_box", use: "Takes any text, and suggests the usual ones." },
				{ name: "Token field", builder: "token_field", use: "Takes several short words, such as tags or people." },
				{ name: "Text area", builder: "text_area", use: "Takes several lines, with undo of its own." },
				{ name: "Date picker", builder: "date_picker", use: "Takes a day, in a field or a calendar." },
				{ name: "Time picker", builder: "time_picker", use: "Takes a time of day in the person’s own format." },
			],
		}
		Collections => {
			category,
			title: "Collections",
			symbol: "square.grid.2x2",
			summary: "Keep a palette of your own, and find each control in a tree.",
			controls: [
				{ name: "List in an order", builder: "ordered_list", use: "Shows rows in the order that the person gave them." },
				{ name: "List or table", builder: "table_list", use: "Shows rows that the app sorts and filters." },
				{ name: "Tiles", builder: "tiles", use: "Shows items that a person knows by sight." },
				{ name: "Outline", builder: "outline", use: "Shows a tree whose branches open and close." },
				{ name: "Editable text", builder: "editable_text", use: "Renames an item where it stands. Return keeps the name and Escape gives it up." },
				{ name: "Colour well", builder: "color_well", use: "Takes a colour from the system’s colour panel." },
			],
		}
		Layout => {
			category,
			title: "Layout",
			symbol: "rectangle.split.3x1",
			summary: "Arrange controls so that they stay readable in any window.",
			controls: [
				{ name: "Split view", builder: "split", use: "Puts two panes side by side, and lets the person divide the space." },
				{ name: "Form", builder: "form_grid", use: "Aligns labels and controls in columns, as settings do." },
				{ name: "Group box", builder: "group_box", use: "Holds a few controls that belong together, under a title." },
				{ name: "Disclosure", builder: "disclosure", use: "Hides what few people need until they ask for it." },
				{ name: "Tabs", builder: "tabs", use: "Shows one of a few pages of the same kind." },
				{ name: "Flow", builder: "wrap", use: "Continues on the next line when the window is narrow." },
				{ name: "Grid", builder: "grid", use: "Gives every item the same width in as many columns as fit." },
				{ name: "Scroll area", builder: "scroll", use: "Shows a part of something larger than its space." },
			],
		}
		Feedback => {
			category,
			title: "Feedback",
			symbol: "bubble.left.and.exclamationmark.bubble.right",
			summary: "Say what happens, and ask before something is lost.",
			controls: [
				{ name: "Progress bar", builder: "progress_bar", use: "Shows how far long work is, or that it goes on." },
				{ name: "Spinner", builder: "progress_spinner", use: "Shows short work of unknown length in little space." },
				{ name: "Popover", builder: "popover", use: "Shows a few details beside the control that they belong to." },
				{ name: "Sheet", builder: "sheet", use: "Asks for something that this window needs before it goes on." },
				{ name: "Alert", builder: "alert", use: "Warns about something that can’t be undone. Use it rarely." },
				{ name: "Status text", builder: "status_text", use: "Shows a result, and VoiceOver says it." },
			],
		}
		Tokens => {
			category,
			title: "Tokens",
			symbol: "swatchpalette",
			summary: "Find the system’s colours and text styles, see its font and symbols in each look, and compare the four sizes of a control.",
			controls: [
				{ name: "Search field", builder: "search_field", use: "Narrows what is shown while the person types." },
				{ name: "Text", builder: "text", use: "Has a style of the system instead of a size, so that it stays in proportion to other apps. Choose a rounded or serif design for a title or a large number." },
				{ name: "Box", builder: "box", use: "Fills an area with a colour of the system, which follows light and dark." },
				{ name: "Symbol", builder: "image", use: "Draws one of Apple’s symbols in the size of the text beside it, in one colour or in several." },
			],
		}
	}

	## A category that answers a search, with the names of its controls that do.
	Found : { entry : Entry, matching : List(Str) }

	## Every category for an empty search. Otherwise those whose title contains the
	## text, or that have a control with the text in its name or its builder's name.
	search : Str -> List(Found)
	search = |typed| {
		wanted = typed.trim().with_ascii_lowercased()
		if (wanted.is_empty()) Catalog.entries.map(|found| { entry: found, matching: [] }) else Catalog.entries.keep_oks(
			|entry| {
				says = |text| text.with_ascii_lowercased().contains(wanted)
				matching = entry.controls.keep_if(|{ name, builder, .. }| says(name) or says(builder)).map(|{ name, .. }| name)
				if (says(entry.title) or !matching.is_empty()) Ok({ entry, matching }) else Err(Elsewhere)
			},
		)
	}

	## The tree and the palette, and the settings of a window, are no samples that
	## can be off.
	has_samples : Category -> Bool
	has_samples = |category| category != Collections and category != Appearance

	first_match : Str -> Try(Category, [NoMatch])
	first_match = |typed| if (typed.trim().is_empty()) Err(NoMatch) else Catalog.search(typed).first().map_ok(|{ entry, .. }| entry.category).map_err(|_| NoMatch)
}

## An empty search finds everything, and names no control.
expect Catalog.search("  ").map(|{ entry, .. }| entry.category) == Catalog.all

## A search looks at the names of the controls and of their builders.
expect Catalog.search("SLIDER").map(|{ entry, matching }| (entry.category, matching)) == [(Selection, ["Slider"])]

expect Catalog.first_match("toggle_switch") == Ok(Selection)

expect Catalog.first_match("toolbar") == Ok(Appearance) and Catalog.first_match("search field") == Ok(Tokens)

expect Catalog.first_match("tokens") == Ok(Tokens)

expect Catalog.first_match("") == Err(NoMatch) and Catalog.first_match("carousel") == Err(NoMatch)

## Each control is in one category, and has a use.
expect {
	builders = Catalog.entries.map(|{ controls, .. }| controls).join()
	names = builders.fold(Set.empty(), |seen, { builder, .. }| seen.insert(builder))
	names.len() == builders.len() and builders.all(|{ use, .. }| use.ends_with("."))
}
