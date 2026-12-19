app [job!] { pf: platform "../platform/main.roc" }

import pf.Host

## The job bodies of the bench (spike/bench/run.sh). A job is a kind and an
## argument, and answers a number.
##
##  0 sleep `arg` ms                         12 scratch, then sleep `arg` ms
##  1 a timer held across its wait           13 scratch, then wait at the gate
##  2 a socket: read to the end              14 scratch, then a socket's first line
##  3 a timer dropped before its wait        15 wait at the gate `arg` times
##  4 a token used after its slot is reused  16 swap with the partner `arg` times
##  5 yield `arg` times                      17 build and drop a list of `arg` items
##  6 recurse `arg` deep, then yield         18 mint and drop a timer `arg` times
##  7 recurse without end                    19 hold `arg` timers at once
##  8 a list held across a yield             20 a short job
##  9 spin `arg` steps, never yielding       21 allocate without end
## 10 hold timers and a list, then wait      22 send `arg` updates to the page
## 11 box and drop `arg` numbers            23 the second partner of a swap
## 24 sleep `arg` ms, again and again        25 recurse `arg` deep, then the gate
## 26 a timer whose box the host holds while it waits
## 27 `arg` steps of F64 and Dec arithmetic, never yielding
## 28 hold four timers and a list, then spin `arg` steps
job! : U64, U64 => U64
job! = |kind, arg|
	match kind {
		0 => Host.sleep!(arg)
		1 => {
			timer = Host.timer!(arg)
			fired = Host.wait!(Box.unbox(timer))
			# The box is read again after the wait, so it lives across it.
			fired + Box.unbox(timer) % 1
		}
		2 => {
			socket = Host.socket!()
			drain!(socket, 0)
		}
		3 => {
			token = Box.unbox(Host.timer!(arg))
			Host.wait!(token)
		}
		4 => {
			stale = Box.unbox(Host.timer!(1))
			fresh = Host.timer!(arg)
			first = Host.wait!(stale)
			second = Host.wait!(Box.unbox(fresh))
			first * 10 + second + Box.unbox(fresh) % 1
		}
		5 => naps!(arg, 0)
		6 => deep!(arg, arg)
		7 => forever!(arg)
		8 => {
			items = build(arg, [])
			_ = Host.sleep!(0)
			items.fold(0, |sum, s| sum + s.count_utf8_bytes())
		}
		9 => spin(arg, 0)
		10 => {
			timers = [Host.timer!(arg), Host.timer!(arg), Host.timer!(arg), Host.timer!(arg)]
			items = build(1000, [])
			fired = match timers.first() {
				Ok(timer) => Host.wait!(Box.unbox(timer))
				Err(_) => 9
			}
			# Each box and each string is read again after the wait: Roc
			# drops a value at its last use, and a token copied out of a
			# box does not hold the box.
			fired + timers.fold(0, |acc, timer| acc + Box.unbox(timer) % 1) + items.fold(0, |acc, item| acc + item.count_utf8_bytes() % 1)
		}
		11 => churn(arg, 0)
		12 => scratch() + Host.sleep!(arg)
		13 => scratch() + Host.gate!()
		14 => {
			seen = scratch()
			socket = Host.socket!()
			seen + Host.read!(Box.unbox(socket), 4096).len() + Box.unbox(socket) % 1
		}
		15 => gates!(arg, 0)
		16 => swaps!(arg, 0)
		17 => build(arg, []).len()
		18 => handles!(arg, 0)
		19 => hold!(arg, [])
		20 => "a short job, number ${arg.to_str()}".count_utf8_bytes()
		21 => churn_forever(arg)
		22 => stream!(arg, 0)
		23 => Host.gate!() + swaps!(arg, 0)
		24 => sleeps!(arg, 0)
		25 => sink!(arg, arg)
		26 => Host.await!(Host.timer!(arg))
		27 => numbers(arg, 0.3, 0.3, 0)
		29 => use_and_spin!(arg, 0)
		28 => {
			timers = [Host.timer!(600_000), Host.timer!(600_000), Host.timer!(600_000), Host.timer!(600_000)]
			items = build(1000, [])
			spun = spin(arg, 0)
			# Each box and each string is read after the spin, and the
			# reading depends on what the spin answered, so they live
			# across it.
			timers.fold(spun, |acc, timer| acc.plus_wrap(Box.unbox(timer))) % 2 + items.fold(spun, |acc, item| acc.plus_wrap(item.count_utf8_bytes())) % 2
		}
		_ => 0
	}

