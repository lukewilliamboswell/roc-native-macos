app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import "../fixtures/clicks.lrc" as clicks : Str
import logic.JsonValue
import logic.Library
import logic.Lyrics
import logic.Preset
import logic.Queue
import star.Bench
import star.Star

## Build with `roc build --debug` and run `bench --fail-on=max-growth`.
## Each setup builds an input before measurement. The runner times only
## the parser or queue operation, so input construction cannot mask its cost.
target = Star.suite([
	Bench.workload({
		name: "lrc parse",
		# The lyrics spec reads this exact file. The gate compares this
		# case's allocations with the turn that receives the file.
		cases: [clicks.count_utf8_bytes(), 1024, 2048, 4096, 8192, 16384],
		setup: |size| if (size == clicks.count_utf8_bytes()) clicks else lrc_of_bytes(size),
		run: Lyrics.from_lrc,
		max_growth: Linear,
	}),
	Bench.workload({
		name: "json decode",
		cases: [32, 64, 128, 256, 512],
		setup: json_of_objects,
		run: JsonValue.parse,
		measure: Bench.input(Str.count_utf8_bytes),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "preset comparison",
		cases: [1, 2, 4, 8, 16, 32, 64],
		setup: preset_pairs,
		run: compare_presets,
		max_growth: Linear,
	}),
	Bench.workload({
		name: "queue add",
		cases: [3, 6, 12, 24, 48],
		setup: song_batches,
		run: add_songs,
		max_growth: Linear,
	}),
])

## Chronological lyrics. Each line takes 16 bytes: 11 for its timestamp,
## four for its words and one for the newline.
lrc_of_bytes : U64 -> Str
lrc_of_bytes = |bytes| Lyrics.to_lrc(cues(bytes)).concat("\n")

cues : U64 -> List(Lyrics.Cue)
cues = |bytes| (0.U64).until(bytes // 16).map(|index| { start_ms: index * 10, lines: ["Line"] }).collect()

## Each object contains a boolean and a string with an escape to decode.
json_of_objects : U64 -> Str
json_of_objects = |count| "[${Str.join_with(List.repeat("{\"title\":\"Roc\\u0021\",\"on\":true}", count), ",")}]"

## One queue can finish in two ticks of the CI clock. Time 128
## independent additions at each size, all below the queue's song limit.
## The x-axis still counts the songs in one addition.
batch_count : U64
batch_count = 128

song_batches : U64 -> List(List(U64))
song_batches = |count|
	(0.U64).until(batch_count).map(
		|batch| (0.U64).until(count).map(|index| batch * count + index).collect(),
	).collect()

add_songs : List(List(U64)) -> List({ queue : Queue(U64), refused : U64 })
add_songs = |batches| batches.map(|tracks| Queue.added(Queue.empty(), tracks))

## Both ends of the lyrics workload have the stated byte size and contain
## every expected cue, including the first and last timestamps.
expect [1024, 16384].all(
	|size| {
		text = lrc_of_bytes(size)
		text.count_utf8_bytes() == size and Lyrics.from_lrc(text) == Timed(cues(size))
	},
)

## The decoder visits every object and decodes the escape in its title.
expect [32, 512].all(
	|count| {
		object = JsonValue.Object([("title", JsonValue.Text("Roc!")), ("on", JsonValue.Bool(Bool.True))])
		JsonValue.parse(json_of_objects(count)) == Ok(JsonValue.Array(List.repeat(object, count)))
	},
)

## All songs fit, retain their order, and receive successive ids.
expect [3, 48].all(
	|count| {
		batches = song_batches(count)
		results = add_songs(batches)
		results.len() == batch_count and results.map_with_index(
			|{ queue, refused }, batch| {
				tracks = batches.get(batch) ?? []
				refused == 0 and Queue.len(queue) == count and Queue.entries(queue) == tracks.map_with_index(|track, id| { id, track })
			},
		).all(|ok| ok)
	},
)

## A mismatch in the last layer exercises comparison of every earlier layer.
## Repeat across separate pairs so the smallest case can also be timed.
preset_pairs : U64 -> List((Preset.Doc, Preset.Doc))
preset_pairs = |count| List.repeat(0.U8, batch_count).map_with_index(
	|_, i| {
		layer = { ..Preset.layer(Ring), size: i.to_i64_wrap() }
		draft_layers = List.repeat(layer, count - 1).append({ ..layer, opacity: 99 })
		saved_layers = List.repeat(layer, count)
		({ ..Library.blank, layers: draft_layers }, { ..Library.blank, layers: saved_layers })
	},
)

compare_presets : List((Preset.Doc, Preset.Doc)) -> List(Bool)
compare_presets = |pairs| pairs.map(|(draft, saved)| Preset.changed(draft, saved))

## Each pair differs only at its last layer, and an unchanged draft compares equal.
expect [1, 64].all(
	|count| preset_pairs(count).all(
		|(draft, saved)| draft.layers.len() == count
			and draft.layers.drop_last(1) == saved.layers.drop_last(1)
			and Preset.changed(draft, saved)
			and !Preset.changed(saved, saved),
	),
)
