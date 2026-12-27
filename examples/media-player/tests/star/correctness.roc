app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import star.Fuzz
import star.Model
import star.Star
import logic.JsonValue
import logic.Leave
import logic.Library
import logic.Lyrics
import logic.Preset
import logic.Queue

## These properties exercise the same `logic/` package that Music imports.
## Run `roc run macos star` for a campaign or add `--check` to run the
## declared examples. With the compiled suite, `--target=NAME replay INPUT`
## reproduces a saved failure and `retain` turns it into a regression example.
##
## To check your own parser, give a `Fuzz.target_with` a unique name, a text
## generator, and examples that reach both success and error paths. Call the
## parser in `test`, check what downstream code relies on, and return
## `Fuzz.keep` or crash with a diagnostic. Add the target to `Star.suite`.
target = Star.suite([lrc_parse, lrc_round_trip, json_round_trip, preset_decode, preset_round_trip, queue_invariants, playback_commands, clear_confirmation, leave_explore, leave_walk])

# ------------------------------------------------------------------ lyrics

## Any text reads as words without crashing, and timed words are in order:
## each cue starts after the one before, holds no blank line, and is the
## one `Lyrics.current` finds at its start. In the timed example the 30 s
## tag appears before the 20 s tag, so leaving cues in file order fails.
## The malformed example pairs a valid cue with `[00:99.00]Two` to exercise
## the plain-text fallback.
lrc_parse = Fuzz.target_with({
	name: "lrc-parse",
	generator: Fuzz.str,
	test: |text|
		match Lyrics.from_lrc(text) {
			Timed(cues) => {
				starts = cues.map(|cue| cue.start_ms)
				ordered = List.map2(starts.drop_last(1), starts.drop_first(1), |a, b| a < b).all(|ok| ok)
				clean = cues.all(|cue| cue.lines.all(|line| !line.trim().is_empty() and !line.contains("\n")))
				found = cues.all(|cue| Lyrics.current(cues, cue.start_ms) == Ok(cue))
				if (ordered and clean and found) Fuzz.keep else crash "the cues of ${Str.inspect(text)} are out of order, blank or not found"
			}
			Plain(verses) => if (verses.all(|verse| !verse.is_empty())) Fuzz.keep else crash "an empty verse from ${Str.inspect(text)}"
			NoWords => Fuzz.keep
		},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "timed", revision: "1", make: || "[ti:Clicks]\n[ar:Luke Boswell]\n[al:Roc]\n[length:02:59]\n[offset:+120]\n[00:05.00]First\n[00:12.00][00:30.00]Second\n[00:20.00]\n" }),
		Fuzz.example({ name: "malformed", revision: "1", make: || "[00:05.00]One\n[00:99.00]Two" }),
	],
})

## A cue as roc-star generates it: a gap after the cue before, and its lines.
GeneratedCue : { gap : U64, lines : List(Str) }

## Cues written as LRC read back as the same cues: starts made increasing
## from the gaps, and each line as a file can hold it (one line, trimmed,
## not starting with a tag, not blank).
lrc_round_trip = Fuzz.target_with({
	name: "lrc-round-trip",
	generator: Fuzz.list({ gap: Fuzz.u64_in(1, 90_000), lines: Fuzz.list(Fuzz.str, 3) }.Fuzz, 12),
	test: |generated| {
		cues = cues_from(generated)
		if cues.is_empty() {
			Fuzz.reject
		} else if Lyrics.from_lrc(Lyrics.to_lrc(cues)) == Timed(cues) {
			Fuzz.keep
		} else {
			crash "cues did not read back as written: ${Str.inspect(Lyrics.to_lrc(cues))}"
		}
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "two-cues", revision: "1", make: || [{ gap: 5_000, lines: ["First"] }, { gap: 7_000, lines: [] }] })],
})

cues_from : List(GeneratedCue) -> List(Lyrics.Cue)
cues_from = |generated|
	generated.fold(
		{ at: 0.U64, cues: [] },
		|acc, g| {
			# Saved and mutated inputs bypass the generator's bounds.
			start = acc.at + g.gap.max(1).min(90_000)
			{ at: start, cues: acc.cues.append({ start_ms: start, lines: g.lines.map(one_line).drop_if(Str.is_empty) }) }
		},
	).cues

## A line as an LRC file can hold it.
one_line : Str -> Str
one_line = |text| {
	var $flat = text.replace_each("\r", " ").replace_each("\n", " ").trim()
	while $flat.starts_with("[") {
		$flat = $flat.drop_prefix("[").trim()
	}
	$flat
}

