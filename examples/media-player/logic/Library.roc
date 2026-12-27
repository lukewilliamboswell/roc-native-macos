import Gallery
import JsonValue
import Preset
import "../tests/fixtures/ember-tunnel.json" as ember_file : Str

## The preset library combines `builtins` and the listener's presets
## stored locally. Use `builtin.` IDs for presets shipped with the app.
## Save As rejects a built-in name and derives a `user.` ID from the name,
## replacing an existing user preset with that ID. Change `builtins` and
## `default` here to change what ships. See `Gallery.roc` for the presets
## that carry shaders.
Library := [].{

	## A green oscilloscope: the waveform drawn across the view.
	scope : Preset.Doc
	scope = {
		id: "builtin.scope",
		name: "Scope",
		background: { r: 0x02, g: 0x0A, b: 0x04 },
		layers: [{ ..Preset.layer(Waveform), size: 400, thickness: 20, colors: [{ r: 0x39, g: 0xFF, b: 0x7A }] }],
		feedback: Preset.no_feedback,
		shaders: NoShaders,
	}

	## The spectrum as bars, blue rising to cyan.
	spectrum_bars : Preset.Doc
	spectrum_bars = {
		id: "builtin.spectrum-bars",
		name: "Spectrum Bars",
		background: { r: 0x05, g: 0x07, b: 0x12 },
		layers: [{ ..Preset.layer(Bars), size: 800, thickness: 60, colors: [{ r: 0x2E, g: 0x7D, b: 0xFF }, { r: 0x7C, g: 0xF0, b: 0xFF }], mappings: [{ feature: Treble, property: Brightness, from: 60, to: 100 }] }],
		feedback: Preset.no_feedback,
		shaders: NoShaders,
	}

	## A ring the level swells, leaving rings that zoom away and fade: visual
	## feedback.
	echo_rings : Preset.Doc
	echo_rings = {
		id: "builtin.echo-rings",
		name: "Echo Rings",
		background: { r: 0x08, g: 0x02, b: 0x10 },
		layers: [{ ..Preset.layer(Ring), size: 150, thickness: 30, colors: [{ r: 0xB2, g: 0x66, b: 0xFF }, { r: 0xFF, g: 0x66, b: 0xD9 }], mappings: [{ feature: Level, property: Size, from: 150, to: 450 }] }],
		feedback: { enabled: Bool.True, zoom: 1050, rotation: 30, half_life_ms: 600 },
		shaders: NoShaders,
	}

	## Not a look but a test: a thick ring that flashes with every click of
	## the Sync Test track (`assets/sync-test.wav`), so a listener can see
	## whether the picture keeps time with what they hear, and set the
	## picture's offset for their speakers (the EQ panel's Picture Sync).
	sync_test : Preset.Doc
	sync_test = {
		id: "builtin.sync-test",
		name: "Sync Test",
		background: { r: 0, g: 0, b: 0 },
		layers: [{ ..Preset.layer(Ring), size: 300, thickness: 200, colors: [{ r: 0xF4, g: 0xF1, b: 0xEA }], opacity: 0, mappings: [{ feature: Level, property: Opacity, from: 0, to: 100 }] }],
		feedback: Preset.no_feedback,
		shaders: NoShaders,
	}

	## Every built-in, in the order the preset list shows them. To add one,
	## write a `Preset.Doc` here (or in `Gallery.roc`, for one with shaders)
	## with an ID starting `builtin.` and add it to this list; the `expect`s
	## below check every built-in round-trips through its file.
	builtins : List(Preset.Doc)
	builtins = [Library.scope, Library.spectrum_bars, Library.echo_rings].concat(Gallery.all).append(Library.sync_test)

	## The preset a first launch shows, and the one chosen when the chosen
	## preset is gone: one of the shaded built-ins, at its best with the
	## default song.
	default : Preset.Doc
	default = Gallery.orb_garden

	## A worked preset for the specs. Bass grows the circular waveform,
	## treble brightens its edge, and trails fade by half every 300 ms.
	ember_tunnel : Preset.Doc
	ember_tunnel = {
		id: "user.ember-tunnel",
		name: "Ember Tunnel",
		background: { r: 0x0B, g: 0x07, b: 0x05 },
		layers: [
			{
				..Preset.layer(CircularWaveform),
				size: 200,
				thickness: 25,
				colors: [{ r: 0xFF, g: 0x8C, b: 0x1A }, { r: 0xFF, g: 0xD2, b: 0x7A }],
				mappings: [{ feature: Bass, property: Size, from: 200, to: 380 }, { feature: Treble, property: Brightness, from: 40, to: 100 }],
			},
		],
		feedback: { enabled: Bool.True, zoom: 1030, rotation: 0, half_life_ms: 300 },
		shaders: NoShaders,
	}

	## A new preset: a black background and no layers yet.
	blank : Preset.Doc
	blank = { id: "user.untitled", name: "Untitled", background: { r: 0, g: 0, b: 0 }, layers: [], feedback: Preset.no_feedback, shaders: NoShaders }

	## The palettes the editor offers for a layer: its base colour first and
	## its edge colour last.
	palettes : List({ name : Str, colors : List(Preset.Color) })
	palettes = [
		{ name: "Phosphor", colors: [{ r: 0x39, g: 0xFF, b: 0x7A }] },
		{ name: "Amber", colors: [{ r: 0xFF, g: 0x8C, b: 0x1A }, { r: 0xFF, g: 0xD2, b: 0x7A }] },
		{ name: "Ice", colors: [{ r: 0x2E, g: 0x7D, b: 0xFF }, { r: 0x7C, g: 0xF0, b: 0xFF }] },
		{ name: "Orchid", colors: [{ r: 0xB2, g: 0x66, b: 0xFF }, { r: 0xFF, g: 0x66, b: 0xD9 }] },
		{ name: "Paper", colors: [{ r: 0xF4, g: 0xF1, b: 0xEA }] },
	]

	## The name of the palette a layer's colours are, or `Custom`.
	palette_name : List(Preset.Color) -> Str
	palette_name = |colors| (Library.palettes.find_first(|p| p.colors == colors) ?? { name: "Custom", colors: [] }).name

	## Every preset: the built-ins, then the listener's in the order saved.
	all : List(Preset.Doc) -> List(Preset.Doc)
	all = |mine| Library.builtins.concat(mine)

	is_builtin : Str -> Bool
	is_builtin = |id| id.starts_with("builtin.")

	## The preset with `id`, among the built-ins and `mine`.
	find : List(Preset.Doc), Str -> Try(Preset.Doc, [NotFound])
	find = |mine, id|
		match Library.builtins.find_first(|p| p.id == id) {
			Ok(preset) => Ok(preset)
			Err(_) => mine.find_first(|p| p.id == id)
		}

	## The preset named `name`.
	named : List(Preset.Doc), Str -> Try(Preset.Doc, [NotFound])
	named = |mine, name| Library.all(mine).find_first(|p| p.name == name)

	## A name as an ID's tail: lowercase letters and digits, with a hyphen
	## for each run of anything else. `Ember Tunnel!` is `ember-tunnel`.
	slug : Str -> Str
	slug = |name| {
		bytes = name.with_ascii_lowercased().to_utf8()
		kept = bytes.fold(
			[],
			|out, b|
				if (b >= 'a' and b <= 'z') or (b >= '0' and b <= '9') {
					out.append(b)
				} else if out.last() == Ok('-') or out.is_empty() {
					out
				} else {
					out.append('-')
				},
		)
		trimmed = if (kept.last() == Ok('-')) kept.drop_last(1) else kept
		text = Str.from_utf8(trimmed.take_first(56)) ?? ""
		if (text.is_empty()) "preset" else text
	}

	Saved : { mine : List(Preset.Doc), saved : Preset.Doc }

	## Saving `preset` as `name` among the listener's presets: under the ID
	## its name gives, replacing a preset of that ID, after the others
	## otherwise. A built-in's name cannot be taken.
	saved_as : List(Preset.Doc), Preset.Doc, Str -> Try(Saved, List(Preset.FieldError))
	saved_as = |mine, preset, name| {
		clean = name.trim()
		if Library.builtins.any(|b| b.name == clean) {
			return Err([{ field: "name", problem: "is a built-in preset's; choose another" }])
		}
		saved = Library.checked({ ..preset, id: "user.${Library.slug(clean)}", name: clean })?
		replaced = if (mine.any(|p| p.id == saved.id)) mine.map(|p| if (p.id == saved.id) saved else p) else mine.append(saved)
		# Another of the listener's presets may hold this name under an older ID.
		Ok({ mine: replaced.drop_if(|p| p.name == clean and p.id != saved.id), saved })
	}

	## A copy of `preset` under the first free name of `<name> Copy`,
	## `<name> Copy 2` and so on. Leave room for the suffix in the saved name.
	duplicated : List(Preset.Doc), Preset.Doc -> Try(Saved, List(Preset.FieldError))
	duplicated = |mine, preset| {
		available = Library.all(mine)
		taken = |candidate| available.any(|p| p.name == candidate or p.id == "user.${Library.slug(candidate)}")
		var $n = 1.U64
		var $name = Library.copy_name(preset.name, " Copy")
		while taken($name) {
			$n = $n + 1
			$name = Library.copy_name(preset.name, " Copy ${$n.to_str()}")
		}
		saved = Library.checked({ ..preset, id: "user.${Library.slug($name)}", name: $name })?
		Ok({ mine: mine.append(saved), saved })
	}

	copy_name : Str, Str -> Str
	copy_name = |name, suffix| {
		room = Preset.most_name_bytes - suffix.count_utf8_bytes()
		if name.count_utf8_bytes() <= room {
			return name.concat(suffix)
		}
		# At most three trailing bytes can belong to an incomplete UTF-8 code point.
		var $bytes = name.to_utf8().take_first(room)
		var $prefix = Str.from_utf8($bytes)
		while $prefix.is_err() {
			$bytes = $bytes.drop_last(1)
			$prefix = Str.from_utf8($bytes)
		}
		($prefix ?? "").trim().concat(suffix)
	}

	## Validate the final name, ID and content with the same rules as loading.
	checked : Preset.Doc -> Try(Preset.Doc, List(Preset.FieldError))
	checked = |preset|
		match Preset.problems(preset) {
			[] => Ok(preset)
			problems => Err(problems)
		}

	## The listener's presets without `id`; a built-in stays.
	removed : List(Preset.Doc), Str -> List(Preset.Doc)
	removed = |mine, id| mine.drop_if(|p| p.id == id)

	## The listener's presets as the text kept in local storage.
	to_storage : List(Preset.Doc) -> Str
	to_storage = |mine| JsonValue.encode(JsonValue.Object([("format", JsonValue.Text("roc-music-library")), ("presets", JsonValue.Array(mine.map(Preset.to_json)))]))

	## The listener's presets read back from local storage. A stored preset
	## that no longer reads (or a damaged store) is left out rather than
	## stopping the app; its name is lost, never the others.
	from_storage : Str -> List(Preset.Doc)
	from_storage = |text|
		match JsonValue.parse(text) {
			Ok(json) =>
				match JsonValue.field(json, "presets") {
					Ok(Array(items)) =>
						items.keep_oks(
							|item| {
								preset = Preset.from_json(item).map_err(|_| Unreadable)?
								if (Preset.problems(preset).is_empty() and !Library.is_builtin(preset.id)) Ok(preset) else Err(Unreadable)
							},
						)
					_ => []
				}
			Err(_) => []
		}
}

