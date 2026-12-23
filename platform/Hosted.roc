## The platform's private hosted functions. `GrantHost` calls the grant
## registration functions during startup. `Effects` supplies the worker
## runtime with lambdas for synchronous effects on handles. A worker's
## `File` and `Builder` methods call them through the files and builders
## that carry the effects.
##
## The platform root binds these functions to the Swift host. A worker
## may call the file effects while running a task or a preparation. The `append!`, `append_file!` and
## `finish!` statuses are 0 done, 1 over the job's output bound (`append!`
## only), 2 not an open builder, and 3 a builder the call that opened it
## has left behind.
##
## A token names a handle in the instance's own heap, and is read from its
## `Box(U64)`. Roc can drop the box as it reads the token, so no other hosted
## call may run between that read and the call that uses the token, not even in
## a later argument of the call. A file's handle stays open until the job's
## call returns, whatever runs in between.
Hosted := [].{

	## The `len` bytes at `start` of the file behind `token`: exactly `len`
	## bytes, or an empty list when the host can no longer read the file. The list
	## is fresh and owned by Roc.
	read! : U64, U64, U64 => List(U8)

	## The size in bytes of the file behind `token` (a file the job was
	## sent, or one a builder finished).
	size! : U64 => U64

	## A fresh handle in the instance's heap, with no object behind it yet:
	## `open!` makes it a builder and `finish!` a file. More live handles than
	## the heap holds is a `resource_limit` fault of the job's instance.
	mint! : () => Box(U64)

	## Make the handle `token` a builder of a file named `name` (UTF-8) of
	## media type `mime`, starting with the range `start`, `len` of the file
	## behind `from` (by reference, no copy), or empty when `from` is 0.
	## Answers 0.
	open! : U64, List(U8), List(U8), U64, U64, U64 => U8

	## Append a copy of `bytes` to the builder `token`. Answers 0 when it
	## did, 1 when the job's output would exceed its bound (nothing was
	## appended), 2 when `token` is not an open builder, 3 when the call that
	## opened it has returned.
	append! : U64, List(U8) => U8

	## Append the range `start`, `len` of the file behind `file` to the
	## builder `token`, by reference. Answers as `append!`, never 1.
	append_file! : U64, U64, U64, U64 => U8

	## Finish the builder `token` into an immutable file behind the fresh
	## handle `file` (from `mint!`). Answers 0, 2 when `token` is not an
	## open builder, or 3 when the call that opened it has returned. A
	## finished builder takes nothing more.
	finish! : U64, U64 => U8

	## Register each optional service during the main-thread startup pass.
	## The status is 0 when registered or 254 outside the main-thread context.
	register_audio! : () => U8
	register_sqlite! : () => U8
	register_http! : () => U8
	register_workers! : () => U8
}
