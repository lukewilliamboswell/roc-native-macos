#!/bin/sh
# Install the native evaluator that searches the models, in the directory
# given as the only argument, unless the pinned copy is already there. Every
# copy is verified before use. evaluator.sha256 pins the release archive and
# the program inside it.
set -eu
pins="$(cd "$(dirname "$0")" && pwd)/evaluator.sha256"
dir=$1
version=v0.8.0
program="$dir/quint_evaluator-$version"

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
	digest=$(awk -v name="$1" '$2 == name { print $1 }' "$pins")
	[ -n "$digest" ] && [ "$(shasum -a 256 < "$2" | cut -d ' ' -f 1)" = "$digest" ]
}

if ! { [ -f "$program" ] && verify "$arch" "$program"; }; then
	mkdir -p "$dir"
	part=$(mktemp -d "$dir/part.XXXXXXXX")
	trap 'rm -rf "$part"' EXIT
	curl --fail --silent --show-error --location --retry 3 --output "$part/evaluator.tar.gz" \
		"https://github.com/quint-co/quint/releases/download/evaluator/$version/quint_evaluator-$arch-apple-darwin.tar.gz" ||
		fail "Could not download the evaluator."
	verify "$arch.tar.gz" "$part/evaluator.tar.gz" || fail "The downloaded evaluator does not match evaluator.sha256."
	tar -xzf "$part/evaluator.tar.gz" -C "$part" quint_evaluator
	verify "$arch" "$part/quint_evaluator" || fail "The unpacked evaluator does not match evaluator.sha256."
	mv -f "$part/quint_evaluator" "$program"
fi
echo "$program"