# ------------------------------------------------------------------ presets

# tag::json-round-trip[]
## Any JSON value encodes to text that parses back to it. An imported
## preset must keep the same JSON value through a save and reopen.
json_round_trip = Fuzz.target_with({
	name: "json-round-trip",
	generator: Fuzz.str,
	test: |text|
		match JsonValue.parse(text) {
			Ok(value) => if (JsonValue.parse(JsonValue.encode(value)) == Ok(value)) Fuzz.keep else crash "${Str.inspect(text)} did not encode and parse back"
			Err(_) => Fuzz.keep
		},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "object", revision: "1", make: || "{\"a\": [1, -2, \"\\u00e9\"], \"b\": {}}" }),
		Fuzz.example({ name: "deep", revision: "1", make: || Str.repeat("[", 40) }),
	],
})

# end::json-round-trip[]

## Any text a listener imports is refused with at least one field, or is a
## valid preset that saves and reads back unchanged.
preset_decode = Fuzz.target_with({
	name: "preset-decode",
	generator: Fuzz.str,
	test: |text|
		match Preset.decode(text) {
			Ok(preset) =>
				if Preset.problems(preset).is_empty() and Preset.decode(Preset.encode(preset)) == Ok(preset) {
					Fuzz.keep
				} else {
					crash "${Str.inspect(text)} was accepted but is not a preset that reads back"
				}
			Err([]) => crash "${Str.inspect(text)} was refused with no field to fix"
			Err(_) => Fuzz.keep
		},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "ember-tunnel", revision: "1", make: || "{\"version\": 1, \"id\": \"user.ember-tunnel\", \"name\": \"Ember Tunnel\", \"background\": \"#0B0705\", \"layers\": [{\"type\": \"circular-waveform\", \"colors\": [\"#FF8C1A\", \"#FFD27A\"], \"size\": 200, \"thickness\": 25, \"opacity\": 100, \"mappings\": [{\"feature\": \"bass\", \"property\": \"size\", \"from\": 200, \"to\": 380}]}], \"feedback\": {\"enabled\": true, \"zoom\": 1030, \"half_life_ms\": 300}}" }),
		Fuzz.example({ name: "out-of-range", revision: "1", make: || "{\"version\": 1, \"id\": \"a\", \"name\": \"A\", \"background\": \"#000000\", \"layers\": [{\"type\": \"ring\", \"colors\": [], \"size\": 5000, \"thickness\": 0, \"opacity\": 100}]}" }),
	],
})

## A preset as roc-star generates it: a name, and numbers that choose
## everything else, often out of range.
GeneratedPreset : { name : Str, numbers : List(U64) }

## Validation and the file agree: a preset reads back from its file as
## itself exactly when it has no problems, and otherwise is refused with
## exactly its problems, field by field.
preset_round_trip = Fuzz.target_with({
	name: "preset-round-trip",
	generator: { name: Fuzz.str, numbers: Fuzz.list(Fuzz.u64, 40) }.Fuzz,
	test: |generated| {
		preset = preset_from(generated)
		expected = if (Preset.problems(preset).is_empty()) Ok(preset) else Err(Preset.problems(preset))
		if Preset.decode(Preset.encode(preset)) == expected {
			Fuzz.keep
		} else {
			crash "a preset's file did not read back as its checks say: ${Preset.encode(preset)}"
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "valid", revision: "1", make: || { name: "Ember Tunnel", numbers: [1, 1, 1, 200, 25, 100, 2, 2, 1, 0, 200, 380] } }),
		Fuzz.example({ name: "every-problem", revision: "1", make: || { name: " ", numbers: [5, 9, 3, 1250, 0, 140, 6, 6, 29, 4, 900, 2000] } }),
	],
})

## Shader stages the numbers choose: sources that carry the generated name
## (any text, so quotes, backslashes and line breaks), a stage sometimes
## missing, and up to 18 params whose names, ranges and values are often
## wrong.
shader_stages : Str, (U64 -> U64) -> Preset.Stages
shader_stages = |name, pick| {
	frac = |i| (pick(i) % 4000).to_dec() / 1000 - 1
	names = ["decay", "glow", "push", "9lives", "zoom_2", "Bad Name", "decay"]
	{
		warp: if (pick(9) % 4 == 0) NoStage else Stage("// ${name}\nfloat4 warp(Frame f, Params p) { return sample(f, f.uv); } // \"q\" \\"),
		composite: if (pick(10) % 2 == 0) NoStage else Stage(name),
		params: List.repeat(0, pick(11) % 19).map_with_index(
			|_, k| {
				n = pick(12 + k)
				{
					name: names.get(n % names.len()) ?? "p",
					value: frac(13 + k),
					low: frac(14 + k),
					high: frac(15 + k),
					follows: if (n % 3 == 0) Fixed else Feature(Preset.features.get(n % 26).map_ok(|f| if (n % 7 == 0) Band(n % 30) else f) ?? Level),
					about: if (n % 2 == 0) "" else name,
				}
			},
		),
	}
}

