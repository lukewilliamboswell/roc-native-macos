#!/bin/sh
# Install the Rust evaluator that `quint run` uses. `npm ci --prefix models`
# runs this script. Quint would otherwise fetch the evaluator during a check
# and trust any copy it finds. `--check` verifies the installed copy.
# evaluator.sha256 pins the release archive and the program inside it.
set -eu
cd "$(dirname "$0")"

version=v0.8.0
quint=node_modules/@informalsystems/quint
dir=node_modules/.quint/rust-evaluator-$version

fail() {
	echo "install-evaluator: $1" >&2
	exit 1
}

[ "$(uname -s)" = Darwin ] || fail "The evaluator is pinned for macOS only."
case "$(uname -m)" in
	arm64) arch=aarch64 ;;
	x86_64) arch=x86_64 ;;
	*) fail "The evaluator is not pinned for $(uname -m)." ;;
esac

verify() {
	digest=$(awk -v name="$1" '$2 == name { print $1 }' evaluator.sha256)
	[ -n "$digest" ] && [ "$(shasum -a 256 < "$2" | cut -d ' ' -f 1)" = "$digest" ]
}

installed=$(sed -n 's/^  "version": "\(.*\)",*$/\1/p' "$quint/package.json" 2>/dev/null || true)
{ [ -n "$installed" ] && grep -q "\"@informalsystems/quint\": \"$installed\"" package.json; } ||
	fail "Install the pinned Quint with npm ci --prefix models."
grep -q "QUINT_EVALUATOR_VERSION = '$version'" "$quint/dist/src/rust/binaryManager.js" ||
	fail "Quint $installed wants another evaluator than $version. Update this script and evaluator.sha256."

if [ -f "$dir/quint_evaluator" ] && verify "$arch" "$dir/quint_evaluator"; then
	exit 0
fi
[ "${1:-}" != --check ] || fail "The evaluator is missing or changed. Run npm ci --prefix models."

part=$(mktemp -d node_modules/.evaluator.XXXXXXXX)
trap 'rm -rf "$part"' EXIT
curl --fail --silent --show-error --location --retry 3 --output "$part/evaluator.tar.gz" \
	"https://github.com/quint-co/quint/releases/download/evaluator/$version/quint_evaluator-$arch-apple-darwin.tar.gz"
verify "$arch.tar.gz" "$part/evaluator.tar.gz" || fail "The downloaded evaluator does not match evaluator.sha256."
tar -xzf "$part/evaluator.tar.gz" -C "$part" quint_evaluator
verify "$arch" "$part/quint_evaluator" || fail "The unpacked evaluator does not match evaluator.sha256."
mkdir -p "$dir"
mv -f "$part/quint_evaluator" "$dir/quint_evaluator"
