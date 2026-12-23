## Staged for pure tests only. Any attempted native effect is a test failure.
StreamHost := [].{
	emit! : List(U8) => U8
	emit! = |_| crash "roc-star: macOS effects unavailable"
}
