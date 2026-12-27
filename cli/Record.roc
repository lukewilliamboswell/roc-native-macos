import Spec

## The format, bounds and completion records shared by the tool and its tests.
Record := [].{
	Options : { spec : Str, format : Format, width : U32 }
	Format : [Gif, Png]
	Frame : Spec.Frame
	Summary : { count : U64, duration : U64 }
	FrameError : Spec.FrameError

	default : Options
	default = { spec: "", format: Gif, width: 800 }

	format_name : Format -> Str
	format_name = |format| if (format == Gif) "gif" else "png"

	width : Str -> Try(U32, [InvalidWidth(Str)])
	width = |text| {
		value = U32.from_str(text) ? |_| InvalidWidth(text)
		if value >= 16 and value <= 3840 and decimal(text) {
			Ok(value)
		} else {
			Err(InvalidWidth(text))
		}
	}

	parse_demo : Str, Str -> Try(Spec.Parsed, [NotADemo(Str), InvalidDemo({ spec : Str, problem : Spec.Problem })])
	parse_demo = |path, source| {
		parsed = Spec.parse(source) ? |problem| InvalidDemo({ spec: path, problem })
		if parsed.demo {
			Ok(parsed)
		} else {
			Err(NotADemo(path))
		}
	}

	parse_frames_txt : Str -> Try(List(Frame), FrameError)
	parse_frames_txt = Spec.parse_frames_txt

	summarize : List(Frame) -> Try(Summary, FrameError)
	summarize = Spec.summarize_frames

	## The host emits one completion record between encoding and @done.
	read_completion : Str -> Try(Summary, [NoCompletion])
	read_completion = |output| {
		var $completion = Err(NoCompletion)
		for line in output.split_on("\n") {
			if line == "@done" {
				return $completion
			}
			match line.split_on("\t") {
				["@record", count, duration] if $completion.is_err() and decimal(count) and decimal(duration) => {
					frames = U64.from_str(count) ? |_| NoCompletion
					ms = U64.from_str(duration) ? |_| NoCompletion
					if frames == 0 or frames > 1200 or ms == 0 {
						return Err(NoCompletion)
					}
					$completion = Ok({ count: frames, duration: ms })
				}
				["@record", ..] => return Err(NoCompletion)
				_ => {}
			}
		}
		Err(NoCompletion)
	}
}

decimal : Str -> Bool
decimal = |text| !text.is_empty() and text.to_utf8().all(|byte| byte >= '0' and byte <= '9')

expect Record.parse_demo("other.scm", "(test \"x\" (steps (wait 1)))") == Err(NotADemo("other.scm"))

expect Record.parse_frames_txt("frame-0001.png\t3\nframe-0002.png\t40\n").map_ok(Record.summarize)
	== Ok(Ok({ count: 2, duration: 43 }))

expect Record.parse_frames_txt("frame-0001.png\t18446744073709551615\nframe-0002.png\t1\n") == Err(DurationOverflow)

expect Record.parse_frames_txt("frame-0001.png\t0\n") == Err(InvalidDuration(1))

expect Record.read_completion("@record\t2\t400\n@done\n") == Ok({ count: 2, duration: 400 })
	and Record.read_completion("@record\t2\t400\n") == Err(NoCompletion)
	and Record.read_completion("@done\n@record\t2\t400\n") == Err(NoCompletion)
	and Record.read_completion("@record\t0\t400\n@done\n") == Err(NoCompletion)
	and Record.read_completion("@record\t2\t400\n@record\t1\t200\n@done\n") == Err(NoCompletion)
