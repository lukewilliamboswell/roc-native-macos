app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.Engine
import pf.ProgramCore
import pf.Ui
import pf.UiWords
import star.Fuzz
import star.Star

Item : { title : Str, style : U8 }

Input : { items : List(Item), custom : U8 }

target = Star.suite([
	Fuzz.target_with({
		name: "toolbar",
		generator: { items: Fuzz.list({ title: Fuzz.str, style: Fuzz.u8 }.Fuzz, 20), custom: Fuzz.u8 }.Fuzz,
		test: |sample| if (toolbar_preserved(sample)) Fuzz.keep else crash "Toolbar order, command attributes, key equivalents or display words changed.",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "empty toolbar", revision: "1", make: || { items: [], custom: 0 } }),
			Fuzz.example({ name: "commands and spaces", revision: "1", make: || { items: [{ title: "New", style: 0 }, { title: "", style: 2 }, { title: "", style: 3 }, { title: "By City", style: 5 }, { title: "開く", style: 4 }], custom: 14 } }),
		],
	}),
	Fuzz.target_with({
		name: "menu tree",
		generator: { items: Fuzz.list({ title: Fuzz.str, style: Fuzz.u8 }.Fuzz, 20), custom: Fuzz.u8 }.Fuzz,
		test: |sample| if (preserved(sample)) Fuzz.keep else crash "A menu mount changed the declared tree or key equivalents.",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "empty", revision: "1", make: || { items: [], custom: 0 } }),
			Fuzz.example({
				name: "all-controls",
				revision: "1",
				make: || {
					custom: 4,
					items: [
						{ title: "開く", style: 0 },
						{ title: "Open", style: 1 },
						{ title: "🌿", style: 2 },
						{ title: "line\nbreak", style: 3 },
						{ title: "Nested", style: 4 },
						{ title: "Again", style: 5 },
						{ title: "", style: 6 },
					],
				},
			}),
		],
	}),
])

menus : Input -> Engine.Elem(Engine.Root)
menus = |sample| {
	items = sample.items.map(element)
	custom = List.repeat("Tools", sample.custom.to_u64() % 5).map(|title| Ui.menu(Engine.const(title), items))
	Ui.menu_bar({ application: items, file: items, edit: items, view: items, window: items, help: items }, custom)
}

# TODO(omitted-signals)
element : Item -> Engine.Elem(Engine.Root)
element = |{ title, style }| {
	label = Engine.const(title)
	run = Engine.handle(|_| [])
	match style % 7 {
		0 => Ui.menu_action({ title: label, enabled: Engine.const(Bool.True), on_run: run })
		1 => Ui.menu_action({ title: label, enabled: Engine.const(Bool.True), on_run: run, key: Key(Ui.command_key("n")) })
		2 => Ui.menu_toggle(label, { enabled: Engine.const(Bool.True), checked: Engine.const(Bool.True), on_toggle: Engine.handle(|_| []) })
		3 => Ui.menu_toggle(label, { enabled: Engine.const(Bool.True), checked: Engine.const(Bool.False), on_toggle: Engine.handle(|_| []), key: Key(Ui.plain_key("F12")) })
		4 => Ui.menu_separator()
		5 => Ui.menu(label, [Ui.menu_separator()])
		_ => Ui.menu(label, [Ui.menu("Inner", [Ui.menu("Deep", [Ui.menu_action({ title: label, enabled: Engine.const(Bool.True), on_run: run })])])])
	}
}

preserved : Input -> Bool
preserved = |sample| {
	(_, commands, _) = (ProgramCore.driver(Engine.program(|| menus(sample))).init)([])
	decode(commands) == expected(sample)
}

Node : { depth : U64, name : Str, slot : Str, title : Str, key : Str, checked : Str, identity : Str, icon : Str, enabled : Str, style : Str, display : Str, listener : Str }

node : U64, Str -> Node
node = |depth, name| { depth, name, slot: "", title: "", key: "", checked: "", identity: "", icon: "", enabled: "", style: "", display: "", listener: "" }

