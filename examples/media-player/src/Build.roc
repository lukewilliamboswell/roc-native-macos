import "../config/selected/build.txt" as build_text : Str

## Values this build embeds. The tool selects config/release/ by default.
## Copy it to config/staging/ or config/dev/ and change build.txt to "on"
## to show the visualizer's timing mode in that build. See
## `Player.timing_readout` for where the setting is read.
Build := [].{
	frame_timing : [Off, On]
	frame_timing = match build_text.trim() {
		"off" => Off
		"on" => On
		_ => crash "config/selected/build.txt: expected on or off"
	}
}
