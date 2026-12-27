## Staged for pure tests only. Any attempted native effect is a test failure.
JobInputHost := [].{
	clock_now! : {} => List(U8)
	clock_now! = |_| crash "roc-star: macOS effects unavailable"

	clock_monotonic! : {} => List(U8)
	clock_monotonic! = |_| crash "roc-star: macOS effects unavailable"

	random_bytes! : U64 => List(U8)
	random_bytes! = |_| crash "roc-star: macOS effects unavailable"
}