## The preset the numbers choose: the nth number picks the nth choice,
## going round the list again when it runs out.
preset_from : GeneratedPreset -> Preset.Doc
preset_from = |{ name, numbers }| {
	pick = |i| if (numbers.is_empty()) 0 else numbers.get(i % numbers.len()) ?? 0
	signed = |i, range| (pick(i) % (range + 1)).to_i64_wrap() - 100
	color = |i| { r: (pick(i) % 256).to_u8_wrap(), g: (pick(i + 1) % 256).to_u8_wrap(), b: (pick(i + 2) % 256).to_u8_wrap() }
	layers = List.repeat(0, pick(1) % 10).map_with_index(
		|_, j| {
			at = 2 + j * 9
			{
				kind: Preset.kinds.get(pick(at) % 4) ?? Ring,
				size: signed(at + 1, 1300),
				thickness: signed(at + 2, 400),
				opacity: signed(at + 3, 300),
				brightness: signed(at + 4, 300),
				rotation: signed(at + 5, 500),
				colors: List.repeat(0, pick(at + 6) % 6).map_with_index(|_, k| color(at + k)),
				mappings: List.repeat(0, pick(at + 7) % 6).map_with_index(
					|_, k| {
						n = pick(at + 8 + k)
						{ feature: Preset.features.get(n % 26).map_ok(|f| if (n % 7 == 0) Band(n % 30) else f) ?? Level, property: Preset.properties.get(n % 5) ?? Size, from: signed(at + k, 1300), to: signed(at + k + 1, 1300) }
					},
				),
			}
		},
	)
	{
		id: if (pick(0) % 5 == 0) "Not An ID" else "user.p${(pick(0) % 100).to_str()}",
		name,
		background: color(3),
		layers,
		feedback: { enabled: pick(4) % 2 == 0, zoom: signed(5, 400) + 900, rotation: signed(6, 900) - 300, half_life_ms: signed(7, 6000) },
		shaders: if (pick(8) % 3 == 0) NoShaders else Shaders(shader_stages(name, pick)),
	}
}

# ------------------------------------------------------------------ the queue

## Any sequence of queue operations keeps the queue's invariants: it holds
## at most `Queue.most` songs under distinct ids, its current song is one of
## them, its generation never goes back, and an end reported for any other
## generation is stale.
queue_invariants = Fuzz.target_with({
	name: "queue-invariants",
	generator: Fuzz.list(Fuzz.u8, 64),
	test: |ops| {
		var $queue = Queue.empty()
		var $count = 0.U64
		for op in ops {
			before = Queue.generation($queue)
			$queue = step($queue, op, $count)
			$count = $count + 1
			ids = Queue.entries($queue).map(|e| e.id)
			distinct = List.map2(ids.drop_last(1), ids.drop_first(1), |a, b| a < b).all(|ok| ok)
			current_held =
				match Queue.current_id($queue) {
					Ok(id) => ids.contains(id)
					Err(Nothing) => Bool.True
				}
			stale = Queue.ended($queue, Queue.generation($queue) + 1) == Stale and (Queue.generation($queue) == 0 or Queue.ended($queue, Queue.generation($queue) - 1) == Stale)
			if Queue.len($queue) > Queue.most or !distinct or !current_held or Queue.generation($queue) < before or !stale {
				crash "the queue broke an invariant after operation ${op.to_str()}: ${Str.inspect(Queue.entries($queue))}"
			}
		}
		Fuzz.keep
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "fill-and-move", revision: "1", make: || [63, 63, 63, 63, 63, 63, 63, 1, 1, 2, 5, 4, 6, 3, 255] }),
	],
})

## A playback command is enabled exactly when its queue operation
## advances the generation, including restarting the first song.
playback_commands = Fuzz.target_with({
	name: "playback commands",
	generator: Fuzz.list(Fuzz.u8, 64),
	test: |ops| {
		var $queue = Queue.empty()
		for (op, index) in ops.map_with_index(|op, index| (op, index)).prepend((1, 0)) {
			$queue = step($queue, op, index)
			generation = Queue.generation($queue)
			if Queue.can_next($queue) != (Queue.generation(Queue.next($queue)) > generation)
				or Queue.can_previous($queue) != (Queue.generation(Queue.previous($queue)) > generation) {
				crash "Playback command availability diverged from the queue."
			}
		}
		Fuzz.keep
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "queue-boundaries", revision: "1", make: || [14, 2, 1, 1, 4, 255, 5] }),
	],
})

