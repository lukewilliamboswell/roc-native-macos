#!/usr/bin/env bash
# Build the waits bench and run each of its specs (bench/waits/README.adoc).
#
#   bench/waits/run.sh             # an optimized build
#   bench/waits/run.sh --smoke     # the same, for the gate
#   NO_BUILD=1 bench/waits/run.sh  # reuse bench/waits/waits
#
# The platform must be built first (blueprint run build -- --platform).
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
case ${1:-} in
	--smoke | "") ;;
	*) echo "Usage: $0 [--smoke]" >&2; exit 2 ;;
esac

if [[ -z ${NO_BUILD:-} ]]; then
	read -r -a flags <<<"$(roc-stable "$root/scripts/build_flags.roc" -- speed)"
	(cd "$here" && "${ROC:-roc}" build src/main.roc "${flags[@]}" --output="$here/waits")
fi

for spec in "$here"/tests/specs/*.scm; do
	wire="$(roc-stable "$root/scripts/lower_spec.roc" -- "$(cat "$spec")")"
	perl -e 'alarm shift; exec @ARGV' "${TIMEOUT:-60}" "$here/waits" --spec "$here" <<<"$wire"
	echo "PASS $(basename "$spec" .scm)"
done
