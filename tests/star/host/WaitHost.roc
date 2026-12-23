## Staged for pure tests only. Any attempted native effect is a test failure.
WaitHost := [].{
	sleep! : U64 => U8
	sleep! = |_| crash "roc-star: macOS effects unavailable"

	look_again! : U64, U64 => U8
	look_again! = |_, _| crash "roc-star: macOS effects unavailable"

	stored! : () => U8
	stored! = || crash "roc-star: macOS effects unavailable"

	read! : () => U8
	read! = || crash "roc-star: macOS effects unavailable"
}
