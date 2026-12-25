## A gallery of the controls that a Mac app can use. Choose a category to try its
## controls, in light and dark and at each size, and keep a palette of colours.
## Start at main for the window. Each category is a module that reads from top to
## bottom, and the logic package describes the controls.
app [grants, main] {
	logic: "../logic/main.roc",
	pf: platform "../../../platform/main.roc",
	time: "https://github.com/lukewilliamboswell/roc-time/releases/download/0.6.1/roc-time-BXJSgpnY5WHHL3ww6LnqE4M8K3uYU8p9G5bvvn2pdQAb.tar.zst",
}
import logic.Catalog
import logic.Palette
import pf.App
import pf.Clipboard
import pf.Engine exposing [Elem, OrderedTable, Signal]
import pf.Grants
import pf.SystemFacts
import pf.Ui
import Appearance
import Banner
import Buttons
import Collections
import Feedback
import Inputs
import Layout
import Samples
import Selection
import State
import Theme
import Tokens

## Copy puts a colour or the name of a token on the clipboard. The gallery reads no
## file and no network.
grants = Grants.use([Grants.clipboard])

expect Grants.check(grants) == Ok({})

main : Engine.Program(_)
main = Engine.program_store({ storage_keys: ["palette", "scheme", "theme", "preview"], media: SystemFacts.queries }, start, |_boot| view())

## The palette, the theme and the appearance come back as the person left them.
start : Engine.Boot -> Engine.Store(_, _)
start = |boot| {
	palette = Engine.boot_storage(boot, "palette").map_ok(Palette.from_text) ?? { colors: Palette.starting, others: [] }
	preview = State.preview_from_text(Engine.boot_storage(boot, "preview") ?? "")
	State.store
		.sending([
			State.cells.leaving.sent_by(Engine.on_post(|command| [Engine.command(command)], Engine.ignore({}))),
			State.cells.copying.sent_by(
				Engine.on_post(
					|text| [Clipboard.copy_text(text)],
					Engine.react(
						|text, answer| match answer {
							Ok({}) => [State.cells.said.set("Copied ${text}")]
							Err(_) => [State.cells.said.set("${text} could not be copied. Try again.")]
						},
					),
				),
			),
		])
		.with_initial(State.cells.tokens.rows, Tokens.table)
		.with_initial(State.cells.colors.rows, OrderedTable.from_list(palette.colors) ?? OrderedTable.empty({}))
		.with_initial(State.cells.other_lines, palette.others)
		.with_initial(State.cells.scheme, Ui.decode_window_scheme(Engine.boot_storage(boot, "scheme") ?? "") ?? FollowSystem)
		.with_initial(State.cells.theme, Theme.from_word(Engine.boot_storage(boot, "theme") ?? "") ?? System)
		.with_initial(State.cells.preview, preview)
		.with_initial(State.cells.saved_preview, preview)
		.with_initial(State.cells.facts, SystemFacts.at_boot(boot) ?? SystemFacts.usual)
}

view : () -> Elem(Engine.StoreRoot(_))
view = || Ui.windows([
	Ui.window(
		{
			title: Engine.const(AppTitle),
			subtitle: State.cells.category.signal().map(|category| Catalog.about(category).title),
			startup: { size: Size({ width: 1180, height: 760 }) },
			frame: Remember("gallery"),
			min_size: Engine.const(Constrained({ width: Points(900), height: Points(600) })),
			appearance: State.cells.scheme.signal().map2(State.cells.theme.signal(), |scheme, theme| Ui.WindowAppearance.{ scheme, background: Theme.named(theme).window }),
			status_bar: StatusBar(in_design(status_bar())),
			close: Handle(Engine.handle(|_| [State.cells.leaving.post(App.quit())])),
		},
		in_design(
			Ui.panes(
				{
					sidebar: Pane({ width: Between({ min: 190, max: 300 }), background: State.cells.theme.signal().map(|name| Theme.named(name).sidebar) }, sidebar()),
					inspector: Pane({ width: Between({ min: 220, max: 340 }) }, inspector()),
					remember: Remember("gallery"),
				},
				content(),
			),
		),
	),
	Engine.when(State.cells.is_preview_open.signal(), Appearance.window, Ui.empty),
	Engine.selected_in_ordered(State.cells.colors, { query: Engine.const({}), keep: Collections.every_color }, |{ only, .. }| menus(only)),
	saves("palette", State.cells.colors.rows.signal().map2(State.cells.other_lines.signal(), |table, others| Palette.to_text({ colors: table.to_list(), others }))),
	saves("scheme", State.cells.scheme.signal().map(Ui.encode_window_scheme)),
	saves("theme", State.cells.theme.signal().map(Theme.word)),
	saves("preview", State.cells.saved_preview.signal().map(State.preview_to_text)),
	# The settings of the system can change while the app runs.
	Engine.watch(
		Engine.const({}),
		|_| SystemFacts.changes(),
		Engine.react(
			|_, heard| match heard {
				Ok(change) => [State.cells.facts.update(|facts| facts.apply(change))]
				Err(_) => []
			},
		),
	),
])

