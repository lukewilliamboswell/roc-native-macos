#!/bin/sh
# Make the certificates of the TLS checks again, in the directory that you name. The
# root is trusted only by who names it, and the keys of both authorities are thrown away.
# Certificates from before July 2019 may be valid for longer than 825 days.
set -eu
out=$1 work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
make() { # name, subject, issuer or "self", end, extensions
	openssl ecparam -name prime256v1 -genkey -noout -out "$work/$1.key"
	openssl req -new -key "$work/$1.key" -subj "/CN=$2" -out "$work/$1.csr"
	printf '%b' "$5" > "$work/$1.ext"
	if [ "$3" = self ]; then set -- "$1" "$4" -signkey "$work/$1.key"
	else set -- "$1" "$4" -CA "$work/$3.pem" -CAkey "$work/$3.key" -CAcreateserial; fi
	name=$1 end=$2; shift 2
	openssl x509 -req -in "$work/$name.csr" "$@" -extfile "$work/$name.ext" -not_before 20190601000000Z -not_after "$end" -out "$work/$name.pem"
}
authority='basicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign\nsubjectKeyIdentifier=hash\n'
server='basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\nsubjectAltName=DNS:'
make root 'roc-native-macos test root' self 20490601000000Z "$authority"
make middle 'roc-native-macos test intermediate' root 20490601000000Z "$authority"
make server localhost middle 20490601000000Z "${server}localhost\n"
make expired localhost middle 20190701000000Z "${server}localhost\n"
cat "$work/server.pem" "$work/middle.pem" > "$out/chain.pem"
for name in root middle expired; do cp "$work/$name.pem" "$out/$name.pem"; done
cp "$work/server.key" "$out/server-key.pem"
