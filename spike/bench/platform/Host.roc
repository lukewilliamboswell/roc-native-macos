## The hosted functions of the bench. `sleep!`, `gate!`, `wait!`, `read!`,
## `swap!` and `send!` wait: on a coroutine they park it, on the baseline
## they block the job's thread. A timer or a socket is a host-owned
## resource: Roc holds a `Box(U64)` whose memory is a slot of the host's
## typed heap, and the host learns of the last drop from `roc_dealloc`.
Host := [].{

	## Wait `ms` milliseconds (0: yield once). Answers 1 when the job
	## resumed on another thread than it parked on.
	sleep! : U64 => U64

	## Wait until the harness opens the job's gate. Answers as `sleep!`.
	gate! : () => U64

	## Open the partner job's gate, then wait at this job's own.
	swap! : () => U64

	## A timer resource that is due `ms` milliseconds from now.
	timer! : U64 => Box(U64)

	## Wait for the timer behind `token`. 0 it fired, 1 the token is stale
	## or foreign, 2 the timer was released while the job waited.
	wait! : U64 => U64

	## Wait for a timer, given its box: the reference moves to the host,
	## which holds it for the length of the wait and drops it after. 0 it
	## fired.
	await! : Box(U64) => U64

	## A connection to the harness's loopback server, as a resource.
	socket! : () => Box(U64)

	## Up to `max` bytes from the socket behind `token`; empty at the end
	## of the stream, or when the token no longer names a live socket.
	read! : U64, U64 => List(U8)

	## Send one update of `bytes` to the page. Waits while the page is
	## behind. Answers how many updates were queued when it was taken.
	send! : List(U8) => U64

	## Report a number to the host (the depth a recursion reached).
	note! : U64, U64 => {}
}
