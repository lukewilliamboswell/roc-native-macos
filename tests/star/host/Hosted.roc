## Staged for pure tests only. Any attempted native effect is a test failure.
Hosted := [].{
	read! : U64, U64, U64 => U8
	read! = |_, _, _| crash "roc-star: macOS effects unavailable"

	read_bytes! : () => List(U8)
	read_bytes! = || crash "roc-star: macOS effects unavailable"

	digest! : U64, U64, U64, U64, U64, U8 => U8
	digest! = |_, _, _, _, _, _| crash "roc-star: macOS effects unavailable"

	size! : U64 => U64
	size! = |_| crash "roc-star: macOS effects unavailable"

	mint! : () => Box(U64)
	mint! = || crash "roc-star: macOS effects unavailable"

	open! : U64, List(U8), List(U8) => U8
	open! = |_, _, _| crash "roc-star: macOS effects unavailable"

	append! : U64, List(U8) => U8
	append! = |_, _| crash "roc-star: macOS effects unavailable"

	append_file! : U64, U64, U64, U64 => U8
	append_file! = |_, _, _, _| crash "roc-star: macOS effects unavailable"

	finish! : U64 => U8
	finish! = |_| crash "roc-star: macOS effects unavailable"

	mime! : U64 => List(U8)
	mime! = |_| crash "roc-star: macOS effects unavailable"

	store! : U64, U64, U64, List(U8) => U8
	store! = |_, _, _, _| crash "roc-star: macOS effects unavailable"

	stored! : List(U8) => U8
	stored! = |_| crash "roc-star: macOS effects unavailable"

	remove_stored! : List(U8) => U8
	remove_stored! = |_| crash "roc-star: macOS effects unavailable"

	asset! : List(U8) => U8
	asset! = |_| crash "roc-star: macOS effects unavailable"

	answer_stored! : U64 => U8
	answer_stored! = |_| crash "roc-star: macOS effects unavailable"

	## Register each optional service during the main-thread startup pass.
	register_audio! : () => U8
	register_audio! = || crash "roc-star: macOS effects unavailable"

	register_sqlite! : () => U8
	register_sqlite! = || crash "roc-star: macOS effects unavailable"

	register_notifications! : () => U8
	register_notifications! = || crash "roc-star: macOS effects unavailable"

	register_tcp! : () => U8
	register_tcp! = || crash "roc-star: macOS effects unavailable"

	register_cmd! : () => U8
	register_cmd! = || crash "roc-star: macOS effects unavailable"
	register_http! : () => U8
	register_http! = || crash "roc-star: macOS effects unavailable"
	register_workers! : () => U8
	register_workers! = || crash "roc-star: macOS effects unavailable"
}
