## Staged for pure tests only. Any attempted native effect is a test failure.
CmdHost := [].{
	output! : List(U8) => List(U8)
	output! = |_| crash "roc-star: macOS effects unavailable"
}
