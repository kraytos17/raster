#!/usr/bin/env sh
# Type-check and vet each package named on the command line.
# The checker flags of ols.json, warnings as errors.
set -eu

odin_bin="${ODIN_BIN:-odin}"
vet="-vet -vet-shadowing -vet-tabs -vet-atomic-access -strict-style -disallow-do -warnings-as-errors"

for dir in "$@"; do
	# Skip when nothing under src/ or fuzz/ changed since this package last
	# passed with the same compiler and flags. CHECK_KEY is computed once by
	# the caller; without it (CI, manual runs) everything is checked.
	if [ -n "${CHECK_KEY:-}" ]; then
		stamp="bin/.check/$(printf '%s' "$dir" | tr / -).stamp"
		if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$CHECK_KEY $dir" ]; then
			continue
		fi
	fi
	# Library packages have no entry point to check for.
	entry=$(grep -qs "^main :: proc" "$dir"/*.odin || echo -no-entry-point)
	# shellcheck disable=SC2086
	"$odin_bin" check "$dir" -collection:src=src $vet $entry
	if [ -n "${CHECK_KEY:-}" ]; then
		mkdir -p "$(dirname "$stamp")"
		printf '%s\n' "$CHECK_KEY $dir" >"$stamp"
	fi
done
