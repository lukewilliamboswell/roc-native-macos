#!/usr/bin/env bash
# Build the files benchmark. Its specs do the measuring, by counting work
# (bench/files/README.adoc), so --smoke only has to build the app they run.
set -euo pipefail
cd "$(dirname "$0")"
case ${1:-} in
	--smoke | "") ;;
	*) echo "Usage: $0 [--smoke]" >&2; exit 2 ;;
esac
"${ROC:-roc}" build src/main.roc --opt=speed --specialize=no --output=files
