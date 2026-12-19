#!/usr/bin/env bash
# Link one mode of stage B. `roc build --keep-temp` compiles the app and
# keeps its object (its own link fails, as the host archive alone lacks the
# Swift part: that failure is expected and ignored); the system linker then
# joins the app's object, the Swift hazards and the Zig host.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
mode="$1"
ROC="${ROC:-roc}"
cp "$here/host/zig-out-$mode/lib/libhost.a" "$here/platform/targets/arm64mac/libhost.a"
kept="$( (cd "$here" && "$ROC" build app/main.roc --opt=speed --keep-temp --output="$here/build/unused" 2>&1 || true) | grep -A2 'Kept temporary directory' | grep 'roc/tmp' | tr -d ' ' | sed 's/\.$//')"
dir="$HOME/Library/Caches/roc/tmp/$(basename "$kept")"
object="$(ls "$dir"/roc_app_*.o | head -1)"
cp "$object" "$here/build/app.o"
rm -rf "$dir"
swiftc -O -o "$here/hazard-$mode" "$here/build/app.o" "$here/build/Hazards.o" "$here/host/zig-out-$mode/lib/libhost.a"
