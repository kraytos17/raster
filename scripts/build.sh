#!/bin/sh
# Build an Odin package, unless the binary already matches the sources.
#
# usage: build.sh OUTPUT PACKAGE [ODIN FLAGS...]
#
# A binary is up to date when it was built by the same compiler with the same
# flags and nothing under src/, native/ or the embedded fonts has changed since.
set -eu

out=$1
package=$2
shift 2
odin=${ODIN_BIN:-odin}
stamp="$out.stamp"
want="$("$odin" version) $package $*"

if [ -x "$out" ] && [ "$(cat "$stamp" 2>/dev/null)" = "$want" ] &&
	[ -z "$(find src native assets/fonts -newer "$stamp" -print -quit)" ]; then
	echo "$out is up to date"
	exit 0
fi

mkdir -p "$(dirname "$out")"
# Dated before the build, so an edit made while it runs is not missed.
printf '%s\n' "$want" >"$stamp.new"
"$odin" build "$package" -collection:src=src -out:"$out" "$@"
mv "$stamp.new" "$stamp"