## What a crawler's job does before its first read: allocate a few hundred
## KiB, use it, and free it.
scratch : () -> U64
scratch = || {
	page = List.repeat(7.U8, 300_000)
	text = "x".repeat(20_000)
	(page.len() + text.count_utf8_bytes()) % 2
}

drain! : Box(U64), U64 => U64
drain! = |socket, seen| {
	bytes = Host.read!(Box.unbox(socket), 4096)
	if bytes.is_empty() {
		seen
	} else {
		drain!(socket, seen + bytes.len())
	}
}

naps! : U64, U64 => U64
naps! = |left, acc|
	if left == 0 {
		acc
	} else {
		naps!(left - 1, acc + Host.sleep!(0))
	}

gates! : U64, U64 => U64
gates! = |left, acc|
	if left == 0 {
		acc
	} else {
		gates!(left - 1, acc + Host.gate!())
	}

swaps! : U64, U64 => U64
swaps! = |left, acc|
	if left == 0 {
		acc
	} else {
		swaps!(left - 1, acc + Host.swap!())
	}

## Sleep until stopped: a waiter that keeps waking.
sleeps! : U64, U64 => U64
sleeps! = |ms, acc| sleeps!(ms, acc + Host.sleep!(ms))

## Not a tail call: each level keeps a frame.
sink! : U64, U64 => U64
sink! = |left, total|
	if left == 0 {
		Host.note!(1, total)
		Host.gate!()
	} else {
		1 + sink!(left - 1, total)
	}

## Not a tail call: each level keeps a frame.
deep! : U64, U64 => U64
deep! = |left, total|
	if left == 0 {
		Host.note!(1, total)
		Host.sleep!(0)
	} else {
		1 + deep!(left - 1, total)
	}

forever! : U64 => U64
forever! = |n| 1 + forever!(n + 1)

## A multiply and an exclusive or per step: a loop the optimizer cannot close.
spin : U64, U64 -> U64
spin = |left, acc| if left == 0 { acc } else { spin(left - 1, acc.times_wrap(6364136223846793005).bitwise_xor(left)) }

## A chaotic map in F64 and the same map in Dec, a bit of each folded into
## the answer every step: one wrong floating-point or general register at
## any step and the answer is another number.
numbers : U64, F64, Dec, U64 -> U64
numbers = |left, x, d, acc|
	if left == 0 {
		acc
	} else {
		next_x = 3.99 * x * (1.0 - x)
		next_d = 3.99 * d * (1.0 - d)
		bit_x = if next_x > 0.5 { 1 } else { 0 }
		bit_d = if next_d > 0.5 { 2 } else { 0 }
		numbers(left - 1, next_x, next_d, acc.times_wrap(6364136223846793005).plus_wrap(bit_x + bit_d))
	}

build : U64, List(Str) -> List(Str)
build = |left, acc| if left == 0 { acc } else { build(left - 1, acc.append("item number ${left.to_str()} of the list")) }

## One boxed number allocated and dropped per step.
churn : U64, U64 -> U64
churn = |left, acc| if left == 0 { acc } else { churn(left - 1, acc.plus_wrap(Box.unbox(Box.box(left)))) }

churn_forever : U64 -> U64
churn_forever = |n| churn_forever(Box.unbox(Box.box(n.plus_wrap(1))))

## A timer minted and dropped per step: its box dies before the next mint.
handles! : U64, U64 => U64
handles! = |left, acc|
	if left == 0 {
		acc
	} else {
		handles!(left - 1, acc.plus_wrap(Box.unbox(Host.timer!(1)) % 2))
	}

# A wait on a handle, then computing long enough to be preempted, again and
# again: the log of a preempted run has operations on handles in it.
use_and_spin! : U64, U64 => U64
use_and_spin! = |left, acc|
	if left == 0 {
		acc
	} else {
		fired = Host.await!(Host.timer!(1))
		# The loop's length depends on what the wait answered, so that it is
		# computed here and not when the program is built.
		use_and_spin!(left - 1, acc.plus_wrap(spin(2_000_000 + fired % 2, acc) % 2))
	}

hold! : U64, List(Box(U64)) => U64
hold! = |left, held|
	if left == 0 {
		held.len()
	} else {
		hold!(left - 1, held.append(Host.timer!(1)))
	}

stream! : U64, U64 => U64
stream! = |left, deepest|
	if left == 0 {
		deepest
	} else {
		queued = Host.send!("update ${left.to_str()}".to_utf8())
		stream!(left - 1, if queued > deepest { queued } else { deepest })
	}
