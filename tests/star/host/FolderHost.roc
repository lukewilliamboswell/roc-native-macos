## Staged for pure tests only. Any attempted native effect is a test failure.
FolderHost := [].{
	open! : U64, List(U8) => List(U8)
	open! = |_, _| crash "roc-star: macOS effects unavailable"

	entries! : U64, U8 => List(U8)
	entries! = |_, _| crash "roc-star: macOS effects unavailable"

	more! : U64, U64 => List(U8)
	more! = |_, _| crash "roc-star: macOS effects unavailable"

	boxed! : U64 => Box(U64)
	boxed! = |_| crash "roc-star: macOS effects unavailable"
}
