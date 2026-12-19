#!/usr/bin/env bash
# Run every hazard of stage B in both scheduling modes, each in a process
# of its own (some are meant to crash), and print what each did.
#
#   spike/swift/run.sh            # build, then run
#   NO_BUILD=1 spike/swift/run.sh
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
[[ -n ${NO_BUILD:-} ]] || "$here/build.sh" >/dev/null 2>&1 || { echo "build failed"; exit 1; }
names=("0 Swift -> Roc -> hosted -> park; object and defer alive"
	"1 Thread.current, threadDictionary, pthread_self across a park"
	"2 C thread-local address across a park"
	"3 autorelease pool open across a park"
	"4 two jobs on one thread, pools open across parks, popped out of order"
	"5 os_unfair_lock held across a park"
	"6 os_unfair_lock held by a parked job, taken by another on its thread"
	"7 exclusive access to a class property open across a park"
	"8 two jobs on one thread, accesses begun and ended out of order"
	"9 stopped while parked, jump point below the Swift frame"
	"10 stopped inside Roc, jump point above the Swift frame"
	"11 Swift recursion 40,000 deep past the committed stack, then a park"
	"12 a 2 MiB C frame (stack probe) past the committed stack, then a park")
extra=("" "" "" "" "JOBS=2 EXECUTORS=1" "" "JOBS=2 EXECUTORS=1" "" "JOBS=2 EXECUTORS=1" "STOP_MS=200" "STOP_MS=200" "" "")
for i in "${!names[@]}"; do
	echo "== ${names[$i]}${extra[$i]:+  [${extra[$i]}]}"
	for mode in ws pinned; do
		out="$(env HAZARD="$i" ${extra[$i]} perl -e 'alarm shift; exec @ARGV' 30 "$here/hazard-$mode" 2>&1)"
		status=$?
		case $status in
		0) how="exit 0" ;;
		132) how="killed: SIGILL (a trap: a runtime's fatal error)" ;;
		133) how="killed: SIGTRAP (a runtime's fatal error)" ;;
		134) how="killed: SIGABRT" ;;
		137) how="killed: SIGKILL (libplatform ends a process that misuses os_unfair_lock)" ;;
		138) how="killed: SIGBUS" ;;
		139) how="killed: SIGSEGV" ;;
		142) how="killed: still running after 30 s (deadlock)" ;;
		*) how="exit $status" ;;
		esac
		printf '   %-7s %s\n' "$mode" "$how"
		printf '%s\n' "$out" | sed 's/^/           /' | head -6
	done
done
