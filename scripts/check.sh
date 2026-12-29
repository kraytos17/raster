#!/usr/bin/env sh
# Type-check and vet each package named on the command line.
# The checker flags of ols.json, warnings as errors.
set -eu

odin_bin="${ODIN_BIN:-odin}"
vet="-vet -vet-shadowing -vet-tabs -vet-atomic-access -strict-style -disallow-do -warnings-as-errors"

for dir in "$@"; do
	# Library packages have no entry point to check for.
	entry=$(grep -qs "^main :: proc" "$dir"/*.odin || echo -no-entry-point)
	# shellcheck disable=SC2086
	"$odin_bin" check "$dir" -collection:src=src $vet $entry
done
