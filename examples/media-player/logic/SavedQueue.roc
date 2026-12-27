import JsonValue
import Queue

## The queue as it outlasts a launch: the songs in order, and which was
## current. A song is its title and its queue ID, or its path if the app ships
## it. The host remembers under the ID where the listener's file is
## (`SavedQueue.song_key`), so nothing here says where anything is on their Mac.
##
## The songs are saved when they change, and the current one apart from
## them. So Next does not save the whole queue again. To save more about a song,
## add it to `Song` and wire it up in `Store.saved_songs` and `Store.queue_at`.
SavedQueue := [].{

	## Where a song comes from: a file that the host remembers, or a path in `assets/`.
	Source : [Remembered, Shipped(Str)]

	## A song, with the name of its lyric file.
	Song : { id : U64, title : Str, source : Source, lyrics : [NoLyrics, LyricsIn(Str)] }

	## `next` is an ID that no song has had, so a new song never gets the file of an old one.
	Songs : { songs : List(Song), next : U64 }

	## The host's key for the file of a song, and for that of its lyrics.
	song_key : U64 -> Str
	song_key = |id| "song-${id.to_str()}"

	lyrics_key : U64 -> Str
	lyrics_key = |id| "lyrics-${id.to_str()}"

	encode : Songs -> Str
	encode = |{ songs, next }|
		JsonValue.encode(
			JsonValue.Object([
				("next", JsonValue.Int(next.to_i64_wrap())),
				(
					"songs",
					JsonValue.Array(
						songs.map(
							|song| {
								shipped = match song.source {
									Shipped(path) => [("shipped", JsonValue.Text(path))]
									Remembered => []
								}
								lyrics = match song.lyrics {
									LyricsIn(name) => [("lyrics", JsonValue.Text(name))]
									NoLyrics => []
								}
								JsonValue.Object([("id", JsonValue.Int(song.id.to_i64_wrap())), ("title", JsonValue.Text(song.title))].concat(shipped).concat(lyrics))
							},
						),
					),
				),
			]),
		)

	## The saved songs. An empty queue was saved as one, so it is not `NothingSaved`. A
	## song that is damaged is left out, and so is one too many or with the ID of another.
	decode : Str -> Try(Songs, [NothingSaved])
	decode = |text| {
		json = JsonValue.parse(text) ? |_| NothingSaved
		found = match JsonValue.field(json, "songs") {
			Ok(Array(values)) => values
			_ => return Err(NothingSaved)
		}
		songs = found.fold(
			[],
			|kept, value| match SavedQueue.read_song(value) {
				Ok(song) if kept.len() < Queue.most and !kept.any(|other| other.id == song.id) => kept.append(song)
				_ => kept
			},
		)
		after = songs.fold(0, |most, { id, .. }| most.max(id + 1))
		next = match JsonValue.field(json, "next") {
			Ok(Int(n)) if n > 0 => n.to_u64_wrap().max(after)
			_ => after
		}
		Ok({ songs, next })
	}

	read_song : JsonValue -> Try(Song, [Damaged])
	read_song = |value|
		match (JsonValue.field(value, "id"), JsonValue.field(value, "title")) {
			(Ok(Int(id)), Ok(Text(title))) if id >= 0 => Ok({
				id: id.to_u64_wrap(),
				title,
				source: match JsonValue.field(value, "shipped") {
					Ok(Text(path)) => Shipped(path)
					_ => Remembered
				},
				lyrics: match JsonValue.field(value, "lyrics") {
					Ok(Text(name)) => LyricsIn(name)
					_ => NoLyrics
				},
			})
			_ => Err(Damaged)
		}

	## The current song, saved as its ID. Empty text is no song.
	encode_current : [Nowhere, At(U64)] -> Str
	encode_current = |on| match on {
		At(id) => id.to_str()
		Nowhere => ""
	}

	## The queue with its songs made into tracks. The first song is current when the one that was
	## has gone.
	queue : Songs, Str, (Song -> Try(t, [NotShipped])) -> Queue(t)
	queue = |{ songs, next }, current, track| {
		held = songs.fold(
			[],
			|kept, saved| match track(saved) {
				Ok(made) => kept.append({ id: saved.id, track: made })
				Err(NotShipped) => kept
			},
		)
		wanted = U64.from_str(current) ?? next
		on = if held.any(|e| e.id == wanted) {
			At(wanted)
		} else {
			match held.first() {
				Ok(first) => At(first.id)
				Err(_) => Nowhere
			}
		}
		Queue.make(held, on, if (on == Nowhere) 0 else 1, next)
	}
}

## Every kind of song survives a round trip, and so does an empty queue.
expect {
	songs = [
		{ id: 0, title: "Shipped \"one\"", source: Shipped("a.mp3"), lyrics: LyricsIn("a.lrc") },
		{ id: 4, title: "Mine", source: Remembered, lyrics: NoLyrics },
	]
	SavedQueue.decode(SavedQueue.encode({ songs, next: 7 })) == Ok({ songs, next: 7 })
		and SavedQueue.decode(SavedQueue.encode({ songs: [], next: 7 })) == Ok({ songs: [], next: 7 })
}

## Nothing saved is not an empty queue, and what is damaged costs only itself.
expect {
	damaged = "{\"next\": 1, \"songs\": [{\"id\": 3, \"title\": \"Kept\"}, {\"id\": 3, \"title\": \"Again\"}, {\"title\": \"No ID\"}, 5]}"
	SavedQueue.decode("") == Err(NothingSaved)
		and SavedQueue.decode("{\"songs\": 1}") == Err(NothingSaved)
		and SavedQueue.decode(damaged) == Ok({ songs: [{ id: 3, title: "Kept", source: Remembered, lyrics: NoLyrics }], next: 4 })
}

## The queue goes on at the song that was current, or else at the first.
expect {
	saved = { songs: [1, 2, 3].map(|id| { id, title: id.to_str(), source: Remembered, lyrics: NoLyrics }), next: 9 }
	track = |song| if (song.id == 2) Err(NotShipped) else Ok(song.title)
	at_three = SavedQueue.queue(saved, SavedQueue.encode_current(At(3)), track)
	Queue.current(at_three).map_ok(|e| e.track) == Ok("3")
		and Queue.generation(at_three) == 1
		and Queue.len(at_three) == 2
		and Queue.current_id(SavedQueue.queue(saved, "2", track)) == Ok(1)
		and Queue.current_id(SavedQueue.queue({ ..saved, songs: [] }, "3", track)) == Err(Nothing)
		and Queue.entries(Queue.added(at_three, ["new"]).queue).last().map_ok(|e| e.id) == Ok(9)
}
