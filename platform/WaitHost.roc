## The hosted functions of effects that wait. While one waits, its job holds
## no thread, so other jobs run. Only a worker task's job may wait.
##
## The worker runtime (`host/zig/src/jobs.zig`) defines these functions, and
## only the module that offers an effect imports them, so an app that never
## waits links nothing for it.
WaitHost := [].{

	## Wait at least this many milliseconds. Answers 0, or 254 at once when
	## the caller may not wait.
	sleep! : U64 => U8
}
