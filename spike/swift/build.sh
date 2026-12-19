#!/usr/bin/env bash
# Build stage B: the Zig host (zio), the Swift hazards and the Roc app into
# hazard-ws (work stealing) and hazard-pinned.
#
# The Roc app's object comes from `roc build --keep-temp`; the final link is
# the system's (swiftc), since this is a test binary and the Swift hazards
# use Foundation freely. Nothing here is a linker input of the platform.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
ROC="${ROC:-roc}"
ZIG="${ZIG:-zig}"
mkdir -p "$here/build" "$here/platform/targets/arm64mac"
swiftc -O -parse-as-library -module-name Hazards -emit-object "$here/Hazards.swift" -o "$here/build/Hazards.o"
for mode in ws pinned; do
	pinned=false
	[[ $mode == pinned ]] && pinned=true
	(cd "$here/host" && "$ZIG" build -Doptimize=ReleaseFast -Dpinned="$pinned" --prefix "$here/host/zig-out-$mode")
	"$here/link.sh" "$mode"
	echo "built $here/hazard-$mode"
done