## The built-ins and the worked example are valid presets, and each reads
## back from its file unchanged.
expect Library.builtins.append(Library.ember_tunnel).all(|p| Preset.problems(p).is_empty() and Preset.decode(Preset.encode(p)) == Ok(p))

## Built-in presets appear in selector order and Orb Garden is the default.
expect Library.builtins.map(|p| p.name) == ["Scope", "Spectrum Bars", "Echo Rings", "Liquid Drift", "Blur Corridor", "Superscope Bloom", "Flux Streaks", "Phase Scope", "Peak Meter", "Plasma Weave", "Hyperspace", "Mirror Shard", "Spectrum Fire", "Ripple Pool", "Orb Garden", "Sync Test"] and Library.default.id == "builtin.orb-garden"

## The three introductory presets and Ember Tunnel use named palettes.
expect [Library.scope, Library.spectrum_bars, Library.echo_rings, Library.ember_tunnel].all(|p| p.layers.all(|l| Library.palette_name(l.colors) != "Custom")) and Library.palette_name([]) == "Custom"

## Preset ID slugs strip punctuation and have a fallback.
expect Library.slug("Ember Tunnel!") == "ember-tunnel" and Library.slug("  ---  ") == "preset" and Library.slug("Über 2") == "ber-2"

## Saving Ember Tunnel from blank gives it its ID; saving again replaces it;
## a built-in's name is refused.
expect {
	drafted = { ..Library.blank, layers: Library.ember_tunnel.layers, feedback: Library.ember_tunnel.feedback, background: Library.ember_tunnel.background }
	match Library.saved_as([], drafted, " Ember Tunnel ") {
		Ok({ mine, saved }) =>
			saved == Library.ember_tunnel
				and mine == [saved]
				and Library.saved_as(mine, { ..saved, layers: [] }, "Ember Tunnel").map_ok(|r| r.mine.len()) == Ok(1)
				and Library.saved_as(mine, saved, "Scope") == Err([{ field: "name", problem: "is a built-in preset's; choose another" }])
				and Library.saved_as(mine, saved, "  ") == Err([{ field: "name", problem: "needs a name" }])
		Err(_) => Bool.False
	}
}