## All texts and controls of a part in the design of the theme.
in_design : Elem(Engine.StoreRoot(_)) -> Elem(Engine.StoreRoot(_))
in_design = |part| Ui.font({ design: State.cells.theme.signal().map(|name| Theme.named(name).design) }, part)

## Keep a text between launches, once for each change.
saves : Str, Signal(Engine.StoreRoot(_), Str) -> Elem(Engine.StoreRoot(_))
saves = |key, text| Engine.watch_changes(text, |value| [Engine.command(Engine.storage_set(Local, { key, value }))], Engine.ignore({}))

## The categories that answer the search, with the controls that do under each.
## The app keeps which one is chosen, so there is always one.
sidebar : () -> Elem(Engine.StoreRoot(_))
sidebar = || {
	found = State.cells.search.signal().map(Catalog.search)
	Engine.when(
		found.map(|entries| entries.is_empty()),
		|| Ui.vstack({ padding: All(16), width: Fill }, [Samples.text(State.cells.search.signal().map(|typed| "No control matches “${typed.trim()}”."), |theme| { ..theme.type.quiet, overflow: Wrap, width: Fill })]),
		|| Samples.themed(
			|theme| Ui.list(
				{ label: "Categories", style: SourceList, tint: theme.rows.tint, selection_shape: theme.rows.selection, min_row_height: theme.rows.least_height, focus_name: Named("categories"), width: Fill, height: Fill },
				Engine.each(
					found.map(|entries| Engine.Rows.distinct(entries, |{ entry, .. }| entry.title)),
					|line| {
						item = line.item()
						Ui.row(
							{
								selected: item.map2(State.cells.category.signal(), |{ entry, .. }, chosen| if (entry.category == chosen) Selected else Unselected),
								on_select: Engine.handle_by(item, |{ entry, .. }, _| State.show(entry.category)),
							},
							[
								Engine.switch(item.map(|{ entry, .. }| entry.category), Catalog.all, |shown| Ui.image_s(Catalog.about(shown).symbol, State.cells.theme.signal().map(|name| { color: Theme.named(name).at(Catalog.place(shown)).palette.symbol }))),
								Ui.text(item.map(|{ entry, .. }| entry.title), {}),
								Ui.text(item.map(|{ matching, .. }| Str.join_with(matching, ", ")), { ..Theme.in_row.quiet, style: Caption1 }),
							],
						)
					},
				),
			),
		),
	)
}

## The title of the category above its samples, under the toolbar.
content : () -> Elem(Engine.StoreRoot(_))
content = || {
	category = State.cells.category.signal()
	about = category.map(Catalog.about)
	samples = Ui.vstack_s(
		State.cells.theme.signal().map(
			|name| {
				{ page, .. } = Theme.named(name).space
				Ui.VStackProps.{ align: Fill, width: Fill, height: Fill, spacing: 0, padding: Each({ top: page.top }) }
			},
		),
		[
			toolbar(),
			Samples.at_edges(
				Above,
				[
					Samples.themed(
						|theme| match theme.banner {
							NoBanner => page_title(theme, about)
							Banner(props) => Ui.overlay({ sized_by: Foreground, vertical: Fill, padding: Zero, width: Fill }, Banner.view(props), page_title(theme, about))
						},
					),
				],
			),
			# Only the shown category is on the page.
			Engine.switch(
				category,
				Catalog.all,
				|shown| match shown {
					Appearance => Appearance.view()
					Buttons => Buttons.view()
					Selection => Selection.view()
					Inputs => Inputs.view()
					Collections => Samples.tool_page(Whole, Collections.view())
					Layout => Layout.view()
					Feedback => Feedback.view()
					Tokens => Ui.scroll({ width: Fill, height: Fill }, Samples.tool_page(Flowing, Tokens.view()))
				},
			),
		],
	)
	Ui.box_s(State.cells.theme.signal().map(|name| Theme.named(name).desk), samples)
}

page_title = |theme, about| Ui.box(
	theme.header,
	Ui.vstack(
		{ spacing: 4, align: Fill, width: Fill },
		[
			Ui.text(about.map(|{ title, .. }| title), theme.type.title),
			Ui.text(about.map(|{ summary, .. }| summary), theme.type.summary),
		],
	),
)