## A builder sends no word for a prop that is the usual one, so it is empty here.
expected : Input -> List(Node)
expected = |sample| {
	items = sample.items.fold(
		[],
		|nodes, { title, style }| {
			action = { ..node(2, "ui-menu-item"), title, listener: "select" }
			menu = { ..node(2, "ui-menu"), title }
			added = match style % 7 {
				0 => [action]
				1 => [{ ..action, key: "pa----P1:n" }]
				2 => [{ ..action, checked: "true", listener: "change" }]
				3 => [{ ..action, checked: "false", listener: "change", key: "pa-----3:F12" }]
				4 => [node(2, "ui-menu-separator")]
				5 => [menu, node(3, "ui-menu-separator")]
				_ => [menu, { ..node(3, "ui-menu"), title: "Inner" }, { ..node(4, "ui-menu"), title: "Deep" }, { ..action, depth: 5 }]
			}
			nodes.concat(added)
		},
	)
	slots = ["app", "file", "edit", "view", "window", "help"].map(|slot| { ..node(1, "ui-menu"), slot })
	custom = List.repeat({ ..node(1, "ui-menu"), title: "Tools" }, sample.custom.to_u64() % 5)
	slots.concat(custom).fold([node(0, "ui-menu-bar")], |nodes, menu| nodes.append(menu).concat(items))
}

toolbar_command : Item -> Ui.Command(Engine.Root)
toolbar_command = |item| {
	title: Engine.const(item.title),
	enabled: Engine.const(item.style % 8 < 4),
	icon: Symbol("plus"),
	on_run: Engine.handle(|_| []),
	key: Key(Ui.command_key("n")),
}

toolbar_element : Item, U64 -> Engine.Elem(Engine.Root)
toolbar_element = |item, index| {
	key = "${index.to_str()}:${item.title}"
	command = toolbar_command(item)
	match item.style % 4 {
		0 => Ui.toolbar_button(command, { key: key })
		1 => Ui.toolbar_menu(command.title, { key, enabled: command.enabled, icon: command.icon, items: [Ui.menu_action(command)] })
		2 => Ui.toolbar_space()
		_ => Ui.toolbar_flexible_space()
	}
}

toolbar_preserved : Input -> Bool
toolbar_preserved = |sample| {
	style = match sample.custom % 4 {
		0 => Automatic
		1 => Unified
		2 => UnifiedCompact
		_ => Expanded
	}
	display = match (sample.custom // 4) % 4 {
		0 => Standard
		1 => IconOnly
		2 => IconAndLabel
		_ => LabelOnly
	}
	style_word = Ui.encode_toolbar_style(style)
	display_word = Ui.encode_toolbar_display(display)
	if Ui.decode_toolbar_style(style_word) != Ok(style) or Ui.decode_toolbar_display(display_word) != Ok(display) or Ui.decode_toolbar_style(display_word) != Err(UnknownToolbarStyle(display_word)) or Ui.decode_toolbar_display(style_word) != Err(UnknownToolbarDisplay(style_word)) {
		return Bool.False
	}
	(_, batch, _) = (ProgramCore.driver(Engine.program(|| Ui.toolbar({ style, display }, sample.items.map_with_index(toolbar_element)))).init)([])
	var $wanted = [{ ..node(0, "ui-toolbar"), style: if (style == Automatic) "" else style_word, display: if (display == Standard) "" else display_word }]
	var $index = 0.U64
	for item in sample.items {
		identity = "${$index.to_str()}:${item.title}"
		title = item.title
		enabled = if (item.style % 8 < 4) "" else "false"
		command = { ..node(1, "ui-toolbar-item"), identity, title, enabled, icon: "symbol:plus", listener: "select" }
		added = match item.style % 4 {
			0 => [command]
			1 => [
				{ ..command, name: "ui-toolbar-menu", listener: "" },
				{ ..node(2, "ui-menu"), title },
				{ ..command, depth: 3, name: "ui-menu-item", identity: "", key: "pa----P1:n" },
			]
			2 => [node(1, "ui-toolbar-space")]
			_ => [node(1, "ui-toolbar-flexible-space")]
		}
		$wanted = $wanted.concat(added)
		$index = $index + 1
	}
	decode(batch) == $wanted
}

