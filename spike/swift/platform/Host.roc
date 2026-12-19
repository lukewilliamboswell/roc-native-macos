Host := [].{
	## Park the job for `ms` milliseconds. 1 when it resumed on another
	## thread than it parked on, else 0.
	sleep! : U64 => U64
}