## Duplicating finds a free name; a built-in cannot be removed.
expect {
	once = Library.duplicated([Library.ember_tunnel], Library.ember_tunnel)?
	twice = Library.duplicated(once.mine, Library.ember_tunnel)?
	once.saved.name == "Ember Tunnel Copy"
		and twice.saved.name == "Ember Tunnel Copy 2"
		and twice.saved.id == "user.ember-tunnel-copy-2"
		and Library.removed(twice.mine, "user.ember-tunnel-copy") == [Library.ember_tunnel, twice.saved]
		and Library.find(Library.removed([], "builtin.scope"), "builtin.scope") == Ok(Library.scope)
}

## Saving checks the final name in UTF-8 bytes. The 40-byte preset and
## both uniquely named copies can all be reopened, including split-byte cases.
expect {
	name = Str.repeat("é", 20)
	original = Library.saved_as([Library.ember_tunnel], Library.blank, " ${name} ")?
	once = Library.duplicated(original.mine, original.saved)?
	twice = Library.duplicated(once.mine, original.saved)?
	too_long = [{ field: "name", problem: "is longer than 40 UTF-8 bytes" }]
	original.saved.name == name
		and Library.saved_as([], Library.blank, Str.repeat("a", 41)) == Err(too_long)
		and Library.saved_as([], Library.blank, name.concat("é")) == Err(too_long)
		and once.saved.name == "${Str.repeat("é", 17)} Copy"
		and twice.saved.name == "${Str.repeat("é", 16)} Copy 2"
		and twice.saved.id == "user.copy-2"
		and Library.from_storage(Library.to_storage(twice.mine)) == twice.mine
}

