## A closed union with module-owned transitions. Callers can inspect the
## phase without constructing an impossible state, such as a running
## countdown with no time remaining.
Countdown :: [
	Idle(U64),
	Running({ remaining_ms : U64, target_ms : U64 }),
	Paused({ remaining_ms : U64, target_ms : U64 }),
	Finished(U64),
].{

	is_eq : _

	## Make an idle countdown with a positive target (at least one millisecond).
	idle : U64 -> Countdown
	idle = |target| Countdown.Idle(if (target == 0) 1 else target)

	## Only an idle or finished countdown accepts a new positive duration.
	set_target : Countdown, U64 -> Countdown
	set_target = |countdown, target|
		if target == 0 {
			countdown
		} else {
			match countdown {
				Countdown.Idle(_) | Countdown.Finished(_) => Countdown.Idle(target)
				_ => countdown
			}
		}

	## Start an idle countdown at its full duration.
	start : Countdown -> Countdown
	start = |countdown| match countdown {
		Countdown.Idle(target) => Countdown.Running({ remaining_ms: target, target_ms: target })
		_ => countdown
	}

	# tag::tick[]
	## Count down while running. Finish as soon as a tick reaches or
	## crosses zero, retaining the target so it can be repeated.
	tick : Countdown, { delta_ms : U64 } -> Countdown
	tick = |countdown, { delta_ms }| match countdown {
		Countdown.Running({ remaining_ms: left, target_ms: target }) =>
			if delta_ms >= left {
				Countdown.Finished(target)
			} else {
				Countdown.Running({ remaining_ms: left - delta_ms, target_ms: target })
			}
		_ => countdown
	}
	# end::tick[]

	## Pause at the current reading.
	pause : Countdown -> Countdown
	pause = |countdown| match countdown {
		Countdown.Running(time) => Countdown.Paused(time)
		_ => countdown
	}

	## Resume at the saved reading.
	resume : Countdown -> Countdown
	resume = |countdown| match countdown {
		Countdown.Paused(time) => Countdown.Running(time)
		_ => countdown
	}

	## Start a finished countdown at its full duration again.
	repeat : Countdown -> Countdown
	repeat = |countdown| match countdown {
		Countdown.Finished(target) => Countdown.start(Countdown.idle(target))
		_ => countdown
	}

	## Return to the configured duration and stop.
	reset : Countdown -> Countdown
	reset = |countdown| Countdown.idle(Countdown.target_ms(countdown))

	## The time left on the display.
	remaining_ms : Countdown -> U64
	remaining_ms = |countdown| match countdown {
		Countdown.Idle(target) => target
		Countdown.Running(time) | Countdown.Paused(time) => time.remaining_ms
		Countdown.Finished(_) => 0
	}

	## The full duration, including when the countdown has finished.
	target_ms : Countdown -> U64
	target_ms = |countdown| match countdown {
		Countdown.Idle(target) | Countdown.Finished(target) => target
		Countdown.Running(time) | Countdown.Paused(time) => time.target_ms
	}

	## A read-only phase for the view and the tests.
	Phase : [Idle, Running, Paused, Finished]

	phase : Countdown -> Phase
	phase = |countdown| match countdown {
		Countdown.Idle(_) => Idle
		Countdown.Running(_) => Running
		Countdown.Paused(_) => Paused
		Countdown.Finished(_) => Finished
	}
}

## Paused ticks and changes to the duration leave the reading and target alone.
expect {
	running = Countdown.idle(1000).start().tick({ delta_ms: 300 })
	paused = running.pause()
	paused.tick({ delta_ms: 300 }) == paused
		and paused.set_target(2000) == paused
		and paused.resume() == running
}

## A large tick finishes at zero, Repeat restores the target, and Reset stops it.
expect {
	running = Countdown.idle(1000).start()
	finished = running.tick({ delta_ms: 1300 })
	finished.phase() == Finished
		and finished.remaining_ms() == 0
		and finished.repeat() == running
		and finished.reset() == Countdown.idle(1000)
}

## Reject a zero replacement target. Even an idle countdown made with zero
## can start with a positive duration.
expect Countdown.idle(1000).set_target(0) == Countdown.idle(1000) and Countdown.idle(0).start().remaining_ms() > 0
