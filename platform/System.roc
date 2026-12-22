import WaitHost

## Effects on time for the jobs of worker tasks.
System := [].{

	## In a worker task, wait at least `ms` milliseconds, and at most about
	## 49.7 days (4,294,967,295 ms). Time that the Mac is asleep does not
	## count.
	## A job that waits holds no worker, so other jobs run meanwhile. `0` is
	## different: the running jobs go first, but the job keeps its worker, so
	## a loop of these holds back the jobs that are queued. The page
	## and a worker preparation get `WrongContext` at once.
	##
	## A cancelled job stops waiting at once. In a spec the wait takes real
	## time, and the spec's virtual clock does not move.
	sleep! : U64 => Try({}, [WrongContext])
	sleep! = |ms| match WaitHost.sleep!(ms.min(4_294_967_295)) {
		0 => Ok({})
		254 => Err(WrongContext)
		_ => crash "contract: System.sleep! received an unrelated answer"
	}
}