## A valid name does not let either save path store invalid preset contents.
expect {
	bad = { ..Library.blank, feedback: { ..Preset.no_feedback, zoom: 4_001 } }
	problems = [{ field: "feedback.zoom", problem: "must be between 500 and 4000" }]
	Library.saved_as([], bad, "Aurora") == Err(problems)
		and Library.duplicated([], bad) == Err(problems)
}

## Storage round-trips the listener's presets, and drops what does not read.
expect {
	mine = [Library.ember_tunnel, { ..Library.blank, id: "user.b", name: "B" }]
	Library.from_storage(Library.to_storage(mine)) == mine and Library.from_storage("nonsense") == [] and Library.from_storage("{\"presets\": [1, {\"version\": 1}]}") == []
}

## The fixture `tests/fixtures/ember-tunnel.json` is Ember Tunnel's file,
## exactly as Export… writes it, and reads back as Ember Tunnel.
expect Preset.encode(Library.ember_tunnel) == ember_file.trim() and Preset.decode(ember_file) == Ok(Library.ember_tunnel)

## A preset's shaders go through its file: their sources with quotes,
## backslashes and line breaks, and params fixed or following the sound.
expect {
	stages = {
		warp: Stage("// \"warp\"\nfloat4 warp(Frame f, Params p) {\n    return sample(f, f.uv) * p.decay; // a \\ fade\n}"),
		composite: NoStage,
		params: [
			{ name: "decay", value: 0.975, low: 0.9, high: 0.995, follows: Fixed, about: "how much a frame keeps" },
			{ name: "push", value: 0, low: 0, high: 0.03, follows: Feature(Bass), about: "" },
			{ name: "glow", value: 1, low: 0, high: 2, follows: Feature(Band(3)), about: "" },
		],
	}
	carrying = { ..Library.blank, shaders: Shaders(stages) }
	Preset.decode(Preset.encode(carrying)) == Ok(carrying)
		and Preset.decode(Preset.encode(Library.blank)) == Ok(Library.blank)
		and Preset.decode("{\"version\": 1, \"id\": \"a\", \"name\": \"A\", \"background\": \"#000000\", \"layers\": [], \"shaders\": 3}") == Err([{ field: "shaders", problem: "is not an object" }])
}

## A preset's shaders are checked field by field.
expect {
	param = { name: "decay", value: 0.5, low: 0, high: 1, follows: Fixed, about: "" }
	stages = {
		warp: Stage(Str.repeat("x", 65_537)),
		composite: NoStage,
		params: [{ ..param, name: "9lives" }, param, param, { ..param, low: 2 }, { ..param, value: 3 }].concat(List.repeat({ ..param, name: "n" }, 12)),
	}
	fields = Preset.problems({ ..Library.blank, shaders: Shaders(stages) }).map(|p| p.field)
	fields.contains("shaders.warp")
		and fields.contains("shaders.params")
		and fields.contains("shaders.params[0].name")
		and fields.contains("shaders.params[2].name")
		and fields.contains("shaders.params[3].high")
		and fields.contains("shaders.params[4].value")
		and Preset.problems({ ..Library.blank, shaders: Shaders({ warp: NoStage, composite: NoStage, params: [] }) }).map(|p| p.field) == ["shaders"]
}