toolbar : () -> Elem(Engine.StoreRoot(_))
toolbar = || Ui.toolbar(
	{},
	[
		Ui.toolbar_toggle_sidebar(),
		Ui.toolbar_sidebar_separator(),
		Ui.toolbar_flexible_space(),
		Ui.toolbar_menu("Theme", { key: "theme", icon: Symbol("paintbrush"), items: themes() }),
		Ui.toolbar_menu("Appearance", { key: "appearance", icon: Symbol("circle.lefthalf.filled"), items: schemes() }),
		Ui.toolbar_search(
			State.cells.search.signal(),
			{
				label: "Search controls",
				placeholder: "Control or builder",
				on_input: Engine.handle(|typed| [State.cells.search.set(typed)]),
				on_submit: Handled(Engine.handle_by(State.cells.search.signal(), |typed, _| Catalog.first_match(typed).map_ok(State.show) ?? [])),
			},
		),
		Ui.toolbar_inspector_separator(),
		Ui.toolbar_toggle_inspector(),
	],
)

## The View menu and the toolbar have the same choices.
themes : () -> List(Elem(ctx))
	where [ctx.store : () -> Engine.Reach(ctx, _)]
themes = || Theme.names.map(
	|name| Ui.menu_toggle(Engine.const(Theme.word(name)), { checked: State.cells.theme.signal().map(|now| now == name), on_toggle: Engine.handle(|_| [State.cells.theme.set(name)]) }),
)

schemes : () -> List(Elem(ctx))
	where [ctx.store : () -> Engine.Reach(ctx, _)]
schemes = || [("System", FollowSystem), ("Light", Light), ("Dark", Dark)].map(
	|(title, scheme)| Ui.menu_toggle(Engine.const(title), { checked: State.cells.scheme.signal().map(|now| now == scheme), on_toggle: Engine.handle(|_| [State.cells.scheme.set(scheme)]) }),
)

## The commands of the palette are here too, for the keyboard and for VoiceOver.
menus : Signal(ctx, [One(U64), NotOne]) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
menus = |only| Ui.menu_bar(
	{ view: [Ui.menu("Theme", themes()), Ui.menu("Appearance", schemes())] },
	[
		Ui.menu("Palette", Collections.commands(only)),
		Ui.menu(
			"Category",
			Catalog.entries.map_with_index(
				|{ category, title, .. }, index| Ui.menu_toggle(
					Engine.const(title),
					{
						checked: State.cells.category.signal().map(|chosen| chosen == category),
						on_toggle: Engine.handle(|_| State.show(category)),
						key: Key(Ui.command_key((index + 1).to_str())),
					},
				),
			),
		),
	],
)

## When to use each control of the category. The setting above turns its samples off, to
## see how a control looks when it can't be used.
inspector : () -> Elem(Engine.StoreRoot(_))
inspector = || Ui.vstack(
	{ align: Fill, width: Fill, height: Fill, spacing: 16, padding: All(16) },
	[
		Samples.themed(|theme| Samples.setting(theme, "Samples enabled", { checked: State.cells.are_samples_on.signal(), enabled: State.cells.category.signal().map(Catalog.has_samples), on_change: Engine.handle(|on| [State.cells.are_samples_on.set(on)]) })),
		Ui.divider(),
		Ui.scroll(
			{ width: Fill, height: Fill },
			Ui.vstack(
				{ align: Fill, width: Fill, spacing: 14 },
				[
					Engine.each(
						State.cells.category.signal().map(|category| Engine.Rows.distinct(Catalog.about(category).controls, |{ builder, .. }| builder)),
						|line| Ui.vstack(
							{ align: Fill, width: Fill, spacing: 2 },
							[
								Samples.text(line.item().map(|{ name, .. }| name), |theme| theme.type.name),
								Samples.text(line.item().map(|{ builder, .. }| "Ui.${builder}"), |theme| theme.type.code),
								Samples.text(line.item().map(|{ use, .. }| use), |theme| { ..theme.type.body, overflow: Wrap, width: Fill }),
							],
						),
					),
				],
			),
		),
	],
)

status_bar : () -> Elem(Engine.StoreRoot(_))
status_bar = || {
	quiet = |theme| theme.type.caption
	Ui.hstack(
		{ width: Fill },
		[
			Samples.text(
				State.cells.category.signal().map(
					|category| match Catalog.about(category).controls.len() {
						1 => "1 control"
						many => "${many.to_str()} controls"
					},
				),
				quiet,
			),
			Ui.spacer(),
			Samples.text(
				State.cells.scheme.signal().map2(
					State.cells.theme.signal(),
					|scheme, theme| {
						shown = match scheme {
							FollowSystem => "Light or dark as the system"
							Light => "Light"
							Dark => "Dark"
						}
						if (theme == System) shown else "${Theme.word(theme)}. ${shown}"
					},
				),
				quiet,
			),
		],
	)
}
