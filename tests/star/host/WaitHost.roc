## Staged for pure tests only. Any attempted native effect is a test failure.
WaitHost := [].{
	sleep! : U64 => U8
	sleep! = |_| crash "roc-star: macOS effects unavailable"
}
