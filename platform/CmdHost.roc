## The hosted functions behind `Cmd`. The ones that wait are the worker
## runtime's (`host/zig/src/cmd.zig`). An answer holds little-endian numbers and
## starts with a status byte, which `Cmd.roc` decodes.
CmdHost := [].{

	## Run a program to its end. After 0 come how it ended, the length of its
	## output as a `U64`, the output and the errors.
	output! : List(U8) => List(U8)
}