# The static menu builders use ELEM, ATTR, LISTEN, and PROP records. Read
# their byte lengths, so a title can itself contain a wire-looking string.
decode : List(U8) -> List(Node)
decode = |bytes| {
	var $at = 1
	var $nodes = Dict.empty()
	var $ids = []
	while $at < bytes.len() {
		op = byte(bytes, $at)
		$at = $at + 1
		match op {
			8 => {
				id = u32(bytes, $at)
				parent = u32(bytes, $at + 4)
				tag = name_at(bytes, $at + 12)
				depth = if (parent == 0) 0 else ($nodes.get(parent) ?? crash "Unknown menu parent.").depth + 1
				$nodes = $nodes.insert(id, node(depth, tag.word))
				$ids = $ids.append(id)
				$at = tag.next + 1
			}
			9 => {
				id = u32(bytes, $at)
				attr = name_at(bytes, $at + 4)
				value = str_at(bytes, attr.next + 1)
				old = $nodes.get(id) ?? crash "Unknown menu attribute target."
				$nodes = $nodes.insert(
					id,
					match attr.word {
						"title" => { ..old, title: value.word }
						"slot" => { ..old, slot: value.word }
						"checked" => { ..old, checked: value.word }
						"enabled" => { ..old, enabled: value.word }
						"icon" => { ..old, icon: value.word }
						"key" => { ..old, identity: value.word }
						"style" => { ..old, style: value.word }
						"display" => { ..old, display: value.word }
						_ => old
					},
				)
				$at = value.next
			}
			11 => {
				id = u32(bytes, $at)
				listener = str_at(bytes, $at + 8)
				if listener.word == "select" or listener.word == "change" {
					old = $nodes.get(id) ?? crash "Unknown command target."
					$nodes = $nodes.insert(id, { ..old, listener: listener.word })
				}
				$at = listener.next + 5
			}
			21 => {
				id = u32(bytes, $at)
				property = byte(bytes, $at + 4)
				value = str_at(bytes, $at + 5)
				old = $nodes.get(id) ?? crash "Unknown menu property target."
				if property != 4 or UiWords.decode_menu_keymap(value.word).is_err() {
					crash "Invalid menu keymap property."
				}
				$nodes = $nodes.insert(id, { ..old, key: value.word })
				$at = value.next
			}
			_ => crash "Unexpected menu command ${op.to_str()}."
		}
	}
	$ids.map(|id| $nodes.get(id) ?? crash "Lost menu node.")
}

byte : List(U8), U64 -> U8
byte = |bytes, at| bytes.get(at) ?? crash "Truncated menu command."

u32 : List(U8), U64 -> U64
u32 = |bytes, at|
	byte(bytes, at).to_u64() + byte(bytes, at + 1).to_u64() * 256
		+ byte(bytes, at + 2).to_u64() * 65536 + byte(bytes, at + 3).to_u64() * 16777216

str_at : List(U8), U64 -> { word : Str, next : U64 }
str_at = |bytes, at| {
	length = u32(bytes, at)
	start = at + 4
	{ word: Str.from_utf8(bytes.sublist({ start, len: length })) ?? crash "Invalid menu text.", next: start + length }
}

name_at : List(U8), U64 -> { word : Str, next : U64 }
name_at = |bytes, at| {
	start = at + 1
	prefix = str_at(bytes, if (byte(bytes, at) == 4) str_at(bytes, start).next else start)
	str_at(bytes, prefix.next)
}

## The pure mount must preserve all four declarations and both key shapes.
expect preserved({
	custom: 4,
	items: [
		{ title: "開く", style: 0 },
		{ title: "Open", style: 1 },
		{ title: "🌿", style: 2 },
		{ title: "line\nbreak", style: 3 },
		{ title: "Nested", style: 4 },
		{ title: "Again", style: 5 },
		{ title: "", style: 6 },
	],
})