## One operation, chosen by a byte: add songs, next, previous, select,
## remove, the current song's end, or clear.
step : Queue(U64), U8, U64 -> Queue(U64)
step = |queue, op, n| {
	arg = (op // 7).to_u64()
	match op % 7 {
		0 => Queue.added(queue, List.repeat(n, arg % 10)).queue
		1 => Queue.next(queue)
		2 => Queue.previous(queue)
		3 => Queue.select(queue, arg)
		4 => Queue.removed(queue, arg)
		5 =>
			match Queue.ended(queue, Queue.generation(queue)) {
				Advanced(after) => after
				_ => queue
			}
		_ => if (op == 255) Queue.cleared(queue) else Queue.added(queue, List.repeat(n, 9)).queue
	}
}

## Compare the Clear Queue question with a model that remembers only
## whether an Ask is outstanding. Repeated and late answers are inert.
clear_confirmation = Fuzz.target_with({
	name: "clear-confirmation",
	generator: Fuzz.map2(Fuzz.list(Fuzz.u8, 60), Fuzz.list(Fuzz.u8, 64), |songs, actions| { songs, actions }),
	test: |sample| {
		var $actual = Queue.added(Queue.empty(), sample.songs).queue
		var $expected = $actual
		var $state = Idle
		var $pending = Bool.False
		for byte in sample.actions {
			action = match byte % 3 {
				0 => Ask
				1 => Confirm
				_ => Cancel
			}
			answer = Queue.clear_decision($state, action)
			$state = answer.next
			if answer.clear {
				$actual = Queue.cleared($actual)
			}
			if $pending and action == Confirm {
				$expected = Queue.cleared($expected)
			}
			$pending = action == Ask
			if $actual != $expected or ($state == Asking) != $pending {
				crash "Clear Queue changed without a confirmation or left the question open."
			}
		}
		Fuzz.keep
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "late-confirm", revision: "1", make: || { songs: [42], actions: [1, 0, 2, 1] } }),
		Fuzz.example({ name: "one-confirm", revision: "1", make: || { songs: [1, 2], actions: [0, 1, 1] } }),
	],
})

# ------------------------------------------------------------------ closing and quitting

## Use two actual document contents for the saved and draft versions. Each
## edit can change the content, rename it, or leave invalid raw text.
LeaveState : {
	phase : Leave.State,
	draft : Bool,
	saved : Bool,
	renamed : Bool,
	valid : Bool,
	held_quit : Bool,
}

LeaveEvent : [Edit, Rename, BreakJson, FixJson, Save, Replace(Leave.Next), CloseRequest, Quit, SaveAndClose, Discard, Cancel]

leave_machine : Model.Machine(LeaveState, LeaveEvent)
leave_machine = {
	init: { phase: Open, draft: Bool.False, saved: Bool.False, renamed: Bool.False, valid: Bool.True, held_quit: Bool.False },
	enabled: |s| match s.phase {
		Open => [Edit, Rename, BreakJson, FixJson, Save, CloseRequest, Quit].concat([Preset("other"), Blank, SyncTest, Import({ text: "{", problems: [] })].map(|next| Replace(next)))
		Replacing(_) => [Quit, SaveAndClose, Discard, Cancel]
		Asking => [SaveAndClose, Discard, Cancel]
		Closed => []
	},
	step: leave_step,
	rules: [
		Model.always("the guard matches unsaved work", |s| leave_unsaved(s) == (s.draft != s.saved or s.renamed or !s.valid)),
		Model.always("only the question holds a quit", |s| !s.held_quit or s.phase == Asking),
		Model.step_always(
			"closing an edited window takes Discard or a successful Save",
			|{ before, event, after }| after.phase != Closed or !leave_unsaved(before)
				or (before.phase == Asking and (event == Discard or (event == SaveAndClose and before.valid and !leave_unsaved(after)))),
		),
		Model.step_always(
			"nothing replaces unsaved work before Discard or a successful Save",
			|{ before, event, after }| !leave_unsaved(before)
				or [Edit, Rename, BreakJson, FixJson, Save, SaveAndClose, Discard].contains(event)
				or after == { ..before, phase: after.phase, held_quit: after.held_quit },
		),
		Model.step_sometimes("a quit takes over the question about another preset", |{ before, event, after }| before.phase == Replacing(Preset("other")) and event == Quit and after.held_quit),
		Model.step_always(
			"a refusal keeps the draft and the window",
			|{ before, event, after }|
				if event == Cancel or (event == SaveAndClose and !before.valid) {
					after == { ..before, phase: Open, held_quit: Bool.False }
				} else {
					Bool.True
				},
		),
		Model.step_sometimes("a held quit can save and exit", |{ before, event, after }| before.held_quit and event == SaveAndClose and after.phase == Closed),
		Model.step_sometimes("an invalid draft can cancel a held quit", |{ before, event, after }| before.held_quit and !before.valid and event == SaveAndClose and after.phase == Open),
	],
}

