## Staged for pure tests only. Any attempted native effect is a test failure.
Hosted := [].{
	read! : U64, U64, U64 => List(U8)
	read! = |_, _, _| crash "roc-star: macOS effects unavailable"

	size! : U64 => U64
	size! = |_| crash "roc-star: macOS effects unavailable"

	mint! : () => Box(U64)
	mint! = || crash "roc-star: macOS effects unavailable"

	open! : U64, List(U8), List(U8), U64, U64, U64 => U8
	open! = |_, _, _, _, _, _| crash "roc-star: macOS effects unavailable"

	append! : U64, List(U8) => U8
	append! = |_, _| crash "roc-star: macOS effects unavailable"

	append_file! : U64, U64, U64, U64 => U8
	append_file! = |_, _, _, _| crash "roc-star: macOS effects unavailable"

	finish! : U64, U64 => U8
	finish! = |_, _| crash "roc-star: macOS effects unavailable"
}
