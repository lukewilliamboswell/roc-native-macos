## Staged for pure tests only. Any attempted native effect is a test failure.
CmdHost := [].{
	output! : List(U8) => List(U8)
	output! = |_| crash "roc-star: macOS effects unavailable"

	spawn! : List(U8) => List(U8)
	spawn! = |_| crash "roc-star: macOS effects unavailable"

	boxed! : U64 => Box(U64)
	boxed! = |_| crash "roc-star: macOS effects unavailable"

	read! : U64, U8 => List(U8)
	read! = |_, _| crash "roc-star: macOS effects unavailable"

	line! : U64 => List(U8)
	line! = |_| crash "roc-star: macOS effects unavailable"

	write! : U64, List(U8) => List(U8)
	write! = |_, _| crash "roc-star: macOS effects unavailable"

	wait! : U64 => List(U8)
	wait! = |_| crash "roc-star: macOS effects unavailable"

	close_input! : U64 => U8
	close_input! = |_| crash "roc-star: macOS effects unavailable"

	kill! : U64 => U8
	kill! = |_| crash "roc-star: macOS effects unavailable"
}
