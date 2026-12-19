#!/usr/bin/env bash
# Build the bench: the Zig host as libhost.a, once for each of zio's
# scheduling modes, and the Roc jobs linked with each.
#
#   spike/bench/build.sh             # bench-ws (work stealing) and bench-pinned
#   OPT=Debug spike/bench/build.sh   # the host without optimization
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
ROC="${ROC:-roc}"
ZIG="${ZIG:-zig}"
opt="${OPT:-ReleaseFast}"
mkdir -p "$here/platform/targets/arm64mac"
for mode in ws pinned; do
	pinned=false
	[[ $mode == pinned ]] && pinned=true
	(cd "$here/host" && "$ZIG" build -Doptimize="$opt" -Dpinned="$pinned" --prefix "$here/host/zig-out-$mode")
	cp "$here/host/zig-out-$mode/lib/libhost.a" "$here/platform/targets/arm64mac/libhost.a"
	(cd "$here" && "$ROC" build jobs/main.roc --opt=speed --output="$here/bench-$mode" >/dev/null)
	echo "built $here/bench-$mode"
done
