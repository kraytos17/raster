#!/bin/sh
# Download the files a manifest lists into assets/, checking each against its
# SHA-256. They are gitignored; the manifests reproduce them.
#
# usage: fetch-assets.sh MANIFEST...
set -eu

jobs=4

# One file: fetch-assets.sh --one SHA PATH URL
if [ "${1:-}" = --one ]; then
	sha=$2
	file=assets/$3
	url=$4
	if [ -f "$file" ] && [ "$(sha256sum "$file" | cut -d' ' -f1)" = "$sha" ]; then
		exit 0
	fi
	echo "fetch $3"
	mkdir -p "$(dirname "$file")"
	# A failed or interrupted download leaves nothing behind.
	partial="$file.tmp"
	trap 'rm -f "$partial"' EXIT
	trap 'exit 1' HUP INT TERM
	curl -fsSL --max-time 600 -o "$partial" "$url"
	actual=$(sha256sum "$partial" | cut -d' ' -f1)
	if [ "$actual" != "$sha" ]; then
		echo "checksum mismatch for $3: got $actual want $sha" >&2
		exit 1
	fi
	mv "$partial" "$file"
	exit 0
fi

[ $# -gt 0 ] || { echo "usage: $0 MANIFEST..." >&2; exit 2; }
if ! sed -e '/^#/d' -e '/^$/d' "$@" | xargs -n 3 -P "$jobs" sh "$0" --one; then
	echo "some downloads failed; run it again to resume" >&2
	exit 1
fi
echo "assets are up to date"
