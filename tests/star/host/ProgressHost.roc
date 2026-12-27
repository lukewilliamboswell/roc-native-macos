## Staged for pure tests only. Any attempted native effect is a test failure.
ProgressHost := [].{
	report! : U64, U64, U8 => U8
	report! = |_, _, _| crash "roc-star: macOS effects unavailable"
}
