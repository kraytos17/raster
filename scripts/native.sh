#!/bin/sh
# Compile the C++ wrappers in native/, and meshoptimizer, into bin/native/libraster_native.a, unless
# it is newer than all of them.
set -eu

lib=bin/native/libraster_native.a
if [ -f "$lib" ] && [ -z "$(find native scripts/native.sh -newer "$lib" -print -quit)" ]; then
	exit 0
fi

mkdir -p bin/native
pids=""
for source in native/*.cpp native/meshoptimizer/*.cpp; do
	object="bin/native/$(basename "$source" .cpp).o"
	"${CXX:-clang++}" -O2 -fPIC -std=c++17 -Wall -Wextra -Werror -c "$source" -o "$object" &
	pids="$pids $!"
done
status=0
for pid in $pids; do
	wait "$pid" || status=1
done
[ "$status" -eq 0 ] || exit 1
rm -f "$lib"
ar rcs "$lib" bin/native/*.o