leave_unsaved : LeaveState -> Bool
leave_unsaved = |s| Leave.unsaved(
	leave_doc(s.draft),
	Ok(leave_doc(s.saved)),
	if (s.renamed) "Aurora" else Library.blank.name,
	s.valid,
)

leave_doc : Bool -> Preset.Doc
leave_doc = |changed| if (changed) { ..Library.blank, layers: [Preset.layer(Ring)] } else Library.blank

leave_step : LeaveState, LeaveEvent -> LeaveState
leave_step = |s, event|
	match event {
		Edit => { ..s, draft: !s.draft }
		Rename => { ..s, renamed: !s.renamed }
		BreakJson => { ..s, valid: Bool.False }
		FixJson => { ..s, valid: Bool.True }
		Save => if (s.valid) { ..s, saved: s.draft, renamed: Bool.False } else s
		Quit if !leave_unsaved(s) => { ..s, phase: Closed }
		Quit => follow_leave({ ..s, held_quit: Bool.True }, CloseRequest)
		CloseRequest => follow_leave(s, CloseRequest)
		Replace(next) => follow_leave(s, Replace(next))
		SaveAndClose => follow_leave(s, SaveAndClose)
		Discard => follow_leave(s, Discard)
		Cancel => follow_leave(s, Cancel)
	}

follow_leave : LeaveState, Leave.Action -> LeaveState
follow_leave = |s, action|
	match Leave.decide(s.phase, leave_unsaved(s), action) {
		Ask => { ..s, phase: Asking }
		AskFirst(next) => { ..s, phase: Replacing(next) }
		Load(next) => leave_replaced(s, next)
		Exit => { ..s, phase: Closed, held_quit: Bool.False }
		SaveThenExit if s.valid => { ..s, phase: Closed, saved: s.draft, renamed: Bool.False, held_quit: Bool.False }
		SaveThenLoad(next) if s.valid => leave_replaced({ ..s, saved: s.draft }, next)
		SaveThenExit | SaveThenLoad(_) | CancelQuit => { ..s, phase: Open, held_quit: Bool.False }
		Keep => s
	}

## A saved preset is in the editor afterwards, or a file that needs work.
leave_replaced : LeaveState, Leave.Next -> LeaveState
leave_replaced = |s, next| {
	valid = match next {
		Import(_) => Bool.False
		_ => Bool.True
	}
	{ ..s, phase: Open, draft: s.saved, renamed: Bool.False, valid }
}

leave_explore = Model.explore_exact_target({
	name: "preset-leave-explore",
	machine: leave_machine,
	depth: 12,
	show_state: Str.inspect,
	show_event: Str.inspect,
	paired_target_name: "preset-leave-walk",
})

leave_walk = Model.walk_target({
	name: "preset-leave-walk",
	machine: leave_machine,
	examples: [
		Model.walk_example(leave_machine, { name: "edit-save-quit", revision: "1", trace: [Edit, Quit, SaveAndClose] }),
		Model.walk_example(leave_machine, { name: "invalid-save-cancel-quit", revision: "1", trace: [BreakJson, Quit, SaveAndClose, FixJson, CloseRequest] }),
		Model.walk_example(leave_machine, { name: "cancel-then-discard", revision: "1", trace: [Rename, CloseRequest, Cancel, CloseRequest, Discard] }),
		Model.walk_example(leave_machine, { name: "replace-then-quit", revision: "1", trace: [Edit, Replace(Preset("other")), Cancel, Replace(Preset("other")), Quit, Cancel] }),
		Model.walk_example(leave_machine, { name: "replace-save-discard", revision: "1", trace: [Edit, Replace(SyncTest), SaveAndClose, Rename, Replace(Blank), Discard, Replace(Import({ text: "{", problems: [] })), CloseRequest] }),
	],
})
