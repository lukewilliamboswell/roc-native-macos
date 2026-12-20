import Spec

## Lower a demo to the host's recording protocol and prepare the PNG
## frame timings for the README's optional palette compression.
Demo := [].{

	## The width of every tile, in pixels.
	tile_width : U64
	tile_width = 400

	## The host captures the content view. The spec needs no window number.
	steps : Str, Str, Str, U32 -> Try(Str, [Unparsed(Str), NotADemo])
	steps = |text, directory, format, width|
		match Spec.parse(text) {
			Ok(parsed) if parsed.demo => Ok(Spec.lower_recording(parsed, directory, format, width))
			Ok(_) => Err(NotADemo)
			Err({ pos, message }) => Err(Unparsed("${pos.line.to_str()}:${pos.column.to_str()}: ${message}"))
		}

	## Accept the host's final count and duration only after a complete run.
	report : Str -> Try({ frames : U64, ms : U64 }, [Incomplete])
	report = |text| {
		if !text.ends_with("@done\n") {
			return Err(Incomplete)
		}
		match text.split_on("\n").keep_if(|line| line.starts_with("@record\t")) {
			[line] =>
				match line.split_on("\t") {
					[_, count, duration] => {
						frames = U64.from_str(count) ?? 0
						ms = U64.from_str(duration) ?? 0
						if frames == 0 or frames > 1200 or ms == 0 {
							Err(Incomplete)
						} else {
							Ok({ frames, ms })
						}
					}
					_ => Err(Incomplete)
				}
			_ => Err(Incomplete)
		}
	}

	## A PNG's width and height, from its `IHDR` chunk.
	png_size : List(U8) -> Try({ width : U64, height : U64 }, [NotPng])
	png_size = |bytes| {
		signature = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]
		if bytes.len() < 24 or bytes.take_first(8) != signature {
			Err(NotPng)
		} else {
			Ok({ width: Demo.be32(bytes.sublist({ start: 16, len: 4 })), height: Demo.be32(bytes.sublist({ start: 20, len: 4 })) })
		}
	}

	be32 : List(U8) -> U64
	be32 = |bytes| bytes.fold(0, |acc, byte| acc * 256 + byte.to_u64())

	## The tile's height: the tallest frame scaled to `tile_width`, rounded
	## up to an even number. Shorter frames (the window grew or shrank) are
	## padded below with the backdrop.
	tile_height : List({ width : U64, height : U64 }) -> U64
	tile_height = |sizes| {
		tallest = sizes.fold(
			0,
			|most, { width, height }| {
				scaled = if (width == 0) 0 else (height * Demo.tile_width + width - 1) // width
				if (scaled > most) scaled else most
			},
		)
		tallest + tallest % 2
	}

	## An ffmpeg concat list showing each frame from the time it was taken
	## until the next one, and the last one until `end_ms`. Times are in
	## milliseconds from the start of the recording.
	concat_list : List({ file : Str, at_ms : U64 }), U64 -> Str
	concat_list = |frames, end_ms| {
		var $lines = ["ffconcat version 1.0"]
		var $index = 0
		while $index < frames.len() {
			frame = frames.get($index) ?? { file: "", at_ms: 0 }
			next = frames.get($index + 1).map_ok(|f| f.at_ms) ?? end_ms
			shown = if (next > frame.at_ms) next - frame.at_ms else 10
			$lines = $lines.concat(["file '${frame.file}'", "duration ${Demo.seconds(shown)}"])
			$index = $index + 1
		}
		match frames.last() {
			Ok(last) => Str.join_with($lines.append("file '${last.file}'"), "\n").concat("\n")
			Err(_) => Str.join_with($lines, "\n").concat("\n")
		}
	}

	## Milliseconds as seconds with three decimals: `1050` is `1.050`.
	seconds : U64 -> Str
	seconds = |ms| {
		fraction = (ms % 1000).to_str()
		"${(ms // 1000).to_str()}.${Str.repeat("0", 3 - fraction.count_utf8_bytes())}${fraction}"
	}

	## The light window background, which fills the window's transparent
	## rounded corners and the padding below a shorter frame. An opaque tile
	## lets the GIF store only what changed from one frame to the next.
	backdrop : Str
	backdrop = "0xEFF1F3"

	## The first pass: every frame scaled to the tile's width, laid on the
	## backdrop and padded below to the tile's height, with frames that
	## repeat the one before dropped (the one before is then shown longer).
	frames_filter : U64 -> Str
	frames_filter = |height| {
		w = Demo.tile_width.to_str()
		"[0:v]scale=${w}:-2:flags=lanczos,format=rgba,split[a][b];[a]drawbox=x=0:y=0:w=iw:h=ih:color=${Demo.backdrop}:t=fill:replace=1[bg];[bg][b]overlay=0:0,format=rgb24,pad=${w}:${height.to_str()}:0:0:color=${Demo.backdrop},mpdecimate=hi=512:lo=256:frac=0.1"
	}

	## The second pass: one palette for the whole tile, used with a light
	## ordered dither, so the parts of a frame that did not change stay
	## the same and only the changed rectangle is stored.
	gif_filter : Str
	gif_filter = "[0:v]split[a][b];[a]palettegen=max_colors=128:stats_mode=full[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle"
}

expect Demo.steps("(test \"d\" (steps (window)))", "/out", "png", 800) == Err(NotADemo)
expect Demo.steps("(demo \"d\" (steps (wait 500)))", "/out", "png", 800)
	== Ok("roc-spec 1\n0\tout\t/out\n0\trecord\tpng\t800\n0\ttime\t0\n1\twait\t500\n")
expect Demo.steps("click:+;quit", "/out", "gif", 400).is_err()

expect Demo.report("@record\t2\t900\n@done\n") == Ok({ frames: 2, ms: 900 })
expect Demo.report("@record\t2\t900\n") == Err(Incomplete)
expect Demo.report("@record\t0\t900\n@done\n") == Err(Incomplete)
expect Demo.report("@record\t1\t0\n@done\n") == Err(Incomplete)
expect Demo.report("@record\t1201\t1\n@done\n") == Err(Incomplete)
expect Demo.report("@record\t1\t1\n@record\t1\t1\n@done\n") == Err(Incomplete)

expect Demo.png_size([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52, 0, 0, 2, 0xd0, 0, 0, 2, 0x12, 8, 6]) == Ok({ width: 720, height: 530 })
expect Demo.png_size([1, 2, 3]) == Err(NotPng)

## A 720×530 window and a taller 720×600 one: the tile fits the taller.
expect Demo.tile_height([{ width: 720, height: 530 }, { width: 720, height: 600 }]) == 334

expect (Demo.seconds(100), Demo.seconds(1050), Demo.seconds(7)) == ("0.100", "1.050", "0.007")

expect
	Demo.concat_list([{ file: "a.png", at_ms: 0 }, { file: "b.png", at_ms: 120 }], 300)
		== "ffconcat version 1.0\nfile 'a.png'\nduration 0.120\nfile 'b.png'\nduration 0.180\nfile 'b.png'\n"

expect Demo.steps("(demo \"d\" (steps (window) (screenshot \"named\")))", "/out", "png", 800)
	== Err(Unparsed("1:27: a screenshot step belongs in a test spec"))
